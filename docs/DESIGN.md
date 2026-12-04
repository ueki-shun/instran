# Instran 設計メモ

仕様は v1 → v2 → v3 と改訂してきた。後の版が前の版を上書きする（現行は v3。既定エンジンや対象 macOS は v1 の記述から変わっている）。先頭の「設計判断の理由」は現行実装の根拠をまとめたもの。

## 設計判断の理由

### なぜ「翻訳キー」方式か（v2）
- 当初は「Return で確定 → 手を止めたら訳す」だった。実機で使うと、長文を推敲中に考えて手が止まっただけで訳される、原文付きモードで区切りごとに原文が文中へ挟まる、という問題が出た。
- 「書き終わり」はアプリには分からない。ユーザーが1キー押して知らせる方式にした。タイマー方式は `autoOnPause`（既定オフ）として残してある。
- 翻訳キーだけを横取りし、他のキーは素通しする。該当なし（訳す対象がない）のときは、横取りしたキーをそのまま再送して元のアプリの動作を壊さない。

### なぜ全文置換・⌘A は文字入力欄（isTextField）のときだけか
- AX で書けないアプリの代替として、クリップボード経由（⌘A→貼り付け）を持っている。これをデザインツール等のキャンバス上で実行すると、全オブジェクトを選択して置き換えかねない（実際に事故寸前になった）。
- そのため全文置換と ⌘A は、フォーカス要素が本物の文字入力欄のときだけ行う。言語判定の結果では対象を広げない。キャンバスのように入力欄でない場所では、選択範囲の字幕表示までに留める。
- クリップボード経由が許されるのは「文字入力欄にいるとき」と、利用者が許可リストに入れたアプリ（`clipboardBundleIds`）だけ。

### なぜ SDK バージョンをリンク時に明示記録するか
- SwiftPM は既定で、Mach-O の LC_BUILD_VERSION に sdk をデプロイ先と同じ値で記録する。Translation.framework は sdk の値で新旧の挙動を切り替えるため、sdk が古いと Mac 内蔵翻訳が「未導入」扱いになる。
- `scripts/build.sh` はリンカに実際の SDK バージョン（`xcrun --show-sdk-version`）を渡して記録させている。

### なぜエンジンを選べるようにしたか（v3）
- 配布先は日本語⇄英語とは限らない。既定は端末内で完結する Mac 内蔵翻訳とし、DeepL / Claude / OpenAI は利用者が API キーを入れたときだけ使う。
- API キーは Keychain に保存し、config.json には書かない。ログにも本文は書かない。

### 署名について
- ad-hoc 署名だと、再ビルドのたびにコード署名が変わり、アクセシビリティ等の権限が外れる。開発中は固定の署名 ID を `INSTRAN_SIGN_IDENTITY` で渡すと外れない。
- 配布用の Developer ID 署名と公証は `scripts/notarize.sh`。

---

# v1 仕様（履歴）

macOS のメニューバー常駐アプリ。どのアプリでも「操作なし」で
(1) 日本語で打つと英語に置き換わる、(2) 英語にマウスを止めると日本語の字幕が出る。

## 前提環境（実測 2026-12-04）
- macOS / arm64 / Swift 6 / Xcode
- Google Chrome（組み込み Translator API が使える）
- 署名: 既定は ad-hoc（再ビルドで権限が外れうる）。固定の署名 ID を使うと外れない。設定は環境変数 `INSTRAN_SIGN_IDENTITY`

## 構成
```
instran/
  Package.swift            # executable target "Instran", macOS 14+
  Sources/Instran/*.swift
  Resources/bridge.html    # Chrome で開く翻訳ブリッジ
  scripts/build.sh         # swift build -c release → Instran.app 組み立て → codesign → ~/Applications へコピー
  README.md
```
- Info.plist: `LSUIElement=true`, bundle id `com.plant.instran`, 名前 Instran
- 設定: `~/Library/Application Support/Instran/config.json`（無ければ既定値で作成）
  ```json
  {"engine":"chrome","deeplKey":"","commitDelayMs":700,"hoverDelayMs":600,
   "writeEnabled":true,"readEnabled":true,"ocrFallback":true,"excludedBundleIds":[]}
  ```

