import AppKit
import SwiftUI

/// 初回だけ出す小さなウィンドウ「Instran の準備」。設定画面からいつでも再表示できる。
struct OnboardingView: View {
    let onFinish: () -> Void
    @ObservedObject private var store = ConfigStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Instran の準備").font(.title2.bold())

            GroupBox("1. 権限（許可すると自動で ✅ になります）") {
                PermissionsList().padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("2. 言語") {
                VStack(alignment: .leading, spacing: 8) {
                    LanguagePicker(title: "自分の言語", selection: store.bind(\.nativeLanguage))
                    LanguagePicker(title: "相手の言語", selection: store.bind(\.targetLanguage))
                }
                .padding(8)
            }

            GroupBox("3. 翻訳エンジン") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("エンジン", selection: store.bind(\.engine)) {
                        ForEach(EngineID.all, id: \.self) { Text(EngineID.name($0)).tag($0) }
                    }
                    Text("そのままで使えます（既定は Mac内蔵の翻訳）。DeepL・Claude・OpenAI のキーは、あとで設定画面から入れられます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("4. 試してみる") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("テキストエディットを開き、自分の言語で1行書いて ⌘Return を押してください。相手の言語に置き換わります。")
                    Button("テキストエディットを開く") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/TextEdit.app"))
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Spacer()
                Button("完了", action: onFinish).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
