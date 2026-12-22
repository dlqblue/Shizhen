import AppKit

extension Display {
    // Both the flipped selection view and ScreenCaptureKit's sourceRect use
    // display-local points. Keep odd non-Retina edges out of the HEVC frame.
    var captureBounds: CGRect {
        CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    }
}

struct CaptureTarget: Equatable {
    enum Kind: Equatable {
        case screen
        case region(CGRect)
        case window(CaptureWindow)
    }
    let display: Display
    let kind: Kind

    static func pixels(_ size: CGSize, scale: CGFloat) -> (Int, Int) {
        (Int((size.width * scale).rounded()) / 2 * 2, Int((size.height * scale).rounded()) / 2 * 2)
    }

    var pixels: (Int, Int) {
        switch kind {
        case .screen: return (display.width, display.height)
        case .region(let rect): return Self.pixels(rect.size, scale: display.scale)
        case .window(let window): return Self.pixels(window.frame.size, scale: display.scale)
        }
    }
}

struct CaptureWindow: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let frame: CGRect  // Quartz global points, top left origin on the primary display

    func localRect(on screen: CGRect) -> CGRect {
        frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
    }

    static func hit(_ point: CGPoint, on screen: CGRect, in windows: [Self]) -> Self? {
        windows.first { $0.localRect(on: screen).contains(point) }
    }

    // Window Server returns front to back. No screenshots or window titles are needed.
    static func visible() -> [Self] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let level = entry[kCGWindowLayer as String] as? Int,
                  level == 0 || level == Int(CGWindowLevelForKey(.floatingWindow)),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  CaptureArea.isUsable(frame) else { return nil }
            let owner = entry[kCGWindowOwnerName as String] as? String ?? "应用窗口"
            guard owner != "Window Server", owner != "Dock", owner != "WindowManager" else { return nil }
            return Self(id: id, pid: pid, appName: owner, frame: frame)
        }
    }
}

enum CaptureArea {
    static let minimum: CGFloat = 32
    static func isUsable(_ rect: CGRect) -> Bool { rect.width >= minimum && rect.height >= minimum }

    // Each component is -1, 0, +1 for the near edge, center, or far edge.
    struct Grip: Equatable {
        let x: CGFloat
        let y: CGFloat
        static let move = Grip(x: 0, y: 0)
        static let handles = [-1, 0, 1].flatMap { i in
            [-1, 0, 1].map { j in Grip(x: CGFloat(i), y: CGFloat(j)) }
        }.filter { $0 != move }

        func location(_ rect: CGRect) -> CGPoint {
            CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
        }

        static func hit(_ point: CGPoint, in rect: CGRect) -> Grip? {
            guard rect.insetBy(dx: -7, dy: -7).contains(point) else { return nil }
            func edge(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
                if abs(value - low) <= 7 { return -1 }
                return abs(value - high) <= 7 ? 1 : 0
            }
            return Grip(x: edge(point.x, rect.minX, rect.maxX), y: edge(point.y, rect.minY, rect.maxY))
        }
    }

    static func drag(from start: CGPoint, to end: CGPoint, on display: Display,
                     original: CGRect? = nil, grip: Grip? = nil) -> CGRect {
        let step = 2 / display.scale
        func align(_ value: CGFloat) -> CGFloat { (value / step).rounded() * step }
        let bounds = display.captureBounds
        func clamp(_ value: CGFloat, _ limit: CGFloat) -> CGFloat { min(limit, max(0, align(value))) }
        guard let rect = original, let grip else {
            let x = clamp(start.x, bounds.width), y = clamp(start.y, bounds.height)
            let tx = clamp(end.x, bounds.width), ty = clamp(end.y, bounds.height)
            return CGRect(x: min(x, tx), y: min(y, ty), width: abs(tx - x), height: abs(ty - y))
        }
        let dx = align(end.x - start.x), dy = align(end.y - start.y)
        if grip == .move {
            return CGRect(origin: CGPoint(x: clamp(rect.minX + dx, bounds.width - rect.width),
                                          y: clamp(rect.minY + dy, bounds.height - rect.height)), size: rect.size)
        }
        let left = grip.x < 0 ? clamp(rect.minX + dx, rect.maxX - minimum) : rect.minX
        let top = grip.y < 0 ? clamp(rect.minY + dy, rect.maxY - minimum) : rect.minY
        let right = grip.x > 0 ? max(rect.minX + minimum, min(rect.maxX + dx, bounds.width)) : rect.maxX
        let bottom = grip.y > 0 ? max(rect.minY + minimum, min(rect.maxY + dy, bounds.height)) : rect.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