## 翻訳エンジン
`protocol Translator { func translate(_ text:String, from:String, to:String) async throws -> String }`
- **ChromeBridge（既定）**: アプリが `127.0.0.1:47812` で最小HTTPサーバ（Network.framework NWListener、外部依存なし）を立てる
  - `GET /` → bridge.html
  - `GET /next` → ロングポール（ジョブが来るまで最大25秒保持、無ければ 204）。JSON `{"id","text","from","to"}`
  - `POST /result` → `{"id","text"}` または `{"id","error"}`
  - bridge.html: `Translator.create({sourceLanguage, targetLanguage})` を言語ペアごとにキャッシュ。`Translator.availability()` が `downloadable/downloading` のときは画面に「有効化」ボタン（ユーザー操作が必要なため）。状態（接続中/モデル準備中/待機中・処理件数）を大きく表示。タブ名は「Instran ブリッジ」
  - アプリ側: 最後のポーリングから 30 秒以上空いたら「ブリッジ未接続」扱い。メニューに「ブリッジを開く」（`open -a "Google Chrome" http://127.0.0.1:47812/`）。起動時に未接続なら自動で1回開く
  - タイムアウト 5 秒
- **DeepL**: `config.deeplKey` が入っていれば選べる。キー末尾 `:fx` なら api-free.deepl.com。エンジンは config の `engine` で切替（"chrome"|"deepl"）
- 結果は LRU キャッシュ（500件）

## 書く：日本語 → 英語の自動置換（AutoWriter）
権限: アクセシビリティ（`AXIsProcessTrustedWithOptions` で初回プロンプト）
1. CGEventTap（listenOnly、keyDown）で全キー入力を見る
2. 現在の入力ソースが日本語（`TISCopyCurrentKeyboardInputSource` の ID に `Japanese` / `Kotoeri` / `inputmethod.Japanese` を含む）のときだけ動作
3. **Return のキーダウン**（＝変換確定とみなす）でタイマー開始。`commitDelayMs` の間に別のキーが来たらタイマーやり直し（連続で確定しても最後にまとめて訳す）。Esc が来たら今回の訳はキャンセル
4. タイマー満了で、フォーカス中の要素（`kAXFocusedUIElementAttribute`）から `AXValue` と `AXSelectedTextRange` を読む
5. **訳す範囲** = 現在の行（直前の改行の次）またはこの要素で前回英語を差し込んだ位置の後、のうち後ろの方 〜 キャレット位置。その範囲に日本語（ひらがな・カタカナ・漢字）が1文字も無ければ何もしない
6. 翻訳（ja→en）。翻訳待ちの間にキー入力があったら破棄
7. 置き換え: `AXSelectedTextRange` を範囲に設定 → `AXSelectedText` に英語を設定 → `AXValue` を読み直して反映を確認
8. AX で読めない・書けない（Figma のキャンバスなど）ときのフォールバック: 合成キー ⇧⌘← で行頭まで選択 → ⌘C → クリップボードから読む → 訳す → ⌘V で貼る。クリップボードは元に戻す（全 pasteboard item を保存して復元）。合成イベントは自分の EventTap で無視する
9. 置き換えた位置（要素ごと）を覚え、次回は二重に訳さない
10. `excludedBundleIds` のアプリ、パスワード欄（AXRole/AXSubrole が secure text field）では動かない

## 読む：マウスを止めると字幕（HoverReader）
1. マウス位置を 100ms ごとに監視。`hoverDelayMs` 動かなければ発動。20px 以上動いたら字幕を消す
2. `AXUIElementCopyElementAtPosition(systemWide)` の要素から文字を取る
   - パラメータ属性 `AXRangeForPosition` が使えれば、その位置の文字インデックス → `AXValue` から前後の段落（改行区切り）を切り出す
   - 使えなければ `AXValue` / `AXTitle` / `AXDescription` のうち最初の空でないもの（1500字超は位置周辺だけ）
3. 文字が取れず `ocrFallback` が true なら、カーソル周り 700×180pt を ScreenCaptureKit（`SCScreenshotManager`）で撮り、Vision（`VNRecognizeTextRequest`, en-US, accurate）で認識 → カーソルに一番近い行と、その上下で行間が近い行をまとめて段落にする。画面収録の権限は OCR を初めて使うときに要求
4. 英語判定: ラテン文字が全体の 60% 以上、かつ 2 語以上。日本語や自アプリのパネル上では出さない
5. 字幕: NSPanel（nonactivating, borderless, ignoresMouseEvents, 最前面, 全スペース）。カーソルの下 16pt に出す（画面端で反転）。最大幅 420pt。文字 13pt、行間 1.5、背景は半透明の濃いグレー＋角丸 8、白文字。出現は 120ms フェード。同じ文字なら再翻訳しない

## メニューバー
アイコンは SF Symbol `character.bubble`。メニュー:
- 書く：オン/オフ（⌥⌘J でも切替）
- 読む：オン/オフ（⌥⌘K でも切替）
- エンジン: Chrome / DeepL（キー未設定なら DeepL はグレーアウト）
- ブリッジ状態の表示＋「ブリッジを開く」
- 「このアプリでは使わない」（最前面アプリを excludedBundleIds に追加/削除）
- 設定ファイルを開く／終了
- 権限が無いときは「アクセシビリティを許可…」項目でシステム設定を開く

