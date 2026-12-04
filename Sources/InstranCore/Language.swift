import Foundation
import NaturalLanguage

// MARK: - 言語コードの正規化

/// "ja-JP" → "ja"、"zh_Hans_CN" → "zh"、"pt-BR" → "pt"。
public func baseLanguageCode(_ id: String) -> String {
    let s = id.replacingOccurrences(of: "_", with: "-")
    return String(s.split(separator: "-", maxSplits: 1).first ?? "").lowercased()
}

/// 設定に保存する形のコード。中国語だけ簡体/繁体を区別し、それ以外は地域を落とす。
/// "en-GB" → "en"、"zh-TW" → "zh-Hant"、"zh-HK" → "zh-Hant"、"zh-Hans-CN" → "zh-Hans"。
public func pickerLanguageCode(_ id: String) -> String {
    let base = baseLanguageCode(id)
    guard base == "zh" else { return base }
    let s = id.replacingOccurrences(of: "_", with: "-").lowercased()
    if s.contains("hant") || s.hasSuffix("-tw") || s.hasSuffix("-hk") || s.hasSuffix("-mo") { return "zh-Hant" }
    return "zh-Hans"
}

/// バッジなどに出す短いコード（大文字）。"zh-Hans" → "ZH"。
public func languageDisplayCode(_ id: String) -> String { baseLanguageCode(id).uppercased() }

/// OS の優先言語から「自分の言語」「相手の言語」の初期値を決める。
/// 自分=第一言語。相手=英語（自分が英語のときだけ衝突を避けて日本語。日本語が自分なら英語）。
public func defaultLanguages(preferred: [String]) -> (native: String, target: String) {
    let native = preferred.first.map(pickerLanguageCode).flatMap { $0.isEmpty ? nil : $0 } ?? "en"
    let target = baseLanguageCode(native) == "en" ? "ja" : "en"
    return (native, target)
}

/// 言語コード同士が同じ言語か。基本は基底コード一致。中国語は双方に字体指定があるときだけ字体も比べる。
public func languageMatches(_ a: String, _ b: String) -> Bool {
    let ba = baseLanguageCode(a), bb = baseLanguageCode(b)
    guard !ba.isEmpty, ba == bb else { return false }
    if ba == "zh" {
        let la = a.lowercased(), lb = b.lowercased()
        let hansA = la.contains("hans"), hantA = la.contains("hant")
        let hansB = lb.contains("hans"), hantB = lb.contains("hant")
        if (hansA && hantB) || (hantA && hansB) { return false }
    }
    return true
}

// MARK: - 文字種による補助判定

/// 文字種から言語の候補を返す。ラテン文字は特定できないので空。
/// かな→ja / ハングル→ko / 漢字のみ→ja か zh / キリル→ru,uk,bg,sr / アラビア→ar,fa,ur ほか。
public func scriptCandidates(_ s: String) -> Set<String> {
    var kana = false, han = false, hangul = false, cyr = false, arabic = false
    var thai = false, greek = false, hebrew = false, deva = false
    for u in s.unicodeScalars {
        switch u.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: kana = true
        case 0x3400...0x4DBF, 0x4E00...0x9FFF: han = true
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: hangul = true
        case 0x0400...0x052F: cyr = true
        case 0x0600...0x06FF, 0x0750...0x077F: arabic = true
        case 0x0E00...0x0E7F: thai = true
        case 0x0370...0x03FF: greek = true
        case 0x0590...0x05FF: hebrew = true
        case 0x0900...0x097F: deva = true
        default: break
        }
    }
    var out = Set<String>()
    if kana { out.insert("ja") }
    if hangul { out.insert("ko") }
    if han && !kana && !hangul { out.formUnion(["ja", "zh"]) }
    if cyr { out.formUnion(["ru", "uk", "bg", "sr"]) }
    if arabic { out.formUnion(["ar", "fa", "ur"]) }
    if thai { out.insert("th") }
    if greek { out.insert("el") }
    if hebrew { out.insert("he") }
    if deva { out.formUnion(["hi", "mr"]) }
    return out
}

/// 文字（Unicode の Letter）の数。
public func letterCount(_ s: String) -> Int {
    s.unicodeScalars.reduce(0) { CharacterSet.letters.contains($1) ? $0 + 1 : $0 }
}

// MARK: - 言語の判定

public enum TextLanguage: Equatable {
    case native            // 自分の言語
    case target            // 相手の言語
    case other(String)     // それ以外（判定した言語コード）
    case unknown           // 判定できない
}

