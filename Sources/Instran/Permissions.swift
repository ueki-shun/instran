import AppKit
import ApplicationServices

/// 権限の確認・要求・システム設定を開く。
enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var inputMonitoring: Bool { CGPreflightListenEventAccess() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) { openPane("Privacy_Accessibility") }
    }
    static func requestInputMonitoring() {
        CGRequestListenEventAccess()
        openPane("Privacy_ListenEvent")
    }
    static func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        openPane("Privacy_ScreenCapture")
    }
    static func openPane(_ name: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(name)") { NSWorkspace.shared.open(u) }
    }
    /// 翻訳の言語データ（システム設定 > 一般 > 言語と地域）
    static func openLanguageSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") { NSWorkspace.shared.open(u) }
    }
}
