//
//  BlendModeInjection_PreservationTests.swift
//  WallpaperEngineMacTests
//
//  Preservation property tests for
//  scene-3219908811-color-blend-mode-effectpassthrough (tasks.md Task 2).
//
//  -----------------------------------------------------------------
//  DESIGN INTENT: Verify that objects with colorBlendMode == 0 (the
//  kde default) are NEVER affected by the effectpassthrough injection.
//  These tests run on UNFIXED code and must PASS — confirming the
//  baseline behavior we must preserve.
//
//  Property 2 (design.md §6):
//    For any image object where obj.colorBlendMode == 0, the fixed
//    loadImageObject SHALL produce the exact same loadedEffects array
//    as the original loadImageObject. No synthetic effect is appended.
//
//  Since loadImageObject is NOT in the SPM target, we verify the
//  decoder-layer preservation property:
//    - colorBlendMode == 0 objects decode identically regardless of
//      whether the field is explicitly 0 or absent (default 0)
//    - The decode path for these objects is byte-identical pre/post fix
//    - No field on WESceneObject changes meaning for colorBlendMode == 0
//
//  The production-side preservation verification (Task 4.5):
//    - Load each preservation-set wallpaper post-Commit-2
//    - Verify zero [BlendModeInjectDiag] emissions
//    - User visual-judges: no regression
//
//  Validates:
//    - design.md §4.1 Preservation Requirements items 2, 3
//    - design.md §6 Correctness Property 2
//    - design.md §8.4 Preservation Checking
//    - bugfix.md §4 Preservation (Z) items 2, 3
//  -----------------------------------------------------------------
//

import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

final class BlendModeInjection_PreservationTests: XCTestCase {

    // MARK: - Property 2: colorBlendMode == 0 objects unchanged

    /// Preservation: explicit colorBlendMode = 0 decodes identically
    /// to absent field. Both must produce colorBlendMode == 0 on the
    /// model, meaning the injection gate `if obj.colorBlendMode != 0`
    /// will NEVER fire for these objects.
    func test_preservation_explicitZero_equalsAbsent() throws {
        let explicitJSON = """
        {
          "id": 100,
          "name": "explicit-zero",
          "image": "models/test.json",
          "colorBlendMode": 0
        }
        """
        let absentJSON = """
        {
          "id": 101,
          "name": "absent-field",
          "image": "models/test.json"
        }
        """

        let explicit = try JSONDecoder().decode(WESceneObject.self, from: Data(explicitJSON.utf8))
        let absent = try JSONDecoder().decode(WESceneObject.self, from: Data(absentJSON.utf8))

        XCTAssertEqual(explicit.colorBlendMode, 0)
        XCTAssertEqual(absent.colorBlendMode, 0)
        // Both must be identical w.r.t. the injection gate
        XCTAssertEqual(explicit.colorBlendMode, absent.colorBlendMode,
            "Explicit colorBlendMode=0 and absent field must both "
            + "produce 0 — the injection gate `if obj.colorBlendMode "
            + "!= 0` must never fire for either case.")
    }

