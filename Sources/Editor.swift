import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// Use the property wrapper, also available in the standalone Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

extension Color {
    static let gold = Color(red: 1.00, green: 0.815, blue: 0.275)
    static let ink = Color(red: 0.075, green: 0.078, blue: 0.087)
    static let panel = Color(red: 0.118, green: 0.122, blue: 0.139)
    static let raised = Color.white.opacity(0.065)
    static let hairline = Color.white.opacity(0.10)
    static let mist = Color(red: 0.69, green: 0.70, blue: 0.75)
}

struct FlatButton: ButtonStyle {
    var highlighted = false
    var height: CGFloat = 33
    @Environment(\.isEnabled) private var enabled
    @ViewState private var over = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 13).frame(height: height)
            .foregroundStyle(highlighted ? Color.ink : .white)
            .background(highlighted ? Color.gold : (over ? Color.white.opacity(0.13) : .raised),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(highlighted ? 0 : 0.055)))
            .opacity(configuration.isPressed ? 0.65 : (enabled ? 1 : 0.4))
            .onHover { over = $0 }
    }
}

struct IconButton: View {
    let name: String
    let hint: String
    var size: CGFloat = 14
    let action: () -> Void
    @ViewState private var over = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: size, weight: .medium))
                .frame(width: 27, height: 27).contentShape(Rectangle())
                .background(over && enabled ? Color.raised : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).onHover { over = $0 }.help(hint).accessibilityLabel(hint)
    }
}

final class PreviewSurface: NSView {
    let videoLayer = AVPlayerLayer()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = videoLayer
        videoLayer.videoGravity = .resizeAspect
        videoLayer.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { nil }
}

struct MoviePreview: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> PreviewSurface {
        let surface = PreviewSurface(frame: .zero)
        surface.videoLayer.player = player
        return surface
    }
    func updateNSView(_ view: PreviewSurface, context: Context) {
        if view.videoLayer.player !== player { view.videoLayer.player = player }
    }
}

