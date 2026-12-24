//
//  SceneColorUserBinding_PreservationTests.swift
//  WallpaperEngineMacTests
//
//  Preservation property tests for
//  scene-color-user-binding-fix (tasks.md Task 2).
//
//  -----------------------------------------------------------------
//  EXPECTED ON UNFIXED HEAD (post predecessor visible-binding merge,
//  pre-this-spec): every test in this file COMPILES + PASSES (the
//  gated `colorUserPropertyName == nil` assertions are excluded by
//  `#if … #endif`; everything else validates today's behavior).
//  These are preservation baselines — they encode behavior that the
//  existing decoder already exhibits and that Commit 1 (decoder
//  additions) MUST NOT regress (byte-additive guarantee — design.md
//  §"Single-Variable Plan" Commit 1 row "What it does NOT do").
//
//  Re-run after Commit 1 lands (Task 3.11 verification gate) to
//  confirm no regression — the gated assertions newly activate and
//  must also pass. Re-run after Commit 2 lands (Task 4.7
//  verification gate) to confirm no regression.
//
//  Macro `SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED` flips on in
//  `WallpaperEngineMacTests/Package.swift` testTarget swiftSettings
//  during Task 3.7 (mirroring predecessor
//  SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED
//  convention).
//  -----------------------------------------------------------------
//
//  Scope of THIS file (the spec-unique preservation contribution):
//  ============================================================
//
//  Property 2 (preservation — design.md §"Correctness Properties"
//  Property 2): for any scene image object O whose `color` shape is
//  NOT the user-bound `{user, value}` form (i.e., static "r g b"
//  string, wrapped `{value: "r g b"}` without `user` key, missing
//  field), the fixed pipeline produces byte-identical color
//  resolution to today. The new `obj.colorUserPropertyName` field
//  SHALL be `nil` for all such objects.
//
//  Property 4 (default-when-store-empty — design.md §"Correctness
//  Properties" Property 4): for any user-bound `{user, value}`
//  object O, when the user-property store is absent for `P`, the
//  resolver SHALL fall back to the static fallback. This is
//  asserted at the decoder level here (the static fallback is
//  preserved on `obj.color`); the renderer-level resolver-helper
//  assertion is deferred to Task 4.7 because `SceneRenderer` is NOT
//  in the SPM test harness (see file header of
//  `SceneColorUserBinding_BugConditionTests.swift`).
//
//  Property 5 (zero overhead — design.md §"Correctness Properties"
//  Property 5): with NO `-colorResolveDumpEnabled` flag set, no
//  `[ColorResolveDiag]` log lines emit. Cannot be a unit test
//  (requires running app + log capture + the AppKit-coupled
//  `SceneRenderer.swift`). Documented as a `// MARK: - Property 5`
//  block; verified at Task 4.10 manual launch verification.
//
//  Bonus (gated only) Property 1 decoder slice: bulk PBT for
//  `color: {user: <propname>, value: "<r g b>"}` shape (3) — assert
//  `obj.colorUserPropertyName == propname` AND `obj.color ≈ triple`.
//  This complements the small concrete fixtures in
//  `SceneColorUserBinding_BugConditionTests.swift`. Per design.md
//  §"Changes Required — Commit 1" `Tests to add` block: "PBT:
//  random user-bound shapes with random `(r, g, b)` fallbacks →
//  assert decoded `obj.colorUserPropertyName == propname` AND
//  `obj.color ≈ triple`."
//
//  Validates:
//    - design.md §"Correctness Properties" Property 2 (preservation
//      — static + wrapped color shapes byte-identical)
//    - design.md §"Correctness Properties" Property 4 (decoder-side
//      slice: static fallback preserved on `obj.color` for user-
//      bound shape (3))
//    - design.md §"Correctness Properties" Property 5 (manual gate —
//      zero overhead default)
//    - design.md §"Correctness Properties" Property 1 decoder
//      bulk slice (gated)
//    - tasks.md Task 2 PBT scope + Task 4.10 manual Property 5 gate
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/
//  Parsers/UserSettingParser.cpp:111-118 (`runtime ?? fallback`
//  resolution semantics — when properties.find(source) ==
//  properties.end(), parser falls through to the static `value`
//  field). For the decoder slice asserted here, only the "preserve
//  the static fallback on `obj.color`" half of that resolution
//  semantics is in scope; the runtime lookup half is the renderer's
//  job at the per-frame `perObjectColor4` construction site
//  (commit 2).
//

import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

final class SceneColorUserBinding_PreservationTests: XCTestCase {

    // MARK: - JSON helpers

    /// Builds a minimal scene-object JSON containing only `id` plus
    /// the caller-supplied raw field literal. All other WESceneObject
    /// fields fall through to their decoder defaults.
    private func minimalObjectJSON(extra: String) -> Data {
        let s = "{\"id\":1,\(extra)}"
        return Data(s.utf8)
    }

