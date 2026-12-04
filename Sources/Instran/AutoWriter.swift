import AppKit
import ApplicationServices
import Carbon.HIToolbox
import InstranCore

/// 翻訳キー（と任意で「確定(Return)＋待ち時間」）を検知し、「自分の言語」の文を「相手の言語」へ置き換える。
///
/// 重要な不変条件: 全文置換・⌘A を使う経路は、フォーカスが本物の文字入力欄（isTextField）のときだけ。
/// Figma のキャンバス等で ⌘A→貼り付けに進むと全レイヤーを置き換えかねない（実際に事故寸前だった）。
/// 言語を一般化しても、この制約は言語判定より前に（＝判定結果にかかわらず）効くようにしてある。
final class AutoWriter: @unchecked Sendable {
    static let shared = AutoWriter()
    private static let syntheticMarker: Int64 = 0x5453_5559 // 自分が合成したキーの目印

    private var tap: CFMachPort?
    private var timer: DispatchWorkItem?
    private let generation = Generation()
    private var busy = false

    // 要素ごとに「最後に英語を差し込んだ位置」を覚える
    private struct InsertMemo { var end: Int; var text: String }
    private var memos: [CFHashCode: InsertMemo] = [:]

    // 自分の字幕（メインスレッドでのみ触る）
    fileprivate var ownSubtitleVisible = false
    fileprivate var subtitleToken = 0

    var isTapActive: Bool { tap != nil }

    // MARK: EventTap

