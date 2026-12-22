import AppKit
import SwiftUI

struct CaptureSettings: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            Label("录屏设置", systemImage: "slider.horizontal.3").font(.title2.bold())
            VStack(alignment: .leading, spacing: 9) {
                Text("初始屏幕").fontWeight(.semibold)
                Picker("初始屏幕", selection: $studio.monitor) {
                    Text("跟随鼠标所在的屏幕").tag(UInt32(0))
                    ForEach(studio.displays) { display in
                        Text(verbatim: "\(display.name)  ·  \(display.width) × \(display.height)  ·  \(display.hdr ? "HDR" : "SDR")").tag(display.id)
                    }
                }.labelsHidden().frame(maxWidth: .infinity).accessibilityLabel("初始屏幕")
                Text("录屏前可切换屏幕、拖选区域或点选窗口。按回车开始，按 Esc 取消。").fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color.mist).font(.callout)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("动态范围").fontWeight(.semibold)
                Picker("动态范围", selection: $studio.forceSDR) {
                    Text("自动 · 优先 HDR").tag(false)
                    Text("仅 SDR").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Text(studio.forceSDR ? "所有屏幕均录制为 SDR。" : "支持扩展动态范围的屏幕使用 HDR，其他屏幕使用 SDR。导出时也可转为 SDR。")
                    .font(.callout).foregroundStyle(Color.mist).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("录制系统声音", isOn: $studio.captureSound).toggleStyle(.switch).controlSize(.small)
            Divider()
            HStack {
                Text("选择范围 / 停止录屏").fontWeight(.medium)
                Spacer()
                Button(studio.listening ? "请按组合键…" : studio.shortcut.label) { studio.beginListening() }
                    .buttonStyle(FlatButton(highlighted: studio.listening))
            }
            Text(studio.listening ? studio.shortcutHint : (studio.hotKeyAvailable ? "点击右侧快捷键即可更改。拾帧在后台时也可以使用。" : "快捷键被占用，请点击上方按键重新设置。"))
                .font(.callout).foregroundStyle(studio.hotKeyAvailable ? Color.mist : Color.orange)
            HStack {
                Button("打开录屏文件夹") {
                    do {
                        try FileManager.default.createDirectory(at: Recorder.library, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(Recorder.library)
                    } catch {
                        studio.showSettings = false
                        studio.message = error.localizedDescription
                    }
                }.buttonStyle(.link)
                Spacer()
                Button("完成") {
                    studio.endListening()
                    studio.showSettings = false
                }.buttonStyle(FlatButton(highlighted: true)).keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width: 438)
            .background(Color.panel).preferredColorScheme(.dark)
            .onDisappear { studio.endListening() }
    }
}

struct ExportDialog: View {
    @ObservedObject var studio: Studio
    @ViewState private var toPhotos = true
    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 10) {
                Image(systemName: "livephoto").foregroundStyle(Color.gold)
                Text("导出 \(studio.edits.moments.count) 张实况照片")
            }.font(.title2.bold())
            if let step = studio.exportProgress {
                ProgressView(value: Double(step), total: Double(studio.edits.moments.count)).tint(.gold)
                HStack {
                    Text(studio.finishingPhotos ? "正在添加到「照片」…" : "正在生成实况照片  \(step) / \(studio.edits.moments.count)")
                        .foregroundStyle(Color.mist)
                    Spacer()
                    Button("取消") { studio.cancelExport() }
                        .buttonStyle(FlatButton()).disabled(studio.finishingPhotos)
                }
            } else {
                Picker("存储到", selection: $toPhotos) {
                    Text("照片图库").tag(true)
                    Text("文件夹").tag(false)
                }.pickerStyle(.segmented)
                Text(toPhotos ? "每个片段会存为一张实况照片。要发到 iPhone，请在「照片」中选中它，点「共享」→「隔空投送」。" : "每张实况照片包含 HEIC 封面和同名 MOV 视频，需成对保留。单独发送 HEIC 只有静态图。要隔空投送实况照片，请选「照片图库」。")
                    .foregroundStyle(Color.mist).font(.callout).fixedSize(horizontal: false, vertical: true)
                Divider()
                if studio.source?.range.isHDR == true {
                    Picker("动态范围", selection: $studio.downconvert) {
                        Text("保留 HDR").tag(false)
                        Text("转为 SDR").tag(true)
                    }.pickerStyle(.segmented)
                }
                if studio.source?.audio == true {
                    Toggle("保留声音", isOn: $studio.sound)
                }
                if let source = studio.source {
                    Text(verbatim: "\(Int(source.size.width)) × \(Int(source.size.height))  ·  \(studio.outputRange.label)  ·  HEVC  ·  30 fps")
                        .font(.callout.monospacedDigit()).foregroundStyle(Color.mist)
                }
                HStack {
                    Spacer()
                    Button("取消") { studio.exportDialog = false }
                        .buttonStyle(FlatButton()).keyboardShortcut(.cancelAction)
                    Button(toPhotos ? "添加到照片" : "选择文件夹…") {
                        studio.beginExport(photos: toPhotos)
                    }.buttonStyle(FlatButton(highlighted: true)).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(26).frame(width: 420)
            .background(Color.panel).interactiveDismissDisabled(studio.exportProgress != nil)
            .preferredColorScheme(.dark)
    }
}
