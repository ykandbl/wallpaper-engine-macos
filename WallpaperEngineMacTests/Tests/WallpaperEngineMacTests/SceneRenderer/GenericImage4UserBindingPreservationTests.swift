
import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

// MARK: - Bug condition predicate (design.md §2 Glossary)

private func isInGenericImage4UserBindingFailure(_ obj: WESceneObject) -> Bool {
    SpecBugConditionIds.contains(obj.id)
}

private let SpecBugConditionIds: Set<Int> = [526, 622]

// MARK: - Preservation wallpaper fixture (Tier 1)

private struct PreservationWallpaperFixture: Equatable {
    let preservationBaselines: [String]

    let seamFixRegressionWallpapers: [String]

    /// Property 6 reference commit. Used for cross-spec traceability
    /// when the seam-fix needs to be re-validated. Inherited from
    /// predecessor spec.
    let seamFixCommit: String

    let genericImage4SampleWallpapers: [String]

    static let canonical = PreservationWallpaperFixture(
        preservationBaselines: [
            "场景/2842323353",
            "场景/2704773569",
        ],
        seamFixRegressionWallpapers: [
            "场景/67",
            "场景/115",
            "场景/116",
        ],
        seamFixCommit: "51ec1bf",
        genericImage4SampleWallpapers: []
    )
}

// MARK: - Generator A — non-bug-condition image object (NOT genericimage4)

private extension Gen where T == WESceneObject {
    static var nonBugConditionImageObject: Gen<WESceneObject> {
        let id = Gen<Int>.int(in: 1...10_000)
            .filter({ !SpecBugConditionIds.contains($0) }, maxAttempts: 50)
        let width = Gen<Double>.double(in: 1.0...4096.0)
        let height = Gen<Double>.double(in: 1.0...4096.0)
        let alpha = Gen<Double>.double(in: 0.0...1.0)
        let blendNames: [String] = WEBlendMode.allCases.map(\.rawValue)
        let blendName = Gen<String>.choose(from: blendNames)
        let visible = Gen<Bool>.bool

        let nonG4Shaders: [String] = [
            "genericimage",
            "genericimage2",
            "genericimage3",
            "particle",
        ]
        let shaderName = Gen<String>.choose(from: nonG4Shaders)

        return Gen<WESceneObject> { rng in
            let oid = id.run(&rng)
            let w = width.run(&rng)
            let h = height.run(&rng)
            let a = alpha.run(&rng)
            let bn = blendName.run(&rng)
            let sn = shaderName.run(&rng)
            let v = visible.run(&rng)

            // Stash blend mode + shader in `extras` rather than
            // abusing a typed field. The renderer reads blend off
            // material; for generator-invariant testing what matters
            // is that we surface parseable values in the obj-shape
            // input.
            var extras: [String: WESceneSettingValue] = [:]
            extras["__test_blend"] = .string(bn)
            extras["__test_shader"] = .string(sn)

            return WESceneObject(
                id: oid,
                name: "test-\(oid)",
                origin: SIMD3<Float>(0, 0, 0),
                scale: SIMD3<Float>(1, 1, 1),
                angles: SIMD3<Float>(0, 0, 0),
                size: SIMD2<Float>(Float(w), Float(h)),
                visible: v,
                alpha: Float(a),
                image: "models/test-\(oid).json",
                effects: [],
                extras: extras
            )
        }
    }
}

// MARK: - Generator A' — hair-edge AA seam-fix (predecessor sub-assertion)

/// Generates a `WESceneObject` representing the hair-edge AA scenario
/// targeted by the seam-fix 51ec1bf non-regression sub-assertion of
/// Property 2 (this spec inherits the predecessor spec's hair-AA
/// preservation requirement):
///   - blend = translucent
///   - alpha < AlphaCoverageThreshold (we use 0.5 as the hair-AA
///     domain — predecessor phase0-baseline.md §4.2 shows objAlpha=
///     0.25 for translucent edge cases)
///   - shader unspecified (any non-genericimage4 — the seam-fix is in
///     the composite blend path, not the material shader path)
private extension Gen where T == WESceneObject {
    static var hairEdgeTranslucentObject: Gen<WESceneObject> {
        let id = Gen<Int>.int(in: 1...10_000)
            .filter({ !SpecBugConditionIds.contains($0) }, maxAttempts: 50)
        // ClosedRange used because Gen<Double>.double takes ClosedRange.
        // The 0.0...0.499 upper bound keeps us strictly below the
        // AlphaCoverageThreshold = 0.5 used by the seam-fix shader.
        let alpha = Gen<Double>.double(in: 0.0...0.499)
        let width = Gen<Double>.double(in: 1.0...4096.0)
        let height = Gen<Double>.double(in: 1.0...4096.0)

        return Gen<WESceneObject> { rng in
            let oid = id.run(&rng)
            let a = alpha.run(&rng)
            let w = width.run(&rng)
            let h = height.run(&rng)
            var extras: [String: WESceneSettingValue] = [:]
            extras["__test_blend"] = .string(WEBlendMode.translucent.rawValue)
            // Hair-AA sub-assertion is composite-side, not material-
            // shader-side. Use a non-genericimage4 shader to keep the
            // scope of this test focused.
            extras["__test_shader"] = .string("genericimage")
            return WESceneObject(
                id: oid,
                name: "hair-\(oid)",
                size: SIMD2<Float>(Float(w), Float(h)),
                visible: true,
                alpha: Float(a),
                image: "models/hair-\(oid).json",
                effects: [],
                extras: extras
            )
        }
    }
}

