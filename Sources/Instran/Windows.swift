import AppKit
import SwiftUI

/// 設定ウィンドウと初回ウィンドウ。LSUIElement アプリなので開くときは明示的に前面化する。
@MainActor
final class AppWindows: NSObject, NSWindowDelegate {
    static let shared = AppWindows()
    private var settings: NSWindow?
    private var onboarding: NSWindow?

    func showSettings(tab: SettingsTab? = nil) {
        if let tab { SettingsRouter.shared.tab = tab }
        if settings == nil {
            let w = makeWindow(title: "Instran 設定", root: SettingsView(), size: NSSize(width: 620, height: 560))
            settings = w
        }
        present(settings)
    }

    func showOnboarding() {
        if onboarding == nil {
            let w = makeWindow(title: "Instran の準備", root: OnboardingView(onFinish: { [weak self] in self?.finishOnboarding() }),
                               size: NSSize(width: 520, height: 600))
            w.delegate = self
            onboarding = w
        }
        present(onboarding)
    }

    private func finishOnboarding() {
        ConfigStore.shared.update { $0.onboardingDone = true }
        onboarding?.close()
    }

    /// 初回ウィンドウを閉じたら（×でも）二度は出さない。再表示は設定画面から。
    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === onboarding {
            ConfigStore.shared.update { $0.onboardingDone = true }
        }
    }

    private func makeWindow<V: View>(title: String, root: V, size: NSSize) -> NSWindow {
        let host = NSHostingController(rootView: root)
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.setContentSize(size)
        w.isReleasedWhenClosed = false
        w.center()
        return w
    }

    private func present(_ w: NSWindow?) {
        guard let w else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}
