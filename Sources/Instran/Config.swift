import Foundation
import CoreGraphics
import Carbon.HIToolbox
import Combine
import InstranCore

enum WriteMode {
    static let order = ["en", "en+ja", "off"]
    /// 送る文を組み立てる（自動翻訳 v1 用）
    static func compose(_ english: String, original: String, mode: String) -> String {
        mode == "en+ja" ? "\(english)（\(original)）" : english
    }
}

/// 翻訳エンジンの id と名前。
enum EngineID {
    static let all = ["apple", "deepl", "claude", "openai", "chrome"]
    static func name(_ id: String) -> String {
        switch id {
        case "apple": return "Mac内蔵の翻訳"
        case "deepl": return "DeepL"
        case "claude": return "Claude"
        case "openai": return "OpenAI"
        case "chrome": return "Chrome内蔵の翻訳"
        default: return id
        }
    }
    /// APIキーが要るエンジン
    static func needsKey(_ id: String) -> Bool { ["deepl", "claude", "openai"].contains(id) }
}

/// 翻訳キー。config の文字列 ↔ keyCode と修飾キー（shift なし固定）。
enum TranslateKey {
    static let order = ["cmd+return", "opt+return", "ctrl+return", "ctrl+opt+return", "opt+cmd+t"]
    static func label(_ k: String) -> String {
        switch k {
        case "opt+return": return "⌥Return"
        case "ctrl+return": return "⌃Return"
        case "ctrl+opt+return": return "⌃⌥Return"
        case "opt+cmd+t": return "⌥⌘T"
        default: return "⌘Return"
        }
    }
    /// 未知の文字列は既定（cmd+return）として扱う
    static func spec(_ k: String) -> (keyCode: Int, flags: CGEventFlags) {
        switch k {
        case "opt+return": return (kVK_Return, .maskAlternate)
        case "ctrl+return": return (kVK_Return, .maskControl)
        case "ctrl+opt+return": return (kVK_Return, [.maskControl, .maskAlternate])
        case "opt+cmd+t": return (kVK_ANSI_T, [.maskAlternate, .maskCommand])
        default: return (kVK_Return, .maskCommand)
        }
    }
    static let modifierMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    static func matches(keyCode: Int, flags: CGEventFlags, key: String) -> Bool {
        let s = spec(key)
        return keyCode == s.keyCode && flags.intersection(modifierMask) == s.flags
    }
}

extension Notification.Name {
    static let instranConfigChanged = Notification.Name("instran.configChanged")
}

struct Config: Codable, Equatable {
    /// "apple"（既定）| "deepl" | "claude" | "openai" | "chrome"
    var engine: String = "apple"
    /// 旧版の平文キー。v3 以降は Keychain に移して常に空で保存する（読み込み時の移行用に残す）
    var deeplKey: String = ""
    var commitDelayMs: Int = 1500
    var hoverDelayMs: Int = 600
    var writeEnabled: Bool = true
    /// 書くモード: "en"=訳す / "en+ja"=訳＋原文 / "off"=訳さない（値は後方互換のため据え置き）
    var writeMode: String = "en"
    var readEnabled: Bool = true
    var ocrFallback: Bool = true
    var excludedBundleIds: [String] = []
    /// AXで書けないとき、クリップボード経由で置き換えてよいアプリ（Figma など）
    var clipboardBundleIds: [String] = []
    /// v2 翻訳キー: "cmd+return" | "opt+return" | "ctrl+return" | "ctrl+opt+return" | "opt+cmd+t"
    var translateKey: String = "cmd+return"
    /// 全文置換のあと Return を合成して送信するアプリ
    var sendAfterBundleIds: [String] = []
    /// キャンバス上で文字を編集するアプリ（Figma 等）。文字の編集中なら、選択・全文とも貼り付けで置き換える
    var canvasEditBundleIds: [String] = ["com.figma.Desktop"]
    /// ウインドウ（ブラウザのタブ）の題がこれで終わるときも canvasEditBundleIds と同じ扱い（ブラウザ版 Figma）
    var canvasEditTitleSuffixes: [String] = ["– Figma", "- Figma"]
    /// AX で見えないアプリで ⌘A して取れた文字がこれより長ければ、入力欄ではない（Web ページ全体など）とみなして置き換えない
    var blindMaxChars: Int = 4000
    /// AX で見えなくても ⌘A を送らないアプリ（Finder は ⌘A で全ファイルを選んでしまう）
    var blindSkipBundleIds: [String] = ["com.apple.finder"]
    /// true のときだけ v1 の「確定(Return)＋待ち時間で自動翻訳」を動かす
    var autoOnPause: Bool = false

    // v3
    /// 自分の言語 / 相手の言語（"ja" "en" "zh-Hans" …）。既定は OS の第一言語 / 英語
    var nativeLanguage: String = defaultLanguages(preferred: Locale.preferredLanguages).native
    var targetLanguage: String = defaultLanguages(preferred: Locale.preferredLanguages).target
    /// DeepL: "default" | "more" | "less"
    var deeplFormality: String = "default"
    var claudeModel: String = "claude-haiku-5-5"
    var claudeStyle: String = ""
    var openaiModel: String = "gpt-5-mini"
    var openaiStyle: String = ""
    /// 選んだエンジンが失敗したときに使うエンジン（"" = なし）
    var fallbackEngine: String = ""
    /// 字幕の文字サイズ（12/13/15/17）
    var subtitleFontSize: Int = 13
    /// 初回ウィンドウを出したか
    var onboardingDone: Bool = false
    /// 一時停止（全機能オフ）
    var paused: Bool = false

