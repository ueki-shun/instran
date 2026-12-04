import Foundation

// MARK: - 言語判定

/// ひらがな・カタカナ・漢字が1文字でも含まれるか。
public func containsJapanese(_ s: String) -> Bool {
    for u in s.unicodeScalars where isJapaneseScalar(u) { return true }
    return false
}

func isJapaneseScalar(_ u: Unicode.Scalar) -> Bool {
    switch u.value {
    case 0x3040...0x309F, // ひらがな
         0x30A0...0x30FF, // カタカナ
         0x31F0...0x31FF, // カタカナ拡張
         0x3400...0x4DBF, // CJK拡張A
         0x4E00...0x9FFF, // CJK統合漢字
         0xFF66...0xFF9F: // 半角カタカナ
        return true
    default:
        return false
    }
}

public func isLatinLetter(_ u: Unicode.Scalar) -> Bool {
    switch u.value {
    case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F:
        return u.value != 0xD7 && u.value != 0xF7
    default:
        return false
    }
}

/// 英語判定: ラテン文字が空白を除く全体の60%以上、かつ2語以上。日本語を含みすぎるものは除外。
public func isEnglishText(_ s: String) -> Bool {
    var total = 0
    var latin = 0
    var japanese = 0
    for u in s.unicodeScalars {
        if CharacterSet.whitespacesAndNewlines.contains(u) { continue }
        total += 1
        if isLatinLetter(u) { latin += 1 }
        else if isJapaneseScalar(u) { japanese += 1 }
    }
    guard total > 0 else { return false }
    if Double(latin) / Double(total) < 0.6 { return false }
    if japanese > 0 && Double(japanese) / Double(total) > 0.2 { return false }
    let words = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        .filter { $0.unicodeScalars.contains(where: isLatinLetter) }
    return words.count >= 2
}

// MARK: - 書く：訳す範囲の切り出し

/// 訳す範囲（UTF-16オフセット）。
/// 現在の行の先頭、またはこの要素で前回英語を差し込んだ位置の後（lastInsertEnd）の後ろの方 〜 キャレット位置。
/// 範囲内（前後の空白を除く）に「自分の言語」（contains が true）が無ければ nil。既定は日本語判定。
public func translationRange(text: String, caret: Int, lastInsertEnd: Int?,
                             contains: (String) -> Bool = containsJapanese) -> Range<Int>? {
    let u = Array(text.utf16)
    let c = max(0, min(caret, u.count))
    var lineStart = 0
    var i = c - 1
    while i >= 0 {
        if u[i] == 10 || u[i] == 13 { lineStart = i + 1; break }
        i -= 1
    }
    var start = lineStart
    if let l = lastInsertEnd, l <= c { start = max(start, l) }
    var end = c
    func isWS(_ x: UInt16) -> Bool { x == 32 || x == 9 || x == 0x3000 || x == 10 || x == 13 }
    while start < end, isWS(u[start]) { start += 1 }
    while end > start, isWS(u[end - 1]) { end -= 1 }
    guard start < end else { return nil }
    let s = String(decoding: u[start..<end], as: UTF16.self)
    return contains(s) ? start..<end : nil
}

/// UTF-16 範囲の部分文字列。範囲外なら nil。
public func utf16Substring(_ text: String, _ range: Range<Int>) -> String? {
    let u = Array(text.utf16)
    guard range.lowerBound >= 0, range.upperBound <= u.count else { return nil }
    return String(decoding: u[range], as: UTF16.self)
}

// MARK: - 読む：位置周辺の段落

/// 指定UTF-16インデックスを含む段落（改行区切り）。limit 超なら位置周辺だけ。
public func paragraph(in text: String, atUTF16Index index: Int, limit: Int = 1500) -> String {
    let r = paragraphRange(in: text, atUTF16Index: index, limit: limit)
    return String(decoding: Array(text.utf16)[r], as: UTF16.self)
}

/// paragraph(in:atUTF16Index:) が取り出す範囲（UTF-16 の位置）。訳した範囲を画面で示すのに使う。
public func paragraphRange(in text: String, atUTF16Index index: Int, limit: Int = 1500) -> Range<Int> {
    let u = Array(text.utf16)
    guard !u.isEmpty else { return 0..<0 }
    let idx = max(0, min(index, u.count - 1))
    var s = idx
    while s > 0, u[s - 1] != 10, u[s - 1] != 13 { s -= 1 }
    var e = idx
    while e < u.count, u[e] != 10, u[e] != 13 { e += 1 }
    if e - s > limit {
        let half = limit / 2
        var a = max(s, idx - half)
        var b = min(e, a + limit)
        a = max(s, b - limit)
        b = min(e, a + limit)
        return a..<b
    }
    return s..<e
}

/// 先頭（または位置周辺）から limit 文字だけ取り出す。
public func excerpt(_ text: String, limit: Int = 1500, aroundUTF16Index index: Int? = nil) -> String {
    let u = Array(text.utf16)
    if u.count <= limit { return text }
    let center = index ?? 0
    var a = max(0, center - limit / 2)
    let b = min(u.count, a + limit)
    a = max(0, b - limit)
    return String(decoding: u[a..<b], as: UTF16.self)
}

// MARK: - OCR 行の段落まとめ

/// OCR で得た1行。座標は取得矩形内の point、原点は左上。
public struct OCRLine: Equatable {
    public var text: String
    public var minX: Double, minY: Double, maxX: Double, maxY: Double
    public init(text: String, minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.text = text; self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    var height: Double { maxY - minY }
}

/// カーソルに一番近い行と、その上下で行間が近い行をまとめて段落にする。
/// カーソルが最寄りの行から maxDistance 以上離れていれば nil。
public func groupOCRParagraph(lines: [OCRLine], cursorX: Double, cursorY: Double, maxDistance: Double = 24) -> String? {
    groupOCRParagraphLines(lines: lines, cursorX: cursorX, cursorY: cursorY, maxDistance: maxDistance)?
        .map { $0.text.trimmingCharacters(in: .whitespaces) }
        .joined(separator: " ")
}

/// groupOCRParagraph と同じ行のまとまり（訳した行の位置を画面で示すのに使う）。
public func groupOCRParagraphLines(lines: [OCRLine], cursorX: Double, cursorY: Double, maxDistance: Double = 24) -> [OCRLine]? {
    let sorted = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.sorted { $0.minY < $1.minY }
    guard !sorted.isEmpty else { return nil }
    func dist(_ l: OCRLine) -> Double {
        let dx = max(l.minX - cursorX, 0, cursorX - l.maxX)
        let dy = max(l.minY - cursorY, 0, cursorY - l.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
    var best = 0
    for i in sorted.indices where dist(sorted[i]) < dist(sorted[best]) { best = i }
    guard dist(sorted[best]) <= maxDistance else { return nil }

    func close(_ a: OCRLine, _ b: OCRLine) -> Bool { // a が上、b が下
        let gap = b.minY - a.maxY
        let h = max(a.height, b.height)
        let overlap = a.minX < b.maxX && b.minX < a.maxX
        return gap <= h * 0.6 && overlap
    }
    var lo = best, hi = best
    while lo > 0, close(sorted[lo - 1], sorted[lo]) { lo -= 1 }
    while hi < sorted.count - 1, close(sorted[hi], sorted[hi + 1]) { hi += 1 }
    return Array(sorted[lo...hi])
}