    private static let unitFloatGen: Gen<Float> = Gen { rng in
        // 0...100000 quantization — produces values like
        // "0.00000", "0.00001", ..., "1.00000". `Float(String)` of any
        // of these yields the same Float because the decimal string is
        // shorter than `Float.significantDigits` representation.
        let q = Int.random(in: 0...100_000, using: &rng)
        return Float(q) / 100_000.0
    }

    private static func formatFloat5(_ f: Float) -> String {
        String(format: "%.5f", f)
    }

    /// Format a `(r, g, b)` triple as a `"r g b"` string identical
    /// to scene.json static color (the "r g b" three-Float space-
    /// separated form parsed by `WEVectorParser.parseVec3`).
    private static func formatRGB(_ r: Float, _ g: Float, _ b: Float) -> String {
        "\(formatFloat5(r)) \(formatFloat5(g)) \(formatFloat5(b))"
    }

    /// Parse a `"r g b"` string back through the canonical
    /// `WEVectorParser.parseVec3` so the assertion target matches the
    /// decoder's actual computation byte-for-byte.
    private static func parseRGB(_ s: String) -> SIMD3<Float> {
        // `try!` is acceptable here: this helper is fed exclusively
        // by `formatRGB` outputs which are by construction valid.
        // A throw would indicate a generator bug, and the test should
        // fail loudly.
        return try! WEVectorParser.parseVec3(s)
    }

    /// Generator for `(r, g, b)` triples in `[0, 1]^3` quantized to
    /// 5 decimal places — survives the format-then-parse roundtrip
    /// exactly.
    private static let rgbTripleGen: Gen<SIMD3<Float>> = Gen { rng in
        SIMD3<Float>(
            unitFloatGen.run(&rng),
            unitFloatGen.run(&rng),
            unitFloatGen.run(&rng)
        )
    }

    /// Generator for valid JSON-string property names — alphanumeric
    /// plus underscore, length 1-32. Avoids JSON-string-escape pitfalls
    /// (no quotes, backslashes, control chars) so we can splice
    /// directly into a JSON template.
    private static let propnameGen: Gen<String> = Gen<String>.string(
        alphabet: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_",
        length: 1...32
    )

    // MARK: - Property 2 — Static + wrapped color unchanged