    init() {}

    // 欠けたキーは既定値で補う。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? d.engine
        deeplKey = try c.decodeIfPresent(String.self, forKey: .deeplKey) ?? d.deeplKey
        commitDelayMs = try c.decodeIfPresent(Int.self, forKey: .commitDelayMs) ?? d.commitDelayMs
        hoverDelayMs = try c.decodeIfPresent(Int.self, forKey: .hoverDelayMs) ?? d.hoverDelayMs
        writeEnabled = try c.decodeIfPresent(Bool.self, forKey: .writeEnabled) ?? d.writeEnabled
        writeMode = try c.decodeIfPresent(String.self, forKey: .writeMode) ?? d.writeMode
        readEnabled = try c.decodeIfPresent(Bool.self, forKey: .readEnabled) ?? d.readEnabled
        ocrFallback = try c.decodeIfPresent(Bool.self, forKey: .ocrFallback) ?? d.ocrFallback
        excludedBundleIds = try c.decodeIfPresent([String].self, forKey: .excludedBundleIds) ?? d.excludedBundleIds
        clipboardBundleIds = try c.decodeIfPresent([String].self, forKey: .clipboardBundleIds) ?? d.clipboardBundleIds
        translateKey = try c.decodeIfPresent(String.self, forKey: .translateKey) ?? d.translateKey
        sendAfterBundleIds = try c.decodeIfPresent([String].self, forKey: .sendAfterBundleIds) ?? d.sendAfterBundleIds
        canvasEditBundleIds = try c.decodeIfPresent([String].self, forKey: .canvasEditBundleIds) ?? d.canvasEditBundleIds
        canvasEditTitleSuffixes = try c.decodeIfPresent([String].self, forKey: .canvasEditTitleSuffixes) ?? d.canvasEditTitleSuffixes
        blindMaxChars = try c.decodeIfPresent(Int.self, forKey: .blindMaxChars) ?? d.blindMaxChars
        blindSkipBundleIds = try c.decodeIfPresent([String].self, forKey: .blindSkipBundleIds) ?? d.blindSkipBundleIds
        autoOnPause = try c.decodeIfPresent(Bool.self, forKey: .autoOnPause) ?? d.autoOnPause
        nativeLanguage = try c.decodeIfPresent(String.self, forKey: .nativeLanguage) ?? d.nativeLanguage
        targetLanguage = try c.decodeIfPresent(String.self, forKey: .targetLanguage) ?? d.targetLanguage
        deeplFormality = try c.decodeIfPresent(String.self, forKey: .deeplFormality) ?? d.deeplFormality
        claudeModel = try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel
        claudeStyle = try c.decodeIfPresent(String.self, forKey: .claudeStyle) ?? d.claudeStyle
        openaiModel = try c.decodeIfPresent(String.self, forKey: .openaiModel) ?? d.openaiModel
        openaiStyle = try c.decodeIfPresent(String.self, forKey: .openaiStyle) ?? d.openaiStyle
        fallbackEngine = try c.decodeIfPresent(String.self, forKey: .fallbackEngine) ?? d.fallbackEngine
        subtitleFontSize = try c.decodeIfPresent(Int.self, forKey: .subtitleFontSize) ?? d.subtitleFontSize
        // v3 以前の config.json（engine キーがある）は設定済みの人なので、初回ウィンドウを出さない
        onboardingDone = try c.decodeIfPresent(Bool.self, forKey: .onboardingDone) ?? c.contains(.engine)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? d.paused
    }
}

final class ConfigStore: ObservableObject, @unchecked Sendable {
    static let shared = ConfigStore()
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Instran/config.json")

    private let lock = NSLock()
    private var _config = Config()

    var config: Config {
        lock.lock(); defer { lock.unlock() }
        return _config
    }

    /// ディスクから読み込む。無ければ既定値で作成。
    func load() {
        let fm = FileManager.default
        // 旧名（Tsuyaku）の設定があれば一度だけ引き継ぐ
        let legacy = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tsuyaku/config.json")
        if !fm.fileExists(atPath: Self.url.path), fm.fileExists(atPath: legacy.path) {
            try? fm.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: legacy, to: Self.url)
        }
        if let data = try? Data(contentsOf: Self.url) {
            if let c = try? JSONDecoder().decode(Config.self, from: data) {
                lock.lock()
                let changed = _config != c
                _config = c
                lock.unlock()
                migrateLegacyKey()
                if changed { notifyChanged() }
            } else {
                Log.write("config.json の解析に失敗。既存値を維持")
            }
        } else {
            try? fm.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            save()
        }
    }

    func update(_ body: (inout Config) -> Void) {
        lock.lock()
        body(&_config)
        lock.unlock()
        save()
        notifyChanged()
    }

    /// 旧版の config.json に平文で入っていた DeepL キーを Keychain へ移し、ファイルからは消す。
    private func migrateLegacyKey() {
        let legacy = config.deeplKey
        guard !legacy.isEmpty else { return }
        if Keychain.get("deepl") == nil { Keychain.set(legacy, for: "deepl") }
        lock.lock(); _config.deeplKey = ""; lock.unlock()
        save()
        Log.write("migrated deepl key to Keychain")
    }

    private func notifyChanged() {
        DispatchQueue.main.async {
            self.objectWillChange.send()
            NotificationCenter.default.post(name: .instranConfigChanged, object: nil)
        }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var c = config
        c.deeplKey = "" // キーは Keychain。config.json には書かない
        if let data = try? enc.encode(c) {
            try? data.write(to: Self.url, options: .atomic)
        }
    }
}
