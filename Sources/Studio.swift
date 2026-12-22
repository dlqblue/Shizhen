import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct EditState: Equatable, Codable {
    var moments: [Moment] = []
    var selected: UUID?
    var active: Moment? { moments.first { $0.id == selected } }
}

// Reopening a recording restores its selections without modifying the original movie.
private struct Draft: Codable {
    let file: URL
    let revision: Date
    let state: EditState

    static var recent: [Draft] {
        guard let data = UserDefaults.standard.data(forKey: "recentEdits") else { return [] }
        return (try? JSONDecoder().decode([Draft].self, from: data)) ?? []
    }

    static func load(for source: Source) -> EditState? {
        guard !source.isExample, let revision = source.revision,
              let item = recent.first(where: { $0.file == source.url && $0.revision == revision }),
              item.state.active != nil else { return nil }
        do {
            for clip in item.state.moments { try clip.validate(total: source.frames) }
            return item.state
        } catch { return nil }
    }

    static func save(_ edits: EditState, for source: Source?) {
        guard let source, !source.isExample, let revision = source.revision else { return }
        var next = recent.filter { $0.file != source.url }
        next.insert(Draft(file: source.url, revision: revision, state: edits), at: 0)
        if let data = try? JSONEncoder().encode(Array(next.prefix(30))) {
            UserDefaults.standard.set(data, forKey: "recentEdits")
        }
    }
}

@MainActor
final class Studio: NSObject, ObservableObject {
    @Published var source: Source?
    @Published var edits = EditState()
    @Published var cursor = 0
    @Published var playing = false
    @Published var sound = false { didSet { player.isMuted = !sound } }
    @Published var downconvert = false
    @Published var startFrame = 0
    @Published var visibleFrames = 1
    @Published var displays = Display.connected
    @Published var monitor = UInt32(UserDefaults.standard.integer(forKey: "monitor")) {
        didSet { UserDefaults.standard.set(Int(monitor), forKey: "monitor") }
    }
    @Published var forceSDR = UserDefaults.standard.bool(forKey: "forceSDR") {
        didSet { UserDefaults.standard.set(forceSDR, forKey: "forceSDR") }
    }
    @Published var captureSound = UserDefaults.standard.bool(forKey: "captureSound") {
        didSet { UserDefaults.standard.set(captureSound, forKey: "captureSound") }
    }
    @Published var shortcut = Shortcut.saved
    @Published var hotKeyAvailable = false
    @Published var listening = false
    @Published var shortcutHint = ""
    @Published var loading = false
    @Published var recording = false
    @Published var switching = false
    @Published var recordingTime = "00:00"
    @Published var message: String?
    @Published var permissionAlert = false
    @Published var exportDialog = false
    @Published var exportProgress: Int?
    @Published var finishingPhotos = false
    @Published var success: String?
    @Published var exportedURL: URL?
    @Published var showSettings = false
    @Published var history: [EditState] = []
    @Published var redoStack: [EditState] = []

    let player = AVPlayer()
    weak var window: NSWindow?
    @Published private var picker: CapturePicker?
    private let recorder = Recorder()
    private let hotKey = GlobalKey()
    private var timeObserver: Any?
    private var keyMonitor: Any?
    private var shortcutMonitor: Any?
    private var statusItem: NSStatusItem?
    private var recordTimer: Timer?
    private var exportTask: Task<Void, Never>?
    private var recordError: Error?
    private var generation = 0
    private var playEnd = 0
    private var playStart = 0
    private var counter = 0
    private var dragStart: EditState?

    var current: Moment? { edits.active }
    var total: Int { source?.frames ?? 0 }
    var busy: Bool { picker != nil || loading || recording || switching || exportProgress != nil }
    var canEdit: Bool { !busy && !exportDialog && !listening && !showSettings }
    var display: Display? {
        let id = monitor == 0 ? Display.underPointer() : monitor
        return displays.first { $0.id == id } ?? displays.first
    }
    var outputRange: DynamicRange { downconvert ? .sdr : (source?.range ?? .sdr) }