// MARK: - Generator B — genericimage4 user-binding sample (NEW)

private extension Gen where T == WESceneObject {
    static var genericImage4SampleObject: Gen<WESceneObject> {
        // id: anything in [1, 10_000] except {526, 622}. Same filter
        // strategy as generator A.
        let id = Gen<Int>.int(in: 1...10_000)
            .filter({ !SpecBugConditionIds.contains($0) }, maxAttempts: 50)
        let width = Gen<Double>.double(in: 1.0...4096.0)
        let height = Gen<Double>.double(in: 1.0...4096.0)
        let alpha = Gen<Double>.double(in: 0.0...1.0)
        let blendNames: [String] = WEBlendMode.allCases.map(\.rawValue)
        let blendName = Gen<String>.choose(from: blendNames)
        let visible = Gen<Bool>.bool

        // g_Color4 propValue — 4 floats in [0, 1].
        let propValueChannel = Gen<Double>.double(in: 0.0...1.0)

        return Gen<WESceneObject> { rng in
            let oid = id.run(&rng)
            let w = width.run(&rng)
            let h = height.run(&rng)
            let a = alpha.run(&rng)
            let bn = blendName.run(&rng)
            let v = visible.run(&rng)

            // 4-channel propValue. Re-roll if the result is byte-
            // identical to the magenta signature (1, 0, 1, 1) so the
            // generator never emits a config that overlaps the bug
            // condition's render-output byte even by accident. Cap at
            // 16 attempts to keep iteration count bounded.
            var r = 0.0
            var g = 0.0
            var bch = 0.0
            var ach = 0.0
            for _ in 0..<16 {
                r = propValueChannel.run(&rng)
                g = propValueChannel.run(&rng)
                bch = propValueChannel.run(&rng)
                ach = propValueChannel.run(&rng)
                let isMagenta = (r == 1.0 && g == 0.0 && bch == 1.0 && ach == 1.0)
                if !isMagenta { break }
            }

            var extras: [String: WESceneSettingValue] = [:]
            extras["__test_blend"] = .string(bn)
            extras["__test_shader"] = .string("genericimage4")
            extras["__test_userPropValue"] = .array([
                .double(r),
                .double(g),
                .double(bch),
                .double(ach),
            ])

            return WESceneObject(
                id: oid,
                name: "g4sample-\(oid)",
                origin: SIMD3<Float>(0, 0, 0),
                scale: SIMD3<Float>(1, 1, 1),
                angles: SIMD3<Float>(0, 0, 0),
                size: SIMD2<Float>(Float(w), Float(h)),
                visible: v,
                alpha: Float(a),
                image: "models/g4sample-\(oid).json",
                effects: [],
                extras: extras
            )
        }
    }
}

// MARK: - Tests

final class GenericImage4UserBindingPreservationTests: XCTestCase {

    // MARK: - Property 2 (Tier 2 — generator A invariants)