    /// Preservation: colorBlendMode == 0 objects retain all other
    /// fields unchanged. The fix must not alter any decode behavior
    /// for these objects.
    func test_preservation_mode0_allFieldsIntact() throws {
        let json = """
        {
          "id": 417,
          "name": "背景",
          "image": "models/m_bg.json",
          "size": "4200 2500",
          "origin": "1920 1080",
          "color": "0.8 0.6 0.4",
          "alpha": 0.75,
          "colorBlendMode": 0,
          "fullscreen": true,
          "brightness": 1.5
        }
        """

        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))

        XCTAssertEqual(obj.id, 417)
        XCTAssertEqual(obj.name, "背景")
        XCTAssertEqual(obj.colorBlendMode, 0,
            "colorBlendMode == 0 → no injection. This object's "
            + "loadedEffects must be byte-identical pre/post fix.")
        XCTAssertEqual(obj.color.x, 0.8, accuracy: 0.001)
        XCTAssertEqual(obj.color.y, 0.6, accuracy: 0.001)
        XCTAssertEqual(obj.color.z, 0.4, accuracy: 0.001)
        XCTAssertEqual(obj.alpha, 0.75, accuracy: 0.001)
        XCTAssertEqual(obj.fullscreen, true)
        XCTAssertEqual(obj.brightness, 1.5, accuracy: 0.001)
    }

    /// Preservation: objects with effects declared in scene.json AND
    /// colorBlendMode == 0 must not get a synthetic effectpassthrough
    /// appended. The existing effects array is untouched.
    func test_preservation_mode0_withDeclaredEffects_noInjection() throws {
        // Object with effects but colorBlendMode == 0
        let json = """
        {
          "id": 512,
          "name": "人物发型2",
          "image": "models/m_hair.json",
          "size": "4200 2500",
          "origin": "2003.4 1088.7",
          "colorBlendMode": 0,
          "effects": [
            {
              "file": "effects/blur/effect.json",
              "id": 1,
              "visible": true
            }
          ]
        }
        """

        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))

        XCTAssertEqual(obj.colorBlendMode, 0)
        // The object has declared effects — these must pass through
        // loadEffects unchanged. No synthetic effectpassthrough appended.
        XCTAssertNotNil(obj.effects)
        XCTAssertEqual(obj.effects?.count, 1,
            "Object with colorBlendMode=0 and 1 declared effect must "
            + "retain exactly 1 effect post-fix. The injection gate "
            + "`if obj.colorBlendMode != 0` ensures zero synthetic "
            + "effects are appended for mode-0 objects.")
        XCTAssertEqual(obj.effects?[0].file, "effects/blur/effect.json")
    }

    /// Preservation: multiple effects + colorBlendMode == 0.
    /// Verifies the effects array count is preserved exactly.
    func test_preservation_mode0_multipleEffects_countPreserved() throws {
        let json = """
        {
          "id": 296,
          "name": "前花",
          "image": "models/m_flower.json",
          "size": "651 1247",
          "colorBlendMode": 0,
          "effects": [
            {"file": "effects/blur/effect.json", "id": 1, "visible": true},
            {"file": "effects/glow/effect.json", "id": 2, "visible": true},
            {"file": "effects/shake/effect.json", "id": 3, "visible": true}
          ]
        }
        """

        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))

        XCTAssertEqual(obj.colorBlendMode, 0)
        XCTAssertEqual(obj.effects?.count, 3,
            "Object with colorBlendMode=0 and 3 declared effects must "
            + "retain exactly 3 effects. No synthetic effectpassthrough "
            + "appended. Post-fix loadedEffects.count must equal "
            + "pre-fix loadedEffects.count for all mode-0 objects.")
    }

    /// Preservation: colorBlendMode == 0 with NO effects declared.
    /// The effects array is nil/empty — must stay that way.
    func test_preservation_mode0_noEffects_staysEmpty() throws {
        let json = """
        {
          "id": 770,
          "name": "提示框2",
          "image": "models/m_prompt.json",
          "size": "2492 1327",
          "colorBlendMode": 0
        }
        """

        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))

        XCTAssertEqual(obj.colorBlendMode, 0)
        // effects is nil (not declared in scene.json)
        XCTAssertNil(obj.effects,
            "Object with colorBlendMode=0 and no declared effects "
            + "must have nil effects array. The injection gate "
            + "ensures no synthetic effect is created for mode-0.")
    }

    // MARK: - Property 2 parametric: random colorBlendMode == 0 objects

    /// Property-based style: generate multiple objects with varying
    /// configurations but all with colorBlendMode == 0. Verify the
    /// injection-relevant field is always 0.
    func test_preservation_parametric_variousMode0Objects() throws {
        let fixtures: [(id: Int, hasEffects: Bool, effectCount: Int)] = [
            (1, false, 0),
            (2, true, 1),
            (3, true, 5),
            (4, false, 0),
            (5, true, 2),
            (6, true, 10),
            (7, false, 0),
            (8, true, 3),
        ]

        for fixture in fixtures {
            var effectsJSON = ""
            if fixture.hasEffects {
                let effects = (0..<fixture.effectCount).map { i in
                    "{\"file\": \"effects/e\(i)/effect.json\", \"id\": \(i), \"visible\": true}"
                }
                effectsJSON = ", \"effects\": [\(effects.joined(separator: ","))]"
            }

            let json = """
            {
              "id": \(fixture.id),
              "name": "parametric-\(fixture.id)",
              "image": "models/test.json",
              "colorBlendMode": 0\(effectsJSON)
            }
            """

            let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))

            XCTAssertEqual(obj.colorBlendMode, 0,
                "Parametric fixture id=\(fixture.id): colorBlendMode "
                + "must be 0 — injection gate never fires.")

            if fixture.hasEffects {
                XCTAssertEqual(obj.effects?.count, fixture.effectCount,
                    "Parametric fixture id=\(fixture.id): declared "
                    + "effects count must be preserved exactly at "
                    + "\(fixture.effectCount). No synthetic append.")
            } else {
                XCTAssertNil(obj.effects,
                    "Parametric fixture id=\(fixture.id): no declared "
                    + "effects → nil. No synthetic creation.")
            }
        }
    }

    private func verifyDefaultLayers(count: Int, explicit: Bool) throws {
        for id in 1...count {
            var fields: [String: Any] = ["id": id, "name": "Layer \(id)", "image": "models/layer.json"]
            if explicit { fields["colorBlendMode"] = 0 }
            let data = try JSONSerialization.data(withJSONObject: fields)
            let object = try JSONDecoder().decode(WESceneObject.self, from: data)
            XCTAssertEqual(object.colorBlendMode, 0)
            XCTAssertNil(object.effects)
        }
    }

    func testDefaultForLayersWithoutBlendMode() throws {
        try verifyDefaultLayers(count: 15, explicit: false)
    }

    func testExplicitZeroDoesNotCreateEffects() throws {
        try verifyDefaultLayers(count: 13, explicit: true)
    }

    // MARK: - Encode roundtrip preservation

    /// Preservation: WESceneObject encode/decode roundtrip for
    /// colorBlendMode == 0 must not emit the field (kde convention:
    /// default values are omitted from serialization).
    func test_preservation_encodeRoundtrip_mode0_omitsField() throws {
        let json = """
        {
          "id": 999,
          "name": "roundtrip-test",
          "image": "models/test.json",
          "colorBlendMode": 0
        }
        """

        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))
        XCTAssertEqual(obj.colorBlendMode, 0)

        // Encode back
        let encoded = try JSONEncoder().encode(obj)
        let dict = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]

        // colorBlendMode == 0 should be OMITTED from encoded output
        // (per WESceneObject.swift encode: `if colorBlendMode != 0 { encode }`)
        XCTAssertNil(dict?["colorBlendMode"],
            "colorBlendMode == 0 must be omitted from encoded JSON "
            + "(kde convention: default values not serialized). "
            + "This ensures roundtrip preservation for mode-0 objects.")
    }

    /// Preservation: WESceneObject encode/decode roundtrip for
    /// colorBlendMode != 0 DOES emit the field.
    func test_preservation_encodeRoundtrip_modeNonZero_emitsField() throws {
        let json = """
        {
          "id": 526,
          "name": "光",
          "image": "models/test.json",
          "colorBlendMode": 31
        }
        """

        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))
        XCTAssertEqual(obj.colorBlendMode, 31)

        let encoded = try JSONEncoder().encode(obj)
        let dict = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]

        // colorBlendMode != 0 MUST be present in encoded output
        XCTAssertEqual(dict?["colorBlendMode"] as? Int, 31,
            "colorBlendMode != 0 must be preserved in encoded JSON "
            + "so downstream consumers (effectpassthrough injection) "
            + "can read it.")
    }
}
