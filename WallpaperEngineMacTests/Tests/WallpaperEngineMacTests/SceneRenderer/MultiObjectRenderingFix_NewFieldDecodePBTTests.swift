//
//  MultiObjectRenderingFix_NewFieldDecodePBTTests.swift
//  WallpaperEngineMacTests
//
//  Property 4 fix-slice PBT for
//  scene-3219908811-multi-object-rendering-fix (tasks.md Task 3.10).
//
//  -----------------------------------------------------------------
//  EXPECTED ON UNFIXED HEAD `63c1d0b`: every test in this file is
//  gated behind `#if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED` and
//  compiles out — Task 2 PBT runs cleanly without these.
//
//  EXPECTED AFTER COMMIT 1 (this commit): gate flag flips on via
//  `Package.swift` testTarget swiftSettings; runtime assertions
//  validate that the new decoder fields (color / colorBlendMode /
//  fullscreen / brightness) roundtrip across all kde-supported
//  scene.json schema shapes per design.md §"Correctness Properties"
//  Property 4 (fix slice) + design.md §"Pre-Pipeline Alignment
//  Table" rows scene.json `color` / `colorBlendMode` / `fullscreen`
//  / `brightness`.
//  -----------------------------------------------------------------
//
//  Validates:
//  - Property 4 fix slice — decoder roundtrip for the four new fields
//    across schema variants (string "r g b", animation-object,
//    {value} wrapper, scalar, integer, bool, missing-defaults)
//  - design.md alignment-table rows scene.json `color` /
//    `colorBlendMode` / `fullscreen` / `brightness` (🔴 broken →
//    ✅ aligned)
//
//  Mirrors catsout/wallpaper-scene-renderer/src/wpscene/
//  WPImageObject.h:64-72 (defaults: color={1,1,1}, colorBlendMode=0,
//  fullscreen=false, brightness=1.0) and the FromJson decoder at
//  WPImageObject.cpp:148-172.
//

import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

final class MultiObjectRenderingFix_NewFieldDecodePBTTests: XCTestCase {

    /// Mirrors `MultiObjectRenderingFix_AlphaDecodePreservationTests.minimalObjectJSON`
    /// (intentionally not shared — each test file builds its own minimal
    /// JSON helper to keep file-level coupling out of the test harness).
    private func minimalObjectJSON(extra: String) -> Data {
        let s = "{\"id\":1,\(extra)}"
        return Data(s.utf8)
    }

    #if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED

    // MARK: - Property 4 fix slice — `color` field schema variants

