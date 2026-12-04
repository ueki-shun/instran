import AppKit
import ScreenCaptureKit
import Vision
import InstranCore

/// カーソル周りを撮って文字を認識する。
enum OCR {
    private static var asked = false

    /// mouse は左上原点のグローバル座標（Quartz）。
    static func paragraph(atQuartz mouse: CGPoint, prompt: Bool) async -> String? {
        await paragraphWithRects(atQuartz: mouse, prompt: prompt)?.text
    }

    /// paragraph と同じ。加えて訳す行の位置（Quartz・グローバル）を返す。
    static func paragraphWithRects(atQuartz mouse: CGPoint, prompt: Bool) async -> (text: String, rects: [CGRect])? {
        if !CGPreflightScreenCaptureAccess() {
            if prompt && !asked { asked = true; CGRequestScreenCaptureAccess() }
            return nil
        }
        let w: CGFloat = 700, h: CGFloat = 180
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.frame.contains(mouse) }) ?? content.displays.first else { return nil }
            let df = display.frame
            var rect = CGRect(x: mouse.x - w / 2, y: mouse.y - h / 2, width: w, height: h)
            rect.origin.x = max(df.minX, min(rect.origin.x, df.maxX - w))
            rect.origin.y = max(df.minY, min(rect.origin.y, df.maxY - h))
            let local = rect.offsetBy(dx: -df.minX, dy: -df.minY)

            let me = Bundle.main.bundleIdentifier
            let own = content.windows.filter { $0.owningApplication?.bundleIdentifier == me }
            let filter = SCContentFilter(display: display, excludingWindows: own)
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = local
            let scale = max(1, filter.pointPixelScale)
            cfg.width = Int(w * CGFloat(scale))
            cfg.height = Int(h * CGFloat(scale))
            cfg.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)

            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.automaticallyDetectsLanguage = true // 言語は固定せず自動（判定は後段の言語判定で行う）
            req.usesLanguageCorrection = true
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
            let lines: [OCRLine] = (req.results ?? []).compactMap { o in
                guard let t = o.topCandidates(1).first else { return nil }
                let b = o.boundingBox // 正規化・左下原点
                return OCRLine(text: t.string, minX: b.minX * w, minY: (1 - b.maxY) * h,
                               maxX: b.maxX * w, maxY: (1 - b.minY) * h)
            }
            guard let picked = groupOCRParagraphLines(lines: lines, cursorX: mouse.x - rect.minX, cursorY: mouse.y - rect.minY) else { return nil }
            let text = picked.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            let rects = picked.map { CGRect(x: rect.minX + $0.minX, y: rect.minY + $0.minY, width: $0.maxX - $0.minX, height: $0.maxY - $0.minY) }
            return (text, rects)
        } catch {
            Log.write("ocr error: \(error.localizedDescription)")
            return nil
        }
    }
}
