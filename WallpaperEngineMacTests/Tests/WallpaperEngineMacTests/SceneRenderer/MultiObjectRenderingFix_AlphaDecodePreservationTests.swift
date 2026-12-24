//
//  MultiObjectRenderingFix_AlphaDecodePreservationTests.swift
//  WallpaperEngineMacTests
//
//  Preservation property tests for
//  scene-3219908811-multi-object-rendering-fix (tasks.md Task 2).
//
//  -----------------------------------------------------------------
//  EXPECTED ON UNFIXED HEAD `63c1d0b`: every test in this file
//  COMPILES + PASSES. These are preservation baselines — they
//  encode behavior that the existing decoder already exhibits and
//  that Task 3 (decoder additions) MUST NOT regress (byte-additive
//  guarantee — design.md §6 Commit 1 row "What it does NOT do").
//
//  Re-run after Task 3 lands (verification gates 3.12 / 3.13) to
//  confirm no regression. Re-run after Task 4 lands (verification
//  gates 4.5 / 4.8 / 5.1) to confirm no regression.
//  -----------------------------------------------------------------
//
//  Scope of THIS file (the spec-unique preservation contribution):
//  ============================================================
//
//  The pre-existing test file
//      WESceneObject_VisibleAlphaPreservationTests.swift
//  already covers the alpha schema variants the previous spec
//  (scene-3219908811-character-render-fix) cared about: scalar
//  Float / scalar Int / scalar String / `{value: <float>}` /
//  `{user: <name>, value: <float>}` / `{value: <float>, script: ...}`.
//  Those are NOT re-tested here.
//
//  What this file adds is the schema variant unique to scene
//  3219908811's id=526 / 622 「光」 + id=600 「纯色占位符」 objects
//  (Phase 0 R1 scene.pkg decode evidence — design.md §"Overview"
//  table row "id=526 「光」"):
//
//      "alpha": {"animation": "<animation-id>", "value": <float>, "magic": <bool>}
//
//  design.md §"Pre-Pipeline Alignment Table" row
//      "scene.json `alpha` schema (animation object)"
//  flags this row as ⚠️ verify: "Existing `extractFloat` recurses
//  into `value` key → may already work; verify in commit 1 with
//  [ObjAlphaDiag] log on id=526". This file is the unit-test layer
//  of that verification — it asserts the existing recursion DOES
//  resolve `dict["value"]` regardless of which sibling keys
//  (`animation`, `magic`, arbitrary extras) are present.
//
//  If any assertion in this file fails on UNFIXED HEAD, the design
//  alignment row was wrong and Task 3.6 must extend `extractFloat`
//  per design.md §6 Commit 1 step 4 ("If fallback fires, extend
//  `extractFloat`"). Today's expectation, based on reading
//  WESceneObject.swift `extractFloat` switch (UNFIXED HEAD):
//
//      private static func extractFloat(from value: WESceneSettingValue) -> Float? {
//          switch value {
//          case .double(let d): return Float(d)
//          case .int(let i):    return Float(i)
//          case .string(let s): return Float(s)
//          case .object(let dict):
//              if let inner = dict["value"] {
//                  return extractFloat(from: inner)   // ← picks dict["value"] regardless of siblings
//              }
//              return nil
//          default: return nil
//          }
//      }
//
//  is that EVERY animation-object alpha shape in this file resolves
//  via the `.object → dict["value"]` recursion arm and the tests
//  pass without any decoder change.
//
//  Validates:
//    - design.md §"Correctness Properties" Property 4 preservation
//      slice (alpha-only): decoder roundtrips alpha across all
//      supported scene.json schema shapes
//    - design.md §"Correctness Properties" Property 2 (default
//      values byte-identical): alpha absent → decoded alpha == 1.0
//      → renderer-side `materialContext.color4 == (1, 1, 1, 1)` by
//      construction (renderer-side assertion deferred to Task 4.6
//      Tag 5 byte-compare per Task 2 prompt's practical scope)
//    - design.md §"Pre-Pipeline Alignment Table" row
//      "scene.json `alpha` schema (animation object)" ⚠️ verify
//      → resolved to ✅ aligned IF this file passes on UNFIXED HEAD
//    - tasks.md Task 2 Property 4 preservation slice + Property 2
//      decoder-side default
//
//  Mirrors catsout/wallpaper-scene-renderer/src/wpscene/
//  WPImageObject.h:64-72 (alpha default = 1.0 — the kde
//  NLOHMANN_DEFINE_TYPE_NON_INTRUSIVE auto-binding default that
//  decoded `alpha` must match when the field is absent).
//
//  Phase 0 R1 evidence (from
//  `场景/3219908811/scene.pkg` Python decode — design.md §"Overview"
//  table):
//    - id=526 「光」: alpha={animation: "<id>", value: 0.25, magic: <bool>}
//    - id=622 「光」: same shape
//    - id=600 「纯色占位符」: alpha={animation: "<id>", value: <paused>, ...}
//
//  Renderer-side Property 2 (`materialContext.color4 == (1, 1, 1, 1)`
//  for objects without scene.json color/alpha overrides):
//  ----------------------------------------------------------------
//  NOT asserted here — `materialContext` is constructed inside
//  `SceneRenderer.renderM2Object` (line ~579-594) which lives in
//  the AppKit/Metal-coupled `Wallpaper Engine for macOS/Services/Scene/`
//  directory and is intentionally NOT compiled into the SPM test
//  harness (Package.swift documents this exclusion). The renderer-
//  side preservation gate is Task 4.8 (visual + Tag 5 byte-compare
//  on the preservation set wallpapers — project convention visual
//  verification is the only completion standard).
//
//  The decoder-side claim asserted here (alpha absent → alpha = 1.0
//  on the parsed `WESceneObject`) is the upstream half of that
//  preservation guarantee: post-Task-4 the renderer reads
//  `obj.alpha` and `obj.color` (NEW — added by Task 3) and writes
//  `materialContext.color4 = SIMD4<Float>(obj.color.x, obj.color.y,
//  obj.color.z, obj.alpha)`. With `obj.alpha == 1.0` (this file)
//  AND `obj.color == (1, 1, 1)` kde default (Task 3.3 added with
//  matching default), the renderer produces `(1, 1, 1, 1)` —
//  byte-identical to today's hard-coded value at
//  SceneRenderer.swift:298-306.
//

