import AppKit
import Carbon.HIToolbox
import InstranCore

/// メニューバーのメニューは最小限: 書くモード3つ／設定…／一時停止／終了。詳細は設定画面。
final class MenuBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var autoOpened = false
    nonisolated(unsafe) static weak var current: MenuBarController?
    private var busy = false

    override init() {
        super.init()
        Self.current = self
        menu.delegate = self
        refreshBadge()
        item.menu = menu
        // 設定画面など、どこで変えてもバッジを追従させる
        NotificationCenter.default.addObserver(forName: .instranConfigChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshBadge()
        }
    }

    // MARK: 操作

    /// ⌥⌘J: 訳す → 訳＋原文 → 訳さない → … と切り替え、カーソル横に一瞬表示する
    @objc func toggleWrite() {
        ConfigStore.shared.update {
            let cur = $0.writeEnabled ? $0.writeMode : "off"
            let i = WriteMode.order.firstIndex(of: cur) ?? 0
            let next = WriteMode.order[(i + 1) % WriteMode.order.count]
            $0.writeEnabled = true
            $0.writeMode = next
        }
        announceMode()
    }
    @objc private func setWriteMode(_ s: NSMenuItem) {
        ConfigStore.shared.update { $0.writeEnabled = true; $0.writeMode = (s.representedObject as? String) ?? "en" }
        refreshBadge()
    }
    private func announceMode() {
        refreshBadge()
        let cfg = ConfigStore.shared.config
        let m = cfg.writeEnabled ? cfg.writeMode : "off"
        let badge = writeBadge(mode: m, native: cfg.nativeLanguage, target: cfg.targetLanguage)
        SubtitlePanel.shared.show("書く：\(writeModeName(m))（\(badge)）", near: NSEvent.mouseLocation)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { SubtitlePanel.shared.hide() }
    }
    func setBusy(_ b: Bool) {
        busy = b
        refreshBadge()
    }
    func refreshBadge() {
        let cfg = ConfigStore.shared.config
        let m = cfg.writeEnabled ? cfg.writeMode : "off"
        let text = cfg.paused ? "⏸" : busy ? "…" : writeBadge(mode: m, native: cfg.nativeLanguage, target: cfg.targetLanguage)
        item.button?.image = nil
        item.button?.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: (m == "off" || cfg.paused) ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ])
    }
    @objc func toggleRead() {
        ConfigStore.shared.update { $0.readEnabled.toggle() }
        HoverReader.shared.setEnabled(ConfigStore.shared.config.readEnabled)
    }
    @objc private func togglePaused() {
        ConfigStore.shared.update { $0.paused.toggle() }
        if ConfigStore.shared.config.paused { HoverReader.shared.setEnabled(false) }
        refreshBadge()
    }
    @objc func openBridge() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", "Google Chrome", ChromeBridge.pageURL]
        try? p.run()
    }
    @objc private func openSettings() { MainActor.assumeIsolated { AppWindows.shared.showSettings() } }
    @objc private func openPermissions() { MainActor.assumeIsolated { AppWindows.shared.showSettings(tab: .general) } }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Chrome エンジンを使うときだけ、起動時に未接続なら1回 Chrome でブリッジを開く。
    func autoOpenBridgeIfNeeded() {
        guard !autoOpened else { return }
        autoOpened = true
        let cfg = ConfigStore.shared.config
        guard cfg.engine == "chrome" || cfg.fallbackEngine == "chrome" else { return }
        if !ChromeBridge.shared.isConnected { openBridge() }
    }

    // MARK: メニュー構築

    func menuWillOpen(_ menu: NSMenu) {
        ConfigStore.shared.load()
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        let cfg = ConfigStore.shared.config

        if !AXIsProcessTrusted() || !AutoWriter.shared.isTapActive {
            menu.addItem(withTitle: "権限が足りません…", action: #selector(openPermissions), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }

        let head = menu.addItem(withTitle: "書くモード（⌥⌘J で切替）", action: nil, keyEquivalent: "")
        head.isEnabled = false
        let current = cfg.writeEnabled ? cfg.writeMode : "off"
        for m in WriteMode.order {
            let badge = writeBadge(mode: m, native: cfg.nativeLanguage, target: cfg.targetLanguage)
            let it = menu.addItem(withTitle: "　\(writeModeName(m))（\(badge)）", action: #selector(setWriteMode(_:)), keyEquivalent: "")
            it.representedObject = m; it.target = self
            it.state = current == m ? .on : .off
        }
        menu.addItem(.separator())
        let s = menu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: ",")
        s.keyEquivalentModifierMask = .command; s.target = self
        let p = menu.addItem(withTitle: "一時停止（全機能オフ）", action: #selector(togglePaused), keyEquivalent: "")
        p.target = self; p.state = cfg.paused ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "終了", action: #selector(quit), keyEquivalent: "q").target = self
    }
}