    override init() {
        super.init()
        hotKey.pressed = { [weak self] in
            Task { @MainActor in
                guard let self, !self.listening, !self.showSettings, !self.exportDialog,
                      NSApp.modalWindow == nil else { return }
                self.toggleRecording()
            }
        }
        hotKeyAvailable = hotKey.bind(shortcut)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: mediaTime(1), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshDisplays),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelSelection),
            name: NSApplication.willHideNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancelSelection),
            name: NSWorkspace.screensDidSleepNotification, object: nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.canEdit, self.window?.isKeyWindow == true, self.source != nil,
                  !(self.window?.firstResponder is NSTextView),
                  event.modifierFlags.intersection([.control, .command, .option]).isEmpty else { return event }
            switch event.keyCode {
            case 49: if !event.isARepeat { self.play() }
            case 123: self.seek(self.cursor - (event.modifierFlags.contains(.shift) ? frameRate : 1))
            case 124: self.seek(self.cursor + (event.modifierFlags.contains(.shift) ? frameRate : 1))
            case 51, 117: self.removeActive()
            default: return event
            }
            return nil
        }
    }

    @objc private func cancelSelection() { picker?.cancel() }

    @objc func refreshDisplays() {
        let current = Display.connected
        if let picker, current != displays || !picker.layoutIsCurrent { picker.cancel() }
        displays = current
        if monitor != 0 && !displays.contains(where: { $0.id == monitor }) { monitor = 0 }
    }

    func beginListening() {
        guard !listening else { return }
        hotKey.clear()
        listening = true
        shortcutHint = "按下组合键，按 Esc 取消"
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.endListening(); return nil }
            guard let key = Shortcut(event: event) else {
                self.shortcutHint = "请同时按住 ⌘、⌥ 或 ⌃ 中的至少一个键"
                return nil
            }
            if !self.hotKey.bind(key) {
                self.shortcutHint = "该组合键已被占用，请换一组"
                return nil
            }
            self.shortcut = key
            UserDefaults.standard.set(try? JSONEncoder().encode(key), forKey: "recordShortcut")
            self.endListening()
            return nil
        }
    }

    func endListening() {
        guard listening else { return }
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        listening = false
        hotKeyAvailable = hotKey.bind(shortcut)
        shortcutHint = ""
    }

    func openPanel() {
        guard !busy else { return }
        pause()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "导入"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        guard picker == nil, !recording, !switching, exportProgress == nil else { return }
        pause()
        loading = true
        generation += 1
        let version = generation
        Task {
            do {
                let input = try await Source.open(url)
                let item = try await input.playerItem()
                guard version == generation else { return }
                source = input
                downconvert = false
                sound = input.audio
                player.replaceCurrentItem(with: item)
                player.isMuted = !sound
                var moments = [Moment(number: 1, start: 0, count: min(total, 3 * frameRate))]
                if input.isExample {
                    moments = [Moment(number: 1, start: 24, count: 90, cover: 69),
                               Moment(number: 2, start: 188, count: 120, cover: 248)]
                }
                history = []
                redoStack = []
                edits = Draft.load(for: input) ?? EditState(moments: moments, selected: moments[0].id)
                counter = edits.moments.map(\.number).max() ?? 1
                visibleFrames = min(total, 30 * frameRate)
                startFrame = 0
                seek(current?.cover ?? 0)
                success = nil
            } catch {
                if version == generation { message = error.localizedDescription }
            }
            if version == generation { loading = false }
        }
    }

    func pause() {
        playing = false
        player.pause()
    }

    func seek(_ frame: Int, follow: Bool = true) {
        pause()
        cursor = min(max(0, total - 1), max(0, frame))
        if follow { reveal(cursor) }
        player.seek(to: mediaTime(cursor), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func reveal(_ frame: Int) {
        if frame < startFrame || frame >= startFrame + visibleFrames {
            startFrame = max(0, min(total - visibleFrames, frame - visibleFrames / 2))
        }
    }

    func zoom(_ factor: Double) {
        let position = Double(cursor - startFrame) / Double(max(1, visibleFrames))
        visibleFrames = min(total, max(2 * frameRate, Int((Double(visibleFrames) * factor).rounded())))
        startFrame = max(0, min(total - visibleFrames, cursor - Int(position * Double(visibleFrames))))
    }

    func play(selection: Bool = false) {
        if playing { pause(); return }
        guard let clip = current else { return }
        playStart = selection ? clip.start : (cursor >= total - 1 ? 0 : cursor)
        playEnd = selection ? clip.end : total
        seek(playStart)
        playing = true
        player.play()
    }

    private func tick(_ time: CMTime) {
        guard playing, time.seconds.isFinite else { return }
        let frame = Int((time.seconds * Double(frameRate)).rounded(.down))
        guard frame >= playStart else { return }
        if frame >= playEnd - 1 {
            seek(playEnd - 1)
        } else {
            cursor = frame
            reveal(cursor)
        }
    }

    func select(_ moment: Moment) {
        guard edits.moments.contains(where: { $0.id == moment.id }) else { return }
        edits.selected = moment.id
        seek(moment.cover)
    }

    func remember(_ state: EditState) {
        guard state != edits else { return }
        history.append(state)
        if history.count > 100 { history.removeFirst() }
        redoStack = []
        Draft.save(edits, for: source)
    }

    func undo(_ redo: Bool = false) {
        guard canEdit else { return }
        if redo, let value = redoStack.popLast() {
            history.append(edits)
            edits = value
        } else if !redo, let value = history.popLast() {
            redoStack.append(edits)
            edits = value
        }
        Draft.save(edits, for: source)
        if let clip = current { seek(clip.cover) }
    }

    func add() {
        guard let clip = current else { return }
        let before = edits
        counter += 1
        let length = min(total, 3 * frameRate)
        let point = clip.contains(cursor) && clip.end < total ? clip.end : cursor
        let moment = Moment(number: counter, start: min(total - length, point), count: length)
        edits.moments.append(moment)
        select(moment)
        remember(before)
    }

    func removeActive() {
        guard edits.moments.count > 1, let index = edits.moments.firstIndex(where: { $0.id == edits.selected }) else { return }
        let before = edits
        edits.moments.remove(at: index)
        select(edits.moments[min(index, edits.moments.count - 1)])
        remember(before)
    }

    func beginEdit() {
        if dragStart == nil { dragStart = edits }
        pause()
    }

    func endEdit() {
        if let dragStart { remember(dragStart) }
        dragStart = nil
    }

    func update(_ clip: Moment, seekTo: Int? = nil) {
        guard let index = edits.moments.firstIndex(where: { $0.id == clip.id }) else { return }
        let before = edits
        edits.moments[index] = clip
        if dragStart == nil { remember(before) }
        if let seekTo { seek(seekTo, follow: dragStart == nil) }
    }

    func setLength(_ frames: Int) {
        guard var clip = current else { return }
        clip.setLength(frames, total: total)
        update(clip, seekTo: clip.end - 1)
    }

    func makeCover() {
        guard var clip = current, clip.contains(cursor) else { return }
        clip.cover = cursor
        update(clip)
    }

    @objc func toggleRecording() {
        guard !switching, !loading, exportProgress == nil else { return }
        if recording { finishCapture(); return }
        if let picker { picker.cancel(); return }
        refreshDisplays()
        guard let initial = display else { message = "没有可用的显示器。"; return }
        pause()
        let wasVisible = window?.isVisible == true && window?.isMiniaturized == false
        let wasActive = NSApp.isActive
        let selector = CapturePicker(initial: initial, forceSDR: forceSDR) { [weak self] target in
            guard let self else { return }
            self.picker = nil
            if let target {
                self.beginCapture(target)
            } else if wasVisible {
                if wasActive { self.showWindow() }
                else { self.window?.orderFront(nil) }
            }
        }
        picker = selector
        if wasVisible { window?.orderOut(nil) }
        selector.present(displays: displays)
    }

    private func beginCapture(_ target: CaptureTarget) {
        let hdr = !forceSDR && target.display.hdr
        switching = true
        recordError = nil
        Task { [self] in
            do {
                try await recorder.start(target: target, hdr: hdr, sound: captureSound) { [weak self] error in
                    Task { @MainActor in
                        guard let self else { return }
                        self.recordError = error
                        if self.recording && !self.switching { self.finishCapture() }
                    }
                }
                recording = true
                switching = false
                if recordError != nil { finishCapture(); return }
                window?.orderOut(nil)
                showStopButton()
            } catch {
                switching = false
                showWindow()
                if !CGPreflightScreenCaptureAccess() { permissionAlert = true }
                else { message = error.localizedDescription }
            }
        }
    }

    private func showStopButton() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(toggleRecording)
        item.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "停止录屏")
        item.button?.imagePosition = .imageLeading
        item.button?.contentTintColor = .systemRed
        item.button?.toolTip = "停止录屏并编辑"
        recordingTime = "00:00"
        item.button?.title = " 00:00"
        let start = Date()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.recordingTime = clockText(Int(Date().timeIntervalSince(start)) * frameRate, precise: false)
                self.statusItem?.button?.title = " " + self.recordingTime
            }
        }
    }

    func showWindow() {
        guard picker == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func finishCapture(after: (() -> Void)? = nil) {
        switching = true
        recordTimer?.invalidate()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        Task {
            do {
                let url = try await recorder.stop()
                recording = false
                switching = false
                if after == nil {
                    showWindow()
                    open(url)
                    if let recordError { message = "录屏意外中断，已保留可用部分。\n" + recordError.localizedDescription }
                }
            } catch {
                recording = false
                switching = false
                showWindow()
                message = (recordError ?? error).localizedDescription
            }
            after?()
        }
    }

    func beginExport(photos: Bool) {
        guard let source, !busy else { return }
        let files = FileManager.default
        var parent = files.temporaryDirectory
        if !photos {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "导出到这里"
            panel.message = "将在所选位置新建文件夹，每张实况照片包含同名的 HEIC 和 MOV。"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            parent = folder
        }
        let date = DateFormatter()
        date.dateFormat = "yyyyMMdd-HHmmss"
        let name = "拾帧 " + date.string(from: Date())
        let destination = parent.appendingPathComponent(name, isDirectory: true)
        let staging = parent.appendingPathComponent(".shizhen-\(UUID().uuidString)", isDirectory: true)
        let clips = edits.moments
        let range = outputRange
        let includeSound = sound
        exportProgress = 0
        finishingPhotos = false
        pause()
        exportTask = Task {
            defer {
                try? files.removeItem(at: staging)
                exportProgress = nil
                finishingPhotos = false
                exportTask = nil
                exportDialog = false
            }
            do {
                try files.createDirectory(at: staging, withIntermediateDirectories: false)
                var pairs = [LivePair]()
                for (i, moment) in clips.enumerated() {
                    try Task.checkCancellation()
                    let base = String(format: "Live-%02d", moment.number)
                    let pair = try await LiveExporter.export(source: source, moment: moment, range: range,
                                                            sound: includeSound, folder: staging, base: base)
                    pairs.append(pair)
                    exportProgress = i + 1
                }
                try Task.checkCancellation()
                if photos {
                    finishingPhotos = true
                    try await LiveExporter.addToPhotos(pairs)
                    exportedURL = nil
                    success = "已将 \(pairs.count) 张实况照片添加到「照片」。要传到 iPhone，请选中实况照片，点「共享」→「隔空投送」。"
                } else {
                    try files.moveItem(at: staging, to: destination)
                    exportedURL = destination
                    success = "已导出 \(pairs.count) 组 HEIC 和 MOV。请成对保留文件。单独发送 HEIC 只有静态封面。"
                }
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func cancelExport() { exportTask?.cancel() }
}
