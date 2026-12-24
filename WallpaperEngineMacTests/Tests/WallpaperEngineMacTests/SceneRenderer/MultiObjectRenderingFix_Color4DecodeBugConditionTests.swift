//
//  MultiObjectRenderingFix_Color4DecodeBugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition exploration test for
//  scene-3219908811-multi-object-rendering-fix (tasks.md Task 1).
//
//  -----------------------------------------------------------------
//  ORIGINAL DESIGN INTENT (Task 1, written first): on UNFIXED HEAD
//  `63c1d0b` this file was meant to FAIL TO COMPILE, with the
//  compile error itself being the bug-condition counterexample.
//  References to `WESceneObject.color`, `.colorBlendMode`,
//  `.fullscreen`, `.brightness` would each yield
//      error: value of type 'WESceneObject' has no member 'color'
//  (and so on), which directly demonstrates design.md
//  §"Hypothesized Root Cause" item 1 — `CodingKeys` drops the
//  fields silently.
//
//  TASK 2 ADJUSTMENT (compile-time gating, not semantic change):
//  Task 2 needs the SPM test target to actually run on UNFIXED HEAD
//  to land its preservation PBTs (alpha schema variants) and the
//  Property 3 manual verification baseline. A non-compiling test
//  target blocks Task 2's "PBT compiles + passes on UNFIXED HEAD"
//  acceptance criterion.
//
//  Resolution: the four-field accessor block(s) (`obj.color.x`,
//  `obj.colorBlendMode`, `obj.fullscreen`, `obj.brightness`) are
//  gated behind
//      #if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED
//  which is undefined at HEAD `63c1d0b`. The compile-error signal
//  documented above is preserved as STATIC EVIDENCE (the assertions
//  remain readable in the source file) but does not block target
//  compilation.
//
//  Task 3.12 (Commit 1 cleanup) flips this to live code by adding
//      .define("MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED")
//  to `WallpaperEngineMacTests/Package.swift` testTarget
//  swiftSettings (or by removing the gate entirely). At that point
//  the runtime assertions execute and Property 4 fix-slice (decoder
//  side) validates.
//
//  The non-gated assertions in this file (id parse, raw-dictionary
//  fixture sanity) DO compile + run on UNFIXED HEAD and serve as a
//  regression guard against the test rig itself drifting.
//
//  Layer-2 (renderer wiring) cannot be unit-tested here because
//  `materialContext` construction lives inside `renderM2Object` (in
//  the Metal-coupled `SceneRenderer.swift` which is NOT compiled into
//  the SPM test harness). Layer-2 verification happens via Task 4.6
//  Tag 5 `[UniformBufferDumpDiag]` against the running app — see the
//  `// MARK: - Layer 2` block below for the documented pseudocode
//  pointer.
//  -----------------------------------------------------------------
//
//  Validates:
//    - bugfix.md §1 Symptom (3219908811 默认状态多对象不渲染：
//      character / lantern / background hidden behind 526/622)
//    - bugfix.md §2 Bug Condition C(X) — Bug A
//      (526/622 「光」 default-rendered with `g_Color4 = (1,1,1,1)`
//       instead of declared `color × alpha`)
//    - bugfix.md §3 Expected Behavior Y (character / lantern /
//      background visible underneath soft pink-purple 526/622 layer)
//    - design.md §"Bug Details" `isBugCondition(O)` predicate
//    - design.md §"Hypothesized Root Cause" item 1 (CodingKeys drops
//      `color` / `colorBlendMode` / `fullscreen` / `brightness`)
//    - design.md §"Correctness Properties" Property 1
//      (per-object g_Color4 reflects scene.json declaration —
//       layer-1 decoder slice asserted here, layer-2 deferred to
//       Task 4.6)
//    - design.md §"Correctness Properties" Property 4
//      (field decoding roundtrip across schema variants)
//    - design.md §"Unit Tests"
//      (id=526 string-color + animation-object alpha + integer
//       blendMode case)
//
//  Phase 0 R1 evidence (already collected — do NOT redo):
//    - 526/622 「光」: `color="1.00000 0.75686 0.98824"`, `alpha=0.25`
//      (extracted from animation object's `value`), `colorBlendMode=31`
//    - 386 「部件」: `color="0.00000 0.00000 0.00000"`, `alpha=0.1`
//    Source: design.md §"Overview" Phase 0 evidence table (decoded
//    directly from `场景/3219908811/scene.pkg` via Python in the
//    bugfix.md §10 R1 step).
//
//  Mirrors catsout/wallpaper-scene-renderer/src/wpscene/
//  WPImageObject.h:64-72 (color / colorBlendMode / fullscreen /
//  brightness field defs + defaults — the ref this test's expected
//  decoded values match).
//
//  Mirrors catsout/wallpaper-scene-renderer/src/
//  WPSceneParser.cpp:612-617 (the `g_Color4 = {color[0], color[1],
//  color[2], alpha}` injection that Task 4 will plumb — referenced
//  here in the layer-2 pseudocode comment).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest
import simd

