import Foundation
import InstranCore

/// 設定の「自分の言語」「相手の言語」に基づく判定の入口。
struct LangPair {
    let native: String
    let target: String

    init(_ cfg: Config = ConfigStore.shared.config) {
        native = cfg.nativeLanguage
        target = cfg.targetLanguage
    }

    func classify(_ s: String) -> TextLanguage { classifyText(s, native: native, target: target) }
    func isNative(_ s: String) -> Bool { classify(s) == .native }
    /// ログ用の向き。例 "ja->en"
    var forward: String { "\(languageDisplayCode(native).lowercased())->\(languageDisplayCode(target).lowercased())" }
    func backward(from: String) -> String { "\(languageDisplayCode(from).lowercased())->\(languageDisplayCode(native).lowercased())" }
}