    @discardableResult
    func installTap(prompt: Bool) -> Bool {
        if tap != nil { return true }
        if !prompt && !CGPreflightListenEventAccess() { return false }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<AutoWriter>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
            } else if type == .keyDown {
                // 翻訳キーだけ nil を返して横取りする。他は素通し
                if me.keyDown(event) { return nil }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: cb,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            if prompt { CGRequestListenEventAccess() }
            return false
        }
        tap = t
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        Log.write("event tap installed")
        return true
    }

    // MARK: キー入力（メインスレッドで呼ばれる）

    /// true を返すとそのキーを横取りする（アプリには届かない）。処理は速く返し、本体は非同期へ。
    private func keyDown(_ e: CGEvent) -> Bool {
        if e.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return false }
        let cfg = ConfigStore.shared.config
        let key = Int(e.getIntegerValueField(.keyboardEventKeycode))
        let flags = e.flags
        if cfg.paused { return false } // 一時停止中は全部素通し
        if cfg.writeEnabled, cfg.writeMode != "off",
           TranslateKey.matches(keyCode: key, flags: flags, key: cfg.translateKey) {
            let front = NSWorkspace.shared.frontmostApplication
            let bid = front?.bundleIdentifier ?? ""
            if cfg.excludedBundleIds.contains(bid) || bid == Bundle.main.bundleIdentifier {
                Log.write("translateKey: pass-through (excluded/self app)")
                return false
            }
            if e.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true } // 長押しの連打は捨てる
            guard Self.beginTranslating() else { Log.write("translateKey: ignored (busy)"); return true }
            generation.bump()
            hideOwnSubtitle()
            timer?.cancel(); timer = nil
            let gen = generation.value
            Log.write("translateKey: intercepted key=\(cfg.translateKey) mode=\(cfg.writeMode)")
            Task { [weak self] in await self?.handleTranslateKey(gen: gen, keyCode: key, flags: flags, bid: bid, pid: front?.processIdentifier) }
            return true
        }
        generation.bump() // 以後の訳・置換中の結果を破棄
        hideOwnSubtitle()
        guard cfg.autoOnPause, cfg.writeEnabled, cfg.writeMode != "off" else { return false }
        let isReturn = key == kVK_Return || key == kVK_ANSI_KeypadEnter
        if !isReturn {
            // 続けて入力が来た＝まだ確定していない。次の確定でやり直す
            timer?.cancel(); timer = nil
            return false
        }
        // 自分の言語が日本語のときだけ、日本語入力に切り替わっているか確認する（他の言語は入力ソースで判別しない）
        if baseLanguageCode(cfg.nativeLanguage) == "ja", !Self.inputSourceIsJapanese() {
            Log.write("return: not japanese input (\(Self.currentInputSourceID()))"); return false
        }
        Log.write("return: armed (autoOnPause)")
        timer?.cancel()
        let gen = generation.value
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { await self.fire(gen) }
        }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(cfg.commitDelayMs), execute: item)
        return false
    }

    static func currentInputSourceID() -> String {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return "?" }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }

    static func inputSourceIsJapanese() -> Bool {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return false }
        let id = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
        return id.contains("Japanese") || id.contains("Kotoeri")
    }

    // MARK: 本処理

    private func fire(_ gen: Int) async {
        guard gen == generation.value, !busy else { Log.write("fire: superseded"); return }
        busy = true
        defer { busy = false }
        let cfg = ConfigStore.shared.config
        guard cfg.writeEnabled, !cfg.paused, AXIsProcessTrusted() else { Log.write("fire: disabled or not trusted"); return }
        let pair = LangPair(cfg)
        let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if cfg.excludedBundleIds.contains(bid) || bid == Bundle.main.bundleIdentifier { return }
        // クリップボード経路は、文字入力欄にいるときか許可したアプリだけ（Finder等で⌘Cを誤爆しない）
        let clipboardAllowed = cfg.clipboardBundleIds.contains(bid)
        var focused = AX.focusedElement()
        if focused == nil, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            AX.enableManualAccessibility(pid: pid)
            try? await Task.sleep(nanoseconds: 250_000_000)
            focused = AX.focusedElement()
        }
        guard let el = focused else {
            Log.write("fire: no focused element (\(bid))")
            if clipboardAllowed { await clipboardFallback(gen: gen, t0: Date(), pair: pair) }
            return
        }
        if AX.isSecure(el) { return }
        let isTextField = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(AX.string(el, kAXRoleAttribute as String) ?? "")
            || AX.attr(el, kAXSelectedTextRangeAttribute as String) != nil
        // クリップボード経由（⇧⌘←・⌘C・⌘V）に進んでよいのは本物の文字入力欄のときだけ
        let mayUseClipboard = isTextField

        let t0 = Date()
        // AX で読めるか
        if let value = AX.string(el, kAXValueAttribute as String),
           let sel = AX.range(el, kAXSelectedTextRangeAttribute as String), sel.length == 0 {
            let key = CFHash(el)
            var last: Int? = nil
            if let m = memos[key] {
                if let s = utf16Substring(value, (m.end - m.text.utf16.count)..<m.end), s == m.text { last = m.end }
                else { memos[key] = nil }
            }
            guard let range = translationRange(text: value, caret: sel.location, lastInsertEnd: last, contains: pair.isNative),
                  let original = utf16Substring(value, range) else { Log.write("fire: no japanese in range (\(bid))"); return }
            do {
                let translated = try await TranslationService.shared.translate(original, from: pair.native, to: pair.target)
                let english = WriteMode.compose(translated, original: original, mode: ConfigStore.shared.config.writeMode)
                guard gen == generation.value else { return }
                try await replaceViaAX(el: el, range: range, original: original, english: english, caret: sel.location, key: key, t0: t0, pair: pair)
            } catch AXFallback.needed {
                if mayUseClipboard { await clipboardFallback(gen: gen, t0: t0, pair: pair) }
            } catch {
                Log.write("write error: \(error.localizedDescription)")
            }
        } else if clipboardAllowed {
            await clipboardFallback(gen: gen, t0: t0, pair: pair)
        } else {
            Log.write("fire: AX text unreadable, role=\(AX.string(el, kAXRoleAttribute as String) ?? "?") app=\(bid)")
        }
    }

    private enum AXFallback: Error { case needed }

    private func replaceViaAX(el: AXUIElement, range: Range<Int>, original: String, english: String,
                              caret: Int, key: CFHashCode, t0: Date, pair: LangPair) async throws {
        // 訳している間に内容が変わっていないか再確認
        guard let now = AX.string(el, kAXValueAttribute as String),
              utf16Substring(now, range) == original,
              let sel = AX.range(el, kAXSelectedTextRangeAttribute as String), sel.location == caret, sel.length == 0
        else { Log.write("write skipped: text changed"); return }
        guard let rv = AX.makeRange(range),
              AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, rv) == .success else { throw AXFallback.needed }
        if AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, english as CFTypeRef) != .success {
            if let back = AX.makeRange(caret..<caret) {
                AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, back)
            }
            throw AXFallback.needed
        }
        try? await Task.sleep(nanoseconds: 80_000_000)
        let after = AX.string(el, kAXValueAttribute as String)
        let end = range.lowerBound + english.utf16.count
        let ok = after.flatMap { utf16Substring($0, range.lowerBound..<end) } == english
        if ok { memos[key] = InsertMemo(end: end, text: english) }
        else if let a = after, utf16Substring(a, range) == original {
            // AX は成功を返したが中身が変わらない（Slack 等の Chromium 製入力欄）→ 文字数ぶん選んで貼る
            if let back = AX.makeRange(caret..<caret) {
                AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, back)
            }
            await pasteReplacing(count: original.count, with: english)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            Log.translation(direction: pair.forward, chars: original.count, ms: ms, path: "paste-count")
            return
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        Log.translation(direction: pair.forward, chars: original.count, ms: ms, path: "AX", note: ok ? "verified" : "unverified")
    }

    // MARK: クリップボード経路

    private func clipboardFallback(gen: Int, t0: Date, pair: LangPair) async {
        let pb = NSPasteboard.general
        let saved = Self.snapshot(pb)
        defer { Self.restore(pb, saved) }

        let before = pb.changeCount
        key(kVK_LeftArrow, flags: [.maskShift, .maskCommand]) // 行頭まで選択
        try? await Task.sleep(nanoseconds: 60_000_000)
        key(kVK_ANSI_C, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard pb.changeCount != before, let text = pb.string(forType: .string) else {
            key(kVK_RightArrow, flags: []) // 選択を畳む
            return
        }
        key(kVK_RightArrow, flags: []) // 翻訳待ちの間にユーザー入力で上書きされないよう選択を畳む
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pair.isNative(core), !core.contains("\n") else { return }
        do {
            let translated = try await TranslationService.shared.translate(core, from: pair.native, to: pair.target)
            let english = WriteMode.compose(translated, original: core, mode: ConfigStore.shared.config.writeMode)
            guard gen == generation.value else { return }
            pb.clearContents()
            pb.setString(english, forType: .string)
            pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            key(kVK_LeftArrow, flags: [.maskShift, .maskCommand])
            try? await Task.sleep(nanoseconds: 60_000_000)
            key(kVK_ANSI_V, flags: .maskCommand)
            try? await Task.sleep(nanoseconds: 350_000_000) // 貼り付け完了を待ってから復元
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            Log.translation(direction: pair.forward, chars: core.count, ms: ms, path: "clipboard")
        } catch {
            Log.write("clipboard write error: \(error.localizedDescription)")
        }
    }

    /// キャレット直前の count 文字を ⇧← で選び、クリップボード経由で置き換える。
    private func pasteReplacing(count: Int, with text: String) async {
        let pb = NSPasteboard.general
        let saved = Self.snapshot(pb)
        defer { Self.restore(pb, saved) }
        pb.clearContents()
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        for _ in 0..<count { key(kVK_LeftArrow, flags: .maskShift) }
        try? await Task.sleep(nanoseconds: 60_000_000)
        key(kVK_ANSI_V, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 350_000_000)
    }

    private func key(_ code: Int, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
            e.post(tap: .cgSessionEventTap)
        }
    }

    private static func snapshot(_ pb: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
    }

    private static func restore(_ pb: NSPasteboard, _ saved: [[(NSPasteboard.PasteboardType, Data)]]) {
        pb.clearContents()
        let items: [NSPasteboardItem] = saved.map { entries in
            let it = NSPasteboardItem()
            for (t, d) in entries { it.setData(d, forType: t) }
            return it
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }
}

