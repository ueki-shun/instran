import AppKit
import Combine
import SwiftUI
import InstranCore

// MARK: - 共通部品

extension ConfigStore {
    /// Config の1項目への Binding。変更は即時に保存・反映される。
    func bind<T>(_ kp: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(get: { self.config[keyPath: kp] }, set: { v in self.update { $0[keyPath: kp] = v } })
    }
}

enum SettingsTab: Hashable { case translate, language, write, read, general }

@MainActor
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab: SettingsTab = .translate
}

struct LanguageItem: Identifiable, Hashable {
    let code: String
    let name: String
    var id: String { code }
}

/// Apple の対応言語一覧（取れなければ固定の候補）。
@MainActor
final class LanguageList: ObservableObject {
    static let shared = LanguageList()
    @Published var items: [LanguageItem] = LanguageList.fallback
    private var loaded = false

    static let fallback: [LanguageItem] = ["ja", "en", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de", "it", "pt", "ru", "ar", "hi", "id",
                                           "nl", "pl", "th", "tr", "uk", "vi"].map { LanguageItem(code: $0, name: languageLocalizedName($0)) }

    func load() async {
        guard !loaded else { return }
        let l = await AppleEngine.supportedLanguages()
        if !l.isEmpty { items = l.map { LanguageItem(code: $0.code, name: $0.name) } }
        loaded = true
    }
}

struct LanguagePicker: View {
    let title: String
    @Binding var selection: String
    @ObservedObject private var list = LanguageList.shared

    var body: some View {
        let items = list.items.contains(where: { $0.code == selection })
            ? list.items : list.items + [LanguageItem(code: selection, name: languageLocalizedName(selection))]
        Picker(title, selection: $selection) {
            ForEach(items) { Text($0.name).tag($0.code) }
        }
        .task { await list.load() }
    }
}

/// bundle id のリスト編集（実行中のアプリから追加）。
struct AppListEditor: View {
    @Binding var ids: [String]

    private func name(_ bid: String) -> String {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
        }
        return bid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ids.isEmpty { Text("（なし）").foregroundStyle(.secondary) }
            ForEach(ids, id: \.self) { bid in
                HStack {
                    Text(name(bid))
                    Text(bid).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { ids.removeAll { $0 == bid } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            Menu {
                let me = Bundle.main.bundleIdentifier
                ForEach(NSWorkspace.shared.runningApplications.filter {
                    $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != me
                        && !ids.contains($0.bundleIdentifier!)
                }, id: \.processIdentifier) { app in
                    Button(app.localizedName ?? app.bundleIdentifier!) { ids.append(app.bundleIdentifier!) }
                }
            } label: {
                Label("実行中のアプリから追加", systemImage: "plus")
            }
            .fixedSize()
        }
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(granted ? "✅" : "⚠️")
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button("システム設定を開く", action: action) }
        }
    }
}

/// 3つの権限の状態（1秒ごとに自動で更新）。設定画面と初回ウィンドウで共有。
struct PermissionsList: View {
    @State private var ax = Permissions.accessibility
    @State private var im = Permissions.inputMonitoring
    @State private var sr = Permissions.screenRecording
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PermissionRow(title: "アクセシビリティ", detail: "入力欄の文字を読み書きします", granted: ax, action: Permissions.requestAccessibility)
            PermissionRow(title: "入力監視", detail: "翻訳キーを検知します（書く）", granted: im, action: Permissions.requestInputMonitoring)
            PermissionRow(title: "画面収録", detail: "画面上の文字を認識して字幕にします（読む・任意）", granted: sr, action: Permissions.requestScreenRecording)
        }
        .onReceive(tick) { _ in
            ax = Permissions.accessibility; im = Permissions.inputMonitoring; sr = Permissions.screenRecording
        }
    }
}

// MARK: - 設定画面

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        TabView(selection: $router.tab) {
            TranslationTab().tabItem { Label("翻訳", systemImage: "character.bubble") }.tag(SettingsTab.translate)
            LanguageTab().tabItem { Label("言語", systemImage: "globe") }.tag(SettingsTab.language)
            WriteTab().tabItem { Label("書く", systemImage: "square.and.pencil") }.tag(SettingsTab.write)
            ReadTab().tabItem { Label("読む", systemImage: "text.bubble") }.tag(SettingsTab.read)
            GeneralTab().tabItem { Label("共通", systemImage: "gearshape") }.tag(SettingsTab.general)
        }
        .frame(width: 620, height: 560)
    }
}

// MARK: 翻訳

struct TranslationTab: View {
    @ObservedObject private var store = ConfigStore.shared
    @State private var states: [String: TranslationService.EngineState] = [:]
    @State private var keyDraft = ""
    @State private var refresh = 0
    @State private var testing = false
    @State private var testResult = ""

