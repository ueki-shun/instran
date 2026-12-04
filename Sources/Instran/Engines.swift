import Foundation
import Translation
import InstranCore

// MARK: - DeepL

struct DeepLTranslator: Translator {
    let key: String
    let formality: String

    func translate(_ text: String, from: String, to: String) async throws -> String {
        guard !key.isEmpty else { throw TranslateError.engineUnavailable("DeepLキー未設定") }
        let host = key.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
        var req = URLRequest(url: URL(string: "https://\(host)/v2/translate")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        req.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["text": [text], "source_lang": deeplCode(from, target: false),
                                   "target_lang": deeplCode(to, target: true)]
        if let f = deeplFormalityValue(formality, target: to) { body["formality"] = f }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw TranslateError.remote("DeepL HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = o["translations"] as? [[String: Any]],
              let t = arr.first?["text"] as? String else { throw TranslateError.remote("DeepL 応答不正") }
        return t
    }
}

// MARK: - Claude / OpenAI（URLSession で直接）

struct ClaudeTranslator: Translator {
    let key: String
    let model: String
    let style: String

    func translate(_ text: String, from: String, to: String) async throws -> String {
        guard !key.isEmpty else { throw TranslateError.engineUnavailable("Claude の APIキー未設定") }
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else { throw TranslateError.engineUnavailable("Claude のモデル名が空") }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = claudeRequestBody(model: model, system: llmSystemPrompt(from: from, to: to, style: style), text: text)
        return try await Self.send(req, parse: parseClaudeResponse, name: "Claude")
    }

    static func send(_ req: URLRequest, parse: (Data) throws -> String, name: String) async throws -> String {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        do { return try parse(data) }
        catch LLMError.api(let m) { throw TranslateError.remote("\(name): \(m)") }
        catch { throw TranslateError.remote("\(name) 応答不正 (HTTP \(code))") }
    }
}

struct OpenAITranslator: Translator {
    let key: String
    let model: String
    let style: String

    func translate(_ text: String, from: String, to: String) async throws -> String {
        guard !key.isEmpty else { throw TranslateError.engineUnavailable("OpenAI の APIキー未設定") }
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else { throw TranslateError.engineUnavailable("OpenAI のモデル名が空") }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = openAIRequestBody(model: model, system: llmSystemPrompt(from: from, to: to, style: style), text: text)
        return try await ClaudeTranslator.send(req, parse: parseOpenAIResponse, name: "OpenAI")
    }
}

// MARK: - Apple（Translation フレームワーク・端末内）

/// 言語ペアごとに TranslationSession を作り置きして使い回す（actor で保護）。UI なしで動く（installedSource 版）。
actor AppleSessions {
    static let shared = AppleSessions()
    private var sessions: [String: AnyObject] = [:]

    func translate(_ text: String, from: String, to: String) async throws -> String {
        guard #available(macOS 26.0, *) else { throw TranslateError.engineUnavailable("Mac内蔵の翻訳は macOS 26 以降で使えます") }
        let key = "\(from)>\(to)"
        let session: TranslationSession
        if let s = sessions[key] as? TranslationSession {
            session = s
        } else {
            // 事前の LanguageAvailability 判定はアプリ内で誤って「未導入」を返すことがあった（12/4実測）ので、
            // まず訳してみて、失敗したときだけ状態を調べて理由を出す
            session = TranslationSession(installedSource: Locale.Language(identifier: from), target: Locale.Language(identifier: to))
            sessions[key] = session
        }
        do {
            return try await session.translate(text).targetText
        } catch {
            sessions[key] = nil // 壊れたセッションを使い回さない
            let status = await AppleEngine.status(from: from, to: to)
            Log.write("apple translate error status=\(status) \(error.localizedDescription)")
            if status == .unsupported { throw TranslateError.engineUnavailable("Mac内蔵の翻訳はこの言語の組に未対応（\(from)→\(to)）") }
            if status != .installed { throw TranslateError.engineUnavailable("言語データ未導入（\(from)→\(to)）。設定で「言語データを入れる」") }
            throw error
        }
    }
}

struct AppleTranslator: Translator {
    func translate(_ text: String, from: String, to: String) async throws -> String {
        try await AppleSessions.shared.translate(text, from: from, to: to)
    }
}

enum AppleEngine {
    enum Status { case installed, supported, unsupported, unavailableOS }

    static func status(from: String, to: String) async -> Status {
        guard #available(macOS 26.0, *) else { return .unavailableOS }
        switch await LanguageAvailability().status(from: Locale.Language(identifier: from), to: Locale.Language(identifier: to)) {
        case .installed: return .installed
        case .supported: return .supported
        default: return .unsupported
        }
    }

    /// 選択肢に出す言語（地域違いは畳み、表示名はローカライズ名）。取れなければ空。
    static func supportedLanguages() async -> [(code: String, name: String)] {
        guard #available(macOS 15.0, *) else { return [] }
        let list = await LanguageAvailability().supportedLanguages
        var seen = Set<String>()
        var out: [(String, String)] = []
        for l in list {
            let code = pickerLanguageCode(l.minimalIdentifier)
            guard !code.isEmpty, seen.insert(code).inserted else { continue }
            out.append((code, languageLocalizedName(code)))
        }
        return out.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}

func languageLocalizedName(_ code: String) -> String {
    Locale.current.localizedString(forIdentifier: code) ?? code
}

// MARK: - エンジン切替 + LRU + 予備エンジン

final class TranslationService: @unchecked Sendable {
    static let shared = TranslationService()
    private let lock = NSLock()
    private var cache = LRUCache<String, String>(capacity: 500)

    /// 設定のエンジン（失敗時は予備エンジン）で訳す。結果は LRU キャッシュ。
    func translate(_ text: String, from: String, to: String) async throws -> String {
        if languageMatches(from, to) { return text }
        let cfg = ConfigStore.shared.config
        do {
            return try await translate(text, from: from, to: to, engine: cfg.engine)
        } catch {
            let fb = cfg.fallbackEngine
            guard !fb.isEmpty, fb != cfg.engine else { throw error }
            Log.write("engine \(cfg.engine) failed (\(error.localizedDescription)) -> fallback \(fb)")
            return try await translate(text, from: from, to: to, engine: fb)
        }
    }

    /// 指定エンジンで訳す（予備なし）。テストボタンや内部用。
    func translate(_ text: String, from: String, to: String, engine: String, useCache: Bool = true) async throws -> String {
        let cfg = ConfigStore.shared.config
        guard let tr = makeTranslator(engine: engine, cfg: cfg) else { throw TranslateError.engineUnavailable("未対応のエンジン: \(engine)") }
        let key = "\(engine)|\(settingsFingerprint(engine, cfg, to: to))|\(from)|\(to)|\(text)"
        if useCache, let hit = cached(key) { return hit }
        let t0 = Date()
        let out = try await withTimeout(seconds: engine == "chrome" ? 6 : 12) { try await tr.translate(text, from: from, to: to) }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        Log.write("engine \(engine) \(from)->\(to) chars=\(text.count) ms=\(ms)")
        if useCache { store(key, out) }
        return out
    }

    private func makeTranslator(engine: String, cfg: Config) -> Translator? {
        switch engine {
        case "apple": return AppleTranslator()
        case "deepl": return DeepLTranslator(key: Keychain.get("deepl") ?? "", formality: cfg.deeplFormality)
        case "claude": return ClaudeTranslator(key: Keychain.get("claude") ?? "", model: cfg.claudeModel, style: cfg.claudeStyle)
        case "openai": return OpenAITranslator(key: Keychain.get("openai") ?? "", model: cfg.openaiModel, style: cfg.openaiStyle)
        case "chrome":
            ChromeBridge.shared.start()
            return ChromeBridge.shared
        default: return nil
        }
    }

    /// 結果が変わる設定（文体・モデル・丁寧さ）をキャッシュキーに含める。
    private func settingsFingerprint(_ engine: String, _ cfg: Config, to: String) -> String {
        switch engine {
        case "deepl": return cfg.deeplFormality
        case "claude": return cfg.claudeModel + "\u{1}" + cfg.claudeStyle
        case "openai": return cfg.openaiModel + "\u{1}" + cfg.openaiStyle
        default: return ""
        }
    }

    private func cached(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return cache.get(key)
    }

    private func store(_ key: String, _ v: String) {
        lock.lock(); defer { lock.unlock() }
        cache.set(key, v)
    }

    // MARK: 状態表示（設定画面）

    struct EngineState { var ok: Bool; var text: String; var needsLanguageData = false }

    /// 各エンジンが今使えるか。
    func state(of engine: String) async -> EngineState {
        let cfg = ConfigStore.shared.config
        switch engine {
        case "apple":
            let pairs = [(cfg.nativeLanguage, cfg.targetLanguage), (cfg.targetLanguage, cfg.nativeLanguage)]
            var worst: AppleEngine.Status = .installed
            for (a, b) in pairs {
                let s = await AppleEngine.status(from: a, to: b)
                if s != .installed { worst = s; break }
            }
            switch worst {
            case .installed: return EngineState(ok: true, text: "使える")
            case .supported: return EngineState(ok: false, text: "言語データなし", needsLanguageData: true)
            case .unsupported: return EngineState(ok: false, text: "この言語の組には未対応")
            case .unavailableOS: return EngineState(ok: false, text: "macOS 26 以降が必要")
            }
        case "deepl", "claude", "openai":
            return Keychain.has(engine) ? EngineState(ok: true, text: "使える") : EngineState(ok: false, text: "キー未設定")
        case "chrome":
            return ChromeBridge.shared.isConnected ? EngineState(ok: true, text: "使える（ブリッジ接続中）")
                                                   : EngineState(ok: false, text: "ブリッジ未接続")
        default:
            return EngineState(ok: false, text: "不明")
        }
    }
}

/// 一定時間で打ち切る。
func withTimeout<T: Sendable>(seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await op() }
        g.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TranslateError.timeout
        }
        let first = try await g.next()!
        g.cancelAll()
        return first
    }
}