    func test_P2_static_string_decodesAsTriple_andHasNoUserPropertyName() {
        forAllXCT(Self.rgbTripleGen, iterations: 200) { triple in
            let s = Self.formatRGB(triple.x, triple.y, triple.z)
            let extra = "\"color\":\"\(s)\""
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            let expected = Self.parseRGB(s)
            XCTAssertEqual(
                obj.color, expected,
                "static color: \"\(s)\" must decode `obj.color == "
                + "parseVec3(\"\(s)\")` — preservation 2.x byte-"
                + "identical to today (existing decodeStringOrWrapped "
                + "`.string` arm)"
            )
            #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.colorUserPropertyName,
                "static color: \"\(s)\" (no `user` key) must produce "
                + "colorUserPropertyName == nil — design.md "
                + "§\"Correctness Properties\" Property 2"
            )
            #endif
        }
    }

    func test_P2_wrapped_value_decodesAsInner_andHasNoUserPropertyName() {
        forAllXCT(Self.rgbTripleGen, iterations: 200) { triple in
            let s = Self.formatRGB(triple.x, triple.y, triple.z)
            let extra = "\"color\":{\"value\":\"\(s)\"}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            let expected = Self.parseRGB(s)
            XCTAssertEqual(
                obj.color, expected,
                "wrapped color: {value: \"\(s)\"} (shape 2 — no "
                + "`user` key) must decode `obj.color == parseVec3"
                + "(\"\(s)\")` via existing decodeStringOrWrapped "
                + "recursion"
            )
            #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.colorUserPropertyName,
                "wrapped color: {value: \"\(s)\"} (no `user` key) "
                + "must produce colorUserPropertyName == nil"
            )
            #endif
        }
    }

    /// Property 2: missing `color` field falls back to
    /// `SIMD3<Float>(1, 1, 1)` (the kde mirror default per
    /// `WPImageObject.h:69`) and produces `colorUserPropertyName ==
    /// nil`. Mirrors predecessor `multi-object-rendering-fix` Phase 1
    /// kde default.
    ///
    /// Drove via a 200-iteration loop instead of a single concrete
    /// example to keep per-property iteration counts uniform across
    /// this file (tasks.md Task 2 PBT 3 specifies "~200 random
    /// samples per run"). The randomness here is in the OTHER decode-
    /// default-driven fields (id, name, etc.) — not the missing-
    /// `color` defaulting path itself, which is non-random by
    /// definition.
    ///
    /// EXPECTED ON UNFIXED HEAD: PASS — existing decoder produces
    /// `color = SIMD3<Float>(1, 1, 1)` when `decodeStringOrWrapped`
    /// returns `nil`.
    /// EXPECTED AFTER COMMIT 1 LANDS: still PASS — the new shape-(3)
    /// arm requires `case .object(let dict) = rawColorValue` which
    /// short-circuits when `rawColorValue == nil`.
    ///
    /// Validates: design.md §"Correctness Properties" Property 2 +
    /// design.md §"Bug Condition" Examples row "Edge — `color` field
    /// absent" + design.md §"Changes Required — Commit 1" `Tests to
    /// add` `test_missingField_defaultsToWhite`
    func test_P2_missing_color_defaultsToWhite_andHasNoUserPropertyName() {
        // Random `id` + name length to vary the surrounding decode
        // shape across iterations; the `color` field absence itself
        // is non-random.
        let idGen = Gen<Int>.int(in: 1...100_000)
        let nameGen = Gen<String>.string(
            alphabet: "abcdefghijklmnopqrstuvwxyz",
            length: 1...16
        )
        forAllXCT(idGen.zip(nameGen), iterations: 200) { tuple in
            let (objId, name) = tuple
            let json = Data("{\"id\":\(objId),\"name\":\"\(name)\"}".utf8)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.color, SIMD3<Float>(1, 1, 1),
                "missing color field must decode as SIMD3<Float>"
                + "(1, 1, 1) (kde mirror default WPImageObject.h:69) "
                + "— preservation"
            )
            #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.colorUserPropertyName,
                "missing color field must produce "
                + "colorUserPropertyName == nil"
            )
            #endif
        }
    }

    // MARK: - Property 4 — Default-when-store-empty (decoder slice)
    //                       (also exercises Property 1 decoder bulk)

    func test_P4_P1_userBinding_staticFallback_preservedAndPropertyNameRetained() {
        forAllXCT(Self.propnameGen.zip(Self.rgbTripleGen), iterations: 200) { tuple in
            let (propname, triple) = tuple
            let s = Self.formatRGB(triple.x, triple.y, triple.z)
            let extra = "\"color\":{\"user\":\"\(propname)\",\"value\":\"\(s)\"}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            let expected = Self.parseRGB(s)
            XCTAssertEqual(
                obj.color, expected,
                "shape (3) {user: \"\(propname)\", value: \"\(s)\"} "
                + "must preserve obj.color == parseVec3(\"\(s)\") "
                + "(static fallback) — Property 4 decoder slice"
            )
            #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
            XCTAssertEqual(
                obj.colorUserPropertyName, propname,
                "shape (3) must retain propname=\"\(propname)\" — "
                + "Property 1 decoder bulk slice"
            )
            #endif
        }
    }

    func test_P2_userBinding_with_nonStringValue_fallsThroughAndHasNoUserPropertyName() {
        forAllXCT(Self.propnameGen.zip(Self.rgbTripleGen), iterations: 200) { tuple in
            let (propname, triple) = tuple
            let s = Self.formatRGB(triple.x, triple.y, triple.z)
            let extra = "\"color\":{\"user\":\"\(propname)\",\"value\":{\"value\":\"\(s)\"}}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            let expected = Self.parseRGB(s)
            XCTAssertEqual(
                obj.color, expected,
                "shape (3) with non-string value (nested {value: "
                + "\"\(s)\"}) must fall through to existing wrapped-"
                + "extract recursion: obj.color == parseVec3(\"\(s)\")"
            )
            #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
            XCTAssertNil(
                obj.colorUserPropertyName,
                "shape (3) with non-string `value` falls through to "
                + "existing wrapped-extract arm — colorUserPropertyName "
                + "must be nil per design.md §\"Changes Required — "
                + "Commit 1\" `Tests to add` "
                + "`test_userBindingNonStringValue_fallsThrough`"
            )
            #endif
        }
    }

    // MARK: - Property 5 — Diagnostic zero overhead (manual gate)
    //
    // Property 5 ("with NO `-colorResolveDumpEnabled` flag set, no
    // `[ColorResolveDiag]` log lines emit") is NOT a PBT — it
    // requires a running app + log capture, which is owned by Task
    // 4.10's manual verification:
    //
    //     pkill -f "Wallpaper Engine for macOS"; sleep 2


    // MARK: - Cross-property sanity

    func test_P2_P4_userBinding_staticFallback_byteIdenticalAcrossPropertyNames() {
        // Hold the triple constant; vary only the propname.
        let fixedRGB = SIMD3<Float>(0.50000, 0.75686, 0.98824)
        let s = Self.formatRGB(fixedRGB.x, fixedRGB.y, fixedRGB.z)
        let expected = Self.parseRGB(s)
        forAllXCT(Self.propnameGen, iterations: 100) { propname in
            let extra = "\"color\":{\"user\":\"\(propname)\",\"value\":\"\(s)\"}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(
                obj.color, expected,
                "shape (3) with same static fallback \"\(s)\" must "
                + "decode obj.color identically regardless of propname"
                + " (\"\(propname)\" vs others)"
            )
            #if SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED
            XCTAssertEqual(
                obj.colorUserPropertyName, propname,
                "shape (3) must retain propname=\"\(propname)\" "
                + "regardless of static fallback"
            )
            #endif
        }
    }
}
