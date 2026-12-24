//
//  SceneColorUserBinding_BugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition exploration test for
//  scene-color-user-binding-fix (tasks.md Task 1).
//
//  -----------------------------------------------------------------
//  ORIGINAL DESIGN INTENT (Task 1, written first): on UNFIXED HEAD
//  this file demonstrates the bug condition by gating the layer-1
//  (decoder) and layer-2 (resolver-helper) assertions behind the
//  compile flag `SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED`.
//
//  References to `WESceneObject.colorUserPropertyName` would each
//  yield
//      error: value of type 'WESceneObject' has no member
//             'colorUserPropertyName'
//  on UNFIXED HEAD (post predecessor visible-binding merge,
//  pre-this-spec). The compile failure inside the `#if … #endif`
//  block is the static counterexample — same convention as
//  `SceneUserPropertyVisibleBinding_BugConditionTests.swift` from
//  the predecessor spec
//  (`scene-user-property-visible-binding-fix-shipped-with-followups`).
//
//  Task 3.7 (Commit 1) flips this to live code by adding
//      .define("SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED")
//  to `WallpaperEngineMacTests/Package.swift` testTarget
//  swiftSettings. At that point the runtime layer-1 assertions
//  execute and Property 1 (decoder slice) validates per design.md
//  §"Correctness Properties" Property 1.
//
//  Layer-2 (`SceneRenderer.resolveUserPropertyColor(name:)`) cannot
//  be unit-tested here because `SceneRenderer.swift` lives in the
//  AppKit/Metal-coupled `Wallpaper Engine for macOS/Services/Scene/`
//  directory and is intentionally NOT compiled into the SPM test
//  harness (see `WallpaperEngineMacTests/Package.swift` header).
//  Layer-2 verification happens via Task 4.8 Tier 1
//  `[ColorResolveDiag]` against the running app + Task 4.9 user
//  visual judgement (project convention — only completion standard).
//
//  Layer 3 (renderer per-frame `perObjectColor4` construction at
//  `SceneRenderer.swift:680`) is documented as a `// MARK: - Layer 3`
//  block; it is also production-side verified at Task 4.8 + 4.9.
//
//  The non-gated assertions in this file (id parse + raw-dictionary
//  fixture sanity + existing `obj.color: SIMD3<Float>` static-
//  fallback decode) compile + run on UNFIXED HEAD and serve as a
//  regression guard against the test rig itself drifting.
//  -----------------------------------------------------------------
//
//  Validates:
//    - bugfix.md §1 Symptom (3219908811 + 3233141951 user-bound
//      color objects render their static fallback regardless of
//      Wallpaper Properties color picker selection — 21 audit hits
//      per predecessor visible-binding spec phase0-audit.md row
//      "color: {user, value}")
//    - bugfix.md §2 Bug Condition C(X) — decoder flattens
//      `color: {user, value}` to static fallback `obj.color:
//      SIMD3<Float>`, discards `user` key entirely (no diagnostic
//      capture today; even less than `visible` had via
//      `[ObjVisibleDiag]` propname classification)
//    - bugfix.md §3 Expected Behavior Y (decoder retains property
//      name; renderer per-frame `perObjectColor4` construction
//      site consults `userPropertyOverrides`)
//    - design.md §"Bug Condition" `isBugCondition(O, store)`
//      predicate
//    - design.md §"Hypothesized Root Cause" item 1 (decoder
//      discards the `user` key entirely — `decodeStringOrWrapped`
//      recurses into `dict["value"]` and returns the static
//      fallback "r g b" string)
//    - design.md §"Correctness Properties" Property 1 (per-frame
//      `perObjectColor4` construction site consults
//      `userPropertyOverrides` — layer-1 decoder slice asserted
//      here, layer-2 deferred to Task 4.8)
//    - design.md §"Unit Tests" — concrete fixture A (synthetic id
//      + propname `P`) + shape (3) `{user, value}` with String
//      "r g b" value
//
//  Phase 0 baseline evidence (already collected — do NOT redo):
//    - 21 audit hits per predecessor visible-binding spec
//      phase0-audit.md row "color: {user, value}" (4 in 3219908811
//      clock/date/weekday + 17 in 3233141951 time-display); 0 hits
//      in preservation set 67 / 115 / 116 / 2842323353 / 2704773569
//    - The exact 21 object IDs are NOT enumerated today; design.md
//      §"Phase 0 Sub-tasks" Step 0.3 last paragraph defers per-
//      object enumeration to Commit 1's extended `[ObjColor4Diag]
//      colorPropname=...` field surfacing automatically at app
//      launch (Task 3.13 captures the concrete list)
//    - Pre-fix `[ObjColor4Diag]` line for user-bound color objects
//      surfaces `color=(r,g,b) alpha=a colorBlendMode=N
//      fullscreen=B brightness=B'` showing the **static fallback**
//      regardless of the runtime user-property value (Task 0.1
//      Phase 0 Step 0.4 baseline isolation test confirms)
//    - Visual: time-display elements in 3233141951 + clock/date/
//      weekday in 3219908811 render in their static fallback
//      regardless of UI color picker selection (bug reproduces)
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/
//  Parsers/UserSettingParser.cpp:11-115 (`{user, value}` shape
//  resolution — extracts `user` key as property source name,
//  resolves runtime value from properties map at access time,
//  falls through to static `value` field when properties.find(
//  source) == properties.end() — lines 111-118).
//
//  kde-wallpaper-plugin-ref is NOT canonical here:
//  WPImageObject.cpp:166-170 is bare-`glm::vec3` NOWARN decode
//  that silently fails on object shape, so kde retains its
//  `color { 1.0f, 1.0f, 1.0f }` default (WPImageObject.h:69).
//  See design.md §"Pre-Pipeline Alignment Table" row "color decode
//  shape coverage".
//