    func test_P2_preservation_generatorInvariants_holdAcrossNonBugConditionObjects() {
        forAllXCT(
            Gen<WESceneObject>.nonBugConditionImageObject,
            iterations: 100
        ) { obj in
            // Universe predicate (design.md §2 Glossary, §6 Property 2).
            XCTAssertFalse(
                isInGenericImage4UserBindingFailure(obj),
                "generator A emitted bug-condition id=\(obj.id); generator filter is broken"
            )

            // Field invariants — what the renderer expects.
            XCTAssertGreaterThanOrEqual(obj.size.x, 0,
                "size.x must be non-negative; got \(obj.size.x) for id=\(obj.id)")
            XCTAssertGreaterThanOrEqual(obj.size.y, 0,
                "size.y must be non-negative; got \(obj.size.y) for id=\(obj.id)")
            XCTAssertGreaterThanOrEqual(obj.alpha, 0.0,
                "alpha must be >= 0; got \(obj.alpha) for id=\(obj.id)")
            XCTAssertLessThanOrEqual(obj.alpha, 1.0,
                "alpha must be <= 1; got \(obj.alpha) for id=\(obj.id)")
            XCTAssertNotNil(obj.image,
                "image objs must have an image path; missing for id=\(obj.id)")

            // Blend mode in extras must be a parseable WEBlendMode.
            guard case .string(let blendStr)? = obj.extras["__test_blend"] else {
                XCTFail("missing __test_blend extras for id=\(obj.id)")
                return
            }
            let blend = WEBlendMode(from: blendStr)
            XCTAssertTrue(
                WEBlendMode.allCases.contains(blend),
                "blend '\(blendStr)' did not map to a legal WEBlendMode for id=\(obj.id)"
            )

            // Shader must be present AND not genericimage4 — the
            // genericimage4 universe is covered by generator B
            // separately; conflating the two would invalidate task
            // 3.12's preservation comparison.
            guard case .string(let shaderStr)? = obj.extras["__test_shader"] else {
                XCTFail("missing __test_shader extras for id=\(obj.id)")
                return
            }
            XCTAssertNotEqual(
                shaderStr,
                "genericimage4",
                "generator A must NOT emit genericimage4 shader (covered by generator B); got id=\(obj.id) shader=\(shaderStr)"
            )
        }
    }

    // MARK: - Property 2 (Tier 2 — hair-edge AA seam-fix sub-assertion)

    func test_P2_seamFix_hairEdgeTranslucent_generatorInvariants() {
        forAllXCT(
            Gen<WESceneObject>.hairEdgeTranslucentObject,
            iterations: 100
        ) { obj in
            XCTAssertFalse(
                isInGenericImage4UserBindingFailure(obj),
                "hair-edge generator emitted bug-condition id=\(obj.id)"
            )

            guard case .string(let blendStr)? = obj.extras["__test_blend"] else {
                XCTFail("missing __test_blend extras for hair id=\(obj.id)")
                return
            }
            XCTAssertEqual(
                WEBlendMode(from: blendStr),
                .translucent,
                "hair-edge AA generator must always emit translucent blend; got \(blendStr) for id=\(obj.id)"
            )

            XCTAssertLessThan(
                obj.alpha,
                0.5,
                "hair-edge AA domain requires alpha < AlphaCoverageThreshold (0.5); got \(obj.alpha) for id=\(obj.id)"
            )
            XCTAssertGreaterThanOrEqual(obj.alpha, 0.0,
                "alpha must be >= 0; got \(obj.alpha) for id=\(obj.id)")

            // Hair-AA seam-fix is composite-side (not material-
            // shader-side). Confirm shader stays out of the
            // genericimage4 universe — Property 6 covers that
            // universe separately.
            guard case .string(let shaderStr)? = obj.extras["__test_shader"] else {
                XCTFail("missing __test_shader extras for hair id=\(obj.id)")
                return
            }
            XCTAssertNotEqual(
                shaderStr,
                "genericimage4",
                "hair-AA generator must NOT emit genericimage4 shader; got id=\(obj.id) shader=\(shaderStr)"
            )
        }
    }

    // MARK: - Property 6 (Tier 2 — generator B invariants — NEW)

