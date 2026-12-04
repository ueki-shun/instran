import ApplicationServices
import AppKit

enum AX {
    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }
    static func string(_ el: AXUIElement, _ name: String) -> String? {
        attr(el, name) as? String
    }
    static func range(_ el: AXUIElement, _ name: String) -> CFRange? {
        guard let v = attr(el, name), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }
    static func isSecure(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute as String)
        let sub = string(el, kAXSubroleAttribute as String)
        return sub == "AXSecureTextField" || role == "AXSecureTextField"
    }
    static func pid(_ el: AXUIElement) -> pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(el, &p)
        return p
    }
    static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        if let v = attr(sys, kAXFocusedUIElementAttribute as String), CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        if let app = NSWorkspace.shared.frontmostApplication {
            let a = AXUIElementCreateApplication(app.processIdentifier)
            if let v = attr(a, kAXFocusedUIElementAttribute as String), CFGetTypeID(v) == AXUIElementGetTypeID() {
                return (v as! AXUIElement)
            }
        }
        return nil
    }
    /// Electron/Chromium 製アプリ（Slack 等）は支援技術を検知しないと AX ツリーを出さない。明示的に有効化する。
    static func enableManualAccessibility(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// アプリの手前のウインドウのタイトル（ブラウザなら開いているタブの題）。
    static func focusedWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        if let w = attr(app, kAXFocusedWindowAttribute as String),
           let t = string(w as! AXUIElement, kAXTitleAttribute as String), !t.isEmpty { return t }
        // AX で取れないとき：ウインドウ一覧の名前（画面収録の許可があるときだけ入っている）。手前から順に並ぶ
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            if let name = w[kCGWindowName as String] as? String, !name.isEmpty { return name }
        }
        return nil
    }

    static func makeRange(_ r: Range<Int>) -> AXValue? {
        var cf = CFRange(location: r.lowerBound, length: r.count)
        return AXValueCreate(.cfRange, &cf)
    }
}

/// スレッド間で共有する世代カウンタ。
final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var v = 0
    func bump() { lock.lock(); v += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return v }
}

func primaryScreenHeight() -> CGFloat {
    NSScreen.screens.first?.frame.height ?? 0
}
