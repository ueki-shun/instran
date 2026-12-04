import XCTest
@testable import InstranCore

final class JapaneseDetectionTests: XCTestCase {
    func testContainsJapanese() {
        XCTAssertTrue(containsJapanese("こんにちは"))
        XCTAssertTrue(containsJapanese("カタカナ"))
        XCTAssertTrue(containsJapanese("hello 世界"))
        XCTAssertFalse(containsJapanese("hello world 123"))
        XCTAssertFalse(containsJapanese(""))
    }

    func testIsEnglish() {
        XCTAssertTrue(isEnglishText("This is a sentence."))
        XCTAssertTrue(isEnglishText("Hello world"))
        XCTAssertFalse(isEnglishText("Hello"))            // 1語
        XCTAssertFalse(isEnglishText("こんにちは 世界"))
        XCTAssertFalse(isEnglishText("12345 67890"))      // ラテン文字なし
        XCTAssertFalse(isEnglishText("   "))
        XCTAssertFalse(isEnglishText("これは test です ok"))
        XCTAssertTrue(isEnglishText("Version 2.0 is out now!"))
    }
}

final class TranslationRangeTests: XCTestCase {
    func testCurrentLineOnly() {
        let t = "first line\nこんにちは世界"
        let c = t.utf16.count
        let r = translationRange(text: t, caret: c, lastInsertEnd: nil)
        XCTAssertEqual(r, 11..<c)
        XCTAssertEqual(utf16Substring(t, r!), "こんにちは世界")
    }

    func testAfterLastInsert() {
        let t = "Hello there 今日は晴れ"
        let lastEnd = "Hello there".utf16.count
        let r = translationRange(text: t, caret: t.utf16.count, lastInsertEnd: lastEnd)
        XCTAssertEqual(utf16Substring(t, r!), "今日は晴れ")
    }

    func testNoJapaneseAfterInsertReturnsNil() {
        let t = "こんにちは Hello"
        // 前回挿入位置が末尾 → 範囲が空
        XCTAssertNil(translationRange(text: t, caret: t.utf16.count, lastInsertEnd: t.utf16.count))
        // 英語だけの行
        XCTAssertNil(translationRange(text: "just english", caret: 12, lastInsertEnd: nil))
    }

    func testLastInsertBeyondCaretIsIgnored() {
        let t = "こんにちは"
        let r = translationRange(text: t, caret: 5, lastInsertEnd: 99)
        XCTAssertEqual(r, 0..<5)
    }

    func testCaretInMiddle() {
        let t = "あいう\nえお"
        let r = translationRange(text: t, caret: 2, lastInsertEnd: nil)
        XCTAssertEqual(r, 0..<2)
    }

    func testTrimsWhitespaceAndEmojiSurrogates() {
        let t = "  今日は😀晴れ  "
        let r = translationRange(text: t, caret: t.utf16.count, lastInsertEnd: nil)!
        XCTAssertEqual(utf16Substring(t, r), "今日は😀晴れ")
    }

    func testEmptyLineAfterReturn() {
        let t = "こんにちは\n"
        XCTAssertNil(translationRange(text: t, caret: t.utf16.count, lastInsertEnd: nil))
    }

    func testCRLineBreak() {
        let t = "abc\rこんにちは"
        XCTAssertEqual(translationRange(text: t, caret: t.utf16.count, lastInsertEnd: nil), 4..<9)
    }
}

final class ParagraphTests: XCTestCase {
    func testParagraphAtIndex() {
        let t = "First para.\nSecond paragraph here.\nThird."
        let idx = t.utf16.count - 10 // Second 内
        XCTAssertEqual(paragraph(in: t, atUTF16Index: 15), "Second paragraph here.")
        XCTAssertEqual(paragraph(in: t, atUTF16Index: 0), "First para.")
        _ = idx
    }

    func testLongParagraphExcerpt() {
        let t = String(repeating: "a", count: 5000)
        XCTAssertEqual(paragraph(in: t, atUTF16Index: 2500, limit: 1500).count, 1500)
        XCTAssertEqual(excerpt(t, limit: 100).count, 100)
        XCTAssertEqual(excerpt("short", limit: 100), "short")
    }

    func testIndexOutOfRangeClamps() {
        XCTAssertEqual(paragraph(in: "abc def", atUTF16Index: 999), "abc def")
        XCTAssertEqual(paragraph(in: "", atUTF16Index: 3), "")
    }
}

final class OCRGroupingTests: XCTestCase {
    private func line(_ t: String, x: Double = 10, y: Double, w: Double = 300, h: Double = 14) -> OCRLine {
        OCRLine(text: t, minX: x, minY: y, maxX: x + w, maxY: y + h)
    }

