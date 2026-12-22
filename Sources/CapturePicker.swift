import AppKit
import SwiftUI

enum PickerMode: String, CaseIterable {
    case screen = "整屏", region = "区域", window = "窗口"

    var icon: String {
        switch self {
        case .screen: return "display"
        case .region: return "rectangle.dashed"
        case .window: return "macwindow"
        }
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class CapturePicker {
    private(set) var display: Display
    private(set) var mode = PickerMode.screen
    private(set) var selection: CaptureTarget.Kind? = .screen
    private let forceSDR: Bool
    private var panels: [SelectionPanel] = []
    private var canvases: [SelectionCanvas] = []
    private var keyMonitor: Any?
    private var completion: ((CaptureTarget?) -> Void)?
    private var windows = [CaptureWindow]()
    private var sampledAt: TimeInterval = 0

    var multipleDisplays: Bool { canvases.count > 1 }
    var layoutIsCurrent: Bool { canvases.allSatisfy { $0.layoutIsCurrent } }

    init(initial: Display, forceSDR: Bool, completion: @escaping (CaptureTarget?) -> Void) {
        display = initial
        self.forceSDR = forceSDR
        self.completion = completion
    }

    func present(displays: [Display]) {
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let item = displays.first(where: { $0.id == id }) else { continue }
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            let canvas = SelectionCanvas(picker: self, display: item, frame: screen.frame,
                                         visible: screen.visibleFrame, quartz: CGDisplayBounds(id),
                                         hdr: item.hdr && !forceSDR)
            panel.contentView = canvas
            panel.setFrame(screen.frame, display: false)
            panels.append(panel)
            canvases.append(canvas)
        }
        guard let index = canvases.firstIndex(where: { $0.display.id == display.id }) else { cancel(); return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.cancel(); return nil }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            guard !event.isARepeat, !self.isDragging else { return nil }
            switch event.keyCode {
            case 36, 76: self.confirm()
            case 48: self.nextDisplay()
            case 49: self.choose(self.mode == .window ? .region : .window, on: self.display)
            default: return event
            }
            return nil
        }
        refresh()
        for panel in panels { panel.orderFrontRegardless() }
        panels[index].makeKeyAndOrderFront(nil)
    }

    private var isDragging: Bool { canvases.contains { $0.dragging } }
    var target: CaptureTarget? {
        guard let selection else { return nil }
        if case .region(let rect) = selection, !CaptureArea.isUsable(rect) { return nil }
        return CaptureTarget(display: display, kind: selection)
    }

    func window(at point: CGPoint, screen: CGRect, fresh: Bool = false) -> CaptureWindow? {
        let now = ProcessInfo.processInfo.systemUptime
        if fresh || now - sampledAt > 0.2 {
            windows = CaptureWindow.visible()
            sampledAt = now
        }
        return CaptureWindow.hit(point, on: screen, in: windows)
    }

    func choose(_ mode: PickerMode, on display: Display, selection: CaptureTarget.Kind? = nil) {
        self.display = display
        self.mode = mode
        self.selection = mode == .screen ? .screen : selection
        refresh()
    }

    func nextDisplay() {
        guard canvases.count > 1, let current = canvases.firstIndex(where: { $0.display.id == display.id }) else { return }
        let next = (current + 1) % canvases.count
        choose(.screen, on: canvases[next].display)
        panels[next].makeKeyAndOrderFront(nil)
    }

    private func refresh() { canvases.forEach { $0.refresh() } }

    func confirm() {
        guard layoutIsCurrent else { cancel(); return }
        guard let target, !isDragging else { NSSound.beep(); return }
        finish(target)
    }
    func cancel() { finish(nil) }

    private func finish(_ result: CaptureTarget?) {
        guard let callback = completion else { return }
        completion = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        NSCursor.arrow.set()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        canvases.removeAll()
        callback(result)
    }
}

