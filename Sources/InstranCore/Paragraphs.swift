import Foundation

// MARK: - v2: 翻訳キーで使う段落単位の翻訳と原文の付け方

/// 改行（\n / \r\n / \r）で分割する。空行・末尾の空要素もそのまま残す。
public func splitParagraphs(_ text: String) -> [String] {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return normalized.components(separatedBy: "\n")
}

/// 段落ごとに訳して改行を保つ。
/// - 空行・空白だけの段落、shouldTranslate が false の段落（相手の言語だけ等）は訳さずそのまま
/// - 訳す段落は前後の空白（インデント等）を保ったまま本文だけ差し替える
/// - 1つでも翻訳が失敗したら全体を失敗にする（途中まで置換しない）
public func translateParagraphs(_ text: String,
                                shouldTranslate: (String) -> Bool = containsJapanese,
                                translate: (String) async throws -> String) async throws -> String {
    var out: [String] = []
    for p in splitParagraphs(text) {
        guard shouldTranslate(p) else { out.append(p); continue }
        let core = p.trimmingCharacters(in: .whitespaces)
        let lead = String(p.prefix(while: { $0 == " " || $0 == "\t" || $0 == "\u{3000}" }))
        let trail = String(p.reversed().prefix(while: { $0 == " " || $0 == "\t" || $0 == "\u{3000}" }).reversed())
        let t = try await translate(core)
        // 翻訳結果の中の改行は段落を壊すので空白に畳む
        let flat = t.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        out.append(lead + flat + trail)
    }
    return out.joined(separator: "\n")
}

/// 置換する文を組み立てる。
/// - mode "en+ja": 英文の後に空行1つ＋（原文）を1回だけ。singleLine（1行入力欄）なら同じ行に ` （原文）`
/// - それ以外: 英文だけ
public func composeReplacement(english: String, original: String, mode: String, singleLine: Bool) -> String {
    guard mode == "en+ja" else { return english }
    let orig = original.trimmingCharacters(in: .whitespacesAndNewlines)
    if singleLine {
        // 1行欄に改行は入らないので原文の改行は空白に畳む
        let flat = orig.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        return "\(english) （\(flat)）"
    }
    return "\(english)\n\n（\(orig)）"
}
