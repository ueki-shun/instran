import XCTest
@testable import InstranCore

final class LanguageCodeTests: XCTestCase {
    func testBaseAndPickerCodes() {
        XCTAssertEqual(baseLanguageCode("ja-JP"), "ja")
        XCTAssertEqual(baseLanguageCode("zh_Hans_CN"), "zh")
        XCTAssertEqual(baseLanguageCode("EN"), "en")
        XCTAssertEqual(pickerLanguageCode("en-GB"), "en")
        XCTAssertEqual(pickerLanguageCode("pt-PT"), "pt")
        XCTAssertEqual(pickerLanguageCode("zh-TW"), "zh-Hant")
        XCTAssertEqual(pickerLanguageCode("zh-HK"), "zh-Hant")
        XCTAssertEqual(pickerLanguageCode("zh-Hant-TW"), "zh-Hant")
        XCTAssertEqual(pickerLanguageCode("zh"), "zh-Hans")
        XCTAssertEqual(pickerLanguageCode("zh-Hans-CN"), "zh-Hans")
        XCTAssertEqual(languageDisplayCode("zh-Hans"), "ZH")
    }

    func testDefaultLanguages() {
        XCTAssertEqual(defaultLanguages(preferred: ["ja-JP", "en-JP"]).native, "ja")
        XCTAssertEqual(defaultLanguages(preferred: ["ja-JP"]).target, "en")
        let en = defaultLanguages(preferred: ["en-US"])
        XCTAssertEqual(en.native, "en")
        XCTAssertNotEqual(en.target, "en")
        XCTAssertEqual(defaultLanguages(preferred: []).native, "en")
        XCTAssertEqual(defaultLanguages(preferred: ["zh-Hans-CN"]).native, "zh-Hans")
    }

    func testLanguageMatches() {
        XCTAssertTrue(languageMatches("ja", "ja-JP"))
        XCTAssertTrue(languageMatches("en-GB", "en"))
        XCTAssertFalse(languageMatches("ja", "ko"))
        XCTAssertTrue(languageMatches("zh-Hans", "zh"))          // 片方に字体指定なし
        XCTAssertFalse(languageMatches("zh-Hans", "zh-Hant"))
        XCTAssertFalse(languageMatches("", ""))
    }

    func testScriptCandidates() {
        XCTAssertEqual(scriptCandidates("こんにちは"), ["ja"])
        XCTAssertEqual(scriptCandidates("会議"), ["ja", "zh"])
        XCTAssertEqual(scriptCandidates("회의"), ["ko"])
        XCTAssertTrue(scriptCandidates("привет").contains("ru"))
        XCTAssertEqual(scriptCandidates("สวัสดี"), ["th"])
        XCTAssertTrue(scriptCandidates("hello").isEmpty)
        XCTAssertEqual(scriptCandidates("漢字とかな"), ["ja"]) // かながあれば ja のみ
    }
}

final class ClassifyLanguageTests: XCTestCase {
    private func c(_ t: String, _ d: String?, native: String = "ja", target: String = "en") -> TextLanguage {
        classifyLanguage(t, detected: d, native: native, target: target)
    }

    func testNativeTargetOther() {
        XCTAssertEqual(c("明日の会議は15時からです", "ja"), .native)
        XCTAssertEqual(c("See you tomorrow at three", "en"), .target)
        XCTAssertEqual(c("Bonjour tout le monde", "fr"), .other("fr"))
        XCTAssertEqual(c("안녕하세요 여러분", "ko"), .other("ko"))
    }

    func testRegionVariantsMatch() {
        XCTAssertEqual(c("Hello there my friend", "en", target: "en-GB"), .target)
        XCTAssertEqual(c("你好，世界和平", "zh-Hans", native: "zh-Hans", target: "en"), .native)
        XCTAssertEqual(c("你好，世界和平", "zh-Hant", native: "zh-Hans", target: "en"), .other("zh-Hant"))
    }

    func testNoLettersIsUnknown() {
        XCTAssertEqual(c("", nil), .unknown)
        XCTAssertEqual(c("   123 !!", "en"), .unknown)
        XCTAssertEqual(c("😀😀", nil), .unknown)
    }

    func testShortTextUsesScriptOnly() {
        // 3文字未満は recognizer の結果を使わず文字種で判定
        XCTAssertEqual(c("はい", "en"), .native)
        XCTAssertEqual(c("OK", "ja"), .unknown)          // ラテン文字は特定不可
        XCTAssertEqual(c("да", "en"), .other("bg"))      // キリル→候補の先頭(辞書順)
        XCTAssertEqual(c("예", nil), .other("ko"))
        XCTAssertEqual(c("会", nil), .native)            // 漢字のみ・自分が ja
    }

