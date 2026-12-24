
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WEPropertyDisplayFix_BugConditionTests: XCTestCase {


    func test_A1_stripsAngleBracketsFromTextField_sample_flower() {
        let json = makeProjectJSON(properties: [
            "flower": [
                "type": "bool",
                "value": true,
                "text": "<hr/><big>花瓣粒子",
                "order": 139,
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let flower = descriptors.first(where: { $0.id == "flower" }) else {
            XCTFail("expected 'flower' descriptor")
            return
        }

        // Bug A: text must not contain literal `<` once stripped.
        XCTAssertFalse(
            flower.text.contains("<"),
            "Bug Condition A holds (UNFIXED v1): descriptor.text='\(flower.text)' contains '<' from HTML markup"
        )
    }

    func test_A2_stripsFontTag_sample_promptBox() {
        // Sample "fontcolorff4848bigbpromptbox":
        // text="<font color=#ff6b6b><big><b>🔘提示框 prompt box"
        let json = makeProjectJSON(properties: [
            "promptbox": [
                "type": "bool",
                "value": true,
                "text": "<font color=#ff6b6b><big><b>🔘提示框 prompt box",
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let prop = descriptors.first(where: { $0.id == "promptbox" }) else {
            XCTFail("expected 'promptbox' descriptor")
            return
        }

        XCTAssertFalse(
            prop.text.contains("<font"),
            "Bug Condition A holds (UNFIXED v1): descriptor.text='\(prop.text)' contains '<font' from HTML markup"
        )
        XCTAssertFalse(
            prop.text.contains("<big>"),
            "Bug Condition A holds (UNFIXED v1): descriptor.text='\(prop.text)' contains '<big>'"
        )
    }

    func test_A3_stripsAnchorTag_sample_night() {
        // Sample "night":
        // text="<big><b><a href='https://example.org/artist?demo=1'>创作者：Studio Sample"
        let json = makeProjectJSON(properties: [
            "night": [
                "type": "bool",
                "value": true,
                "text": "<big><b><a href='https://example.org/artist?demo=1'>创作者：Studio Sample",
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let prop = descriptors.first(where: { $0.id == "night" }) else {
            XCTFail("expected 'night' descriptor")
            return
        }

        XCTAssertFalse(
            prop.text.contains("<a href"),
            "Bug Condition A holds (UNFIXED v1): descriptor.text contains '<a href' from anchor tag"
        )
        XCTAssertFalse(
            prop.text.contains("</a>"),
            "Bug Condition A holds (UNFIXED v1): descriptor.text contains '</a>' close tag"
        )
    }

    // MARK: - C. New type recognition (bugfix.md §2.6, §2.7, §2.8, §2.9)
    //
    // Property dicts with type ∈ {group, text, textinput, scenetexture}
    // should produce a non-nil descriptor. v1 skips them (returns
    // nothing for that key).
    //
    // EXPECTED ON UNFIXED v1: assertions FAIL (descriptor missing).
    // EXPECTED AFTER FIX:     assertions PASS.

    func test_C1_groupTypeProducesDescriptor_sample_mainSettings() {
        // Sample "h3brmainsettingsbrh3":
        // type="group", text="⚙️主要设置/Main settings", value=""
        let json = makeProjectJSON(properties: [
            "mainsettings": [
                "type": "group",
                "value": "",
                "text": "⚙️主要设置/Main settings",
                "order": 114,
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)

        XCTAssertTrue(
            descriptors.contains(where: { $0.id == "mainsettings" }),
            "Bug Condition C holds (UNFIXED v1): type='group' was skipped, no descriptor produced"
        )
    }

    func test_C2_textTypeProducesDescriptor_sample_layerNotes() {
        // Sample "hrb": type="text", value="", text="<hr/><big><b>图层说明..."
        let json = makeProjectJSON(properties: [
            "layer_notes": [
                "type": "text",
                "value": "",
                "text": "<hr/><big><b>图层说明<br/>Layer notes",
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)

        XCTAssertTrue(
            descriptors.contains(where: { $0.id == "layer_notes" }),
            "Bug Condition C holds (UNFIXED v1): type='text' was skipped, no descriptor produced"
        )
    }

    func test_C3_textinputTypeProducesDescriptor_sample_bgm() {
        // Sample "bgm": type="textinput", text="bgm：", value="晨光"
        let json = makeProjectJSON(properties: [
            "bgm": [
                "type": "textinput",
                "value": "晨光",
                "text": "bgm：",
                "order": 172,
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)

        XCTAssertTrue(
            descriptors.contains(where: { $0.id == "bgm" }),
            "Bug Condition C holds (UNFIXED v1): type='textinput' was skipped, no descriptor produced"
        )
    }

    func test_C4_scenetextureTypeProducesDescriptor_sample_bgSelection() {
        // Sample "newproperty":
        // type="scenetexture", value="", text="<p>背景自选 Background selection"
        let json = makeProjectJSON(properties: [
            "bg_selection": [
                "type": "scenetexture",
                "value": "",
                "text": "<p>背景自选 Background selection",
            ]
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)

        let descriptor = descriptors.first(where: { $0.id == "bg_selection" })
        XCTAssertNotNil(
            descriptor,
            "Bug Condition C holds (UNFIXED v1): type='scenetexture' was skipped, no descriptor produced"
        )
        XCTAssertEqual(descriptor?.sceneTextureIsPicker, true)
    }

    func test_C4_richSceneTextureProducesLinkedContentInsteadOfPicker() {
        let json = makeProjectJSON(properties: [
            "author_link": [
                "type": "scenetexture",
                "value": "",
                "text": "<a href=\"https://example.com/author\"><img src=\"preview.png\"></a>",
            ]
        ])

        let descriptor = WEPropertyParser.parse(projectData: json).first

        XCTAssertEqual(descriptor?.sceneTextureIsPicker, false)
        XCTAssertEqual(descriptor?.sceneTextureLink, "https://example.com/author")
    }

    func test_C5_allFourNewTypesRecognized() {
        // All 4 new types in one project; v1 produces 0 descriptors for
        // them; post-fix produces 4.
        let json = makeProjectJSON(properties: [
            "g1": ["type": "group", "value": "", "text": "Section A"],
            "t1": ["type": "text", "value": "", "text": "Note A"],
            "ti1": ["type": "textinput", "value": "abc", "text": "Input A"],
            "st1": ["type": "scenetexture", "value": "", "text": "BG A"],
        ])

        let descriptors = WEPropertyParser.parse(projectData: json)
        let ids = Set(descriptors.map { $0.id })
        let expected: Set<String> = ["g1", "t1", "ti1", "st1"]

        XCTAssertEqual(
            ids.intersection(expected).count, expected.count,
            "Bug Condition C holds (UNFIXED v1): expected all 4 new types to produce descriptors, got ids=\(ids)"
        )
    }

    // MARK: - Helpers

    private func makeProjectJSON(properties: [String: [String: Any]]) -> Data {
        let project: [String: Any] = [
            "general": [
                "properties": properties,
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: project, options: [])
    }
}
