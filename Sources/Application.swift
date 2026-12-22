import AppKit
import SwiftUI

@main @MainActor
final class ShizhenApplication: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private var studio: Studio!
    private var pending: URL?

    static func main() {
        let app = NSApplication.shared
        let delegate = ShizhenApplication()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        studio = Studio()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = menu()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1190, height: 790),
                          styleMask: [.titled, .fullSizeContentView, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "拾帧"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Color.panel)
        let root = NSHostingView(rootView: Editor(studio: studio))
        root.sizingOptions = []
        window.contentView = root
        window.minSize = NSSize(width: 970, height: 693)
        window.setFrameAutosaveName("ShizhenEditor")
        if !window.setFrameUsingName("ShizhenEditor") { window.center() }
        studio.window = window
        studio.showWindow()
        let argument = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("/") }).map { URL(fileURLWithPath: $0) }
        if let url = pending ?? argument ?? Bundle.main.url(forResource: "Sunset", withExtension: "mp4") {
            studio.open(url)
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if let studio {
            guard studio.canEdit else { return }
            studio.showWindow()
            studio.open(url)
        } else { pending = url }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        studio?.showWindow()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard studio.exportProgress == nil, !studio.switching else { return false }
        studio.pause()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let studio else { return .terminateNow }
        if studio.exportProgress != nil || studio.switching { return .terminateCancel }
        if studio.recording {
            studio.finishCapture { sender.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        return .terminateNow
    }

    private func menu() -> NSMenu {
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let m = NSMenu(title: name)
            bar.addItem(item)
            item.submenu = m
            return m
        }
        func command(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
        }
        let app = submenu("拾帧")
        app.addItem(withTitle: "关于拾帧", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        command(app, "录屏设置…", #selector(settings), ",")
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏拾帧", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出拾帧", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("文件")
        command(file, "导入视频…", #selector(openFile), "o")
        command(file, "打开示例", #selector(example), "")
        command(file, "导出实况照片…", #selector(export), "e")
        file.addItem(.separator())
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu("编辑")
        command(edit, "撤销", #selector(undo), "z")
        command(edit, "重做", #selector(redo), "Z")
        edit.addItem(.separator())
        command(edit, "添加片段", #selector(add), "n")
        command(edit, "设为封面", #selector(cover), "k")
        let view = submenu("窗口")
        command(view, "显示编辑器", #selector(show), "1")
        view.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = view
        return bar
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let studio else { return false }
        if menuItem.action == #selector(show) { return true }
        guard studio.canEdit else { return false }
        switch menuItem.action {
        case #selector(undo): return !studio.history.isEmpty
        case #selector(redo): return !studio.redoStack.isEmpty
        case #selector(cover): return studio.current?.contains(studio.cursor) == true
        case #selector(export), #selector(add): return studio.current != nil
        default: return true
        }
    }

    @objc private func openFile() { studio.showWindow(); studio.openPanel() }
    @objc private func settings() { studio.showWindow(); studio.pause(); studio.refreshDisplays(); studio.showSettings = true }
    @objc private func show() { studio.showWindow() }
    @objc private func undo() { studio.undo() }
    @objc private func redo() { studio.undo(true) }
    @objc private func add() { studio.add() }
    @objc private func cover() { studio.makeCover() }
    @objc private func export() { studio.showWindow(); studio.pause(); studio.exportDialog = true }
    @objc private func example() {
        studio.showWindow()
        if let url = Bundle.main.url(forResource: "Sunset", withExtension: "mp4") { studio.open(url) }
    }
}