import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

final class SceneColorUserBinding_BugConditionTests: XCTestCase {

    // MARK: - Synthetic fixtures (Phase 0 baseline evidence)

    private static let fixtureAJSON: String = """
    {
      "id": 1,
      "name": "userBoundColor-fixtureA",
      "image": "models/fixture.json",
      "color": {"user": "P", "value": "1.0 1.0 1.0"}
    }
    """

    /// Synthetic scene.json fragment for shape (3) with `value: "0.0
    /// 0.0 0.0"`. Distinguishing test from fixture A: the static
    /// fallback is itself black, exercising the decoder's "user-
    /// bound + zero fallback" branch — relevant because
    /// `parseVec3` on `"0.0 0.0 0.0"` is a valid `SIMD3<Float>` (no
    /// special "missing field → white default" path to worry
    /// about).
    private static let fixtureAZeroFallbackJSON: String = """
    {
      "id": 2,
      "name": "userBoundColor-fixtureA-zero",
      "image": "models/fixture.json",
      "color": {"user": "P", "value": "0.0 0.0 0.0"}
    }
    """

    // MARK: - Layer 1 — Decoder (Property 1 layer-1 slice)

    func test_layer1_decoder_userBinding_retainsPropertyName_andStaticFallback() throws {
        let data = Data(Self.fixtureAJSON.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: data)

        // Sanity: id parsed (runs on UNFIXED HEAD).
        XCTAssertEqual(obj.id, 1, "fixture A must roundtrip id=1")

        XCTAssertEqual(
            obj.color, SIMD3<Float>(1, 1, 1),
            "fixture A `color` static fallback must decode as "
            + "SIMD3<Float>(1, 1, 1) — design.md §\"Bug Condition\" "
            + "Examples row \"hypothetical 3233141951 time-display "
            + "element with value: 1.0 1.0 1.0\". If FAIL, the "
            + "existing decodeStringOrWrapped recursion does NOT "
            + "match the {user, value} shape's `value` key."
        )

        #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
        // === LAYER-1 BUG CONDITION ASSERTION (Property 1 layer-1 slice) ===
        //
        // Counterexample format on UNFIXED code:
        //   "fixture A expected colorUserPropertyName=\"P\"
        //    actual=<does not compile / equals nil>"
        //
        // The compile failure on UNFIXED HEAD is the actual signal
        // (see file header). The runtime assertions below execute
        // once Task 3 (commit 1) lands.
        XCTAssertEqual(
            obj.colorUserPropertyName, "P",
            "fixture A colorUserPropertyName expected \"P\", got "
            + "\(obj.colorUserPropertyName ?? "nil"). "
            + "Phase 0 baseline: scene.json declares "
            + "color={user: \"P\", value: \"1.0 1.0 1.0\"}. Bug: "
            + "decoder discards `user` key entirely (no diagnostic "
            + "capture today) — design.md §\"Hypothesized Root "
            + "Cause\" item 1."
        )
        #endif
    }