    func test_P6_genericimage4_userBinding_generatorInvariants() {
        forAllXCT(
            Gen<WESceneObject>.genericImage4SampleObject,
            iterations: 100
        ) { obj in
            XCTAssertFalse(
                isInGenericImage4UserBindingFailure(obj),
                "generator B emitted bug-condition id=\(obj.id); filter is broken"
            )

            // Field invariants — same shape as generator A.
            XCTAssertGreaterThanOrEqual(obj.size.x, 0,
                "size.x must be non-negative; got \(obj.size.x) for id=\(obj.id)")
            XCTAssertGreaterThanOrEqual(obj.size.y, 0,
                "size.y must be non-negative; got \(obj.size.y) for id=\(obj.id)")
            XCTAssertGreaterThanOrEqual(obj.alpha, 0.0,
                "alpha must be >= 0; got \(obj.alpha) for id=\(obj.id)")
            XCTAssertLessThanOrEqual(obj.alpha, 1.0,
                "alpha must be <= 1; got \(obj.alpha) for id=\(obj.id)")
            XCTAssertNotNil(obj.image,
                "image objs must have an image path; missing for id=\(obj.id)")

            // Shader must be exactly genericimage4 — that's the
            // Property 6 universe by definition.
            guard case .string(let shaderStr)? = obj.extras["__test_shader"] else {
                XCTFail("missing __test_shader extras for id=\(obj.id)")
                return
            }
            XCTAssertEqual(
                shaderStr,
                "genericimage4",
                "generator B must emit genericimage4 shader; got id=\(obj.id) shader=\(shaderStr)"
            )

            // Blend mode parseable.
            guard case .string(let blendStr)? = obj.extras["__test_blend"] else {
                XCTFail("missing __test_blend extras for id=\(obj.id)")
                return
            }
            let blend = WEBlendMode(from: blendStr)
            XCTAssertTrue(
                WEBlendMode.allCases.contains(blend),
                "blend '\(blendStr)' did not map to a legal WEBlendMode for id=\(obj.id)"
            )

            // propValue: 4 floats in [0, 1], not the magenta byte
            // signature.
            guard case .array(let propValueArr)? = obj.extras["__test_userPropValue"] else {
                XCTFail("missing __test_userPropValue extras for id=\(obj.id)")
                return
            }
            XCTAssertEqual(propValueArr.count, 4,
                "propValue must be 4 channels; got \(propValueArr.count) for id=\(obj.id)")

            var channels: [Double] = []
            for v in propValueArr {
                guard case .double(let d) = v else {
                    XCTFail("propValue channel non-double for id=\(obj.id)")
                    return
                }
                XCTAssertGreaterThanOrEqual(d, 0.0,
                    "propValue channel must be >= 0; got \(d) for id=\(obj.id)")
                XCTAssertLessThanOrEqual(d, 1.0,
                    "propValue channel must be <= 1; got \(d) for id=\(obj.id)")
                channels.append(d)
            }

            let isMagenta = channels.count == 4
                && channels[0] == 1.0
                && channels[1] == 0.0
                && channels[2] == 1.0
                && channels[3] == 1.0
            XCTAssertFalse(
                isMagenta,
                "generator B must NOT emit magenta propValue (1,0,1,1); got id=\(obj.id) channels=\(channels)"
            )
        }
    }

    // MARK: - Tier 1 — Visual baseline fixture stability

    func test_P2_preservation_visualBaselineFixture_matchesSpec() {
        let actual = PreservationWallpaperFixture.canonical

        XCTAssertEqual(
            actual.preservationBaselines,
            [
                "场景/2842323353",
                "场景/2704773569",
            ],
            "preservation baseline wallpaper list drifted from design.md §6.4 / bugfix.md §4"
        )

        XCTAssertEqual(
            actual.seamFixRegressionWallpapers,
            [
                "场景/67",
                "场景/115",
                "场景/116",
            ],
            "seam-fix regression wallpaper list drifted from design.md §6.4 / bugfix.md §4"
        )

        XCTAssertEqual(
            actual.seamFixCommit,
            "51ec1bf",
            "Property 6 reference commit drifted; design.md §6 Property 2 sub-assertion specifies 51ec1bf"
        )

        XCTAssertEqual(
            actual.genericImage4SampleWallpapers,
            [],
            "genericImage4SampleWallpapers is a placeholder pending task 3.7 Phase 0 add-on Q-SCOPE answer; populating it requires also updating design.md §6.4 row 'Test wallpapers (genericimage4 通用化 sanity)'"
        )
    }

    func test_bugConditionPredicate_matchesCanonicalIds() {
        XCTAssertEqual(SpecBugConditionIds, [526, 622],
            "bug-condition id set drifted from bugfix.md §1 / phase0-addon-baseline.md §3")

        for chainId in [469, 477, 481, 492, 512] {
            let stub = WESceneObject(id: chainId, image: "models/chain-\(chainId).json")
            XCTAssertFalse(
                isInGenericImage4UserBindingFailure(stub),
                "chain id=\(chainId) must NOT be classified as bug-condition"
            )
        }

        // Concrete bug-condition ids — must be flagged.
        for bugId in [526, 622] {
            let stub = WESceneObject(id: bugId, image: "models/bug-\(bugId).json")
            XCTAssertTrue(
                isInGenericImage4UserBindingFailure(stub),
                "id=\(bugId) must be classified as bug-condition per bugfix.md §1"
            )
        }
    }
}
