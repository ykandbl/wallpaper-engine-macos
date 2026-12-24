//
//  SceneUserPropertyVisibleBinding_PreservationTests.swift
//  WallpaperEngineMacTests
//
//  Preservation property tests for
//  scene-user-property-visible-binding-fix (tasks.md Task 2).
//
//  -----------------------------------------------------------------
//  EXPECTED ON UNFIXED HEAD `c29b1b6`: every test in this file
//  COMPILES + PASSES (the gated `visibleUserPropertyName == nil`
//  assertions are excluded by `#if … #endif`; everything else
//  validates today's behavior). These are preservation baselines —
//  they encode behavior that the existing decoder already exhibits
//  and that Commit 1 (decoder additions) MUST NOT regress (byte-
//  additive guarantee — design.md §"Single-Variable Plan" Commit 1
//  row "What it does NOT do").
//
//  Re-run after Commit 1 lands (Task 3.11 verification gate) to
//  confirm no regression — the gated assertions newly activate and
//  must also pass.
//  Re-run after Commit 2 lands (Task 4.7 verification gate) to
//  confirm no regression.
//  -----------------------------------------------------------------
//
//  Scope of THIS file (the spec-unique preservation contribution):
//  ============================================================
//
//  Property 2 (preservation — design.md §"Correctness Properties"):
//  for any scene object O whose `visible` shape is NOT the user-
//  bound `{user, value}` form (i.e., static bool, wrapped
//  `{value: ...}` without `user` key, missing field, or other
//  shape), the fixed pipeline produces byte-identical visibility
//  resolution to today.
//
//  Property 4 (default-when-store-empty — design.md §"Correctness
//  Properties"): for any user-bound visible object O, when
//  `WEPropertyStore[wpId][P]` is absent, the resolver SHALL fall
//  back to the static fallback. This is asserted at the decoder
//  level here (the static fallback is preserved on
//  `obj.visible: Bool`); the runtime resolver-helper assertion is
//  deferred to Task 4.7 because `SceneRenderer` is NOT in the SPM
//  test harness (see file header of
//  `SceneUserPropertyVisibleBinding_BugConditionTests.swift`).
//
//  Property 5 (zero overhead — design.md §"Correctness Properties"):
//  with NO `-visibilityResolveDumpEnabled` flag set, no
//  `[VisibilityResolveDiag]` log lines emit. Cannot be a unit test
//  (requires running app + log capture + the AppKit-coupled
//  `SceneRenderer.swift`). Documented as a `// MARK: - Property 5`
//  block; verified at Task 4.10 manual launch verification.
//
//  Validates:
//    - design.md §"Correctness Properties" Property 2 (preservation
//      — static + wrapped `visible` shapes byte-identical)
//    - design.md §"Correctness Properties" Property 4 (decoder-side
//      default-when-store-empty preserves static fallback on
//      `obj.visible`)
//    - design.md §"Correctness Properties" Property 5 (manual gate —
//      zero overhead default)
//    - tasks.md Task 2 PBT scope + Task 4.10 manual Property 5 gate
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/
//  Parsers/UserSettingParser.cpp:111-118 (`runtime ?? fallback`
//  resolution semantics — when properties.find(source) ==
//  properties.end(), parser falls through to the static `value`
//  field).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class SceneUserPropertyVisibleBinding_PreservationTests: XCTestCase {

    // MARK: - JSON helpers

    /// Builds a minimal scene-object JSON containing only `id` plus
    /// the caller-supplied raw field literal. All other WESceneObject
    /// fields fall through to their decoder defaults.
    private func minimalObjectJSON(extra: String) -> Data {
        let s = "{\"id\":1,\(extra)}"
        return Data(s.utf8)
    }

    // MARK: - Property 2 — Static + wrapped visibility unchanged

    func test_P2_static_bool_decodesAsLiteral_andHasNoUserPropertyName() {
        forAllXCT(Gen<Bool>.bool, iterations: 200) { bv in
            let extra = "\"visible\":\(bv)"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.visible, bv,
                "static visible: \(bv) must decode as \(bv) — "
                + "preservation 2.x byte-identical to today"
            )
            #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.visibleUserPropertyName,
                "static visible: \(bv) (no `user` key) must produce "
                + "visibleUserPropertyName == nil — design.md "
                + "§\"Correctness Properties\" Property 2"
            )
            #endif
        }
    }

    func test_P2_wrapped_value_decodesAsInner_andHasNoUserPropertyName() {
        forAllXCT(Gen<Bool>.bool, iterations: 200) { bv in
            let extra = "\"visible\":{\"value\":\(bv)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.visible, bv,
                "wrapped visible: {value: \(bv)} (shape 2 — no `user` "
                + "key) must decode `obj.visible == \(bv)` via existing "
                + "extractBool recursion"
            )
            #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.visibleUserPropertyName,
                "wrapped visible: {value: \(bv)} (no `user` key) must "
                + "produce visibleUserPropertyName == nil"
            )
            #endif
        }
    }

    func test_P2_missing_visible_defaultsTrueAndNoUserPropertyName() throws {
        // Build a JSON object that does NOT declare `visible`.
        let json = Data("{\"id\":1,\"name\":\"sample\"}".utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(
            obj.visible, true,
            "missing visible field must decode as true — preservation"
        )
        #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
        XCTAssertNil(
            obj.visibleUserPropertyName,
            "missing visible field must produce visibleUserPropertyName == nil"
        )
        #endif
    }

    func test_P2_intAsBool_decodesAsBoolAndNoUserPropertyName() {
        let intGen = Gen<Int>.int(in: -10...10)
        forAllXCT(intGen, iterations: 100) { i in
            let extra = "\"visible\":\(i)"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.visible, i != 0,
                "visible: \(i) must decode as \(i != 0) — preservation "
                + "of existing `extractBool .int` arm"
            )
            #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.visibleUserPropertyName,
                "visible: \(i) (int, not object) must produce "
                + "visibleUserPropertyName == nil"
            )
            #endif
        }
    }

    /// Numeric 0/1 fallbacks are valid Bool-compatible user bindings. Keep the
    /// source name so runtime overrides continue to work instead of silently
    /// flattening the envelope to its authoring fallback.
    func test_P2_userBinding_with_int_valueRetainsPropertyName() {
        let intGen = Gen<Int>.int(in: 0...1)
        forAllXCT(intGen, iterations: 50) { i in
            let extra = "\"visible\":{\"user\":\"someProp\",\"value\":\(i)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.visible, i != 0,
                "user-bound shape with int value falls through to "
                + "wrapped-extract: obj.visible == \(i != 0)"
            )
            #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
            XCTAssertEqual(obj.visibleUserPropertyName, "someProp")
            XCTAssertTrue(obj.visibilityRule.resolve(
                overrides: ["someProp": .double(1)]
            ))
            XCTAssertFalse(obj.visibilityRule.resolve(
                overrides: ["someProp": .double(0)]
            ))
            #endif
        }
    }

    // MARK: - Property 4 — Default-when-store-empty (decoder slice)

    func test_P4_userBinding_staticFallback_preservedOnObjVisible() {
        let propnameGen = Gen<String>.string(
            alphabet: "abcdefghijklmnopqrstuvwxyz0123456789",
            length: 1...32
        )
        let staticGen = Gen<Bool>.bool
        forAllXCT(propnameGen.zip(staticGen), iterations: 200) { tuple in
            let (propname, staticFallback) = tuple
            let extra = "\"visible\":{\"user\":\"\(propname)\",\"value\":\(staticFallback)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.visible, staticFallback,
                "shape (3) {user: \"\(propname)\", value: "
                + "\(staticFallback)} must preserve obj.visible == "
                + "\(staticFallback) (static fallback) — Property 4 "
                + "decoder slice"
            )
            #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
            XCTAssertEqual(
                obj.visibleUserPropertyName, propname,
                "shape (3) must retain propname=\"\(propname)\" — "
                + "Property 1 decoder slice"
            )
            #endif
        }
    }

    /// Property 4: explicit `visible: true` (static) decodes
    /// byte-identical to missing-visible-default (which also falls
    /// back to `true`). Confirms the "declared kde-equivalent
    /// default" path produces the same `Bool` as the "missing field"
    /// path — the renderer cannot tell them apart at the
    /// `obj.visible: Bool` level.
    ///
    /// Validates: design.md §"Correctness Properties" Property 2 +
    /// Property 4 cross-consistency (decoder slice)
    func test_P4_explicitTrue_equalsMissingFieldDefault() throws {
        let jsonExplicit = Data("{\"id\":1,\"visible\":true}".utf8)
        let jsonMissing = Data("{\"id\":1}".utf8)
        let objExplicit = try JSONDecoder().decode(
            WESceneObject.self, from: jsonExplicit
        )
        let objMissing = try JSONDecoder().decode(
            WESceneObject.self, from: jsonMissing
        )
        XCTAssertEqual(
            objExplicit.visible, objMissing.visible,
            "explicit visible=true must equal missing-visible-default "
            + "true (byte-identity required for renderer-side branch "
            + "preservation)"
        )
        XCTAssertEqual(objExplicit.visible, true)
        #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
        XCTAssertNil(objExplicit.visibleUserPropertyName)
        XCTAssertNil(objMissing.visibleUserPropertyName)
        #endif
    }

    // MARK: - Property 5 — Diagnostic zero overhead (manual gate)
    //
    // Property 5 ("with NO `-visibilityResolveDumpEnabled` flag set,
    // no `[VisibilityResolveDiag]` log lines emit") is NOT a PBT —
    // it requires a running app + log capture, which is owned by
    // Task 4.10's manual verification:
    //
    //     pkill -f "Wallpaper Engine for macOS"; sleep 2


    // MARK: - Cross-property sanity

    func test_P2_P4_userBinding_staticFallback_byteIdenticalAcrossPropertyNames() {
        let propnameGen = Gen<String>.string(
            alphabet: "abcdefghijklmnopqrstuvwxyz",
            length: 4...16
        )
        forAllXCT(propnameGen, iterations: 100) { propname in
            let jsonTrue = Data(
                "{\"id\":1,\"visible\":{\"user\":\"\(propname)\",\"value\":true}}".utf8
            )
            let jsonFalse = Data(
                "{\"id\":1,\"visible\":{\"user\":\"\(propname)\",\"value\":false}}".utf8
            )
            let objTrue = try JSONDecoder().decode(
                WESceneObject.self, from: jsonTrue
            )
            let objFalse = try JSONDecoder().decode(
                WESceneObject.self, from: jsonFalse
            )
            XCTAssertEqual(objTrue.visible, true)
            XCTAssertEqual(objFalse.visible, false)
            #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
            XCTAssertEqual(objTrue.visibleUserPropertyName, propname)
            XCTAssertEqual(objFalse.visibleUserPropertyName, propname)
            #endif
        }
    }
}