/// 言語判定。recognizer の結果（detected）を引数で受ける純粋関数。
/// - 文字（Letter）が 3 未満: 文字種の補助判定だけ。それでも不明なら .unknown
/// - detected が無い: 文字種の補助判定
/// - 漢字だけの文は ja/zh を区別できないので、自分/相手の言語が ja か zh ならそちらに寄せる
public func classifyLanguage(_ text: String, detected: String?, native: String, target: String) -> TextLanguage {
    let letters = letterCount(text)
    guard letters > 0 else { return .unknown }
    let cands = scriptCandidates(text)

    func byScript() -> TextLanguage {
        if cands.contains(where: { languageMatches($0, native) }) { return .native }
        if cands.contains(where: { languageMatches($0, target) }) { return .target }
        if let c = cands.sorted().first { return .other(c) }
        return .unknown
    }
    if letters < 3 { return byScript() }
    guard let d = detected, !d.isEmpty else { return byScript() }

    if languageMatches(d, native) { return .native }
    if languageMatches(d, target) { return .target }
    // 漢字だけの文は ja と zh を区別できない。recognizer が ja/zh を取り違えただけなら、自分/相手の言語に寄せる
    if cands == ["ja", "zh"] {
        let db = baseLanguageCode(d)
        func confusable(_ x: String) -> Bool {
            let b = baseLanguageCode(x)
            return (b == "ja" || b == "zh") && (db == "ja" || db == "zh") && b != db
        }
        if confusable(native) { return .native }
        if confusable(target) { return .target }
    }
    return .other(d)
}

/// NLLanguageRecognizer の薄いラッパ。
/// languageHints は事前確率として強く効き、他言語の文を自分/相手の言語に誤判定させる（実測: ドイツ語が英語 1.0）ので使わない。
public enum LanguageDetector {
    /// 最有力の言語コード（"ja" "en" "zh-Hans" …）。確信が低い（<0.3）ときは nil。
    public static func detect(_ text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let top = r.languageHypotheses(withMaximum: 1).first, top.value >= 0.3 else { return nil }
        return top.key.rawValue
    }
}

/// 本番用の判定（recognizer ＋ 文字種補助）。
public func classifyText(_ text: String, native: String, target: String) -> TextLanguage {
    classifyLanguage(text, detected: LanguageDetector.detect(text), native: native, target: target)
}

// MARK: - どちら向きに訳すか

public enum TranslationPlan: Equatable {
    case toTarget                // 自分の言語 → 相手の言語
    case toNative(from: String)  // それ以外 → 自分の言語（from は原文の言語コード）
    case none                    // 何もしない
}

/// 判定結果から訳す向きを決める。
/// - 自分の言語: 相手の言語へ（書く・選択を訳す）
/// - 相手の言語・それ以外: 自分の言語へ（字幕）
/// - 不明: 何もしない
public func translationPlan(for lang: TextLanguage, target: String) -> TranslationPlan {
    switch lang {
    case .native: return .toTarget
    case .target: return .toNative(from: target)
    case .other(let c): return .toNative(from: c)
    case .unknown: return .none
    }
}

/// 段落のどれかが自分の言語か（入力欄全文を訳すか／素通しするかの判定）。
public func containsNativeParagraph(_ text: String, isNative: (String) -> Bool) -> Bool {
    splitParagraphs(text).contains { isNative($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
}

/// ホバー字幕の対象になりうる文か（短すぎる語や記号だけを避ける）。
/// 文字が4未満は対象外。ラテン文字主体の文は2語以上を要求する（UI の単語ラベルを訳さない）。
public func isHoverCandidate(_ text: String) -> Bool {
    guard letterCount(text) >= 4 else { return false }
    var total = 0, latin = 0
    for u in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(u) {
        total += 1
        if isLatinLetter(u) { latin += 1 }
    }
    guard total > 0 else { return false }
    if Double(latin) / Double(total) >= 0.6 {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .filter { $0.unicodeScalars.contains(where: isLatinLetter) }
        return words.count >= 2
    }
    return true
}

// MARK: - 書くモードの表示

/// モード（"en" / "en+ja" / "off"）のバッジ。相手言語コード / 相手言語コード+ / 自分の言語コード。
public func writeBadge(mode: String, native: String, target: String) -> String {
    switch mode {
    case "en+ja": return languageDisplayCode(target) + "+"
    case "off": return languageDisplayCode(native)
    default: return languageDisplayCode(target)
    }
}

/// 設定画面・メニューの名称。
public func writeModeName(_ mode: String) -> String {
    switch mode {
    case "en+ja": return "訳＋原文"
    case "off": return "訳さない"
    default: return "訳す"
    }
}