import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

final class MultiObjectRenderingFix_AlphaDecodePreservationTests: XCTestCase {

    // MARK: - JSON helpers

    /// Builds a minimal scene-object JSON containing only `id` plus
    /// the caller-supplied raw field literal. All other WESceneObject
    /// fields fall through to their decoder defaults.
    ///
    /// Mirrors the helper in
    /// `WESceneObject_VisibleAlphaPreservationTests.swift` — kept
    /// local so the two test files don't develop a coupling neither
    /// asks for.
    private func minimalObjectJSON(extra: String) -> Data {
        let s = "{\"id\":1,\(extra)}"
        return Data(s.utf8)
    }


    func test_P4_alpha_animationObjectValue_resolvesViaValueKey() {
        let alphaGen = Gen<Float> { rng in
            // Float(Int) / 100.0 ranges over {0.00, 0.01, ..., 1.00}
            // — survives the JSON Float -> Double -> Float roundtrip
            // exactly per the Float bit-preservation property
            // documented in `WESceneObject_VisibleAlphaPreservationTests`.
            Float(Int.random(in: 0...100, using: &rng)) / 100.0
        }
        let animIdGen = Gen<String> { rng in
            let len = Int.random(in: 1...32, using: &rng)
            let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
            return String((0..<len).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] })
        }
        forAllXCT(alphaGen.zip(animIdGen), iterations: 200) { tuple in
            let (alpha, animId) = tuple
            let extra = "\"alpha\":{\"animation\":\"\(animId)\",\"value\":\(alpha)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.alpha, alpha,
                "{animation: \"\(animId)\", value: \(alpha)} must decode as \(alpha) "
                + "via existing extractFloat .object → dict[\"value\"] recursion. "
                + "If failing, design.md alignment table row 'scene.json `alpha` "
                + "schema (animation object)' is wrong — see Task 3.6 fallback "
                + "extension plan."
            )
        }
    }

    func test_P4_alpha_animationObjectValueMagic_resolvesViaValueKey_id526Shape() {
        let alphaGen = Gen<Float> { rng in
            Float(Int.random(in: 0...100, using: &rng)) / 100.0
        }
        let animIdGen = Gen<String> { rng in
            let len = Int.random(in: 1...32, using: &rng)
            let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
            return String((0..<len).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] })
        }
        let magicGen = Gen<Bool>.bool

        // Three independent generators — collapse into a single
        // Gen<(Float, String, Bool)> via two zips. forAllXCT only
        // accepts a single Gen so we're stuck with nested tuples.
        let combined = alphaGen.zip(animIdGen).zip(magicGen)
        forAllXCT(combined, iterations: 200) { nested in
            let ((alpha, animId), magic) = nested
            let extra = "\"alpha\":{\"animation\":\"\(animId)\",\"value\":\(alpha),\"magic\":\(magic)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.alpha, alpha,
                "{animation: \"\(animId)\", value: \(alpha), magic: \(magic)} "
                + "must decode as \(alpha) — id=526 shape per Phase 0 R1 evidence "
                + "(design.md §\"Overview\")."
            )
        }
    }

    func test_P4_alpha_id526_concreteFixture_resolvesAsQuarter() throws {
        let extra = "\"alpha\":{\"animation\":\"animationId-id526\",\"value\":0.25,\"magic\":true}"
        let json = self.minimalObjectJSON(extra: extra)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(
            obj.alpha, 0.25, accuracy: 1e-6,
            "id=526 concrete Phase 0 R1 fixture must decode alpha=0.25 — "
            + "if FAIL on UNFIXED HEAD, the decoder is silently returning "
            + "1.0 fallback and Task 4 will plumb the wrong alpha into "
            + "g_Color4 (design.md §6 Commit 1 step 4)."
        )
    }

    /// Property 4: animation-object alpha with arbitrary extra
    /// sibling keys (`animation` + `value` + `magic` + N random
    /// string keys) must still resolve via `dict["value"]`. Guards
    /// against the recursion accidentally short-circuiting on
    /// "unknown shape" if a future scene.json adds new metadata
    /// fields kde NLOHMANN's auto-binding ignores (the existing
    /// recursion is intentionally permissive).
    ///
    /// Note: scene.json fields could in principle nest objects. We
    /// keep extras as JSON booleans / numbers / strings here because
    /// nested objects could collide with the `value` recursion and
    /// would represent a behavior change rather than preservation.
    /// Specifically, an extra `{"value": ...}` SIBLING (one level
    /// up) is fine — the OUTER `dict["value"]` is the alpha value.
    /// An extra `{"foo": {"value": 99}}` is also fine — `extractFloat`
    /// only inspects `dict["value"]` at the OUTER dict and never
    /// recurses into other keys.
    ///
    /// Validates: design.md §"Correctness Properties" Property 4
    /// (alpha schema variant — robustness to unknown sibling keys)
    func test_P4_alpha_animationObject_arbitrarySiblings_resolvesViaValueKey() {
        let alphaGen = Gen<Float> { rng in
            Float(Int.random(in: 0...100, using: &rng)) / 100.0
        }
        let extraKeyGen = Gen<String> { rng in
            // Extras must NOT collide with the recursion target
            // `value` — that's the alpha field. Other names are
            // safe.
            let names = ["framerate", "duration", "loop", "easing",
                         "tag", "weight", "blend", "ease",
                         "phase", "speed", "id"]
            return names[Int.random(in: 0..<names.count, using: &rng)]
        }
        let extraValueGen: Gen<String> = Gen<Int>.int(in: 0...100).map { "\($0)" }

        forAllXCT(alphaGen.zip(extraKeyGen).zip(extraValueGen), iterations: 200) { nested in
            let ((alpha, extraKey), extraValue) = nested
            let extra = "\"alpha\":{\"animation\":\"someAnim\",\"value\":\(alpha),"
                + "\"magic\":false,\"\(extraKey)\":\(extraValue)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.alpha, alpha,
                "{animation, value: \(alpha), magic, \(extraKey): \(extraValue)} "
                + "must decode as \(alpha) — sibling keys outside `value` are "
                + "invisible to extractFloat .object recursion."
            )
        }
    }

    // MARK: - Property 2 — Default values byte-identical (decoder side)

    /// Property 2 (decoder-side, alpha-only slice): when scene.json
    /// does NOT declare `alpha`, decoded `WESceneObject.alpha` MUST
    /// be 1.0 — matching the kde NLOHMANN auto-binding default
    /// (`WPImageObject.h:64-72 — float alpha { 1.0f }`).
    ///
    /// This is the upstream half of the renderer-side Property 2
    /// claim ("`materialContext.color4 == (1, 1, 1, 1)` for objects
    /// without color/alpha declarations"). Renderer-side assertion
    /// is deferred to Task 4 Tag 5 byte-compare — see the file
    /// header.
    ///
    /// EXPECTED ON UNFIXED HEAD: PASS via existing
    /// `case .none: resolvedAlpha = 1.0` fallback in
    /// `WESceneObject.init(from:)`.
    /// EXPECTED AFTER TASK 3 LANDS: still PASS — Task 3 does not
    /// touch the alpha decode path.
    ///
    /// Validates: design.md §"Correctness Properties" Property 2
    /// (alpha default 1.0 byte-identical to today)
    func test_P2_alpha_missingField_defaultsToOne() {
        // Generator wraps the test universe of "valid objects
        // without alpha". Each iteration synthesizes a different
        // legal scene.json shape (varying id / name / size / origin /
        // visible) but ALL omit the `alpha` field. The decoded
        // `obj.alpha` must equal 1.0 every time.
        let idGen = Gen<Int>.int(in: 1...100_000)
        let visibleGen = Gen<Bool>.bool
        // Integer-valued sizes survive the WEVectorParser %.5f
        // format roundtrip — same trick as
        // WESceneObject_VisibleAlphaPreservationTests.
        let sizeWGen = Gen<Int>.int(in: 0...4096).map { Float($0) }
        let sizeHGen = Gen<Int>.int(in: 0...4096).map { Float($0) }

        let combined = idGen.zip(visibleGen).zip(sizeWGen).zip(sizeHGen)
        forAllXCT(combined, iterations: 200) { nested in
            let (((id, visible), w), h) = nested
            // Build a JSON literal that DELIBERATELY omits "alpha".
            // Only fields that won't accidentally re-enable an
            // alpha-bearing path are included.
            let extra = "\"name\":\"obj_\(id)\","
                + "\"visible\":\(visible),"
                + "\"size\":\"\(Int(w)).00000 \(Int(h)).00000\""
            // We need a different id than the helper's hard-coded
            // 1, so build the JSON manually.
            let s = "{\"id\":\(id),\(extra)}"
            let json = Data(s.utf8)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.alpha, 1.0,
                "id=\(id) (no alpha field) must decode alpha=1.0 — kde "
                + "WPImageObject.h:64 default. If FAIL, the renderer-side "
                + "Property 2 byte-identity claim is broken at the source."
            )
        }
    }

    func test_P2_alpha_minimalObject_isExactlyOne() throws {
        let json = Data("{\"id\":1}".utf8)
        let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(obj.alpha, 1.0,
            "{\"id\":1} must decode alpha=1.0 (no fields besides id)")
        XCTAssertNil(obj.extras["alpha"],
            "alpha must NOT leak through extras")
    }

    /// Property 2 (decoder-side): explicit `"alpha": 1.0` decodes to
    /// 1.0. Confirms the "declared kde default" path produces the
    /// same Float as the "missing field" path — i.e., post-fix the
    /// renderer cannot tell the two apart at the byte-comparison
    /// layer.
    ///
    /// Validates: design.md §"Correctness Properties" Property 2
    func test_P2_alpha_explicitOne_equalsMissingFieldDefault() throws {
        let jsonExplicit = Data("{\"id\":1,\"alpha\":1.0}".utf8)
        let jsonMissing = Data("{\"id\":1}".utf8)
        let objExplicit = try JSONDecoder().decode(WESceneObject.self, from: jsonExplicit)
        let objMissing = try JSONDecoder().decode(WESceneObject.self, from: jsonMissing)
        XCTAssertEqual(objExplicit.alpha, objMissing.alpha,
            "explicit alpha=1.0 must equal missing-alpha-default 1.0 "
            + "(byte-identity required for renderer-side Property 2)")
        XCTAssertEqual(objExplicit.alpha, 1.0)
    }

    // MARK: - Property 3 — Diagnostic zero overhead (manual gate)
    //
    // Property 3 ("with NO -uniformBufferDumpIds / -userBindingDumpIds
    // / ... / -sharedFBOWriteTrace flags set, run the app for 60s on
    // wallpaper 67, then grep logs for diagnostic tags and assert 0
    // lines except the load-boundary one-shot tags
    // [ObjColor4Diag] / [ObjVisibleDiag] / [ObjAlphaDiag]") is NOT a
    // PBT — it requires a running app + log capture, which is owned
    // by Task 2's `phase0-addon-preservation-baseline.md` manual
    // verification log. This file does not assert Property 3.
    //
    // The reason Property 3 cannot be a unit test:
    //   - The flags it checks (-uniformBufferDumpIds, etc.) are
    //     parsed inside `SceneRenderer` / `SceneLoader` (AppKit-
    //     coupled, NOT in SPM target — see Package.swift exclusion).
    //   - The "60-second observation window" requires a live app,
    //     which the SPM test harness cannot launch.
    //   - The tag set itself (`[UniformBufferDumpDiag]` etc.) is
    //     emitted from the same AppKit-coupled sources.
    //
    // → Property 3 is documented in
    //   `phase0-addon-preservation-baseline.md` §"Property 3 Manual
    //   Verification" with the exact `pkill / open / sleep / log show`
    //   sequence and the observed result.

    // MARK: - Cross-property sanity

    func test_P2_P4_alphaOne_acrossSchemaShapes_isByteIdentical() throws {
        let scalar = Data("{\"id\":1,\"alpha\":1.0}".utf8)
        let wrapped = Data("{\"id\":1,\"alpha\":{\"value\":1.0}}".utf8)
        let animation = Data("{\"id\":1,\"alpha\":{\"animation\":\"a\",\"value\":1.0,\"magic\":true}}".utf8)
        let missing = Data("{\"id\":1}".utf8)

        let objs = try [scalar, wrapped, animation, missing].map {
            try JSONDecoder().decode(WESceneObject.self, from: $0)
        }
        // Bit-pattern equality (exact) — Float(1.0) is one specific
        // bit pattern and all four inputs must produce it.
        let alphas = objs.map { $0.alpha }
        for (i, a) in alphas.enumerated() {
            XCTAssertEqual(a, 1.0,
                "shape #\(i) (\(["scalar","wrapped","animation","missing"][i])) "
                + "must produce alpha=1.0; got \(a)")
        }
        // Pairwise equality is implied by all-equal-1.0 above; assert
        // explicitly so a future float-precision drift (e.g., %.5f
        // re-encode of 1.0) shows up immediately.
        XCTAssertEqual(alphas[0], alphas[1])
        XCTAssertEqual(alphas[1], alphas[2])
        XCTAssertEqual(alphas[2], alphas[3])
    }
}