// Keep the tool strip on the selected display. Other screens offer a one-click
// switch, and accept a click on a window or a freehand drag immediately.
private struct PickerBar: View {
    let display: Display
    let hdr: Bool
    let active: Bool
    let mode: PickerMode
    let target: CaptureTarget?
    let multipleDisplays: Bool
    let nextDisplay: () -> Void
    let choose: (PickerMode) -> Void
    let confirm: () -> Void
    let cancel: () -> Void
    let move: (Bool) -> Void

    private var hint: String {
        switch target?.kind {
        case .screen: return "点选窗口，或拖动框选区域"
        case .region: return "拖动选区可移动，拖动边缘可缩放"
        case .window(let window): return window.appName + "  ·  仅录制此窗口"
        case nil:
            if mode == .window { return "移动鼠标高亮窗口，点击选取" }
            return "按住鼠标拖出区域，宽高至少 32 点"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "display").foregroundStyle(active ? Color.gold : Color.mist)
                Text(display.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text(hdr ? "HDR" : "SDR").font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 2).foregroundStyle(hdr ? Color.gold : Color.mist)
                    .background((hdr ? Color.gold : Color.white).opacity(0.11), in: RoundedRectangle(cornerRadius: 4))
                if active {
                    if let target {
                        let (w, h) = target.pixels
                        Text(verbatim: "\(w) × \(h)").monospacedDigit().fixedSize()
                    }
                    Spacer(minLength: 2)
                    Text(hint).foregroundStyle(Color.mist).lineLimit(1)
                } else {
                    Spacer(minLength: 0)
                    Button("选取整屏") { choose(.screen) }.buttonStyle(FlatButton(height: 29))
                }
            }.font(.system(size: 12))
            if active {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(Color.mist)
                        .frame(width: 23, height: 32).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in move(true) }.onEnded { _ in move(false) })
                        .help("拖动工具栏")
                    ForEach(PickerMode.allCases, id: \.self) { item in
                        Button { choose(item) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.icon).font(.system(size: 15))
                                Text(item.rawValue)
                            }.font(.system(size: 13, weight: .medium))
                                .foregroundStyle(item == mode ? Color.gold : .white)
                                .frame(width: 76, height: 33)
                                .background(item == mode ? Color.gold.opacity(0.13) : Color.raised,
                                            in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if multipleDisplays {
                        Button("切屏  ⇥", action: nextDisplay).buttonStyle(FlatButton())
                            .help("切换到下一块屏幕  Tab")
                    }
                    Spacer(minLength: 0)
                    Button("取消  esc", action: cancel).buttonStyle(FlatButton())
                    Button("开始录制  ↩", action: confirm).buttonStyle(FlatButton(highlighted: true))
                        .disabled(target == nil)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.panel.opacity(0.99), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.18)))
        .foregroundStyle(.white).preferredColorScheme(.dark)
    }
}

final class SelectionCanvas: NSView {
    let display: Display
    private let quartz: CGRect
    private let safeBounds: CGRect
    private let hdr: Bool
    private weak var picker: CapturePicker?
    private var bar: NSHostingView<PickerBar>?
    private var barStart: (mouse: CGPoint, origin: CGPoint)?
    private var active = false
    private var mode = PickerMode.screen
    private var selection: CaptureTarget.Kind?
    private var hover: CaptureWindow? {
        didSet { if oldValue != hover { needsDisplay = true } }
    }
    private var press: (point: CGPoint, rect: CGRect?, grip: CaptureArea.Grip?)?
    private(set) var dragging = false
    private let gold = NSColor(srgbRed: 1, green: 0.815, blue: 0.275, alpha: 1)