    func test_layer1_decoder_userBinding_zeroFallback_retainsPropertyName() throws {
        let data = Data(Self.fixtureAZeroFallbackJSON.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(obj.id, 2)
        XCTAssertEqual(
            obj.color, SIMD3<Float>(0, 0, 0),
            "user-bound color with static fallback `(0, 0, 0)` "
            + "must decode `obj.color == SIMD3<Float>(0, 0, 0)` "
            + "(the static fallback). Runtime resolution against "
            + "the user-property store is the renderer's job at "
            + "the per-frame perObjectColor4 construction site "
            + "(commit 2)."
        )

        #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
        XCTAssertEqual(
            obj.colorUserPropertyName, "P",
            "user-bound color with static fallback `(0, 0, 0)` "
            + "must still retain the property name; got "
            + "\(obj.colorUserPropertyName ?? "nil")"
        )
        #endif
    }

    /// Sanity: confirm the synthetic fixture JSON parses as plain
    /// dictionaries (does not rely on the
    /// `WESceneObject.colorUserPropertyName` field accessor).
    ///
    /// This test compiles AND passes on UNFIXED HEAD —
    /// it serves as a regression guard so a future test-rig
    /// refactor that breaks JSON decoding entirely still surfaces
    /// a localized failure rather than masking the layer-1 compile
    /// signal.
    func test_fixtures_parseAsRawDictionaries() throws {
        let dataA = Data(Self.fixtureAJSON.utf8)
        let dictA = try JSONSerialization.jsonObject(with: dataA) as? [String: Any]
        XCTAssertNotNil(dictA)
        XCTAssertEqual(dictA?["id"] as? Int, 1)
        XCTAssertEqual(dictA?["name"] as? String, "userBoundColor-fixtureA")
        if let color = dictA?["color"] as? [String: Any] {
            XCTAssertEqual(
                color["user"] as? String, "P",
                "fixture A must carry `user` key — Phase 0 baseline"
            )
            XCTAssertEqual(
                color["value"] as? String, "1.0 1.0 1.0",
                "fixture A must carry `value: \"1.0 1.0 1.0\"` — "
                + "static fallback (string \"r g b\" form)"
            )
        } else {
            XCTFail("fixture A `color` must parse as nested dict")
        }

        let dataZero = Data(Self.fixtureAZeroFallbackJSON.utf8)
        let dictZero = try JSONSerialization.jsonObject(with: dataZero) as? [String: Any]
        XCTAssertNotNil(dictZero)
        XCTAssertEqual(dictZero?["id"] as? Int, 2)
        if let color = dictZero?["color"] as? [String: Any] {
            XCTAssertEqual(color["user"] as? String, "P")
            XCTAssertEqual(color["value"] as? String, "0.0 0.0 0.0")
        } else {
            XCTFail("fixture zero-fallback `color` must parse as "
                    + "nested dict")
        }
    }



    // MARK: - Layer 3 — Renderer per-frame perObjectColor4 (production-side only)
    //
    // Property 1 (layer-3): at SceneRenderer.swift:680, the per-
    // frame `perObjectColor4` construction replacement
    //
    //     let resolvedColorRGB: SIMD3<Float>
    //     if let propName = obj.colorUserPropertyName {
    //         let runtime = resolveUserPropertyColor(name: propName)
    //         resolvedColorRGB = runtime ?? obj.color
    //         ...
    //     } else {
    //         resolvedColorRGB = obj.color
    //     }
    //     let perObjectColor4 = SIMD4<Float>(
    //         resolvedColorRGB.x, resolvedColorRGB.y,
    //         resolvedColorRGB.z, obj.alpha)
    //
    // mirrors linux-wallpaperengine-ref UserSettingParser.cpp:111-
    // 118 resolution semantics (`runtime ?? fallback`).
    //
    // Why this is NOT a unit test:
    //   - The construction site sits inside the per-frame
    //     `draw(in:)` loop on `SceneRenderer` (AppKit/Metal-
    //     coupled, NOT in SPM target).
    //   - Verification requires watching the rendered scene's
    //     `g_Color4` fragment uniform change in response to a
    //     property toggle.
    //   - The `materialContext.color4` is then read by
    //     `WEUniformBinder.standardUniformBytes:264-268` for the
    //     `g_Color4` standard-uniform branch (predecessor
    //     `multi-object-rendering-fix` done.md §3.3 confirms this
    //     is the architectural seat — `constantValues.merging(...)`
    //     at SceneRenderer.swift:851 cannot reach `g_Color4`).
    //
    // Production-side verification (project convention visual gate):
    //   - Task 4.9 color picker dance — user picks a non-default
    //     color in Wallpaper Properties UI for one of the 17
    //     time-display color pickers in 3233141951; agent observes
    //     the corresponding element tracking the picker without
    //     scene reload.
    //   - Property 3 (roundtrip) is the visual signal that the
    //     construction site consults `userPropertyOverrides` per
    //     frame, not at decode time — see design.md §"Correctness
    //     Properties" Property 3.
    //   - Cross-reference with Tag 5 `[UniformBufferDumpDiag]`
    //     (predecessor `multi-object-rendering-fix` Phase 0 add-on,
    //     gated by `-uniformBufferDumpIds <ids>` flag): assert the
    //     `g_Color4` byte content at offset 0..16 in the standard
    //     uniform region matches `[ColorResolveDiag] resolvedRGB`
    //     × `obj.alpha`.
}