## ログ
`~/Library/Logs/Instran.log` に各翻訳の方向・文字数・所要ms・どの置換経路を使ったか（AX/クリップボード）を記録。本文は記録しない。

## 受け入れ条件
- `scripts/build.sh` 一発で `~/Applications/Instran.app` ができ、起動するとメニューバーにアイコンが出る
- `curl 127.0.0.1:47812/` で bridge.html が返り、`/next` がロングポールで動く
- 書く／読むのロジックは、AX に依存しない部分（範囲の切り出し・英語判定・OCR行の段落まとめ・LRU）を単体テスト（`swift test`）で確認

---

# v2 改訂（2026-12-04）: 「手を止めたら訳す」→「翻訳キー」

## 理由（実機での使用で判明した問題）
- 長文を推敲中に、考えて手が止まっただけで訳されてしまう
- 「英語＋原文」で、区切りごとに原文が文中へ挟まる
- 選んだ任意の文を訳したい
- 結論: 「書き終わり」はアプリには分からない。ユーザーが1キーで知らせる

## 翻訳キー（既定 ⌘Return、メニューで ⌥Return / ⌃Return / ⌥⌘T に変更可）
config: `"translateKey": "cmd+return" | "opt+return" | "ctrl+return" | "ctrl+opt+return" | "opt+cmd+t"`
- EventTap を listenOnly から **defaultTap（横取り可）** に変える。横取りするのは翻訳キーだけで、他のキーは素通しする。自分が合成したイベント（syntheticMarker）は素通しする
- writeMode が "off"（JA）のときは翻訳キーも素通し（アプリ本来の動作）
- 押されたら、そのキーは横取りして以下を順に判定:
  1. **選択がある**（AX の kAXSelectedTextAttribute が空でない。AX で取れなければ、⌘C でクリップボードが変わったかで判定し、クリップボードは元に戻す）
     - 選択が日本語を含む → ja→en。入力欄の中なら選択範囲を英語で置換（en+ja モードなら原文を末尾に付ける。下の「原文の付け方」）。入力欄でなければ英訳を字幕で表示
     - 選択が英語 → en→ja を字幕で表示（置換しない）
  2. **選択がなく、入力欄に日本語がある** → 入力欄の全文を訳して置換
     - 段落（改行区切り）ごとに訳して改行を保つ。空行も保つ。英語だけの段落は訳さずそのまま
     - 置換経路は既存と同じ順: AX（範囲＝全文を選択→kAXSelectedText 設定→検証）→ 検証で変わっていなければ ⌘A→貼り付け（クリップボード復元）
     - config `sendAfterBundleIds`（既定 []）に入っているアプリでは、置換のあと Return を合成して送信する
  3. どれにも当てはまらない → 横取りしたキーをそのまま再送（アプリ本来の動作）
- 訳している間はメニューバー表示を「…」にする。失敗したら字幕で「翻訳できませんでした」と1.5秒出す

## 原文の付け方（en+ja）
英文の後に **空行1つ＋原文** を1回だけ付ける。全文置換のときは全文の原文、選択置換のときは選択部分の原文。
```
Can we change tomorrow's meeting to 3pm?

（明日の打ち合わせ、15時からに変更できますか）
```
※ 1行入力欄（AXTextField）では改行が入らないので ` （原文）` を同じ行の末尾に付ける

## 自動翻訳（v1の「手を止めたら訳す」）
config `autoOnPause`（既定 **false**）。true のときだけ v1 の Return＋待ち時間の動作をする。メニューの「確定してから訳すまで」は autoOnPause のサブメニュー内に移し、項目「手を止めたら自動で訳す」のオン/オフを並べる

## メニュー
- 先頭: 書くモード（EN / EN+ / JA、⌥⌘J で切替）
- 翻訳キー: ⌘Return / ⌥Return / ⌃Return / ⌥⌘T
- 「このアプリでは訳したらそのまま送信」（最前面アプリを sendAfterBundleIds に追加/削除）
- 自動翻訳（オン/オフ＋待ち時間）
- 以降は既存どおり

---

# v3 改訂（2026-12-04）: 配布用。使う人が翻訳を自分で選んで調整できる

## 背景
無料・ソース公開で配布する。配布先は日本語⇄英語とは限らない。設定は JSON 手編集ではなく設定画面で。