    var layoutIsCurrent: Bool { quartz == CGDisplayBounds(display.id) }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(picker: CapturePicker, display: Display, frame: CGRect, visible: CGRect, quartz: CGRect, hdr: Bool) {
        self.picker = picker
        self.display = display
        self.quartz = quartz
        self.hdr = hdr
        safeBounds = CGRect(x: visible.minX - frame.minX, y: frame.maxY - visible.maxY,
                            width: visible.width, height: visible.height).insetBy(dx: 12, dy: 12)
        super.init(frame: CGRect(origin: .zero, size: frame.size))
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways,
                                                            .inVisibleRect, .cursorUpdate], owner: self))
    }
    required init?(coder: NSCoder) { nil }

    func refresh() {
        guard let picker else { return }
        let wasActive = active
        active = picker.display.id == display.id
        // A window can span two monitors. The independent stream records the
        // entire window, so highlight each visible portion of it.
        var next = active ? picker.selection : nil
        if !active, case .window(let chosen) = picker.selection, chosen.frame.intersects(quartz) {
            next = .window(chosen)
        }
        let currentMode = active ? picker.mode : .screen
        guard bar == nil || active != wasActive || next != selection || currentMode != mode else { return }
        let previous = region
        selection = next
        mode = currentMode
        hover = nil
        if let previous, let region {
            // Only invalidate the changing part of a Retina display during a drag.
            setNeedsDisplay(previous.union(region).insetBy(dx: -165, dy: -54))
            if previous.size == region.size { return }
        } else {
            needsDisplay = true
        }
        let contents = PickerBar(display: display, hdr: hdr, active: active, mode: mode, target: active ? picker.target : nil,
                                 multipleDisplays: picker.multipleDisplays && safeBounds.width >= 570,
                                 nextDisplay: { [weak picker] in picker?.nextDisplay() },
                                 choose: { [weak self] tool in
                                     guard let self else { return }
                                     self.picker?.choose(tool, on: self.display)
                                 }, confirm: { [weak picker] in picker?.confirm() },
                                 cancel: { [weak picker] in picker?.cancel() },
                                 move: { [weak self] down in self?.moveBar(down) })
        let host: NSHostingView<PickerBar>
        if let bar {
            host = bar
            host.rootView = contents
        } else {
            host = NSHostingView(rootView: contents)
            host.sizingOptions = []
            host.wantsLayer = true
            host.layer?.shadowColor = NSColor.black.cgColor
            host.layer?.shadowOpacity = 0.32
            host.layer?.shadowRadius = 14
            host.layer?.shadowOffset = CGSize(width: 0, height: -4)
            bar = host
            addSubview(host)
        }
        if wasActive != active || host.frame.isEmpty {
            let size = CGSize(width: min(safeBounds.width, active ? (picker.multipleDisplays ? 590 : 542) : 320), height: active ? 89 : 55)
            host.frame = CGRect(x: (safeBounds.midX - size.width / 2).rounded(),
                                y: safeBounds.maxY - size.height - 14, width: size.width, height: size.height)
        }
    }

    private func moveBar(_ down: Bool) {
        guard down, let bar else { barStart = nil; return }
        let mouse = NSEvent.mouseLocation
        guard let start = barStart else { barStart = (mouse, bar.frame.origin); return }
        let x = start.origin.x + mouse.x - start.mouse.x
        let y = start.origin.y - mouse.y + start.mouse.y
        bar.setFrameOrigin(CGPoint(x: max(safeBounds.minX, min(x, safeBounds.maxX - bar.frame.width)),
                                   y: max(safeBounds.minY, min(y, safeBounds.maxY - bar.frame.height))))
    }

    private var region: CGRect? {
        if case .region(let rect) = selection { return rect }
        return nil
    }

    private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hover = nil }
    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard press == nil else { return }
        let point = location(event)
        if bar?.frame.contains(point) == true || !bounds.contains(point) {
            hover = nil
            NSCursor.arrow.set()
            return
        }
        if let rect = region, let grip = CaptureArea.Grip.hit(point, in: rect) {
            hover = nil
            if grip == .move { NSCursor.openHand.set(); return }
            let position: NSCursor.FrameResizePosition
            switch (grip.x, grip.y) {
            case (-1, -1): position = .topLeft
            case (1, -1): position = .topRight
            case (-1, 1): position = .bottomLeft
            case (1, 1): position = .bottomRight
            case (-1, 0): position = .left
            case (1, 0): position = .right
            case (0, -1): position = .top
            default: position = .bottom
            }
            NSCursor.frameResize(position: position, directions: .all).set()
            return
        }
        let candidate = mode == .region ? nil : picker?.window(at: point, screen: quartz)
        if case .window(let chosen) = selection, chosen == candidate { hover = nil }
        else { hover = candidate }
        (candidate == nil ? NSCursor.crosshair : NSCursor.pointingHand).set()
    }

    override func mouseDown(with event: NSEvent) {
        let point = location(event)
        guard bar?.frame.contains(point) != true else { return }
        let grip = region.flatMap { CaptureArea.Grip.hit(point, in: $0) }
        press = (point, region, grip)
        if grip == .move { NSCursor.closedHand.set() }
        dragging = false
        hover = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let picker else { return }
        let point = location(event)
        guard dragging || hypot(point.x - press.point.x, point.y - press.point.y) >= 3 else { return }
        dragging = true
        let rect = CaptureArea.drag(from: press.point, to: point, on: display, original: press.rect, grip: press.grip)
        picker.choose(.region, on: display, selection: .region(rect))
    }

    override func mouseUp(with event: NSEvent) {
        guard let press, let picker else { return }
        if dragging { mouseDragged(with: event) }
        self.press = nil
        if dragging {
            dragging = false
            if let region, !CaptureArea.isUsable(region) { picker.choose(.region, on: display) }
            NSCursor.arrow.set()
            return
        }
        guard press.grip == nil, mode != .region else { return }
        if let candidate = picker.window(at: press.point, screen: quartz, fresh: true) {
            picker.choose(.window, on: display, selection: .window(candidate))
        } else if mode == .screen {
            picker.choose(.screen, on: display)
        }
    }

    override func rightMouseDown(with event: NSEvent) { picker?.cancel() }

    override func draw(_ dirtyRect: NSRect) {
        // A nearly transparent fill keeps the clear portion mouse-interactive.
        NSColor.black.withAlphaComponent(0.012).setFill()
        dirtyRect.fill(using: .copy)
        let focus: CGRect
        switch selection {
        case .screen: focus = bounds
        case .region(let rect): focus = rect
        case .window(let window): focus = window.localRect(on: quartz).intersection(bounds)
        case nil: focus = .null
        }
        let shade = NSBezierPath(rect: bounds)
        shade.windingRule = .evenOdd
        if !focus.isEmpty { shade.appendRect(focus) }
        NSColor.black.withAlphaComponent(active ? 0.44 : 0.51).setFill()
        shade.fill()
        if !focus.isEmpty {
            let stroke = NSBezierPath(rect: focus.insetBy(dx: 1.5, dy: 1.5))
            stroke.lineWidth = 3
            gold.setStroke()
            stroke.stroke()
            if let region {
                let (w, h) = CaptureTarget.pixels(region.size, scale: display.scale)
                badge("\(w) × \(h)", near: region)
                for handle in CaptureArea.Grip.handles {
                    let p = handle.location(region)
                    let dot = NSBezierPath(ovalIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
                    NSColor.white.setFill()
                    dot.fill()
                    NSColor.black.withAlphaComponent(0.6).setStroke()
                    dot.stroke()
                }
            }
        }
        if let hover {
            let rect = hover.localRect(on: quartz).intersection(bounds)
            guard !rect.isEmpty else { return }
            let preview = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
            gold.withAlphaComponent(0.17).setFill()
            preview.fill()
            NSColor.white.setStroke()
            preview.lineWidth = 2
            preview.stroke()
            badge("点击选取  ·  " + hover.appName, near: rect)
        }
    }

    private func badge(_ label: String, near rect: CGRect) {
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        let size = text.size()
        let width = ceil(size.width) + 24
        let x = max(8, min(bounds.maxX - width - 8, rect.midX - width / 2))
        let y = rect.minY >= 48 ? rect.minY - 40 : rect.minY + 12
        let box = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: 29)
        NSColor.black.withAlphaComponent(0.86).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        text.draw(at: CGPoint(x: box.minX + 12, y: (box.midY - size.height / 2).rounded()))
    }
}
