//
//  SceneUserPropertyVisibleBinding_BugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition exploration test for
//  scene-user-property-visible-binding-fix (tasks.md Task 1).
//
//  -----------------------------------------------------------------
//  ORIGINAL DESIGN INTENT (Task 1, written first): on UNFIXED HEAD
//  `c29b1b6` this file demonstrates the bug condition by gating the
//  layer-1 (decoder) and layer-2 (resolver-helper) assertions behind
//  the compile flag `SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED`.
//
//  References to `WESceneObject.visibleUserPropertyName` would each
//  yield
//      error: value of type 'WESceneObject' has no member
//             'visibleUserPropertyName'
//  on UNFIXED HEAD. The compile failure inside the `#if … #endif`
//  block is the static counterexample — same convention as
//  `MultiObjectRenderingFix_Color4DecodeBugConditionTests.swift`
//  from the predecessor spec
//  (`scene-3219908811-multi-object-rendering-fix`).
//
//  Task 3.7 (Commit 1) flips this to live code by adding
//      .define("SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED")
//  to `WallpaperEngineMacTests/Package.swift` testTarget
//  swiftSettings. At that point the runtime layer-1 assertions
//  execute and Property 1 (decoder slice) validates per design.md
//  §"Correctness Properties" Property 1.
//
//  Layer-2 (`SceneRenderer.resolveUserPropertyBool(name:)`) cannot
//  be unit-tested here because `SceneRenderer.swift` lives in the
//  AppKit/Metal-coupled `Wallpaper Engine for macOS/Services/Scene/`
//  directory and is intentionally NOT compiled into the SPM test
//  harness (see `WallpaperEngineMacTests/Package.swift` header).
//  Layer-2 verification happens via Task 4.8 Tier 1
//  `[VisibilityResolveDiag]` against the running app + Task 4.9
//  user visual judgement (project convention — only completion standard).
//
//  Layer 3 (renderer per-frame visibility gate at
//  `SceneRenderer.swift:380`) is documented as a `// MARK: - Layer 3`
//  block; it is also production-side verified at Task 4.8 + 4.9.
//
//  The non-gated assertions in this file (id parse + raw-dictionary
//  fixture sanity) compile + run on UNFIXED HEAD `c29b1b6` and
//  serve as a regression guard against the test rig itself drifting.
//  -----------------------------------------------------------------
//
//  Validates:
//    - bugfix.md §1 Symptom (3219908811 id=770 「提示框2」 renders
//      despite `fontcolorff4848bigbpromptbox` toggle OFF)
//    - bugfix.md §2 Bug Condition C(X) — decoder flattens
//      `visible: {user, value}` to static fallback, discards `user`
//      key
//    - bugfix.md §3 Expected Behavior Y (decoder retains property
//      name; renderer per-frame gate consults user-property store)
//    - design.md §"Bug Condition" `isBugCondition(O, store)`
//      predicate
//    - design.md §"Hypothesized Root Cause" item 1 (decoder discards
//      the `user` key beyond diagnostic)
//    - design.md §"Correctness Properties" Property 1
//      (per-frame visibility gate consults `userPropertyOverrides`
//       — layer-1 decoder slice asserted here, layer-2 deferred to
//       Task 4.8)
//    - design.md §"Unit Tests" — concrete fixture A (id=770) +
//      shape (3) `{user, value}` with Bool value
//
//  Phase 0 baseline evidence (already collected — do NOT redo):
//    - id=770 「提示框2」: scene.json declares
//      `visible: {"user": "fontcolorff4848bigbpromptbox", "value": true}`
//      (predecessor spec done.md §10.4 + bugfix.md §1.1)
//    - `~/Library/Application Support/org.openwallpaperengine.mac/
//      wallpaper-properties.json` persists
//      `{"3219908811": {"fontcolorff4848bigbpromptbox": false}}`
//    - Pre-fix `[ObjVisibleDiag]` line for 770 surfaces
//      `rawShape=userBinding(propname=fontcolorff4848bigbpromptbox,
//                            value=true) resolved=true
//       path=wrappedExtract`
//    - Visual: prompt-box renders despite property OFF (bug
//      reproduces)
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/
//  Parsers/UserSettingParser.cpp:33-49 (`{user, value}` shape
//  resolution — extracts `user` key as property name source).
//
//  kde-wallpaper-plugin-ref is NOT canonical here:
//  WPImageObject.cpp:139 is bare-bool NOWARN decode that silently
//  fails on object shape (design.md §"Pre-Pipeline Alignment Table"
//  row "`visible` decode shape coverage").
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class SceneUserPropertyVisibleBinding_BugConditionTests: XCTestCase {

    // MARK: - Synthetic fixtures (Phase 0 baseline evidence)

    private static let id770JSON: String = """
    {
      "id": 770,
      "name": "提示框2",
      "image": "models/promptbox.json",
      "visible": {"user": "fontcolorff4848bigbpromptbox", "value": true}
    }
    """

    /// Synthetic scene.json fragment for shape (3) with `value: false`.
    /// Distinguishing test from id=770: the static fallback is itself
    /// `false`, exercising the decoder's "user-bound + falsy fallback"
    /// branch.
    private static let id770FalseStaticJSON: String = """
    {
      "id": 770,
      "name": "提示框2-falseStatic",
      "image": "models/promptbox.json",
      "visible": {"user": "fontcolorff4848bigbpromptbox", "value": false}
    }
    """

    // MARK: - Layer 1 — Decoder (Property 1 layer-1 slice)

    func test_layer1_decoder_id770_userBinding_retainsPropertyName() throws {
        let data = Data(Self.id770JSON.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: data)

        // Sanity: id parsed (runs on UNFIXED HEAD).
        XCTAssertEqual(obj.id, 770, "id=770 fixture must roundtrip id")

        // Sanity: existing `visible: Bool` decode still produces the
        // static fallback `true` — preserves today's behavior on
        // UNFIXED HEAD AND post-Commit 1 (commit 1 is byte-additive).
        XCTAssertEqual(
            obj.visible, true,
            "id=770 visible static fallback must decode as true — "
            + "design.md §\"Bug Condition\" Examples row id=770. "
            + "If FAIL, the existing extractBool recursion does NOT "
            + "match the {user, value} shape's `value` key."
        )

        #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
        // === LAYER-1 BUG CONDITION ASSERTION (Property 1 layer-1 slice) ===
        //
        // Counterexample format on UNFIXED code:
        //   "id=770 expected visibleUserPropertyName=
        //      \"fontcolorff4848bigbpromptbox\" actual=<does not
        //    compile / equals nil>"
        //
        // The compile failure on UNFIXED HEAD is the actual signal
        // (see file header). The runtime assertions below execute
        // once Task 3 (commit 1) lands.
        XCTAssertEqual(
            obj.visibleUserPropertyName, "fontcolorff4848bigbpromptbox",
            "id=770 visibleUserPropertyName expected "
            + "\"fontcolorff4848bigbpromptbox\", got "
            + "\(obj.visibleUserPropertyName ?? "nil"). "
            + "Phase 0 baseline: scene.json declares "
            + "visible={user: \"fontcolorff4848bigbpromptbox\", "
            + "value: true}. Bug: decoder discards `user` key beyond "
            + "[ObjVisibleDiag] classification — design.md "
            + "§\"Hypothesized Root Cause\" item 1."
        )
        #endif
    }

    func test_layer1_decoder_userBinding_falseStaticFallback_retainsPropertyName() throws {
        let data = Data(Self.id770FalseStaticJSON.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(obj.id, 770)
        XCTAssertEqual(
            obj.visible, false,
            "user-bound visible with static fallback `false` must "
            + "decode `obj.visible == false` (the static fallback). "
            + "Runtime resolution against the user-property store is "
            + "the renderer's job at the per-frame visibility gate "
            + "(commit 2)."
        )

        #if SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
        XCTAssertEqual(
            obj.visibleUserPropertyName, "fontcolorff4848bigbpromptbox",
            "user-bound visible with static fallback `false` must "
            + "still retain the property name; got "
            + "\(obj.visibleUserPropertyName ?? "nil")"
        )
        #endif
    }

    /// Sanity: confirm the synthetic fixture JSON parses as plain
    /// dictionaries (does not rely on the
    /// `WESceneObject.visibleUserPropertyName` field accessor).
    ///
    /// This test compiles AND passes on UNFIXED HEAD `c29b1b6` —
    /// it serves as a regression guard so a future test-rig refactor
    /// that breaks JSON decoding entirely still surfaces a localized
    /// failure rather than masking the layer-1 compile signal.
    func test_fixtures_parseAsRawDictionaries() throws {
        let data770 = Data(Self.id770JSON.utf8)
        let dict770 = try JSONSerialization.jsonObject(with: data770) as? [String: Any]
        XCTAssertNotNil(dict770)
        XCTAssertEqual(dict770?["id"] as? Int, 770)
        XCTAssertEqual(dict770?["name"] as? String, "提示框2")
        if let visible = dict770?["visible"] as? [String: Any] {
            XCTAssertEqual(
                visible["user"] as? String, "fontcolorff4848bigbpromptbox",
                "id=770 fixture must carry `user` key — Phase 0 baseline"
            )
            XCTAssertEqual(
                visible["value"] as? Bool, true,
                "id=770 fixture must carry `value: true` — static fallback"
            )
        } else {
            XCTFail("id=770 visible must parse as nested dict")
        }
    }



    // MARK: - Layer 3 — Renderer per-frame visibility gate (production-side only)
    //
    // Property 1 (layer-3): at SceneRenderer.swift:380, the per-frame
    // visibility gate replacement
    //
    //     let resolvedVisible: Bool
    //     if let propName = obj.visibleUserPropertyName {
    //         resolvedVisible = resolveUserPropertyBool(name: propName)
    //                           ?? obj.visible
    //         ...
    //     } else {
    //         resolvedVisible = obj.visible
    //     }
    //     guard resolvedVisible else { continue }
    //
    // mirrors linux-wallpaperengine-ref UserSettingParser.cpp:111-118
    // resolution semantics (`runtime ?? fallback`).
    //
    // Why this is NOT a unit test:
    //   - The gate sits inside the per-frame `draw(in:)` loop on
    //     `SceneRenderer` (AppKit/Metal-coupled, NOT in SPM target).
    //   - Verification requires watching the rendered scene change
    //     in response to a property toggle.
    //
    // Production-side verification (project convention visual gate):
    //   - Task 4.9 toggle dance — user toggles
    //     `fontcolorff4848bigbpromptbox` ON / OFF in Wallpaper
    //     Properties UI; agent observes 770 prompt-box appearing /
    //     disappearing without scene reload.
    //   - Property 3 (roundtrip) is the visual signal that the gate
    //     consults `userPropertyOverrides` per frame, not at decode
    //     time — see design.md §"Correctness Properties" Property 3.
}
