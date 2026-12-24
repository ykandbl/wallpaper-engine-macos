
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WEPropertyDisplayFix_PreservationTests: XCTestCase {

    // MARK: - 2.A — Pure text identity (preservation 3.2)
    //
    // text containing no HTML tag and no mapped HTML entity must reach
    // the descriptor unchanged. v1 already does this (it doesn't strip
    // anything); post-fix HTMLStripper must also leave such inputs alone.

    func test_2A_pureTextUnchanged_chinese() {
        let json = makeProjectJSON(properties: [
            "k": [
                "type": "bool",
                "value": true,
                "text": "鼠标视差大小",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        XCTAssertEqual(descriptors.first?.text, "鼠标视差大小")
    }

    func test_2A_pureTextUnchanged_emoji() {
        let json = makeProjectJSON(properties: [
            "k": [
                "type": "bool",
                "value": true,
                "text": "🔘 prompt 🎵 audio",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        XCTAssertEqual(descriptors.first?.text, "🔘 prompt 🎵 audio")
    }

    func test_2A_pureTextUnchanged_ascii() {
        let json = makeProjectJSON(properties: [
            "k": [
                "type": "slider",
                "value": 0.5,
                "min": 0.0,
                "max": 1.0,
                "text": "Plain ascii label",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        XCTAssertEqual(descriptors.first?.text, "Plain ascii label")
    }

    // MARK: - 2.B — ui_browse_properties_ fallback (preservation 3.3)
    //
    // text starting with `ui_browse_properties_` is converted via v1
    // fallback (drop prefix, _ → space, capitalize). This must survive
    // the fix.

    func test_2B_uiBrowseFallback_schemeColor() {
        let json = makeProjectJSON(properties: [
            "schemecolor": [
                "type": "color",
                "value": "0.5 0.5 0.5",
                "text": "ui_browse_properties_scheme_color",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        // v1 converts ui_browse_properties_scheme_color → "Scheme Color"
        XCTAssertEqual(descriptors.first?.text, "Scheme Color")
    }

    func test_2B_uiBrowseFallback_multiUnderscore() {
        let json = makeProjectJSON(properties: [
            "k": [
                "type": "bool",
                "value": false,
                "text": "ui_browse_properties_some_long_name",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        XCTAssertEqual(descriptors.first?.text, "Some Long Name")
    }

    // MARK: - 2.C — v1 4 types byte-identical descriptor (preservation 3.1, 3.8)

    func test_2C_sliderDescriptor() {
        let json = makeProjectJSON(properties: [
            "speed": [
                "type": "slider",
                "value": 0.4,
                "min": 0.1,
                "max": 1.0,
                "text": "Speed",
                "order": 5,
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let d = descriptors.first else { XCTFail(); return }
        XCTAssertEqual(d.id, "speed")
        XCTAssertEqual(d.type, .slider)
        XCTAssertEqual(d.text, "Speed")
        XCTAssertEqual(d.order, 5)
        XCTAssertEqual(d.sliderMin, 0.1)
        XCTAssertEqual(d.sliderMax, 1.0)
        if case .float(let v) = d.defaultValue {
            XCTAssertEqual(v, 0.4)
        } else {
            XCTFail("expected .float(0.4), got \(d.defaultValue)")
        }
    }

    func test_2C_colorDescriptor() {
        let json = makeProjectJSON(properties: [
            "tint": [
                "type": "color",
                "value": "0.1 0.2 0.3",
                "text": "Tint",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let d = descriptors.first else { XCTFail(); return }
        XCTAssertEqual(d.type, .color)
        if case .color(let r, let g, let b) = d.defaultValue {
            XCTAssertEqual(r, 0.1, accuracy: 0.0001)
            XCTAssertEqual(g, 0.2, accuracy: 0.0001)
            XCTAssertEqual(b, 0.3, accuracy: 0.0001)
        } else {
            XCTFail("expected .color, got \(d.defaultValue)")
        }
    }

    func test_2C_comboDescriptor() {
        let json = makeProjectJSON(properties: [
            "mode": [
                "type": "combo",
                "value": "1",
                "text": "Mode",
                "options": [
                    ["label": "On", "value": "1"],
                    ["label": "Off", "value": "0"],
                ],
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let d = descriptors.first else { XCTFail(); return }
        XCTAssertEqual(d.type, .combo)
        XCTAssertNotNil(d.comboOptions)
        XCTAssertEqual(d.comboOptions?.count, 2)
        if case .string(let v) = d.defaultValue {
            XCTAssertEqual(v, "1")
        } else {
            XCTFail("expected .string(\"1\"), got \(d.defaultValue)")
        }
    }

    func test_2C_boolDescriptor() {
        let json = makeProjectJSON(properties: [
            "flag": [
                "type": "bool",
                "value": true,
                "text": "Flag",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        guard let d = descriptors.first else { XCTFail(); return }
        XCTAssertEqual(d.type, .bool)
        if case .bool(let v) = d.defaultValue {
            XCTAssertEqual(v, true)
        } else {
            XCTFail("expected .bool(true), got \(d.defaultValue)")
        }
    }

    // MARK: - 2.D — empty / missing properties (preservation 3.4 idea —
    // here we only assert v1's existing behavior: missing condition
    // doesn't crash, doesn't change descriptor count)

    func test_2D_missingPropertiesField_returnsEmpty() {
        // No general.properties at all
        let json = try! JSONSerialization.data(
            withJSONObject: ["general": [:]],
            options: []
        )
        let descriptors = WEPropertyParser.parse(projectData: json)
        XCTAssertEqual(descriptors.count, 0)
    }

    func test_2D_emptyPropertiesField_returnsEmpty() {
        let json = makeProjectJSON(properties: [:])
        let descriptors = WEPropertyParser.parse(projectData: json)
        XCTAssertEqual(descriptors.count, 0)
    }

    // MARK: - 2.E — order sorting (preservation 3.5)
    //
    // Properties with `order` come first (ascending), then unordered
    // properties (sorted by id ascending).

    func test_2E_orderSortingMixed() {
        let json = makeProjectJSON(properties: [
            "z_no_order": ["type": "bool", "value": false, "text": "Z"],
            "a_no_order": ["type": "bool", "value": false, "text": "A"],
            "ord_50": ["type": "bool", "value": false, "text": "50", "order": 50],
            "ord_10": ["type": "bool", "value": false, "text": "10", "order": 10],
            "ord_30": ["type": "bool", "value": false, "text": "30", "order": 30],
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)
        let ids = descriptors.map { $0.id }
        // Expected: ord_10, ord_30, ord_50, a_no_order, z_no_order
        XCTAssertEqual(ids, ["ord_10", "ord_30", "ord_50", "a_no_order", "z_no_order"])
    }

    // MARK: - 2.F — WEPropertyStore round-trip (preservation 3.6, 3.8)

    func test_2F_storeRoundTrip_floatColorBoolString() throws {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = WEPropertyStore(directory: tmpDir)
        let wallpaperID = "test_wallpaper_id"
        let original: [String: WEPropertyValue] = [
            "speed": .float(0.42),
            "tint": .color(r: 0.1, g: 0.2, b: 0.3),
            "flag": .bool(true),
            "mode": .string("1"),
        ]

        store.save(wallpaperID: wallpaperID, values: original)
        let loaded = store.load(wallpaperID: wallpaperID)

        XCTAssertEqual(loaded.count, original.count)
        if case .float(let v) = loaded["speed"] {
            XCTAssertEqual(v, 0.42, accuracy: 0.0001)
        } else { XCTFail("speed lost") }

        if case .color(let r, let g, let b) = loaded["tint"] {
            XCTAssertEqual(r, 0.1, accuracy: 0.0001)
            XCTAssertEqual(g, 0.2, accuracy: 0.0001)
            XCTAssertEqual(b, 0.3, accuracy: 0.0001)
        } else { XCTFail("tint lost") }

        if case .bool(let v) = loaded["flag"] {
            XCTAssertEqual(v, true)
        } else { XCTFail("flag lost") }

        // New writes carry an explicit type tag, so combo strings remain
        // strings regardless of their textual shape.
        if case .string(let v) = loaded["mode"] {
            XCTAssertEqual(v, "1")
        } else { XCTFail("mode lost: \(String(describing: loaded["mode"]))") }
    }

    func test_2F_storeRemove_clearsValues() throws {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = WEPropertyStore(directory: tmpDir)
        store.save(wallpaperID: "wid", values: ["x": .float(1.0)])
        XCTAssertEqual(store.load(wallpaperID: "wid").count, 1)

        store.remove(wallpaperID: "wid")
        XCTAssertEqual(store.load(wallpaperID: "wid").count, 0)
    }


    func test_2G_simpleWallpaperBaseline_2842323353() {
        let json = makeProjectJSON(properties: [
            "schemecolor": [
                "type": "color",
                "value": "0.49020 0.71765 0.90196",
                "text": "ui_browse_properties_scheme_color",
            ]
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)

        XCTAssertEqual(descriptors.count, 1)
        guard let d = descriptors.first else { return }
        XCTAssertEqual(d.id, "schemecolor")
        XCTAssertEqual(d.type, .color)
        XCTAssertEqual(d.text, "Scheme Color")  // ui_browse_properties_ fallback
        if case .color(let r, _, _) = d.defaultValue {
            XCTAssertEqual(r, 0.49020, accuracy: 0.0001)
        } else {
            XCTFail("expected color, got \(d.defaultValue)")
        }
    }

    // MARK: - 2.H — Unknown type still skipped (preservation 3.7)
    //
    // Types not in v1's set AND not in this fix's new set (e.g. "file",
    // "fakeshouldbeskipped") must still be skipped + warned. This rule
    // changes: post-fix, group/text/textinput/scenetexture become
    // RECOGNIZED. So this preservation test asserts a type that NEITHER
    // v1 NOR this fix supports.

    func test_2H_trulyUnknownTypeSkipped() {
        let json = makeProjectJSON(properties: [
            "weirdthing": [
                "type": "fakeshouldbeskipped",
                "value": "x",
                "text": "weird",
            ],
            "validone": [
                "type": "bool",
                "value": true,
                "text": "valid",
            ],
        ])
        let descriptors = WEPropertyParser.parse(projectData: json)

        // weirdthing is skipped; validone present
        XCTAssertEqual(descriptors.count, 1)
        XCTAssertEqual(descriptors.first?.id, "validone")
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