    func testNilDetectionFallsBackToScript() {
        XCTAssertEqual(c("こんにちは世界", nil), .native)
        XCTAssertEqual(c("Hello world", nil), .unknown)
    }

    func testHanOnlyAmbiguity() {
        // 漢字だけ: recognizer が zh と言っても、自分が ja なら自分の言語に寄せる
        XCTAssertEqual(c("会議資料", "zh-Hans"), .native)
        XCTAssertEqual(c("会議資料", "ja"), .native)
        // 自分が ja でも zh でもないなら通常判定
        XCTAssertEqual(c("会議資料", "zh-Hans", native: "es", target: "en"), .other("zh-Hans"))
        // 相手の言語が中国語
        XCTAssertEqual(c("会议资料", "zh-Hans", native: "en", target: "zh-Hans"), .target)
    }

    func testMixedKeepsDetected() {
        XCTAssertEqual(c("明日のmeetingについて", "ja"), .native)
        XCTAssertEqual(c("Please send the 資料 today", "en"), .target)
    }

    func testNativeLatinLanguage() {
        XCTAssertEqual(c("¿Podemos mover la reunión a las tres?", "es", native: "es", target: "en"), .native)
        XCTAssertEqual(c("Can we move the meeting?", "en", native: "es", target: "en"), .target)
        XCTAssertEqual(c("Können wir das verschieben", "de", native: "es", target: "en"), .other("de"))
    }
}

final class PlanTests: XCTestCase {
    func testPlans() {
        XCTAssertEqual(translationPlan(for: .native, target: "en"), .toTarget)
        XCTAssertEqual(translationPlan(for: .target, target: "en"), .toNative(from: "en"))
        XCTAssertEqual(translationPlan(for: .other("fr"), target: "en"), .toNative(from: "fr"))
        XCTAssertEqual(translationPlan(for: .unknown, target: "en"), .none)
    }

    func testContainsNativeParagraph() {
        let isJa: (String) -> Bool = { containsJapanese($0) }
        XCTAssertTrue(containsNativeParagraph("Hello there\n\nこんにちは", isNative: isJa))
        XCTAssertFalse(containsNativeParagraph("Hello there\n\nSecond line", isNative: isJa))
        XCTAssertFalse(containsNativeParagraph("", isNative: isJa))
    }

    func testHoverCandidate() {
        XCTAssertTrue(isHoverCandidate("This is a sentence."))
        XCTAssertFalse(isHoverCandidate("Settings"))            // 1語
        XCTAssertFalse(isHoverCandidate("12 34"))
        XCTAssertTrue(isHoverCandidate("안녕하세요"))            // 非ラテンは語数を問わない
        XCTAssertFalse(isHoverCandidate("OK"))
    }

    func testWriteBadge() {
        XCTAssertEqual(writeBadge(mode: "en", native: "ja", target: "en"), "EN")
        XCTAssertEqual(writeBadge(mode: "en+ja", native: "ja", target: "en"), "EN+")
        XCTAssertEqual(writeBadge(mode: "off", native: "ja", target: "en"), "JA")
        XCTAssertEqual(writeBadge(mode: "en", native: "en", target: "zh-Hans"), "ZH")
        XCTAssertEqual(writeModeName("en+ja"), "訳＋原文")
    }
}

final class RealRecognizerTests: XCTestCase {
    // NLLanguageRecognizer を実際に通す（言語データは OS 内蔵）
    func testRecognizerEndToEnd() {
        XCTAssertEqual(classifyText("明日の打ち合わせ、15時からに変更できますか", native: "ja", target: "en"), .native)
        XCTAssertEqual(classifyText("Can we change tomorrow's meeting to 3pm?", native: "ja", target: "en"), .target)
        if case .other(let c) = classifyText("Wie spät ist es heute Abend im Büro?", native: "ja", target: "en") {
            XCTAssertEqual(baseLanguageCode(c), "de")
        } else { XCTFail("expected other") }
        XCTAssertEqual(classifyText("はい", native: "ja", target: "en"), .native)
    }
}

