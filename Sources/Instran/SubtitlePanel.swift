import AppKit

/// カーソルの下に出す字幕。クリックを素通しし、フォーカスも奪わない。
final class SubtitlePanel: NSPanel {
    static let shared = SubtitlePanel()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let box = NSView()
    private var hideToken = 0
    private let padH: CGFloat = 12, padV: CGFloat = 8, maxWidth: CGFloat = 420

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        alphaValue = 0

        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        box.layer?.cornerRadius = 8
        contentView = box
        label.isSelectable = false
        label.isBordered = false
        label.drawsBackground = false
        label.maximumNumberOfLines = 0
        box.addSubview(label)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isShown: Bool { isVisible && alphaValue > 0 }

    /// mouse は Cocoa 座標（左下原点）。
    func show(_ text: String, near mouse: NSPoint) {
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.5
        let attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(ConfigStore.shared.config.subtitleFontSize)), .foregroundColor: NSColor.white, .paragraphStyle: para,
        ])
        label.attributedStringValue = attr
        // 文字列の外接矩形ではなく、ラベル（セル）が実際に描くのに要る大きさで測る。
        // 外接矩形で測るとセルの内側余白のぶん幅が足りず、折り返した2行目が切れていた（12/4 Figmaで実測）
        let inner = maxWidth - padH * 2
        let cell = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: .greatestFiniteMagnitude))
            ?? attr.boundingRect(with: NSSize(width: inner, height: .greatestFiniteMagnitude),
                                 options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let w = min(inner, ceil(cell.width)) + padH * 2
        let h = ceil(cell.height) + padV * 2
        label.frame = NSRect(x: padH, y: padV, width: w - padH * 2, height: h - padV * 2)

        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var y = mouse.y - 16 - h
        if y < vis.minY { y = mouse.y + 16 } // 画面下端なら上へ反転
        var x = mouse.x - 16
        x = max(vis.minX + 4, min(x, vis.maxX - w - 4))
        y = min(y, vis.maxY - h - 4)
        setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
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
}
