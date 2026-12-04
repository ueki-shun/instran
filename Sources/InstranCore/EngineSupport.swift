import Foundation

// MARK: - DeepL

/// DeepL の言語コード。target=true で地域つき（EN-US / PT-BR / ZH-HANS など）。
public func deeplCode(_ id: String, target: Bool) -> String {
    let base = baseLanguageCode(id)
    if base == "zh" {
        if !target { return "ZH" }
        return pickerLanguageCode(id) == "zh-Hant" ? "ZH-HANT" : "ZH-HANS"
    }
    if target {
        if base == "en" { return "EN-US" }
        if base == "pt" { return "PT-BR" }
    }
    return base.uppercased()
}

/// formality を受け付ける言語（DeepL 公式: DE FR IT ES NL PL PT JA RU）。
public func deeplSupportsFormality(_ id: String) -> Bool {
    ["de", "fr", "it", "es", "nl", "pl", "pt", "ja", "ru"].contains(baseLanguageCode(id))
}

/// config の formality（"default" / "more" / "less"）→ API 値。非対応言語・自動は nil。
/// `prefer_*` は対応外のときもエラーにならない。
public func deeplFormalityValue(_ setting: String, target: String) -> String? {
    guard deeplSupportsFormality(target) else { return nil }
    switch setting {
    case "more": return "prefer_more"
    case "less": return "prefer_less"
    default: return nil
    }
}

// MARK: - LLM（Claude / OpenAI）

public func languageEnglishName(_ id: String) -> String {
    let en = Locale(identifier: "en")
    return en.localizedString(forIdentifier: id) ?? en.localizedString(forLanguageCode: baseLanguageCode(id)) ?? id
}

/// システムプロンプト。style が空ならスタイル行を付けない。
public func llmSystemPrompt(from: String, to: String, style: String) -> String {
    var s = "Translate from \(languageEnglishName(from)) to \(languageEnglishName(to)). Output only the translation. Preserve line breaks."
    let st = style.trimmingCharacters(in: .whitespacesAndNewlines)
    if !st.isEmpty { s += " Style: \(st)" }
    return s
}

public enum LLMError: Error, Equatable {
    case api(String)
    case malformed
}

private func encode(_ o: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
}

public func claudeRequestBody(model: String, system: String, text: String, maxTokens: Int = 4096) -> Data {
    encode(["model": model, "max_tokens": maxTokens, "system": system,
            "messages": [["role": "user", "content": text]]])
}

public func openAIRequestBody(model: String, system: String, text: String) -> Data {
    encode(["model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": text]]])
}

private func apiErrorMessage(_ o: [String: Any]) -> String? {
    if let e = o["error"] as? [String: Any] { return (e["message"] as? String) ?? "API error" }
    if let e = o["error"] as? String { return e }
    return nil
}

/// Claude: content[0].text
public func parseClaudeResponse(_ data: Data) throws -> String {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.malformed }
    if let m = apiErrorMessage(o) { throw LLMError.api(m) }
    guard let arr = o["content"] as? [[String: Any]],
          let t = arr.first(where: { ($0["type"] as? String ?? "text") == "text" })?["text"] as? String
    else { throw LLMError.malformed }
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// OpenAI: choices[0].message.content
public func parseOpenAIResponse(_ data: Data) throws -> String {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.malformed }
    if let m = apiErrorMessage(o) { throw LLMError.api(m) }
    guard let ch = o["choices"] as? [[String: Any]],
          let msg = ch.first?["message"] as? [String: Any],
          let t = msg["content"] as? String else { throw LLMError.malformed }
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
}