final class EngineSupportTests: XCTestCase {
    func testDeepLCodes() {
        XCTAssertEqual(deeplCode("en", target: true), "EN-US")
        XCTAssertEqual(deeplCode("en", target: false), "EN")
        XCTAssertEqual(deeplCode("pt", target: true), "PT-BR")
        XCTAssertEqual(deeplCode("ja", target: true), "JA")
        XCTAssertEqual(deeplCode("zh-Hant", target: true), "ZH-HANT")
        XCTAssertEqual(deeplCode("zh-Hans", target: true), "ZH-HANS")
        XCTAssertEqual(deeplCode("zh-Hans", target: false), "ZH")
    }

    func testDeepLFormality() {
        XCTAssertEqual(deeplFormalityValue("more", target: "ja"), "prefer_more")
        XCTAssertEqual(deeplFormalityValue("less", target: "de"), "prefer_less")
        XCTAssertNil(deeplFormalityValue("more", target: "en"))     // 英語は非対応
        XCTAssertNil(deeplFormalityValue("default", target: "ja"))
        XCTAssertNil(deeplFormalityValue("garbage", target: "ja"))
    }

    func testSystemPrompt() {
        let p = llmSystemPrompt(from: "ja", to: "en", style: "")
        XCTAssertEqual(p, "Translate from Japanese to English. Output only the translation. Preserve line breaks.")
        let q = llmSystemPrompt(from: "en", to: "ja", style: " 短く丁寧に ")
        XCTAssertTrue(q.hasPrefix("Translate from English to Japanese."))
        XCTAssertTrue(q.hasSuffix("Style: 短く丁寧に"))
    }

    func testClaudeBodyAndParse() throws {
        let body = claudeRequestBody(model: "claude-haiku-5-5", system: "S", text: "こんにちは")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(o["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(o["system"] as? String, "S")
        XCTAssertNotNil(o["max_tokens"] as? Int)
        let m = try XCTUnwrap((o["messages"] as? [[String: String]])?.first)
        XCTAssertEqual(m["role"], "user"); XCTAssertEqual(m["content"], "こんにちは")

        let ok = Data(#"{"content":[{"type":"text","text":"  Hello\n"}],"role":"assistant"}"#.utf8)
        XCTAssertEqual(try parseClaudeResponse(ok), "Hello")
        let err = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        XCTAssertThrowsError(try parseClaudeResponse(err)) { XCTAssertEqual($0 as? LLMError, .api("invalid x-api-key")) }
        XCTAssertThrowsError(try parseClaudeResponse(Data(#"{"content":[]}"#.utf8))) { XCTAssertEqual($0 as? LLMError, .malformed) }
        XCTAssertThrowsError(try parseClaudeResponse(Data("nope".utf8)))
    }

    func testOpenAIBodyAndParse() throws {
        let body = openAIRequestBody(model: "gpt-5-mini", system: "S", text: "Hi")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let msgs = try XCTUnwrap(o["messages"] as? [[String: String]])
        XCTAssertEqual(msgs.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(msgs[1]["content"], "Hi")

        let ok = Data(#"{"choices":[{"message":{"role":"assistant","content":"こんにちは"}}]}"#.utf8)
        XCTAssertEqual(try parseOpenAIResponse(ok), "こんにちは")
        let err = Data(#"{"error":{"message":"model not found","type":"invalid_request_error"}}"#.utf8)
        XCTAssertThrowsError(try parseOpenAIResponse(err)) { XCTAssertEqual($0 as? LLMError, .api("model not found")) }
        XCTAssertThrowsError(try parseOpenAIResponse(Data(#"{"choices":[]}"#.utf8)))
    }
}

final class GeneralizedHelpersTests: XCTestCase {
    func testTranslationRangeWithCustomPredicate() {
        let t = "hello\nbonjour tout le monde"
        let isFr: (String) -> Bool = { $0.contains("bonjour") }
        let r = translationRange(text: t, caret: t.utf16.count, lastInsertEnd: nil, contains: isFr)
        XCTAssertEqual(utf16Substring(t, r!), "bonjour tout le monde")
        XCTAssertNil(translationRange(text: "hello world", caret: 11, lastInsertEnd: nil, contains: isFr))
    }

    func testTranslateParagraphsWithPredicate() async throws {
        let src = "Hola amigo\n\nHello friend\nOtra línea"
        let out = try await translateParagraphs(src, shouldTranslate: { $0.contains("Hola") || $0.contains("Otra") }) { "EN(\($0))" }
        XCTAssertEqual(out, "EN(Hola amigo)\n\nHello friend\nEN(Otra línea)")
    }
}
