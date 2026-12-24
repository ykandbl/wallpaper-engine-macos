import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class WEPropertyStoreTypedPersistenceTests: XCTestCase {
    func test_roundTripPreservesAmbiguousNumericAndStringTypes() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreTyped_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WEPropertyStore(directory: directory)
        let original: [String: WEPropertyValue] = [
            "zero": .float(0),
            "one": .float(1),
            "integerFloat": .float(2),
            "int": .int(2),
            "bool": .bool(true),
            "threeNumberText": .string("1 2 3"),
            "color": .color(r: 1, g: 0.5, b: 0.25),
            "shortcut": .userShortcut(
                isBound: true,
                commandType: "application",
                file: "/Applications/Preview.app"
            ),
        ]

        store.save(wallpaperID: "wallpaper", values: original)

        XCTAssertEqual(store.load(wallpaperID: "wallpaper"), original)
    }

    func test_newWritesUseTaggedTypeAndValueShape() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreTagged_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WEPropertyStore(directory: directory)
        store.save(wallpaperID: "wallpaper", values: [
            "slider": .float(1),
            "text": .string("1 2 3"),
            "color": .color(r: 0.25, g: 0.5, b: 0.75),
        ])

        let data = try Data(contentsOf: directory.appendingPathComponent("wallpaper-properties.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let wallpaper = try XCTUnwrap(root["wallpaper"] as? [String: Any])
        let slider = try XCTUnwrap(wallpaper["slider"] as? [String: Any])
        let text = try XCTUnwrap(wallpaper["text"] as? [String: Any])
        let color = try XCTUnwrap(wallpaper["color"] as? [String: Any])

        XCTAssertEqual(slider["type"] as? String, "float")
        XCTAssertEqual((slider["value"] as? NSNumber)?.doubleValue, 1)
        XCTAssertEqual(text["type"] as? String, "string")
        XCTAssertEqual(text["value"] as? String, "1 2 3")
        XCTAssertEqual(color["type"] as? String, "color")
        XCTAssertEqual((color["value"] as? [NSNumber])?.map(\.doubleValue), [0.25, 0.5, 0.75])
    }

    func test_legacyNumericEndpointsDecodeWithoutNSNumberBoolConfusion() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreLegacy_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: [
            "wallpaper": ["zero": 0.0, "one": 1.0, "two": 2.0, "flag": true]
        ])
        try data.write(to: directory.appendingPathComponent("wallpaper-properties.json"))

        let loaded = WEPropertyStore(directory: directory).load(wallpaperID: "wallpaper")

        XCTAssertEqual(loaded["zero"], .float(0))
        XCTAssertEqual(loaded["one"], .float(1))
        XCTAssertEqual(loaded["two"], .float(2))
        XCTAssertEqual(loaded["flag"], .bool(true))
    }

    func test_legacyStringsStayStringsEvenWhenTheyLookLikeColors() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreLegacyString_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: [
            "wallpaper": ["threeNumberText": "1 2 3", "combo": "1"]
        ])
        try data.write(to: directory.appendingPathComponent("wallpaper-properties.json"))

        let loaded = WEPropertyStore(directory: directory).load(wallpaperID: "wallpaper")

        XCTAssertEqual(loaded["threeNumberText"], .string("1 2 3"))
        XCTAssertEqual(loaded["combo"], .string("1"))
    }

    func test_taggedBoolRejectsNumericNSNumberPayload() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WEPropertyStoreStrictBool_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: [
            "wallpaper": [
                "valid": ["type": "bool", "value": true],
                "invalid": ["type": "bool", "value": 1],
            ]
        ])
        try data.write(to: directory.appendingPathComponent("wallpaper-properties.json"))

        let loaded = WEPropertyStore(directory: directory).load(wallpaperID: "wallpaper")

        XCTAssertEqual(loaded["valid"], .bool(true))
        XCTAssertNil(loaded["invalid"])
    }

    func test_descriptorAwareNormalizationMigratesLegacyValues() {
        let slider = descriptor(
            id: "slider", type: .slider, defaultValue: .float(0),
            sliderMin: 0, sliderMax: 2
        )
        XCTAssertEqual(
            WEPropertyStore.normalize(value: .int(1), descriptor: slider),
            .float(1)
        )
        XCTAssertEqual(
            WEPropertyStore.normalize(value: .float(9), descriptor: slider),
            .float(2)
        )

        let toggle = descriptor(id: "toggle", type: .bool, defaultValue: .bool(false))
        XCTAssertEqual(
            WEPropertyStore.normalize(value: .float(1), descriptor: toggle),
            .bool(true)
        )
        XCTAssertNil(WEPropertyStore.normalize(value: .float(2), descriptor: toggle))

        let combo = descriptor(
            id: "combo", type: .combo, defaultValue: .string("1"),
            comboOptions: [
                WEComboOption(label: "One", value: "1"),
                WEComboOption(label: "Two", value: "2"),
            ]
        )
        XCTAssertEqual(
            WEPropertyStore.normalize(value: .float(2), descriptor: combo),
            .string("2")
        )
        XCTAssertNil(WEPropertyStore.normalize(value: .string("3"), descriptor: combo))

        let color = descriptor(
            id: "color", type: .color,
            defaultValue: .color(r: 1, g: 1, b: 1)
        )
        XCTAssertEqual(
            WEPropertyStore.normalize(
                value: .color(r: 0.1, g: 0.2, b: 0.3), descriptor: color
            ),
            .color(r: 0.1, g: 0.2, b: 0.3)
        )
        XCTAssertNil(
            WEPropertyStore.normalize(value: .string("0.1 0.2 0.3"), descriptor: color)
        )

        let sceneTexture = descriptor(
            id: "background", type: .scenetexture, defaultValue: .string(""),
            sceneTextureIsPicker: true
        )
        XCTAssertEqual(
            WEPropertyStore.normalize(
                value: .string("/tmp/background.png"), descriptor: sceneTexture
            ),
            .string("/tmp/background.png")
        )

        let richSceneTexture = descriptor(
            id: "author", type: .scenetexture, defaultValue: .string(""),
            sceneTextureIsPicker: false
        )
        XCTAssertNil(
            WEPropertyStore.normalize(
                value: .string("/tmp/background.png"), descriptor: richSceneTexture
            )
        )

        let shortcut = descriptor(
            id: "launcher1",
            type: .usershortcut,
            defaultValue: .userShortcut(
                isBound: false,
                commandType: "",
                file: ""
            )
        )
        let boundShortcut = WEPropertyValue.userShortcut(
            isBound: true,
            commandType: "application",
            file: "/Applications/Preview.app"
        )
        XCTAssertEqual(
            WEPropertyStore.normalize(
                value: boundShortcut,
                descriptor: shortcut
            ),
            boundShortcut
        )
        XCTAssertNil(
            WEPropertyStore.normalize(
                value: .string("/Applications/Preview.app"),
                descriptor: shortcut
            )
        )
    }

    private func descriptor(
        id: String,
        type: WEPropertyType,
        defaultValue: WEPropertyValue,
        sliderMin: Double? = nil,
        sliderMax: Double? = nil,
        sliderStep: Double? = nil,
        comboOptions: [WEComboOption]? = nil,
        sceneTextureIsPicker: Bool = false
    ) -> WEPropertyDescriptor {
        WEPropertyDescriptor(
            id: id,
            type: type,
            text: id,
            order: nil,
            defaultValue: defaultValue,
            sliderMin: sliderMin,
            sliderMax: sliderMax,
            sliderStep: sliderStep,
            comboOptions: comboOptions,
            sceneTextureIsPicker: sceneTextureIsPicker
        )
    }
}