## 1. 翻訳エンジン（設定画面で選ぶ）
`protocol Translator` を言語ペア対応のまま使う。エンジンごとに「使えるか」を判定して表示する。
| id | 名前 | 必要なもの | 調整できること |
|---|---|---|---|
| `apple`（**既定**） | Mac内蔵の翻訳 | なし（端末内）。言語データ未導入なら設定画面に「言語データを入れる」→ システム設定を開く | なし |
| `deepl` | DeepL | APIキー（Free/Pro。末尾 `:fx` で Free エンドポイント） | 丁寧さ `formality`（自動/丁寧/くだけた。対応言語のみ） |
| `claude` | Claude | Anthropic APIキー | 文体の指示（自由記述。例「短く丁寧に」「友達口調」）。モデルは `claude-haiku-5-5` 既定、設定で変更可（自由入力） |
| `openai` | OpenAI | APIキー | 文体の指示（同上）。モデルは自由入力（既定値は空欄にせず `gpt-5-mini` を仮置き。使えない場合はテストボタンでエラー表示） |
| `chrome` | Chrome内蔵の翻訳 | Chrome を起動しブリッジのタブを開く（既存実装） | なし |
- **Apple**: `TranslationSession(installedSource:target:)`（macOS 26+、UI不要で動くことを実測済み。初回1.3秒）。**言語ペアごとにセッションを作り置きして使い回す**。`LanguageAvailability().status(from:to:)` で導入状況を確認
- **Claude / OpenAI**: URLSession で各 API を直接呼ぶ。システムプロンプト「Translate from {src} to {tgt}. Output only the translation. Preserve line breaks. Style: {userStyle}」。タイムアウト 10 秒（LLM は遅いので、訳している間はメニューバーを「…」）
- **APIキーは Keychain に保存**（service `com.plant.instran`, account = エンジンid）。config.json には書かない。画面では伏せ字表示＋「テスト」ボタン（短文を1回訳して結果と所要時間を出す）
- 予備エンジン（任意）: 選んだエンジンが失敗したとき使うエンジンを1つ選べる（既定: なし）

## 2. 言語（設定画面で選ぶ）
- 「自分の言語」（既定: システムの第一言語）と「相手の言語」（既定: 英語）。選択肢は Apple の対応言語一覧（`LanguageAvailability().supportedLanguages`）から、表示名はローカライズ名
- これまでの `ja`/`en` 固定を全部この2つに置き換える。`containsJapanese` 等の判定は **言語判定**（`NLLanguageRecognizer`）に置き換える:
  - 書く（翻訳キー・入力欄）: 文が「自分の言語」なら → 相手の言語へ。すでに相手の言語なら何もしない（キーは素通し）
  - 選択を訳す: 自分の言語 → 相手の言語（入力欄なら置換、それ以外は字幕）。それ以外の言語 → 自分の言語で字幕
  - 読む（ホバー字幕）: 自分の言語以外の文 → 自分の言語で字幕
  - 短すぎて判定できないとき（3文字未満）: 文字種の補助判定（かな・漢字・ハングル・キリル等）。それでも不明なら何もしない
- 「英語＋原文」モードは「相手の言語＋原文」に名称変更（バッジは相手言語コード: `EN` / `EN+` / 自分の言語コード `JA`）

## 3. 設定画面（SwiftUI の Settings ウィンドウ。メニュー「設定…」⌘,）
タブ4つ:
- **翻訳**: エンジン選択（各エンジンの状態表示: 使える/キー未設定/言語データなし/ブリッジ未接続）、キー入力欄、調整項目、テストボタン、予備エンジン
- **言語**: 自分の言語・相手の言語、入れ替えボタン
- **書く**: 書くモード（訳す/訳＋原文/訳さない）、翻訳キー（⌘Return/⌥Return/⌃Return/⌥⌘T）、「訳したらそのまま送信するアプリ」リスト（＋ボタンで実行中アプリから追加）、自動翻訳（オン/オフ・待ち時間 0.7〜3秒）
- **読む**: ホバー字幕オン/オフ、止めてから出るまで（0.3〜1.5秒）、画面の文字認識を使う、字幕の文字サイズ（12/13/15/17）
- **共通**: 使わないアプリのリスト、ログを開く、権限の状態（アクセシビリティ/入力監視/画面収録を ✅/⚠️ で表示し、⚠️ ならシステム設定を開くボタン）
- 変更は即時反映（ConfigStore を ObservableObject 化 or 変更通知）

## 4. 初回起動（配布先向け）
初回だけ小さなウィンドウ「Instran の準備」: 権限3つのチェックリスト（許可されると自動で ✅）、自分の言語・相手の言語、エンジン（既定 Apple のまま次へで可）。最後に「試してみる」= テキストエディットで⌘Enterを押す案内。設定画面からいつでも再表示できる

## 5. その他
- メニューバーのメニューは簡素化: 書くモード3つ／設定…／一時停止（全機能オフ）／終了。詳細は設定画面へ
- ログ・本文を外へ送らないこと（LLMエンジン利用時に訳す文だけが各社APIへ送られる旨を設定画面のエンジン説明に明記）
- 既存の config.json は読み込んで新項目は既定値で補完（後方互換）