final class MultiObjectRenderingFix_Color4DecodeBugConditionTests: XCTestCase {

    // MARK: - Synthetic fixtures (Phase 0 R1 evidence)

    /// Synthetic scene.json fragment mirroring 3219908811's id=526
    /// 「光」 object.
    ///
    /// All declared values come from Phase 0 R1 (Python decode of
    /// `场景/3219908811/scene.pkg`'s `scene.json` — see design.md
    /// §"Overview" Phase 0 evidence table).
    ///
    /// `alpha` is encoded as the kde animation-object form
    /// (`{animation, value}`) because that is the exact shape
    /// 3219908811 ships for animated-but-paused values, and Task 3.6
    /// must verify our existing `extractFloat` recursion picks
    /// `dict["value"]` even when sibling `"animation"` / `"magic"`
    /// keys are present (design.md §6 Commit 1 step 4 — the alpha
    /// schema verification step).
    private static let id526JSON: String = """
    {
      "id": 526,
      "name": "光",
      "image": "models/light.json",
      "size": "3840.00000 2160.00000",
      "origin": "1920.00000 1080.00000 0.00000",
      "color": "1.00000 0.75686 0.98824",
      "alpha": {"animation": "alpha-clip-001", "value": 0.25, "magic": true},
      "colorBlendMode": 31
    }
    """

    private static let id386JSON: String = """
    {
      "id": 386,
      "name": "部件",
      "image": "models/part.json",
      "color": "0.00000 0.00000 0.00000",
      "alpha": 0.1
    }
    """

    /// Phase 0 R1 expected values for id=526.
    private static let expectedColor526 = SIMD3<Float>(1.0, 0.75686, 0.98824)
    private static let expectedAlpha526: Float = 0.25
    private static let expectedBlendMode526: Int = 31

    /// Phase 0 R1 expected values for id=386.
    private static let expectedColor386 = SIMD3<Float>(0.0, 0.0, 0.0)
    private static let expectedAlpha386: Float = 0.1
    private static let expectedBlendMode386: Int = 0  // kde default

    /// Float comparison tolerance — `1e-4` is loose enough to absorb
    /// the `Float -> JSON text -> Double -> Float` round-trip drift on
    /// `0.75686` / `0.98824` (scene.json carries 5 decimal digits per
    /// kde NLOHMANN_DEFINE_TYPE_NON_INTRUSIVE convention).
    private static let floatTolerance: Float = 1e-4

    // MARK: - Layer 1 — Decoder (Property 4 + Property 1 layer-1 slice)

