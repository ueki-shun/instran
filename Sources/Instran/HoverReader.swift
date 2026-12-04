import AppKit
import ApplicationServices
import InstranCore

/// マウスを止めると、その下の「自分の言語以外」の文を自分の言語の字幕で表示する。
final class HoverReader: @unchecked Sendable {
    static let shared = HoverReader()
    private var timer: Timer?
    private var lastPos = NSPoint.zero
    private var lastMove = Date()
    private var triggered = false
    private var shownAt: NSPoint?
    private var token = 0
    private var lastText: String?
    private var lastResult: String?
    var promptForPermissions = true

    func start() {
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func setEnabled(_ on: Bool) {
        if !on { dismiss() }
    }

    /// 翻訳キーが出した字幕を引き取る（マウスが20px動くまで HoverReader は出し直さない）。
    func adoptExternalSubtitle(mouseAt: NSPoint) {
        token += 1
        shownAt = mouseAt
    }
    func dismissExternalSubtitle() { dismiss() }

    private func dismiss() {
        token += 1
        shownAt = nil
        SubtitlePanel.shared.hide()
        SourceHighlight.shared.hide()
    }

    private func tick() {
        let cfg = ConfigStore.shared.config
        guard cfg.readEnabled, !cfg.paused else { if shownAt != nil { dismiss() }; return }
        let pos = NSEvent.mouseLocation
        if let s = shownAt, hypot(pos.x - s.x, pos.y - s.y) >= 20 { dismiss() }
        if hypot(pos.x - lastPos.x, pos.y - lastPos.y) > 2 {
            lastPos = pos; lastMove = Date(); triggered = false
            token += 1 // 動いたら実行中の取得を無効化
            return
        }
        guard !triggered, shownAt == nil, NSEvent.pressedMouseButtons == 0,
              Date().timeIntervalSince(lastMove) * 1000 >= Double(cfg.hoverDelayMs) else { return }
        triggered = true
        if let app = NSWorkspace.shared.frontmostApplication, let bid = app.bundleIdentifier,
           cfg.excludedBundleIds.contains(bid) { return }
        guard AXIsProcessTrusted() else { return }
        let myToken = token
        let quartz = CGPoint(x: pos.x, y: primaryScreenHeight() - pos.y)
        let ocr = cfg.ocrFallback
        let prompt = promptForPermissions
        Task.detached { [weak self] in
            await self?.read(at: quartz, cocoa: pos, token: myToken, ocr: ocr, prompt: prompt)
        }
    }

    private func read(at q: CGPoint, cocoa: NSPoint, token myToken: Int, ocr: Bool, prompt: Bool) async {
        let t0 = Date()
        var path = "hover-ax"
        let ax = Self.textFromAX(at: q)
        var text = ax?.text
        var rects: [CGRect] = ax?.rect.map { [$0] } ?? []
        // AX で取れた文字が短すぎる等で使えないとき（画像の代替テキスト等）も、画面の文字読み取りに回す
        let axUsable = text.map { isHoverCandidate($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? false
        if !axUsable, ocr {
            let o = await OCR.paragraphWithRects(atQuartz: q, prompt: prompt)
            text = o?.text
            rects = o?.rects ?? []
            path = "hover-ocr"
        }
        // 自分の言語以外の文だけ、自分の言語で字幕にする（自分の言語・判定不能は何もしない）
        let pair = LangPair()
        guard let src = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { Log.write("hover: skip (no text \(path))"); return }
        guard isHoverCandidate(src) else { Log.write("hover: skip (not candidate \(path) chars=\(src.count))"); return }
        guard case .toNative(let from) = translationPlan(for: pair.classify(src), target: pair.target) else { return }
        let cacheKey = "\(from)>\(pair.native)|\(src)"
        let result: String
        if cacheKey == lastText, let r = lastResult { result = r }
        else {
            do { result = try await TranslationService.shared.translate(src, from: from, to: pair.native) }
            catch { Log.write("read error: \(error.localizedDescription)"); return }
            lastText = cacheKey; lastResult = result
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        Log.translation(direction: pair.backward(from: from), chars: src.count, ms: ms, path: path)
        let shownRects = rects
        await MainActor.run {
            guard myToken == self.token, !result.isEmpty else { Log.write("hover: stale (mouse moved)"); return }
            Log.write("hover: shown")
            self.shownAt = cocoa
            SubtitlePanel.shared.show(result, near: cocoa)
            SourceHighlight.shared.show(quartzRects: shownRects)
        }
    }

    /// カーソル下の要素から文字を取る。rect は訳す範囲の位置（Quartz・グローバル）。取れなければ nil。
    static func textFromAX(at q: CGPoint) -> (text: String, rect: CGRect?)? {
        let sys = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(q.x), Float(q.y), &el) == .success, let el else { return nil }
        if AX.pid(el) == getpid() || AX.isSecure(el) { return nil }
        var idx: Int?
        var pt = q
        if let pv = AXValueCreate(.cgPoint, &pt) {
            var out: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(el, "AXRangeForPosition" as CFString, pv, &out) == .success,
               let o = out, CFGetTypeID(o) == AXValueGetTypeID() {
                var r = CFRange()
                if AXValueGetValue(o as! AXValue, .cfRange, &r), r.location != kCFNotFound { idx = r.location }
            }
        }
        if let value = AX.string(el, kAXValueAttribute as String), !value.isEmpty {
            let limit = 1500
            let r = idx.map { paragraphRange(in: value, atUTF16Index: $0, limit: limit) }
                ?? (0..<min(value.utf16.count, limit))
            let text = String(decoding: Array(value.utf16)[r], as: UTF16.self)
            return (text, boundsForRange(el, r) ?? elementFrame(el))
        }
        for name in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let s = AX.string(el, name as String), !s.trimmingCharacters(in: .whitespaces).isEmpty {
                return (excerpt(s, limit: 1500), elementFrame(el))
            }
        }
        return nil
    }

    /// 文字の範囲が画面のどこにあるか（Quartz・グローバル）。アプリが答えなければ nil。
    private static func boundsForRange(_ el: AXUIElement, _ r: Range<Int>) -> CGRect? {
        var cf = CFRange(location: r.lowerBound, length: r.count)
        guard let rv = AXValueCreate(.cfRange, &cf) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rv, &out) == .success,
              let o = out, CFGetTypeID(o) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(o as! AXValue, .cgRect, &rect), rect.width > 1, rect.height > 1 else { return nil }
        return rect
    }

    /// 要素の外枠（Quartz・グローバル）。
    private static func elementFrame(_ el: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        guard sz.width > 1, sz.height > 1 else { return nil }
        return CGRect(origin: pt, size: sz)
    }
}