// MARK: - v2 翻訳キー

private let translatingLock = NSLock()
nonisolated(unsafe) private var translatingSince: Date?

extension AutoWriter {
    /// 翻訳中フラグ。取り残しても 20 秒で自動解除（キーを飲み込み続けないため）。
    static func beginTranslating() -> Bool {
        translatingLock.lock(); defer { translatingLock.unlock() }
        if let t = translatingSince, Date().timeIntervalSince(t) < 20 { return false }
        translatingSince = Date()
        DispatchQueue.main.async { MenuBarController.current?.setBusy(true) }
        return true
    }
    static func endTranslating() {
        translatingLock.lock(); translatingSince = nil; translatingLock.unlock()
        DispatchQueue.main.async { MenuBarController.current?.setBusy(false) }
    }

    fileprivate enum Probe { case text(String, viaAX: Bool), none, unknown }

    /// 翻訳キーの本体。どの分岐でも最後に endTranslating。
    fileprivate func handleTranslateKey(gen: Int, keyCode: Int, flags: CGEventFlags, bid: String, pid: pid_t?) async {
        defer { Self.endTranslating() }
        let cfg = ConfigStore.shared.config
        let pair = LangPair(cfg)
        let t0 = Date()
        // 翻訳できなかったときにキーをアプリへ渡すと、Return 系のキーでは未翻訳のまま送信されてしまう（12/4 Figma のコメントで発生）。
        // キーを渡すのは「もう相手の言語になっている（＝もう一度押して送る）」と「パスワード欄」のときだけ。
        // それ以外はキーを飲み込み、反応したことが分かるよう短い字幕を出す。
        let elForNotice = AX.focusedElement()
        func passThrough(_ why: String) {
            Log.write("translateKey: branch=passthrough reason=\(why)")
            if Self.keyPassesThrough(why) { key(keyCode, flags: flags); return }
            Task { await self.showNotice("翻訳する文が見つかりませんでした", el: elForNotice) }
        }
        guard AXIsProcessTrusted() else { passThrough("not-trusted"); return }

        var focused = AX.focusedElement()
        if focused == nil, let pid {
            AX.enableManualAccessibility(pid: pid)
            try? await Task.sleep(nanoseconds: 250_000_000)
            focused = AX.focusedElement()
        }
        if let el = focused, AX.isSecure(el) { passThrough("secure-field"); return }
        let clipboardAllowed = cfg.clipboardBundleIds.contains(bid)
        var role = ""
        var isTextField = false
        if let el = focused {
            role = AX.string(el, kAXRoleAttribute as String) ?? ""
            isTextField = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
                || AX.attr(el, kAXSelectedTextRangeAttribute as String) != nil
        }
        // 全文置換・⌘A に進んでよいのは文字入力欄だけ（言語判定の結果では広げない）。
        // Figmaのキャンバス等で ⌘A→貼り付け に進むと全レイヤーを置き換えかねない
        // キャンバスで文字を編集するアプリ（Figma 等）は AX の入力欄の見え方が当てにならない
        // （隠れた要素が入力欄に見え、中身もキャンバスの文字と一致しない）ので、AX は使わずクリップボードで判断する
        // ブラウザ版の Figma も同じ扱い（タブの題が「〇〇 – Figma」）。12/4 本人がブラウザ版のコメント欄で使った
        let windowTitle = pid.flatMap { AX.focusedWindowTitle(pid: $0) } ?? ""
        let canvasApp = cfg.canvasEditBundleIds.contains(bid)
            || cfg.canvasEditTitleSuffixes.contains(where: { !$0.isEmpty && windowTitle.contains($0) }) // Chrome は題の後ろにプロフィール名等が付くことがある
        // 入力の仕組みが同じ系統ごとの守り（AppSafety.swift）。ターミナルは読むだけ・コードエディタは選んだ所だけ・
        // Adobe 等のキャンバスは ⌘A を送らない（12/4 本人「だいたいのツールに対応できる手法で」）
        let kind = appKind(bundleId: bid)
        let inInput = isTextField && !canvasApp && kind != .terminal
        // Figma は文字の編集中だけフォーカスが AXTextArea になる（キャンバスでは AXGroup）。
        // 編集中の文字をコピーしてもレイヤーと同じ (figmeta) が付くので、コピーの中身では見分けられない（12/4 実測）
        let canvasEditing = canvasApp && role == "AXTextArea"
        // フォーカスが AX で見えない（Chrome の Web ページ、AX 未対応のアプリ等）。どのアプリでも文字を入力できる所なら使えるよう、
        // このときはコピーの中身で判断する：文字だけなら置き換え、ファイル・画像・Figma のレイヤーなら何もしない（12/4 本人要望）
        let axBlind = role.isEmpty && kind != .terminal
        let singleLine = ["AXTextField", "AXSearchField", "AXComboBox"].contains(role)
        Log.write("translateKey: focus role=\(role.isEmpty ? "none" : role) textField=\(isTextField) clipboardApp=\(clipboardAllowed) canvasApp=\(canvasApp) kind=\(kind) app=\(bid) titleRead=\(!windowTitle.isEmpty)")

        // 1) 選択の有無
        var probe: Probe = canvasApp ? .unknown : Self.axSelection(focused)
        // キャンバスで文字を編集するアプリ（Figma 等）で、⌘C で取れたのが文字そのもの（レイヤーではない）なら、
        // 入力欄と同じく貼り付けで置き換えてよい
        var canvasTextSelection = false
        if case .unknown = probe {
            let info = await clipboardCopyInfo(selectAll: false)
            probe = info.map { .text($0.text, viaAX: false) } ?? .none
            canvasTextSelection = info != nil && (
                (canvasApp && (canvasEditing || info?.objectCopy == false)) // 編集中の文字か、コメント欄などレイヤーでない文字
                || (axBlind && info?.objectCopy == false && info?.grid == false)) // AX で見えないアプリで、選んだのが文字だけ（表のセル範囲は除く）
            Log.write("translateKey: selection probe via clipboard -> \(info == nil ? "none" : "text") canvasText=\(canvasTextSelection)")
        }
        guard gen == generation.value else { Log.write("translateKey: superseded"); return }

        if case let .text(sel, viaAX) = probe {
            let selRange = focused.flatMap { AX.range($0, kAXSelectedTextRangeAttribute as String) }
            // 自分の言語 → 相手の言語（入力欄なら置換・それ以外は字幕）／それ以外の言語 → 自分の言語で字幕／判定不能 → 素通し
            switch translationPlan(for: pair.classify(sel.trimmingCharacters(in: .whitespacesAndNewlines)), target: pair.target) {
            case .toTarget:
                do {
                    let translated = try await translateParagraphs(sel, shouldTranslate: pair.isNative) {
                        try await TranslationService.shared.translate($0, from: pair.native, to: pair.target)
                    }
                    guard gen == generation.value else { Log.write("translateKey: superseded"); return }
                    if inInput || canvasTextSelection {
                        let composed = composeReplacement(english: translated, original: sel, mode: cfg.writeMode, singleLine: singleLine)
                        let route = await replaceSelection(el: viaAX ? focused : nil, composed: composed)
                        // AX で見えないアプリでは、選んだ所が書き換えられない（Web ページの本文など）こともある。
                        // 貼り付け後もまだ同じ文字が選ばれていれば、置き換わっていない → 字幕で見せる
                        if axBlind && !canvasEditing, let again = await clipboardCopy(selectAll: false), again == sel {
                            Log.write("translateKey: branch=selection-native-subtitle (blind paste had no effect)")
                            await showSubtitle(translated, el: focused, range: selRange)
                            Log.translation(direction: pair.forward, chars: sel.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-selection-subtitle")
                            return
                        }
                        Log.write("translateKey: branch=selection-native-replace route=\(route)")
                        Log.translation(direction: pair.forward, chars: sel.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-selection-\(route)")
                    } else {
                        Log.write("translateKey: branch=selection-native-subtitle")
                        await showSubtitle(translated, el: focused, range: selRange)
                        Log.translation(direction: pair.forward, chars: sel.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-selection-subtitle")
                    }
                } catch {
                    Log.write("translateKey: translate error \(error.localizedDescription)")
                    await showFailure(el: focused)
                }
            case .toNative(let from):
                do {
                    let native = try await TranslationService.shared.translate(sel.trimmingCharacters(in: .whitespacesAndNewlines), from: from, to: pair.native)
                    guard gen == generation.value else { Log.write("translateKey: superseded"); return }
                    Log.write("translateKey: branch=selection-other-subtitle")
                    await showSubtitle(native, el: focused, range: selRange)
                    Log.translation(direction: pair.backward(from: from), chars: sel.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-selection-subtitle")
                } catch {
                    Log.write("translateKey: translate error \(error.localizedDescription)")
                    await showFailure(el: focused)
                }
            case .none:
                passThrough("selection-not-translatable")
            }
            return
        }

        // 2) 選択なし → 入力欄の全文。
        // ⚠️ 全文置換・⌘A は「本物の文字入力欄（isTextField）」のときだけ。言語判定の前にここで弾く
        // （Figma のキャンバス等で ⌘A→貼り付けに進むと全レイヤーを置き換えかねない）。
        if canvasEditing {
            await canvasReplaceAll(gen: gen, pair: pair, cfg: cfg, focused: focused, keyCode: keyCode, flags: flags, t0: t0)
            return
        }
        // AX で中が見えない（ブラウザ版 Figma の Chrome など）ときは、⌘A→⌘C で中身を見て決める。
        // レイヤーがコピーされた（＝キャンバス）なら Esc で全選択を解いて何もしない。コメント欄など文字だけなら置き換える
        if kind == .terminal {
            Log.write("translateKey: branch=passthrough reason=terminal-no-selection")
            await showNotice("ターミナルでは、選んだ文を字幕で訳します", el: focused); return
        }
        if kind == .codeEditor {
            Log.write("translateKey: branch=passthrough reason=code-editor-no-selection")
            await showNotice("コードエディタでは、選んだ所だけ置き換えます", el: focused); return
        }
        if axBlind && kind != .creativeCanvas && !cfg.blindSkipBundleIds.contains(bid) {
            await canvasReplaceAll(gen: gen, pair: pair, cfg: cfg, focused: focused, keyCode: keyCode, flags: flags, t0: t0,
                                   rejectObjects: true, escapeOnReject: canvasApp)
            return
        }
        guard inInput else { passThrough("no-selection-not-input"); return }
        if let el = focused, let value = AX.string(el, kAXValueAttribute as String) {
            // 自分の言語の段落がひとつも無ければ何もしない（すでに相手の言語ならキーは素通し）
            guard containsNativeParagraph(value, isNative: pair.isNative) else { passThrough("input-has-no-native-language"); return }
            // 長い文書をまるごと置き換えない（メモ・文書アプリの本文全体など）
            guard value.count <= cfg.blindMaxChars else {
                Log.write("translateKey: branch=passthrough reason=all-too-long chars=\(value.count)")
                await showNotice("長い文はまとめて置き換えません。置き換える所を選んでください", el: focused); return
            }
            do {
                let english = try await translateParagraphs(value, shouldTranslate: pair.isNative) {
                    try await TranslationService.shared.translate($0, from: pair.native, to: pair.target)
                }
                guard gen == generation.value else { Log.write("translateKey: superseded"); return }
                let composed = composeReplacement(english: english, original: value, mode: cfg.writeMode, singleLine: singleLine)
                let route = await replaceAll(el: el, value: value, composed: composed)
                Log.write("translateKey: branch=all-replace route=\(route)")
                Log.translation(direction: pair.forward, chars: value.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-all-\(route)")
                if cfg.sendAfterBundleIds.contains(bid), route != "failed" {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard gen == generation.value else { return }
                    key(kVK_Return, flags: [])
                    Log.write("translateKey: sent Return after replace")
                }
            } catch {
                Log.write("translateKey: translate error \(error.localizedDescription)")
                await showFailure(el: focused)
            }
            return
        }
        // AX で全文が読めない → ⌘A→⌘C で読む（inInput 確認済みの入力欄のときだけここに来る）
        guard let all = await clipboardCopy(selectAll: true) else { passThrough("clipboard-all-empty"); return }
        guard all.count <= cfg.blindMaxChars else {
            key(kVK_RightArrow, flags: [])
            Log.write("translateKey: branch=passthrough reason=all-too-long chars=\(all.count)")
            await showNotice("長い文はまとめて置き換えません。置き換える所を選んでください", el: focused); return
        }
        guard containsNativeParagraph(all, isNative: pair.isNative) else {
            key(kVK_RightArrow, flags: []) // ⌘A の選択を畳む
            passThrough("clipboard-all-no-native-language"); return
        }
        do {
            let english = try await translateParagraphs(all, shouldTranslate: pair.isNative) {
                try await TranslationService.shared.translate($0, from: pair.native, to: pair.target)
            }
            guard gen == generation.value else { Log.write("translateKey: superseded"); return }
            let composed = composeReplacement(english: english, original: all, mode: cfg.writeMode, singleLine: singleLine)
            await pasteString(composed) // ⌘A の選択がまだ生きている前提
            Log.write("translateKey: branch=all-replace route=clipboard-all")
            Log.translation(direction: pair.forward, chars: all.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-all-clipboard")
            if cfg.sendAfterBundleIds.contains(bid) {
                try? await Task.sleep(nanoseconds: 150_000_000)
                key(kVK_Return, flags: [])
            }
        } catch {
            Log.write("translateKey: translate error \(error.localizedDescription)")
            await showFailure(el: focused)
        }
    }

    /// キャンバスで文字を編集するアプリで、文字の編集中・選択なし → ⌘A→⌘C。
    /// 編集中の ⌘A はその文字だけを選ぶので、貼り付けで置き換える。編集中でなければここには来ない（⌘A で全レイヤーを選ばないため）。
    fileprivate func canvasReplaceAll(gen: Int, pair: LangPair, cfg: Config, focused: AXUIElement?, keyCode: Int, flags: CGEventFlags, t0: Date,
                                      rejectObjects: Bool = false, escapeOnReject: Bool = true) async {
        guard let info = await clipboardCopyInfo(selectAll: true) else {
            if !rejectObjects { key(kVK_RightArrow, flags: []) } else if escapeOnReject { key(kVK_Escape, flags: []) }
            Log.write("translateKey: branch=passthrough reason=canvas-all-empty")
            await showNotice("翻訳する文が見つかりませんでした", el: focused); return
        }
        if rejectObjects && info.objectCopy {
            if escapeOnReject { key(kVK_Escape, flags: []) } // Figma：⌘A で全レイヤーが選ばれたのを解く
            Log.write("translateKey: branch=passthrough reason=canvas-not-editing-text")
            await showNotice("翻訳する文が見つかりませんでした", el: focused); return
        }
        // 入力欄でなく Web ページ全体などを ⌘A で取ってしまったとき（長すぎる）は置き換えない
        if rejectObjects && info.text.count > cfg.blindMaxChars {
            Log.write("translateKey: branch=passthrough reason=blind-all-too-long chars=\(info.text.count)")
            await showNotice("入力欄が見つかりませんでした", el: focused); return
        }
        // 表計算のセル範囲（Google スプレッドシート等）をまとめて貼ると列がずれる・全セルを上書きする
        if info.grid {
            key(kVK_RightArrow, flags: [])
            Log.write("translateKey: branch=passthrough reason=blind-all-grid")
            await showNotice("表は、セルの中の文を選んでから押してください", el: focused); return
        }
        let all = info.text
        guard containsNativeParagraph(all, isNative: pair.isNative) else {
            key(kVK_RightArrow, flags: []) // ⌘A の選択を畳む
            Log.write("translateKey: branch=passthrough reason=canvas-all-no-native-language")
            key(keyCode, flags: flags); return
        }
        do {
            let english = try await translateParagraphs(all, shouldTranslate: pair.isNative) {
                try await TranslationService.shared.translate($0, from: pair.native, to: pair.target)
            }
            guard gen == generation.value else { Log.write("translateKey: superseded"); return }
            let composed = composeReplacement(english: english, original: all, mode: cfg.writeMode, singleLine: false)
            await pasteString(composed) // ⌘A の選択（編集中の文字全体）がまだ生きている前提
            // AX で見えないアプリで、入力欄でない所（Web ページの本文など）だった → 貼り付けても変わらず全体が選ばれたまま
            if rejectObjects, let again = await clipboardCopy(selectAll: false), again == all {
                Log.write("translateKey: branch=passthrough reason=blind-paste-no-effect")
                await showNotice("入力欄が見つかりませんでした", el: focused); return
            }
            Log.write("translateKey: branch=all-replace route=canvas-clipboard")
            Log.translation(direction: pair.forward, chars: all.count, ms: Int(Date().timeIntervalSince(t0) * 1000), path: "key-all-canvas")
        } catch {
            Log.write("translateKey: translate error \(error.localizedDescription)")
            await showFailure(el: focused)
        }
    }

    // MARK: 選択の読み取り

    fileprivate static func axSelection(_ el: AXUIElement?) -> Probe {
        guard let el else { return .unknown }
        let s = AX.string(el, kAXSelectedTextAttribute as String)
        let r = AX.range(el, kAXSelectedTextRangeAttribute as String)
        if let s, !s.isEmpty { return .text(s, viaAX: true) }
        if let r, r.length > 0 { return .unknown } // 範囲はあるのに文字が取れない
        if s != nil || r != nil { return .none }
        return .unknown
    }

    /// ⌘C（selectAll なら ⌘A→⌘C）で文字を取る。クリップボードは必ず元に戻す。変化が無ければ nil。
    /// selectAll の場合、選択は残す（呼び出し側が貼り付けで使う／畳む）。
    fileprivate func clipboardCopy(selectAll: Bool) async -> String? {
        await clipboardCopyInfo(selectAll: selectAll)?.text
    }

    /// clipboardCopy と同じ。加えて「文字でなくオブジェクト（Figma のレイヤー等）をコピーした」かを返す。
    /// Figma はレイヤーのコピーでも中の文字をプレーンテキストで入れるので、HTML の (figmeta)/(figma) で見分ける。
    fileprivate func clipboardCopyInfo(selectAll: Bool) async -> (text: String, objectCopy: Bool, grid: Bool)? {
        let pb = NSPasteboard.general
        let saved = Self.snapshot(pb)
        defer { Self.restore(pb, saved) }
        let before = pb.changeCount
        if selectAll {
            key(kVK_ANSI_A, flags: .maskCommand)
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        key(kVK_ANSI_C, flags: .maskCommand)
        for _ in 0..<12 { // 最大約360ms
            try? await Task.sleep(nanoseconds: 30_000_000)
            if pb.changeCount != before { break }
        }
        guard pb.changeCount != before, let text = pb.string(forType: .string), !text.isEmpty else { return nil }
        let html = pb.string(forType: .html) ?? ""
        let types = Set((pb.types ?? []).map(\.rawValue))
        let objectTypes: Set<String> = ["public.file-url", "NSFilenamesPboardType", "public.png", "public.tiff", "public.jpeg",
                                        "com.adobe.pdf", "public.url"]
        // 文字でなく、ファイル・画像・Figma のレイヤー等をコピーした
        let objectCopy = html.contains("(figmeta)") || html.contains("(figma)") || !types.isDisjoint(with: objectTypes)
        let grid = isGridCopy(text: text, html: html)
        Log.write("translateKey: clipboard types=\((pb.types ?? []).map(\.rawValue).joined(separator: ",")) object=\(objectCopy) grid=\(grid)")
        return (text, objectCopy, grid)
    }

    // MARK: 置換

    /// 選択範囲を置換。AX（検証つき）→ だめなら貼り付け。戻り値は経路名。
    fileprivate func replaceSelection(el: AXUIElement?, composed: String) async -> String {
        if let el {
            let before = AX.string(el, kAXValueAttribute as String)
            if AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, composed as CFTypeRef) == .success {
                try? await Task.sleep(nanoseconds: 80_000_000)
                let after = AX.string(el, kAXValueAttribute as String)
                if before == nil || after == nil { return "ax-unverified" }
                if after != before { return "ax" }
                Log.write("translateKey: AX set returned success but text unchanged -> paste")
            } else {
                Log.write("translateKey: AX set failed -> paste")
            }
        }
        await pasteString(composed) // 選択はそのまま残っている
        return "paste"
    }

    /// 全文を置換。範囲=全文を選択→kAXSelectedText→検証。変わっていなければ ⌘A→貼り付け。
    fileprivate func replaceAll(el: AXUIElement, value: String, composed: String) async -> String {
        let len = value.utf16.count
        if let rv = AX.makeRange(0..<len),
           AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, rv) == .success,
           AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, composed as CFTypeRef) == .success {
            try? await Task.sleep(nanoseconds: 80_000_000)
            let after = AX.string(el, kAXValueAttribute as String)
            if after == composed { return "ax" }
            if let a = after, a != value { return "ax-changed" } // 末尾改行の正規化など。変わってはいる
            if after == nil { return "ax-unverified" }
            Log.write("translateKey: AX set returned success but text unchanged -> select-all paste")
        } else {
            Log.write("translateKey: AX range/text set failed -> select-all paste")
        }
        key(kVK_ANSI_A, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 60_000_000)
        await pasteString(composed)
        return "paste-all"
    }

    /// 今ある選択をクリップボード経由で置き換える（snapshot/restore）。
    fileprivate func pasteString(_ text: String) async {
        let pb = NSPasteboard.general
        let saved = Self.snapshot(pb)
        defer { Self.restore(pb, saved) }
        pb.clearContents()
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        key(kVK_ANSI_V, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 350_000_000)
    }

    // MARK: 字幕

    fileprivate func showSubtitle(_ text: String, el: AXUIElement?, range: CFRange?) async {
        let anchor = Self.caretPoint(el: el, range: range)
        let secs = max(4.0, min(20.0, 3.0 + Double(text.count) / 12.0))
        await MainActor.run {
            let mouse = NSEvent.mouseLocation
            SubtitlePanel.shared.show(text, near: anchor ?? mouse)
            HoverReader.shared.adoptExternalSubtitle(mouseAt: mouse)
            self.ownSubtitleVisible = true
            self.subtitleToken += 1
            let tok = self.subtitleToken
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { [weak self] in
                guard let self, self.subtitleToken == tok, self.ownSubtitleVisible else { return }
                self.hideOwnSubtitle()
            }
        }
        Log.write("translateKey: subtitle shown anchor=\(anchor == nil ? "mouse" : "caret")")
    }

    fileprivate func showFailure(el: AXUIElement?) async {
        let anchor = Self.caretPoint(el: el, range: el.flatMap { AX.range($0, kAXSelectedTextRangeAttribute as String) })
        await MainActor.run {
            SubtitlePanel.shared.show("翻訳できませんでした", near: anchor ?? NSEvent.mouseLocation)
            self.ownSubtitleVisible = true
            self.subtitleToken += 1
            let tok = self.subtitleToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.subtitleToken == tok else { return }
                self.hideOwnSubtitle()
            }
        }
    }

    /// 翻訳キーをアプリへ渡してよい場合（それ以外は飲み込む）。
    static func keyPassesThrough(_ why: String) -> Bool {
        ["input-has-no-native-language", "clipboard-all-no-native-language", "canvas-all-no-native-language", "secure-field"].contains(why)
    }

    /// 翻訳しなかったことを短い字幕で知らせる。
    fileprivate func showNotice(_ text: String, el: AXUIElement?) async {
        let anchor = Self.caretPoint(el: el, range: el.flatMap { AX.range($0, kAXSelectedTextRangeAttribute as String) })
        await MainActor.run {
            SubtitlePanel.shared.show(text, near: anchor ?? NSEvent.mouseLocation)
            self.ownSubtitleVisible = true
            self.subtitleToken += 1
            let tok = self.subtitleToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.subtitleToken == tok else { return }
                self.hideOwnSubtitle()
            }
        }
    }

    /// 自分が出した字幕を消す（メインスレッド）。
    func hideOwnSubtitle() {
        guard ownSubtitleVisible else { return }
        ownSubtitleVisible = false
        subtitleToken += 1
        HoverReader.shared.dismissExternalSubtitle()
    }

    /// キャレット（または選択の先頭）の下の座標（Cocoa）。取れなければ nil。
    fileprivate static func caretPoint(el: AXUIElement?, range: CFRange?) -> NSPoint? {
        guard let el, let r = range else { return nil }
        var tries = [CFRange(location: r.location, length: r.length)]
        if r.length == 0, r.location > 0 { tries.append(CFRange(location: r.location - 1, length: 1)) }
        if r.length > 0 { tries.append(CFRange(location: r.location, length: 1)) }
        let H = primaryScreenHeight()
        for var t in tries {
            guard let v = AXValueCreate(.cfRange, &t) else { continue }
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, v, &out) == .success,
                  let o = out, CFGetTypeID(o) == AXValueGetTypeID() else { continue }
            var rect = CGRect.zero
            guard AXValueGetValue(o as! AXValue, .cgRect, &rect), rect.height > 0, rect.height < 400,
                  !(rect.origin == .zero) else { continue }
            let p = NSPoint(x: rect.minX, y: H - rect.maxY)
            if NSScreen.screens.contains(where: { $0.frame.contains(p) || $0.frame.contains(NSPoint(x: p.x, y: p.y + 1)) }) { return p }
        }
        return nil
    }
}