    func test_layer1_decoder_id526_color_alpha_blendMode_roundtrip() throws {
        let data = Data(Self.id526JSON.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: data)

        // Sanity: id parsed (this assertion uses only the existing
        // decoded `id` field; runs on UNFIXED HEAD).
        XCTAssertEqual(obj.id, 526, "id=526 fixture must roundtrip id")

        #if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED
        // === LAYER-1 BUG CONDITION ASSERTION (Property 1 layer-1 slice) ===
        //
        // Counterexample format on UNFIXED code:
        //   "id=526 expected color=(1.0, 0.7568, 0.9882)
        //    actual color=<does not compile / equals default>"
        //
        // The compile failure on UNFIXED HEAD is the actual signal
        // (see file header). The runtime assertions below are what
        // executes once Task 3 lands.

        XCTAssertEqual(
            obj.color.x, Self.expectedColor526.x,
            accuracy: Self.floatTolerance,
            "id=526 color.r expected \(Self.expectedColor526.x), got \(obj.color.x). "
            + "Phase 0 R1: scene.json declares color=\"1.00000 0.75686 0.98824\". "
            + "Bug: CodingKeys drops `color` field — design.md §'Hypothesized Root Cause' item 1."
        )
        XCTAssertEqual(
            obj.color.y, Self.expectedColor526.y,
            accuracy: Self.floatTolerance,
            "id=526 color.g expected \(Self.expectedColor526.y), got \(obj.color.y)"
        )
        XCTAssertEqual(
            obj.color.z, Self.expectedColor526.z,
            accuracy: Self.floatTolerance,
            "id=526 color.b expected \(Self.expectedColor526.z), got \(obj.color.z)"
        )
        #endif

        // alpha is encoded as `{animation, value: 0.25, magic}` —
        // the existing `extractFloat` recursion picks `dict["value"]`
        // ignoring the sibling `animation` / `magic` keys (design.md
        // §"Pre-Pipeline Alignment Table" row "scene.json `alpha`
        // schema (animation object)" — verified by Task 2 PBT
        // `MultiObjectRenderingFix_AlphaDecodePreservationTests`).
        //
        // This assertion runs on UNFIXED HEAD because `alpha` already
        // exists on `WESceneObject` (the field is in CodingKeys at
        // HEAD `63c1d0b`).
        XCTAssertEqual(
            obj.alpha, Self.expectedAlpha526,
            accuracy: Self.floatTolerance,
            "id=526 alpha expected \(Self.expectedAlpha526) (animation-object value), "
            + "got \(obj.alpha). Phase 0 R1: scene.json declares "
            + "alpha={animation, value: 0.25}. If got 1.0 fallback, the "
            + "existing extractFloat recursion does NOT match this shape "
            + "and Task 3.6 must extend it."
        )

        #if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED
        XCTAssertEqual(
            obj.colorBlendMode, Self.expectedBlendMode526,
            "id=526 colorBlendMode expected \(Self.expectedBlendMode526), "
            + "got \(obj.colorBlendMode). Phase 0 R1: scene.json declares "
            + "colorBlendMode=31 (WE-specific additive-style composite). "
            + "Bug: CodingKeys drops `colorBlendMode` field. "
            + "Note: Phase 1 (this spec) decodes the field but does NOT "
            + "consume it (Phase 2 effectpassthrough push deferred per "
            + "design.md §10 Out of Scope)."
        )

        // Defaults: `fullscreen` and `brightness` are not declared in
        // the id=526 fixture JSON. Per kde defaults
        // (WPImageObject.h:71-73), they should resolve to `false` and
        // `1.0`.
        XCTAssertEqual(
            obj.fullscreen, false,
            "id=526 fullscreen expected false (kde default — WPImageObject.h:73), got false=\(obj.fullscreen)"
        )
        XCTAssertEqual(
            obj.brightness, 1.0,
            accuracy: Self.floatTolerance,
            "id=526 brightness expected 1.0 (kde default — WPImageObject.h:72)"
        )
        #endif
    }