struct Editor: View {
    @ObservedObject var studio: Studio
    @ViewState private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let source = studio.source {
                HStack(spacing: 0) {
                    viewer(source)
                    Divider()
                    Inspector(studio: studio, source: source).frame(width: 288)
                }.disabled(studio.recording)
                Divider()
                Timeline(studio: studio).disabled(studio.recording)
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "livephoto").font(.system(size: 52)).foregroundStyle(Color.gold)
                    Text("录制屏幕，或将视频拖到这里").font(.title3)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.ink)
        .foregroundStyle(.white)
        .disabled(studio.busy && !studio.recording)
        .overlay {
            if studio.loading || studio.switching {
                ZStack {
                    Color.black.opacity(0.46)
                    ProgressView(studio.switching ? (studio.recording ? "正在保存录屏…" : "正在准备录屏…") : "正在载入素材…")
                        .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            if dropping {
                RoundedRectangle(cornerRadius: 14).fill(Color.gold.opacity(0.09))
                    .strokeBorder(Color.gold, style: StrokeStyle(lineWidth: 2, dash: [8, 5])).padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { items in
            guard let first = items.first, !studio.busy else { return false }
            first.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in studio.open(url) }
            }
            return true
        }
        .sheet(isPresented: $studio.showSettings) { CaptureSettings(studio: studio) }
        .sheet(isPresented: $studio.exportDialog) { ExportDialog(studio: studio) }
        .alert("拾帧", isPresented: Binding(get: { studio.message != nil }, set: { if !$0 { studio.message = nil } })) {
            Button("好") { studio.message = nil }
        } message: { Text(studio.message ?? "") }
        .alert("请允许屏幕录制", isPresented: $studio.permissionAlert) {
            Button("打开系统设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("在「隐私与安全性 → 屏幕与系统音频录制」中允许拾帧。若系统提示，请退出并重新打开拾帧。") }
        .alert("导出完成", isPresented: Binding(get: { studio.success != nil }, set: { if !$0 { studio.success = nil } })) {
            if let folder = studio.exportedURL {
                Button("打开文件夹") { NSWorkspace.shared.open(folder) }
            } else if let photos = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
                Button("打开「照片」") { NSWorkspace.shared.open(photos) }
            }
            Button("完成", role: .cancel) {}
        } message: { Text(studio.success ?? "") }
        .preferredColorScheme(.dark).tint(.gold)
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "livephoto").font(.system(size: 23, weight: .semibold)).foregroundStyle(Color.gold)
                Text("拾帧").font(.system(size: 18, weight: .semibold))
            }
            Divider().frame(height: 22).padding(.horizontal, 6)
            Button { studio.toggleRecording() } label: {
                HStack(spacing: 7) {
                    Image(systemName: studio.recording ? "stop.circle.fill" : "record.circle")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color(red: 1, green: 0.38, blue: 0.36))
                    Text(studio.recording ? "停止  \(studio.recordingTime)" : "开始录屏")
                    if studio.hotKeyAvailable {
                        Text(studio.shortcut.label).foregroundStyle(Color.mist).font(.system(size: 12))
                    }
                }
            }
            .buttonStyle(FlatButton())
            .help(studio.recording ? "停止录屏并编辑" : "选择屏幕、区域或窗口，按回车开始录制")
            Button { studio.openPanel() } label: { Label("导入视频", systemImage: "folder") }
                .buttonStyle(FlatButton()).disabled(studio.recording)
            Button {
                studio.pause()
                studio.refreshDisplays()
                studio.showSettings = true
            } label: {
                Label("录屏设置", systemImage: studio.hotKeyAvailable ? "slider.horizontal.3" : "exclamationmark.triangle")
                    .foregroundStyle(studio.hotKeyAvailable ? Color.mist : Color.orange)
                    .padding(.horizontal, 6).frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(studio.recording).help("选择屏幕、动态范围和快捷键  ⌘,")
            Spacer()
            IconButton(name: "arrow.uturn.backward", hint: "撤销  ⌘Z") { studio.undo() }.disabled(studio.history.isEmpty)
            IconButton(name: "arrow.uturn.forward", hint: "重做  ⇧⌘Z") { studio.undo(true) }.disabled(studio.redoStack.isEmpty)
            Divider().frame(height: 22).padding(.horizontal, 5)
            Button {
                studio.pause()
                studio.exportDialog = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                    Text("导出 \(studio.edits.moments.count) 张").fontWeight(.semibold)
                }
            }.buttonStyle(FlatButton(highlighted: true, height: 35))
                .disabled(studio.source == nil || studio.recording)
        }
        .padding(.horizontal, 20).frame(height: 61).background(Color.panel)
    }

    private func viewer(_ source: Source) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "film").foregroundStyle(Color.mist)
                Text(source.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if !source.isExample {
                    IconButton(name: "magnifyingglass", hint: "在访达中显示原片", size: 11) {
                        NSWorkspace.shared.activateFileViewerSelecting([source.url])
                    }
                }
                Spacer()
                Text(verbatim: "\(Int(source.size.width)) × \(Int(source.size.height))")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.mist)
                Text(source.range.label).font(.system(size: 10, weight: .bold))
                    .foregroundStyle(source.range.isHDR ? Color.gold : .mist)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.mist.opacity(0.44)))
            }.frame(height: 39)
            GeometryReader { geo in
                let scale = min(geo.size.width / source.size.width, geo.size.height / source.size.height)
                MoviePreview(player: studio.player)
                    .frame(width: source.size.width * scale, height: source.size.height * scale)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .onTapGesture { studio.play() }
            }
            HStack(spacing: 7) {
                Text(clockText(studio.cursor)).foregroundStyle(.white)
                Text("/  " + clockText(source.frames)).foregroundStyle(Color.mist)
                Spacer()
                if source.audio {
                    IconButton(name: studio.sound ? "speaker.wave.2.fill" : "speaker.slash.fill",
                               hint: studio.sound ? "静音并移除导出音轨" : "播放并导出声音") { studio.sound.toggle() }
                }
                Button { studio.play(selection: true) } label: {
                    Label("预览片段", systemImage: "play.rectangle")
                        .font(.system(size: 12)).padding(.horizontal, 3)
                }.buttonStyle(.plain).help("从所选片段的开头播放到结尾")
            }.font(.system(size: 12, design: .monospaced))
            .overlay {
                HStack(spacing: 16) {
                    IconButton(name: "backward.end.fill", hint: "上一帧  ←") { studio.seek(studio.cursor - 1) }
                    IconButton(name: studio.playing ? "pause.fill" : "play.fill", hint: "播放或暂停  空格", size: 20) {
                        studio.play()
                    }
                    IconButton(name: "forward.end.fill", hint: "下一帧  →") { studio.seek(studio.cursor + 1) }
                }
            }
            .frame(height: 51)
        }.padding(.horizontal, 20).background(Color.ink)
    }
}