    private func description(_ id: String) -> String {
        switch id {
        case "apple": return "Mac の内蔵翻訳を使います。端末内で訳すので、文は外へ送られません。"
        case "deepl": return "訳す文だけが DeepL のサーバに送られます。APIキー（Free/Pro）が必要です。末尾が :fx のキーは Free として扱います。"
        case "claude": return "訳す文だけが Anthropic の API に送られます。APIキーが必要です。文体を自由記述で指定できます。"
        case "openai": return "訳す文だけが OpenAI の API に送られます。APIキーが必要です。文体を自由記述で指定できます。"
        case "chrome": return "Chrome 内蔵の翻訳を使います。Chrome を起動し、「Instran ブリッジ」のタブを開いたままにしてください。"
        default: return ""
        }
    }

    private var stateKey: String {
        let c = store.config
        return "\(c.nativeLanguage)|\(c.targetLanguage)|\(refresh)"
    }

    var body: some View {
        let engine = store.config.engine
        Form {
            Section("エンジン") {
                Picker("使うエンジン", selection: store.bind(\.engine)) {
                    ForEach(EngineID.all, id: \.self) { Text(EngineID.name($0)).tag($0) }
                }
                Text(description(engine)).font(.caption).foregroundStyle(.secondary)

                if EngineID.needsKey(engine) {
                    HStack {
                        SecureField("APIキー", text: $keyDraft)
                        Button("保存") {
                            if Keychain.set(keyDraft, for: engine) { keyDraft = ""; refresh += 1 }
                        }.disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        if Keychain.has(engine) {
                            Button("削除") { Keychain.delete(engine); refresh += 1 }
                        }
                    }
                    Text(Keychain.has(engine) ? "キーは Keychain に保存済みです（config.json には書きません）。" : "キーは Keychain に保存します（config.json には書きません）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if engine == "deepl" {
                    Picker("丁寧さ", selection: store.bind(\.deeplFormality)) {
                        Text("自動").tag("default"); Text("丁寧").tag("more"); Text("くだけた").tag("less")
                    }
                    Text("対応言語（ドイツ語・フランス語・イタリア語・スペイン語・オランダ語・ポーランド語・ポルトガル語・日本語・ロシア語）へ訳すときだけ効きます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if engine == "claude" {
                    TextField("モデル名", text: store.bind(\.claudeModel))
                    TextField("文体の指示（例: 短く丁寧に）", text: store.bind(\.claudeStyle))
                }
                if engine == "openai" {
                    TextField("モデル名", text: store.bind(\.openaiModel))
                    TextField("文体の指示（例: 友達口調）", text: store.bind(\.openaiStyle))
                }
                if engine == "apple", states["apple"]?.needsLanguageData == true {
                    Button("言語データを入れる（システム設定を開く）") { Permissions.openLanguageSettings() }
                }
                if engine == "chrome" {
                    Button("ブリッジを開く") { MenuBarController.current?.openBridge() }
                }
                HStack {
                    Button("テスト") { runTest() }.disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                    Text(testResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }

            Section("予備エンジン") {
                Picker("失敗したとき使う", selection: store.bind(\.fallbackEngine)) {
                    Text("なし").tag("")
                    ForEach(EngineID.all.filter { $0 != engine }, id: \.self) { Text(EngineID.name($0)).tag($0) }
                }
            }

            Section("各エンジンの状態") {
                ForEach(EngineID.all, id: \.self) { id in
                    HStack {
                        Text(EngineID.name(id))
                        Spacer()
                        let s = states[id]
                        Text(s?.text ?? "確認中…").foregroundStyle(s == nil ? Color.secondary : (s!.ok ? Color.green : Color.orange))
                    }
                }
                Button("状態を更新") { refresh += 1 }
            }
        }
        .formStyle(.grouped)
        .task(id: stateKey) { await loadStates() }
        .onChange(of: store.config.engine) { _, new in
            keyDraft = ""
            testResult = ""
            if new == "chrome" { ChromeBridge.shared.start() }
        }
        .onChange(of: store.config.fallbackEngine) { _, new in
            if new == "chrome" { ChromeBridge.shared.start() }
        }
    }

    private func loadStates() async {
        for id in EngineID.all { states[id] = await TranslationService.shared.state(of: id) }
    }

    private func runTest() {
        let cfg = store.config
        let to = baseLanguageCode(cfg.nativeLanguage) == "en" ? cfg.targetLanguage : cfg.nativeLanguage
        testing = true
        testResult = ""
        Task {
            let t0 = Date()
            do {
                let r = try await TranslationService.shared.translate("Good morning. Shall we start the meeting at three?",
                                                                      from: "en", to: to, engine: cfg.engine, useCache: false)
                testResult = "\(r)（\(Int(Date().timeIntervalSince(t0) * 1000)) ms）"
            } catch {
                testResult = "エラー: \(error.localizedDescription)"
            }
            testing = false
        }
    }
}

// MARK: 言語

struct LanguageTab: View {
    @ObservedObject private var store = ConfigStore.shared

    var body: some View {
        Form {
            Section {
                LanguagePicker(title: "自分の言語", selection: store.bind(\.nativeLanguage))
                LanguagePicker(title: "相手の言語", selection: store.bind(\.targetLanguage))
                Button("入れ替える") {
                    store.update { let n = $0.nativeLanguage; $0.nativeLanguage = $0.targetLanguage; $0.targetLanguage = n }
                }
                if languageMatches(store.config.nativeLanguage, store.config.targetLanguage) {
                    Text("自分の言語と相手の言語が同じです。違う言語を選んでください。").foregroundStyle(.orange)
                }
            } footer: {
                Text("書く: 自分の言語の文を相手の言語へ訳します（すでに相手の言語なら何もしません）。読む: 自分の言語以外の文を、自分の言語の字幕にします。選択を訳す: 自分の言語は相手の言語へ、それ以外は自分の言語の字幕にします。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: 書く

struct WriteTab: View {
    @ObservedObject private var store = ConfigStore.shared

    private var modeBinding: Binding<String> {
        Binding(get: { store.config.writeEnabled ? store.config.writeMode : "off" },
                set: { v in store.update { $0.writeEnabled = true; $0.writeMode = v } })
    }
    private var delayBinding: Binding<Double> {
        Binding(get: { Double(store.config.commitDelayMs) }, set: { v in store.update { $0.commitDelayMs = Int(v) } })
    }

    var body: some View {
        Form {
            Section("書くモード（⌥⌘J でも切替）") {
                let c = store.config
                Picker("モード", selection: modeBinding) {
                    ForEach(WriteMode.order, id: \.self) {
                        Text("\(writeModeName($0))（\(writeBadge(mode: $0, native: c.nativeLanguage, target: c.targetLanguage))）").tag($0)
                    }
                }
                .pickerStyle(.segmented)
                Picker("翻訳キー", selection: store.bind(\.translateKey)) {
                    ForEach(TranslateKey.order, id: \.self) { Text(TranslateKey.label($0)).tag($0) }
                }
                Text("選択があればその部分を、無ければ入力欄の全文を訳します。訳せないときはキーはそのまま元のアプリへ渡ります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("訳したらそのまま送信するアプリ") {
                AppListEditor(ids: store.bind(\.sendAfterBundleIds))
            }
            Section("自動翻訳") {
                Toggle("手を止めたら自動で訳す", isOn: store.bind(\.autoOnPause))
                HStack {
                    Text("確定してから訳すまで")
                    Slider(value: delayBinding, in: 700...3000, step: 100)
                    Text(String(format: "%.1f 秒", Double(store.config.commitDelayMs) / 1000)).monospacedDigit().frame(width: 56, alignment: .trailing)
                }
                .disabled(!store.config.autoOnPause)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: 読む

struct ReadTab: View {
    @ObservedObject private var store = ConfigStore.shared

    private var delayBinding: Binding<Double> {
        Binding(get: { Double(store.config.hoverDelayMs) }, set: { v in store.update { $0.hoverDelayMs = Int(v) } })
    }

    var body: some View {
        Form {
            Section {
                Toggle("ホバー字幕", isOn: store.bind(\.readEnabled))
                HStack {
                    Text("止めてから出るまで")
                    Slider(value: delayBinding, in: 300...1500, step: 100)
                    Text(String(format: "%.1f 秒", Double(store.config.hoverDelayMs) / 1000)).monospacedDigit().frame(width: 56, alignment: .trailing)
                }
                .disabled(!store.config.readEnabled)
                Toggle("画面の文字認識を使う", isOn: store.bind(\.ocrFallback))
                    .disabled(!store.config.readEnabled)
                Picker("字幕の文字サイズ", selection: store.bind(\.subtitleFontSize)) {
                    ForEach([12, 13, 15, 17], id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("マウスを止めると、その下の「自分の言語以外」の文を自分の言語で字幕にします。文字認識は画面収録の権限を使います。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: 共通

struct GeneralTab: View {
    @ObservedObject private var store = ConfigStore.shared

    var body: some View {
        Form {
            Section("使わないアプリ") {
                AppListEditor(ids: store.bind(\.excludedBundleIds))
            }
            Section("権限の状態") {
                PermissionsList()
            }
            Section {
                Toggle("一時停止（全機能オフ）", isOn: store.bind(\.paused))
                Button("ログを開く") { NSWorkspace.shared.open(Log.url) }
                Button("初回の準備ウィンドウを表示") { AppWindows.shared.showOnboarding() }
            } footer: {
                Text("ログには方向・文字数・所要時間・経路だけを記録し、本文は記録しません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