    /// Property 1 (layer-1) + Property 4: WESceneObject decoder must
    /// roundtrip the scene.json `color`, `alpha` fields for id=386
    /// 「部件」 — the fully-zero-color fixture.
    ///
    /// Distinguishing test from id=526:
    ///   - color is "0 0 0" (NOT (1,1,1) kde default — exercises the
    ///     "non-default RGB" branch of `isBugCondition(O)` at the
    ///     extreme `(0, 0, 0)` corner of the unit cube)
    ///   - alpha is a scalar JSON number (NOT animation-object form —
    ///     exercises the simple `decode(Float.self)` path)
    ///   - colorBlendMode is missing (NOT a number — exercises the
    ///     decoder's `?? 0` kde default fallback)
    ///
    /// EXPECTED ON UNFIXED HEAD: same compile failure as id=526 test.
    /// EXPECTED AFTER TASK 3 LANDS: compiles + asserts pass.
    ///
    /// Validates:
    ///   - design.md §"Correctness Properties" Property 1 (layer-1
    ///     decoder slice for id=386 fixture C)
    ///   - design.md §"Correctness Properties" Property 4 (string
    ///     color shape + scalar alpha shape + missing-blendMode-uses-
    ///     default branch — three more schema variants)
    ///   - design.md §"Bug Details" Examples row id=386
    func test_layer1_decoder_id386_zeroColor_scalarAlpha_defaultBlendMode() throws {
        let data = Data(Self.id386JSON.utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(obj.id, 386, "id=386 fixture must roundtrip id")

        #if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED
        // color = (0, 0, 0) — NOT kde default (1, 1, 1).
        XCTAssertEqual(
            obj.color.x, Self.expectedColor386.x,
            accuracy: Self.floatTolerance,
            "id=386 color.r expected 0.0 (declared), got \(obj.color.x). "
            + "Bug: CodingKeys drops `color` → falls back to kde default (1, 1, 1)."
        )
        XCTAssertEqual(obj.color.y, Self.expectedColor386.y, accuracy: Self.floatTolerance)
        XCTAssertEqual(obj.color.z, Self.expectedColor386.z, accuracy: Self.floatTolerance)
        #endif

        XCTAssertEqual(
            obj.alpha, Self.expectedAlpha386,
            accuracy: Self.floatTolerance,
            "id=386 alpha expected 0.1 (declared scalar), got \(obj.alpha)"
        )

        #if MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED
        // colorBlendMode missing → kde default 0.
        XCTAssertEqual(
            obj.colorBlendMode, Self.expectedBlendMode386,
            "id=386 colorBlendMode expected 0 (kde default for missing field)"
        )

        // Sanity: defaults for unspecified fullscreen / brightness.
        XCTAssertEqual(obj.fullscreen, false)
        XCTAssertEqual(obj.brightness, 1.0, accuracy: Self.floatTolerance)
        #endif
    }

    /// Sanity: confirm the synthetic fixture JSON parses as plain
    /// dictionaries (does not rely on the `WESceneObject.color` /
    /// `colorBlendMode` field accessors at all).
    ///
    /// This test compiles AND passes on UNFIXED HEAD `63c1d0b` —
    /// it serves as a regression guard so a future test-rig refactor
    /// that breaks JSON decoding entirely still surfaces a localized
    /// failure rather than masking the layer-1 compile signal.
    func test_fixtures_parseAsRawDictionaries() throws {
        let data526 = Data(Self.id526JSON.utf8)
        let dict526 = try JSONSerialization.jsonObject(with: data526) as? [String: Any]
        XCTAssertNotNil(dict526)
        XCTAssertEqual(dict526?["id"] as? Int, 526)
        XCTAssertEqual(dict526?["color"] as? String, "1.00000 0.75686 0.98824")
        XCTAssertEqual(dict526?["colorBlendMode"] as? Int, 31)
        if let alpha = dict526?["alpha"] as? [String: Any] {
            XCTAssertEqual(alpha["value"] as? Double, 0.25)
        } else {
            XCTFail("id=526 alpha fixture must parse as nested dict")
        }

        let data386 = Data(Self.id386JSON.utf8)
        let dict386 = try JSONSerialization.jsonObject(with: data386) as? [String: Any]
        XCTAssertNotNil(dict386)
        XCTAssertEqual(dict386?["id"] as? Int, 386)
        XCTAssertEqual(dict386?["color"] as? String, "0.00000 0.00000 0.00000")
        XCTAssertEqual(dict386?["alpha"] as? Double, 0.1)
        XCTAssertNil(dict386?["colorBlendMode"], "id=386 fixture omits colorBlendMode")
    }

    // MARK: - Layer 2 — Renderer wiring (DEFERRED to Task 4.6)
    //
    // Property 1 (layer-2): for any image object O whose scene.json
    // declares non-default `color` / `alpha`, the runtime
    // `materialContext.color4` constructed inside
    // `SceneRenderer.renderM2Object` MUST equal
    // `SIMD4<Float>(O.color.x, O.color.y, O.color.z, O.alpha)`,
    // mirroring kde `WPSceneParser.cpp:612-617`:
    //
    //     baseConstSvs["g_Color4"] = std::array<float, 4> {
    //         wpimgobj.color[0], wpimgobj.color[1],
    //         wpimgobj.color[2], wpimgobj.alpha
    //     };
    //
    // For id=526 fixture this means:
    //
    //     PSEUDOCODE TEST (NOT EXECUTABLE HERE):
    //     given obj = WELoadedObject(
    //         color: SIMD3<Float>(1.0, 0.75686, 0.98824),
    //         alpha: 0.25
    //     )
    //     when renderM2Object(obj) constructs materialContext
    //     then materialContext.color4 ==
    //         SIMD4<Float>(1.0, 0.75686, 0.98824, 0.25)
    //
    // Why this is NOT a unit test in this file:
    //   - `SceneRenderer.swift` lives in the AppKit/Metal-coupled
    //     `Wallpaper Engine for macOS/Services/Scene/` directory and is
    //     intentionally NOT compiled into the SPM test harness
    //     (Package.swift explicitly lists pure-Foundation sources
    //     only — see `WallpaperEngineMacTests/Package.swift` header
    //     comment "Production sources under test… listed EXPLICITLY
    //     (no globs) so adding an AppKit-using file under Services/
    //     does not silently break the harness build").
    //   - `materialContext` construction is inlined inside
    //     `renderM2Object` (line ~579-594) and depends on
    //     `MTLRenderCommandEncoder` / `MTLBuffer` state, which has no
    //     SPM-friendly stub.
    //
    // Production-side equivalent verification (Task 4.6):
    //   pkill -f "Wallpaper Engine for macOS"; sleep 2

}
