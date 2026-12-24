
import XCTest
import WallpaperEngineMacSourcesUnderTest

final class HTMLStripperTests: XCTestCase {

    // MARK: - Property 1 — Pure Text Identity (no tags, no entities)
    //
    // For raw with no `<` and no mapped `&xxx;`, strip(raw) == raw
    // (modulo trim).

    func test_P1_pureASCIIUnchanged() {
        XCTAssertEqual(HTMLStripper.strip("Plain ASCII text"), "Plain ASCII text")
    }

    func test_P1_pureChineseUnchanged() {
        XCTAssertEqual(HTMLStripper.strip("鼠标视差大小"), "鼠标视差大小")
    }

    func test_P1_pureEmojiUnchanged() {
        XCTAssertEqual(HTMLStripper.strip("🔘 prompt 🎵 audio"), "🔘 prompt 🎵 audio")
    }

    func test_P1_emptyString() {
        XCTAssertEqual(HTMLStripper.strip(""), "")
    }

    func test_P1_mixedScriptUnchanged() {
        XCTAssertEqual(
            HTMLStripper.strip("Hello 世界 🌍 こんにちは!"),
            "Hello 世界 🌍 こんにちは!"
        )
    }

    // MARK: - Property 2 — Tag Removal
    //
    // After stripping, no <[^>]+> substring should remain (except `<`
    // / `>` introduced by entity decoding).

    func test_P2_removesBigTag() {
        let result = HTMLStripper.strip("<big>花瓣粒子")
        XCTAssertFalse(result.contains("<big>"))
        XCTAssertEqual(result, "花瓣粒子")
    }

    func test_P2_removesNestedTags_sample_promptBox() {
        let result = HTMLStripper.strip("<font color=#ff6b6b><big><b>🔘提示框 prompt box")
        XCTAssertFalse(result.contains("<font"))
        XCTAssertFalse(result.contains("<big>"))
        XCTAssertFalse(result.contains("<b>"))
        XCTAssertEqual(result, "🔘提示框 prompt box")
    }

    func test_P2_removesAnchorTag_sample_night() {
        let result = HTMLStripper.strip(
            "<big><b><a href='https://example.org/artist?demo=1'>创作者：Studio Sample"
        )
        XCTAssertFalse(result.contains("<a href"))
        XCTAssertFalse(result.contains("<big>"))
        XCTAssertEqual(result, "创作者：Studio Sample")
    }

    func test_P2_removesAllConsecutiveTags() {
        XCTAssertEqual(HTMLStripper.strip("<a><b><c>"), "")
    }

    // MARK: - Paragraph tags → newline (design.md §4.1, §5 Algorithm 2 Step 1)

    func test_P2_brTagBecomesNewline() {
        XCTAssertEqual(HTMLStripper.strip("a<br/>b<br/>c"), "a\nb\nc")
    }

    func test_P2_brTagCaseInsensitive() {
        XCTAssertEqual(HTMLStripper.strip("a<BR/>b<Br>c<br />d"), "a\nb\nc\nd")
    }

    func test_P2_hrTagBecomesSeparator() {
        let result = HTMLStripper.strip("a<hr/>b")
        XCTAssertTrue(result.contains("\n--\n"))
        XCTAssertFalse(result.contains("<hr"))
    }

    func test_P2_pCloseTagBecomesNewline() {
        XCTAssertEqual(HTMLStripper.strip("<p>para1</p>para2"), "para1\npara2")
    }

    // MARK: - Property 3 — Entity Decoding

    func test_P3_decodesAmpEntity() {
        XCTAssertEqual(HTMLStripper.strip("a &amp; b"), "a & b")
    }

    func test_P3_decodesLtGtEntity() {
        XCTAssertEqual(HTMLStripper.strip("&lt;tag&gt;"), "<tag>")
    }

    func test_P3_decodesNbspEntity() {
        XCTAssertEqual(HTMLStripper.strip("a&nbsp;b"), "a b")
    }

    func test_P3_decodesQuotEntity() {
        XCTAssertEqual(HTMLStripper.strip("she said &quot;hi&quot;"), "she said \"hi\"")
    }

    func test_P3_unmappedEntityPreserved() {
        XCTAssertEqual(HTMLStripper.strip("&copy; 2026"), "&copy; 2026")
    }

    /// Critical correctness: `&amp;` must be decoded LAST. Otherwise
    /// `&amp;lt;` would round through `&lt;` → `<`, double-decoding.
    func test_P3_decodingOrderAvoidsDoubleDecode() {
        // After stripping: "&lt;" (the &amp; in raw decodes to & and stops).
        XCTAssertEqual(HTMLStripper.strip("&amp;lt;"), "&lt;")
    }


    func test_unclosedAngleBracketPreserved() {
        // tagRegex `<[^>]+>` requires a closing `>`. A dangling `<`
        // fails the match and passes through literally.
        XCTAssertEqual(HTMLStripper.strip("<unclosed"), "<unclosed")
    }

    func test_consecutiveNewlinesCollapsed() {
        // ≥3 consecutive newlines collapse to 2 (then trimmed if
        // leading/trailing).
        XCTAssertEqual(HTMLStripper.strip("\n\n\n\n"), "")
    }

    func test_excessNewlinesBetweenContent() {
        // a<br/><br/><br/>b → a\n\n\nb → collapsed to a\n\nb
        XCTAssertEqual(HTMLStripper.strip("a<br/><br/><br/>b"), "a\n\nb")
    }

    func test_leadingTrailingWhitespaceTrimmed() {
        XCTAssertEqual(HTMLStripper.strip("  hello  "), "hello")
    }


    func test_sample_flower_hrThenBig() {
        // Sample "flower": text="<hr/><big>花瓣粒子"
        let result = HTMLStripper.strip("<hr/><big>花瓣粒子")
        // <hr/> → \n--\n, <big> stripped, leading newline trimmed
        XCTAssertEqual(result, "--\n花瓣粒子")
    }

    func test_sample_combinedSampler() {
        // Composite of multiple patterns from dump
        let raw = "<big><b>头发飘动速度"
        XCTAssertEqual(HTMLStripper.strip(raw), "头发飘动速度")
    }
}
