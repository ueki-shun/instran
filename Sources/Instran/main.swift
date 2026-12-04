import AppKit
import Carbon.HIToolbox

/// INSTRAN_NO_PROMPT=1 なら権限ダイアログとブリッジ自動オープンを抑止する（検証用）。
let noPrompt = ProcessInfo.processInfo.environment["INSTRAN_NO_PROMPT"] == "1"

final class AppDelegate: NSObject, NSApplicationDelegate {
    var menuBar: MenuBarController!
    var tapRetry: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        ConfigStore.shared.load()
        // Mac内蔵翻訳は最初の1回だけ約1.7秒かかる（12/4実測）。起動時に両方向を空打ちして準備しておく
        let c0 = ConfigStore.shared.config
        if c0.engine == "apple" {
            Task.detached {
                _ = try? await AppleSessions.shared.translate("Hello", from: c0.targetLanguage, to: c0.nativeLanguage)
                _ = try? await AppleSessions.shared.translate(c0.nativeLanguage == "ja" ? "こんにちは" : "Hello", from: c0.nativeLanguage, to: c0.targetLanguage)
            }
        }
        Log.write("launch noPrompt=\(noPrompt)")
        let cfg0 = ConfigStore.shared.config
        // ブリッジ（ローカルHTTP）は Chrome エンジンを使うときだけ起動する
        if cfg0.engine == "chrome" || cfg0.fallbackEngine == "chrome" { ChromeBridge.shared.start() }
        // 初回だけ準備ウィンドウ。出すときは権限ダイアログをそちらに任せる
        let showOnboarding = !cfg0.onboardingDone && !noPrompt
        menuBar = MenuBarController()

        let mods = optionKey | cmdKey
        HotKeys.shared.register(keyCode: kVK_ANSI_J, modifiers: mods, id: 1) { [weak self] in self?.menuBar.toggleWrite() }
        HotKeys.shared.register(keyCode: kVK_ANSI_K, modifiers: mods, id: 2) { [weak self] in self?.menuBar.toggleRead() }

        if !noPrompt && !showOnboarding {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        HoverReader.shared.promptForPermissions = !noPrompt
        HoverReader.shared.start()

        // 前面に来たアプリ（とくに Slack 等の Electron 製）に AX ツリーを出させる
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                AX.enableManualAccessibility(pid: a.processIdentifier)
            }
        }
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            AX.enableManualAccessibility(pid: a.processIdentifier)
        }

        // タップは権限が付くまで3秒おきに再試行（初回のみプロンプト）
        var first = true
        tapRetry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
            if AutoWriter.shared.installTap(prompt: !noPrompt && !showOnboarding && first && AXIsProcessTrusted()) { t.invalidate(); self?.tapRetry = nil }
            first = false
        }
        tapRetry?.fire()

        if showOnboarding { AppWindows.shared.showOnboarding() }
        if !noPrompt {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.menuBar.autoOpenBridgeIfNeeded() }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