    func testGroupsAdjacentLines() {
        let lines = [
            line("Title of page", y: 10),
            line("This is the first line", y: 60),
            line("of a paragraph that wraps.", y: 76),
            line("Another unrelated line", y: 140),
        ]
        let s = groupOCRParagraph(lines: lines, cursorX: 50, cursorY: 80)
        XCTAssertEqual(s, "This is the first line of a paragraph that wraps.")
    }

    func testFarCursorReturnsNil() {
        XCTAssertNil(groupOCRParagraph(lines: [line("Hello world", y: 10)], cursorX: 400, cursorY: 170))
        XCTAssertNil(groupOCRParagraph(lines: [], cursorX: 0, cursorY: 0))
    }

    func testDifferentColumnsNotJoined() {
        let lines = [
            line("left column text", x: 0, y: 10, w: 100),
            line("right column text", x: 300, y: 26, w: 100),
        ]
        XCTAssertEqual(groupOCRParagraph(lines: lines, cursorX: 20, cursorY: 15), "left column text")
    }

    func testNearestLineChosen() {
        let lines = [line("upper line here", y: 10), line("lower line there", y: 120)]
        XCTAssertEqual(groupOCRParagraph(lines: lines, cursorX: 20, cursorY: 125), "lower line there")
    }
}

final class LRUTests: XCTestCase {
    func testEviction() {
        var c = LRUCache<String, Int>(capacity: 2)
        c.set("a", 1); c.set("b", 2)
        _ = c.get("a")          // a を最近使用に
        c.set("c", 3)           // b が追い出される
        XCTAssertEqual(c.get("a"), 1)
        XCTAssertNil(c.get("b"))
        XCTAssertEqual(c.get("c"), 3)
        XCTAssertEqual(c.count, 2)
    }

    func testOverwriteKeepsCount() {
        var c = LRUCache<String, Int>(capacity: 2)
        c.set("a", 1); c.set("a", 9)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c.get("a"), 9)
    }

    func testCapacity500() {
        var c = LRUCache<Int, Int>(capacity: 500)
        for i in 0..<600 { c.set(i, i) }
        XCTAssertEqual(c.count, 500)
        XCTAssertNil(c.get(0))
        XCTAssertEqual(c.get(599), 599)
    }
}

