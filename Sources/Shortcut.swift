import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var code: UInt32
    var flags: UInt32
    var key: String

    static let standard = Shortcut(code: UInt32(kVK_ANSI_R), flags: UInt32(controlKey | optionKey), key: "R")
    static var saved: Shortcut {
        guard let data = UserDefaults.standard.data(forKey: "recordShortcut"),
              let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) else { return .standard }
        return shortcut
    }

    var label: String {
        var name = ""
        if flags & UInt32(controlKey) != 0 { name += "⌃" }
        if flags & UInt32(optionKey) != 0 { name += "⌥" }
        if flags & UInt32(shiftKey) != 0 { name += "⇧" }
        if flags & UInt32(cmdKey) != 0 { name += "⌘" }
        return name + key
    }

    init(code: UInt32, flags: UInt32, key: String) {
        self.code = code
        self.flags = flags
        self.key = key
    }

    init?(event: NSEvent) {
        let keys: [UInt16: String] = [49: "空格", 36: "↩", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        let mods = event.modifierFlags
        guard mods.contains(.command) || mods.contains(.control) || mods.contains(.option) else { return nil }
        var flags: UInt32 = 0
        if mods.contains(.command) { flags |= UInt32(cmdKey) }
        if mods.contains(.option) { flags |= UInt32(optionKey) }
        if mods.contains(.control) { flags |= UInt32(controlKey) }
        if mods.contains(.shift) { flags |= UInt32(shiftKey) }
        let key = keys[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        guard !key.isEmpty, key.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 0xf700 }) else { return nil }
        self.init(code: UInt32(event.keyCode), flags: flags, key: key)
    }
}

final class GlobalKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var pressed: (() -> Void)?

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, opaque in
            guard let opaque, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard key.signature == 0x535A4C50 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalKey>.fromOpaque(opaque).takeUnretainedValue().pressed?()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func clear() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    func bind(_ shortcut: Shortcut) -> Bool {
        clear()
        let id = EventHotKeyID(signature: 0x535A4C50, id: 1)
        return handler != nil && RegisterEventHotKey(shortcut.code, shortcut.flags, id,
                                    GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    deinit {
        clear()
        if let handler { RemoveEventHandler(handler) }
    }
}
