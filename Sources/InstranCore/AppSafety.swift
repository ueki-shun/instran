import Foundation

/// アプリの種類ごとに「どこまで書き換えてよいか」を決める。
/// アプリを1本ずつ対処するのでなく、入力の仕組みが同じ系統をまとめて扱う（12/4 本人要望）。
public enum AppKind: Equatable {
    /// ターミナル。書き換えると打ちかけのコマンドに貼り込まれる → 読むだけ（選んだ文を字幕で）
    case terminal
    /// コードエディタ。入力欄の全文＝ソースファイル全体 → 選んだ所だけ置き換える
    case codeEditor
    /// 画像・レイアウト等のキャンバス（Adobe 等）。⌘A は全オブジェクト・全ピクセルを選ぶ → ⌘A を送らない
    case creativeCanvas
    case other
}

public func appKind(bundleId bid: String) -> AppKind {
    let b = bid.lowercased()
    let terminals = ["com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp", "com.mitchellh.ghostty",
                     "net.kovidgoyal.kitty", "io.alacritty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
                     "com.raphaelamorim.rio", "dev.commandline.waveterm", "com.termius"]
    if terminals.contains(where: { b == $0 || b.hasPrefix($0 + ".") || b.hasPrefix($0 + "-") }) { return .terminal }
    let editors = ["com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92",
                   "com.vscodium", "dev.zed.zed", "com.sublimetext", "com.panic.nova", "com.barebones.bbedit",
                   "com.jetbrains.", "com.google.android.studio", "com.exafunction.windsurf", "abnerworks.typora"]
    if editors.contains(where: { b.hasPrefix($0) }) { return .codeEditor }
    let canvases = ["com.adobe.photoshop", "com.adobe.indesign", "com.adobe.aftereffects", "com.adobe.premierepro",
                    "com.adobe.lightroom", "com.adobe.mas.lightroomcc", "com.adobe.audition", "com.adobe.xd", "com.adobe.dimension",
                    "com.bohemiancoding.sketch3", "com.apple.keynote", "com.pixelmatorteam.", "com.seriflabs.",
                    "design.yugen.flow", "derivative.touchdesigner", "com.blackmagic-design.davinciresolve", "com.apple.finalcut",
                    "com.apple.motionapp", "com.apple.finder"]
    if canvases.contains(where: { b.hasPrefix($0) }) { return .creativeCanvas }
    return .other
}

/// ⌘A→⌘C で取れた中身が表計算のセル範囲か（セルの区切りはタブ）。
/// まとめて平文で訳して貼ると、タブが崩れて列がずれる・全セルを上書きする → 置き換えない。
/// 文書（見出し・署名の画像など）は ⌘Z で戻せるので止めない（Gmail の署名は表で組まれていることが多い）。
public func isGridCopy(text: String, html: String) -> Bool {
    let lines = text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    guard text.contains("\t") else { return false }
    if lines.count >= 2, lines.allSatisfy({ $0.contains("\t") }) { return true }
    return html.lowercased().contains("<table")
}