final class HTTPTests: XCTestCase {
    func testGet() {
        let raw = Data("GET /next?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        guard case let .complete(req, consumed) = parseHTTPRequest(raw) else { return XCTFail() }
        XCTAssertEqual(req.method, "GET")
        XCTAssertEqual(req.path, "/next")
        XCTAssertEqual(req.headers["host"], "127.0.0.1")
        XCTAssertEqual(consumed, raw.count)
    }

    func testPostBodyAndIncomplete() {
        let full = "POST /result HTTP/1.1\r\nContent-Length: 11\r\nOrigin: http://127.0.0.1:47812\r\n\r\n{\"id\":\"a1\"}"
        XCTAssertEqual(parseHTTPRequest(Data(full.utf8).prefix(full.utf8.count - 3)), .incomplete)
        guard case let .complete(req, _) = parseHTTPRequest(Data(full.utf8)) else { return XCTFail() }
        XCTAssertEqual(String(data: req.body, encoding: .utf8), "{\"id\":\"a1\"}")
        XCTAssertEqual(req.headers["origin"], "http://127.0.0.1:47812")
    }

    func testIncompleteHeader() {
        XCTAssertEqual(parseHTTPRequest(Data("GET / HTTP/1.1\r\nHo".utf8)), .incomplete)
        XCTAssertEqual(parseHTTPRequest(Data()), .incomplete)
    }

    func testInvalid() {
        XCTAssertEqual(parseHTTPRequest(Data("garbage\r\n\r\n".utf8)), .invalid)
        XCTAssertEqual(parseHTTPRequest(Data("POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)), .invalid)
        XCTAssertEqual(parseHTTPRequest(Data("POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n".utf8)), .invalid)
    }

    func testJapaneseBodyLengthIsBytes() {
        let body = "{\"text\":\"こんにちは\"}"
        let raw = Data("POST /result HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        guard case let .complete(req, _) = parseHTTPRequest(raw) else { return XCTFail() }
        XCTAssertEqual(String(data: req.body, encoding: .utf8), body)
    }

    func testResponse() {
        let r = String(decoding: buildHTTPResponse(status: 204), as: UTF8.self)
        XCTAssertTrue(r.hasPrefix("HTTP/1.1 204 No Content\r\n"))
        XCTAssertTrue(r.contains("Content-Length: 0"))
        let r2 = String(decoding: buildHTTPResponse(status: 200, body: Data("hi".utf8)), as: UTF8.self)
        XCTAssertTrue(r2.hasSuffix("\r\n\r\nhi"))
    }
}

final class ReplacementParagraphTests: XCTestCase {
    func testSplitKeepsEmptyLines() {
        XCTAssertEqual(splitParagraphs("a\n\nb\n"), ["a", "", "b", ""])
        XCTAssertEqual(splitParagraphs("a\r\nb\rc"), ["a", "b", "c"])
        XCTAssertEqual(splitParagraphs(""), [""])
    }

    private func fake(_ s: String) async throws -> String { "EN(\(s))" }

    func testTranslateKeepsBlankLinesAndSkipsEnglish() async throws {
        let src = "こんにちは\n\nAlready English here\n  明日です  \n"
        let out = try await translateParagraphs(src, translate: fake)
        XCTAssertEqual(out, "EN(こんにちは)\n\nAlready English here\n  EN(明日です)  \n")
    }

    func testEnglishOnlyNeverCallsTranslator() async throws {
        var calls = 0
        let out = try await translateParagraphs("Hello\n\nWorld") { s in calls += 1; return s }
        XCTAssertEqual(out, "Hello\n\nWorld")
        XCTAssertEqual(calls, 0)
    }

    func testTranslateFailurePropagates() async {
        struct E: Error {}
        do {
            _ = try await translateParagraphs("日本語\n二行目") { _ in throw E() }
            XCTFail("should throw")
        } catch {}
    }

    func testTranslatedNewlinesFlattened() async throws {
        let out = try await translateParagraphs("一\n二") { s in s == "一" ? "a\nb" : "c" }
        XCTAssertEqual(out, "a b\nc")
    }

    func testComposeEnOnly() {
        XCTAssertEqual(composeReplacement(english: "Hi", original: "やあ", mode: "en", singleLine: false), "Hi")
    }

    func testComposeEnJaMultiLine() {
        XCTAssertEqual(composeReplacement(english: "Can we move it?", original: "ずらせますか", mode: "en+ja", singleLine: false),
                       "Can we move it?\n\n（ずらせますか）")
    }

    func testComposeEnJaSingleLine() {
        XCTAssertEqual(composeReplacement(english: "Hi", original: "やあ\nまた", mode: "en+ja", singleLine: true),
                       "Hi （やあ また）")
    }

    func testComposeOriginalAppearsOnce() {
        let s = composeReplacement(english: "A\n\nB", original: "あ\n\nい", mode: "en+ja", singleLine: false)
        XCTAssertEqual(s, "A\n\nB\n\n（あ\n\nい）")
        XCTAssertEqual(s.components(separatedBy: "（").count - 1, 1)
    }
}

final class AppSafetyTests: XCTestCase {
    func testAppKind() {
        XCTAssertEqual(appKind(bundleId: "com.apple.Terminal"), .terminal)
        XCTAssertEqual(appKind(bundleId: "com.googlecode.iterm2"), .terminal)
        XCTAssertEqual(appKind(bundleId: "dev.warp.Warp-Stable"), .terminal)
        XCTAssertEqual(appKind(bundleId: "com.apple.dt.Xcode"), .codeEditor)
        XCTAssertEqual(appKind(bundleId: "com.microsoft.VSCode"), .codeEditor)
        XCTAssertEqual(appKind(bundleId: "com.jetbrains.intellij"), .codeEditor)
        XCTAssertEqual(appKind(bundleId: "com.adobe.Photoshop"), .creativeCanvas)
        XCTAssertEqual(appKind(bundleId: "com.adobe.InDesign"), .creativeCanvas)
        XCTAssertEqual(appKind(bundleId: "com.apple.finder"), .creativeCanvas)
        XCTAssertEqual(appKind(bundleId: "com.adobe.illustrator"), .other) // 文字の編集中は AXTextField で見える（12/4 実測）
        XCTAssertEqual(appKind(bundleId: "com.google.Chrome"), .other)
        XCTAssertEqual(appKind(bundleId: "com.tinyspeck.slackmacgap"), .other)
        XCTAssertEqual(appKind(bundleId: "com.figma.Desktop"), .other)
    }
    func testGrid() {
        XCTAssertTrue(isGridCopy(text: "a\tb\nc\td", html: ""))
        XCTAssertTrue(isGridCopy(text: "a\tb", html: "<table><tr><td>a</td><td>b</td></tr></table>"))
        XCTAssertFalse(isGridCopy(text: "こんにちは\n元気？", html: "<p>こんにちは</p>"))
        XCTAssertFalse(isGridCopy(text: "本文\n署名", html: "<div>本文</div><table><tr><td>署名</td></tr></table>"))
        XCTAssertFalse(isGridCopy(text: "a\tb\nふつうの行", html: ""))
    }
}