    /// `color` as a 3-component string `"r g b"` (the form 526/622 use).
    /// Mirrors kde NLOHMANN auto-binding for `std::array<float, 3> color`.
    func test_P4_color_directString_resolvesToVec3() {
        let rGen = Gen<Int>.int(in: 0...100).map { Float($0) / 100.0 }
        let gGen = Gen<Int>.int(in: 0...100).map { Float($0) / 100.0 }
        let bGen = Gen<Int>.int(in: 0...100).map { Float($0) / 100.0 }
        forAllXCT(rGen.zip(gGen).zip(bGen), iterations: 100) { nested in
            let ((r, g), b) = nested
            // %.5f keeps the JSON encoded value within decoder tolerance.
            let extra = String(format: "\"color\":\"%.5f %.5f %.5f\"", r, g, b)
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.color.x, r, accuracy: 1e-4,
                "color \"r=\(r) g=\(g) b=\(b)\" must decode .x=\(r), got \(obj.color.x)")
            XCTAssertEqual(obj.color.y, g, accuracy: 1e-4,
                "color \"r=\(r) g=\(g) b=\(b)\" must decode .y=\(g), got \(obj.color.y)")
            XCTAssertEqual(obj.color.z, b, accuracy: 1e-4,
                "color \"r=\(r) g=\(g) b=\(b)\" must decode .z=\(b), got \(obj.color.z)")
        }
    }

    /// `color` as `{value: "r g b"}` wrapped — mirrors WE editor user-property
    /// binding shape (existing pattern from `decodeStringOrWrapped`).
    func test_P4_color_wrappedValue_resolvesToVec3() throws {
        let extra = "\"color\":{\"value\":\"0.40000 0.50000 0.60000\"}"
        let json = self.minimalObjectJSON(extra: extra)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.color.x, 0.4, accuracy: 1e-4)
        XCTAssertEqual(obj.color.y, 0.5, accuracy: 1e-4)
        XCTAssertEqual(obj.color.z, 0.6, accuracy: 1e-4)
    }

    /// `color` as `{user: "...", value: "r g b"}` — full WE editor user-
    /// property binding shape.
    func test_P4_color_userBinding_resolvesToVec3() throws {
        let extra = "\"color\":{\"user\":\"customColor\",\"value\":\"0.10000 0.20000 0.30000\"}"
        let json = self.minimalObjectJSON(extra: extra)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.color.x, 0.1, accuracy: 1e-4)
        XCTAssertEqual(obj.color.y, 0.2, accuracy: 1e-4)
        XCTAssertEqual(obj.color.z, 0.3, accuracy: 1e-4)
    }

    /// `color` missing → kde default `(1, 1, 1)`.
    /// Property 2 + Property 4 cross-coverage.
    func test_P4_color_missing_defaultsToOne() throws {
        let json = Data("{\"id\":1}".utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.color, SIMD3<Float>(1, 1, 1),
            "missing color must default to kde (1, 1, 1) per WPImageObject.h:69")
    }

    /// id=526 「光」 concrete fixture — Phase 0 R1 evidence.
    /// Decisive guard against PBT generator drift.
    func test_P4_color_id526_concreteFixture_resolvesToPinkPurple() throws {
        let extra = "\"color\":\"1.00000 0.75686 0.98824\""
        let json = self.minimalObjectJSON(extra: extra)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.color.x, 1.0, accuracy: 1e-4,
            "id=526 fixture color.x must be 1.0 per Phase 0 R1 scene.pkg decode")
        XCTAssertEqual(obj.color.y, 0.7568627, accuracy: 1e-4,
            "id=526 fixture color.y must be 0.7568627 per Phase 0 R1 scene.pkg decode")
        XCTAssertEqual(obj.color.z, 0.9882353, accuracy: 1e-4,
            "id=526 fixture color.z must be 0.9882353 per Phase 0 R1 scene.pkg decode")
    }

    // MARK: - Property 4 fix slice — `colorBlendMode` field

    /// `colorBlendMode` as integer — kde scalar shape.
    func test_P4_colorBlendMode_directInt_roundtrip() {
        let modeGen = Gen<Int>.int(in: 0...64)
        forAllXCT(modeGen, iterations: 100) { mode in
            let extra = "\"colorBlendMode\":\(mode)"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.colorBlendMode, mode,
                "colorBlendMode=\(mode) must roundtrip; got \(obj.colorBlendMode)")
        }
    }

    /// `colorBlendMode` missing → kde default 0.
    func test_P4_colorBlendMode_missing_defaultsToZero() throws {
        let json = Data("{\"id\":1}".utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.colorBlendMode, 0,
            "missing colorBlendMode must default to kde 0 per WPImageObject.h:70")
    }

    /// id=526 「光」 concrete fixture: colorBlendMode=31 per Phase 0 R1.
    func test_P4_colorBlendMode_id526_concreteFixture_is31() throws {
        let extra = "\"colorBlendMode\":31"
        let json = self.minimalObjectJSON(extra: extra)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.colorBlendMode, 31,
            "id=526 fixture colorBlendMode must be 31 per Phase 0 R1 scene.pkg decode")
    }

    // MARK: - Property 4 fix slice — `fullscreen` field

    func test_P4_fullscreen_directBool_roundtrip() throws {
        let jsonTrue = self.minimalObjectJSON(extra: "\"fullscreen\":true")
        let objTrue = try JSONDecoder().decode(WESceneObject.self, from: jsonTrue)
        XCTAssertTrue(objTrue.fullscreen, "fullscreen=true must roundtrip")

        let jsonFalse = self.minimalObjectJSON(extra: "\"fullscreen\":false")
        let objFalse = try JSONDecoder().decode(WESceneObject.self, from: jsonFalse)
        XCTAssertFalse(objFalse.fullscreen, "fullscreen=false must roundtrip")
    }

    func test_P4_fullscreen_missing_defaultsToFalse() throws {
        let json = Data("{\"id\":1}".utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertFalse(obj.fullscreen,
            "missing fullscreen must default to kde false per WPImageObject.h:73")
    }

    // MARK: - Property 4 fix slice — `brightness` field

    func test_P4_brightness_directFloat_roundtrip() {
        let bGen = Gen<Int>.int(in: 0...500).map { Float($0) / 100.0 }
        forAllXCT(bGen, iterations: 100) { b in
            let extra = String(format: "\"brightness\":%.5f", b)
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.brightness, b, accuracy: 1e-4,
                "brightness=\(b) must roundtrip; got \(obj.brightness)")
        }
    }

    func test_P4_brightness_missing_defaultsToOne() throws {
        let json = Data("{\"id\":1}".utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.brightness, 1.0,
            "missing brightness must default to kde 1.0 per WPImageObject.h:72")
    }

    /// `brightness` as `{user, value: scalar}` — wrapped form via existing
    /// `decodeFloatOrWrapped` helper.
    func test_P4_brightness_userBinding_resolvesToScalar() throws {
        let extra = "\"brightness\":{\"user\":\"customBright\",\"value\":2.5}"
        let json = self.minimalObjectJSON(extra: extra)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.brightness, 2.5, accuracy: 1e-4)
    }

    // MARK: - Cross-field — full id=526 fixture

    /// All four new fields combined — id=526 「光」 full Phase 0 R1 fixture.
    /// This is the layer-1 scene-json-side counterexample-resolution gate
    /// for Task 1's bug-condition test (Property 1 layer 1).
    func test_P4_id526_full_fixture_allFieldsResolveCorrectly() throws {
        let extra = """
        "name":"光",\
        "image":"models/solid_instance_model_ca864720.json",\
        "color":"1.00000 0.75686 0.98824",\
        "alpha":{"animation":"animationId-id526","value":0.25,"magic":true},\
        "colorBlendMode":31,\
        "size":"3840.00000 2160.00000",\
        "origin":"1910.44775 1077.84277 -0.00012"
        """
        let s = "{\"id\":526,\(extra)}"
        let json = Data(s.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.id, 526)
        XCTAssertEqual(obj.color.x, 1.0, accuracy: 1e-4)
        XCTAssertEqual(obj.color.y, 0.7568627, accuracy: 1e-4)
        XCTAssertEqual(obj.color.z, 0.9882353, accuracy: 1e-4)
        XCTAssertEqual(obj.alpha, 0.25, accuracy: 1e-6)
        XCTAssertEqual(obj.colorBlendMode, 31)
        XCTAssertFalse(obj.fullscreen,
            "id=526 has no scene.json `fullscreen` field — kde default false expected")
        XCTAssertEqual(obj.brightness, 1.0,
            "id=526 has no scene.json `brightness` field — kde default 1.0 expected")
    }

    /// id=386 「部件」 concrete fixture (Phase 0 R1 evidence).
    /// Exercises the all-zero-color corner with scalar alpha + missing
    /// colorBlendMode (defaults to 0).
    func test_P4_id386_full_fixture_allFieldsResolveCorrectly() throws {
        let extra = """
        "name":"部件",\
        "color":"0.00000 0.00000 0.00000",\
        "alpha":0.1
        """
        let s = "{\"id\":386,\(extra)}"
        let json = Data(s.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.id, 386)
        XCTAssertEqual(obj.color.x, 0.0, accuracy: 1e-6)
        XCTAssertEqual(obj.color.y, 0.0, accuracy: 1e-6)
        XCTAssertEqual(obj.color.z, 0.0, accuracy: 1e-6)
        XCTAssertEqual(obj.alpha, 0.1, accuracy: 1e-6)
        XCTAssertEqual(obj.colorBlendMode, 0,
            "id=386 has no scene.json `colorBlendMode` — kde default 0 expected")
    }

    // MARK: - Property 2 cross-coverage — non-bug-condition objects unchanged

    /// Verifies preservation: an object with NO color/alpha/colorBlendMode
    /// declarations decodes to all-defaults — so Phase 2 renderer-side
    /// `materialContext.color4 = (color × alpha) = (1,1,1,1)` will be
    /// byte-identical to today's hard-coded `(1,1,1,1)`.
    func test_P2_objectWithoutOverrides_allFieldsDefault() throws {
        let extra = """
        "name":"chain-5-character-part",\
        "size":"4200.00000 2500.00000"
        """
        let s = "{\"id\":469,\(extra)}"
        let json = Data(s.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.color, SIMD3<Float>(1, 1, 1))
        XCTAssertEqual(obj.alpha, 1.0)
        XCTAssertEqual(obj.colorBlendMode, 0)
        XCTAssertFalse(obj.fullscreen)
        XCTAssertEqual(obj.brightness, 1.0)
    }

    #else

    /// Sentinel — file always has at least one runnable test. On UNFIXED
    /// HEAD this is the only test in the file; once the gate flips it
    /// joins the gated suite.
    func test_gate_isOff_onUnfixedHead() {
        // No-op. Documents the gating behavior.
    }

    #endif
}