struct Inspector: View {
    @ObservedObject var studio: Studio
    let source: Source
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("实况照片").font(.system(size: 15, weight: .semibold))
                Text("\(studio.edits.moments.count)").font(.system(size: 13, design: .rounded)).foregroundStyle(Color.mist)
                Spacer()
                Button { studio.add() } label: { Label("添加", systemImage: "plus") }
                    .buttonStyle(FlatButton(height: 28)).help("从播放头新增一段实况照片")
            }.padding(.horizontal, 16).frame(height: 55)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(studio.edits.moments) { clip in
                            row(clip).id(clip.id)
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 12)
                }.onChange(of: studio.edits.selected) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id) } }
                }
            }
            if let clip = studio.current {
                Divider()
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("片段时长").fontWeight(.medium)
                        Spacer()
                        IconButton(name: "minus", hint: "缩短 0.1 秒", size: 11) { studio.setLength(clip.count - 3) }
                            .disabled(clip.count <= frameRate)
                        Text(String(format: "%.2f 秒", seconds(clip.count)))
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.gold).frame(width: 66, height: 26).background(Color.ink, in: RoundedRectangle(cornerRadius: 5))
                        IconButton(name: "plus", hint: "增加 0.1 秒", size: 11) { studio.setLength(clip.count + 3) }
                            .disabled(clip.count >= min(studio.total, 6 * frameRate))
                    }
                    VStack(spacing: 3) {
                        Slider(value: Binding(get: { Double(clip.count) }, set: { studio.setLength(Int($0.rounded())) }),
                               in: Double(frameRate)...Double(6 * frameRate), step: 1,
                               onEditingChanged: { editing in editing ? studio.beginEdit() : studio.endEdit() })
                            .controlSize(.small).tint(.gold).disabled(studio.total == frameRate)
                        HStack {
                            Text("1 秒")
                            Spacer()
                            Text("6 秒")
                        }.font(.system(size: 11)).foregroundStyle(Color.mist)
                    }
                    Divider()
                    HStack {
                        Text("封面帧").fontWeight(.medium)
                        Spacer()
                        Button { studio.seek(clip.cover) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "diamond.fill").font(.system(size: 8))
                                Text(clockText(clip.cover)).font(.system(size: 12, design: .monospaced))
                            }.foregroundStyle(Color.gold)
                        }.buttonStyle(.plain).help("跳转到封面帧")
                    }
                    Button { studio.makeCover() } label: {
                        Label(clip.cover == studio.cursor ? "当前帧已设为封面" : (clip.contains(studio.cursor) ? "将当前帧设为封面" : "请移到片段内选择封面"),
                              systemImage: clip.cover == studio.cursor ? "checkmark.circle" : "photo")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(FlatButton(height: 33)).disabled(!clip.contains(studio.cursor) || clip.cover == studio.cursor)
                }
                .font(.system(size: 13)).padding(.horizontal, 18).padding(.vertical, 16)
            }
        }.background(Color.panel)
    }

    private func row(_ clip: Moment) -> some View {
        let active = clip.id == studio.edits.selected
        return HStack(spacing: 8) {
            Thumbnail(source: source, frame: clip.cover)
                .frame(width: 84, height: 52).clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 7) {
                Text(clip.name).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(active ? Color.gold : .white)
                Text(clockText(clip.start) + " · " + String(format: "%.2f 秒", seconds(clip.count)))
                    .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Color.mist)
                    .lineLimit(1).minimumScaleFactor(0.82)
            }
            Spacer(minLength: 0)
            if active && studio.edits.moments.count > 1 {
                IconButton(name: "trash", hint: "移除此片段", size: 12) { studio.removeActive() }.foregroundStyle(Color.mist)
            }
        }
        .padding(9).background(active ? Color.gold.opacity(0.075) : Color.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(active ? Color.gold.opacity(0.86) : .clear, lineWidth: 1.3))
        .contentShape(Rectangle()).onTapGesture { studio.select(clip) }
        .contextMenu {
            Button("查看封面") { studio.select(clip) }
            Button("移除片段", role: .destructive) {
                studio.select(clip)
                studio.removeActive()
            }.disabled(studio.edits.moments.count <= 1)
        }
    }
}
