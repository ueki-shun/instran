import AppKit

/// 読む側の字幕を出しているあいだ、訳した元の文の位置に枠を出す（どこからどこまで訳したかを示す）。
/// クリックを素通しし、フォーカスも奪わない。
final class SourceHighlight: NSPanel {
    static let shared = SourceHighlight()
    private let canvas = RectsView()
    private var hideToken = 0

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        alphaValue = 0
        contentView = canvas
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// rects は Quartz（左上原点・グローバル）。空なら何も出さない。
    func show(quartzRects: [CGRect]) {
        let h = primaryScreenHeight()
        let pad: CGFloat = 3
        let cocoa = quartzRects
            .filter { $0.width > 1 && $0.height > 1 }
            .map { NSRect(x: $0.minX - pad, y: h - $0.maxY - pad, width: $0.width + pad * 2, height: $0.height + pad * 2) }
        guard let first = cocoa.first else { hide(); return }
        let union = cocoa.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -2, dy: -2)
        // 画面より大きい範囲（要素全体など）は示しても意味がないので出さない
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(union) }),
           union.width * union.height > screen.frame.width * screen.frame.height * 0.6 { hide(); return }
        setFrame(union, display: false)
        canvas.rects = cocoa.map { $0.offsetBy(dx: -union.minX, dy: -union.minY) }
        canvas.needsDisplay = true
        hideToken += 1
        alphaValue = 1
        orderFrontRegardless()
    }

    func hide() {
        guard isVisible else { return }
        hideToken += 1
        let t = hideToken
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if self?.hideToken == t { self?.orderOut(nil) }
        })
    }

    private final class RectsView: NSView {
        var rects: [NSRect] = []
        override func draw(_ dirtyRect: NSRect) {
            let accent = NSColor.controlAccentColor
            for r in rects {
                let path = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
                accent.withAlphaComponent(0.10).setFill(); path.fill()
                accent.withAlphaComponent(0.85).setStroke(); path.lineWidth = 1.5; path.stroke()
            }
        }
    }
}
