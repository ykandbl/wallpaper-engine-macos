
import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

// MARK: - Bug condition predicate (design.md §2 Glossary)

private func isInMagentaFallback(_ obj: WESceneObject) -> Bool {
    SpecBugConditionIds.contains(obj.id)
}

private let SpecBugConditionIds: Set<Int> = [526, 622]

// MARK: - Preservation wallpaper fixture (Tier 1)

private struct PreservationWallpaperFixture: Equatable {
    let preservationBaselines: [String]

    let seamFixRegressionWallpapers: [String]

    /// Property 6 reference commit. Used for cross-spec traceability
    /// when the seam-fix needs to be re-validated.
    let seamFixCommit: String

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
        seamFixCommit: "51ec1bf"
    )
}

// MARK: - WESceneObject generator (non-bug-condition)

private extension Gen where T == WESceneObject {
    static var nonBugConditionImageObject: Gen<WESceneObject> {
        // id: anything in [1, 10_000] except {526, 622}. Generator-side
        // filter (vs post-hoc) keeps the iteration count meaningful.
        let id = Gen<Int>.int(in: 1...10_000)
            .filter({ !SpecBugConditionIds.contains($0) }, maxAttempts: 50)
        let width = Gen<Double>.double(in: 1.0...4096.0)
        let height = Gen<Double>.double(in: 1.0...4096.0)
        let alpha = Gen<Double>.double(in: 0.0...1.0)
        let blendNames: [String] = WEBlendMode.allCases.map(\.rawValue)
        let blendName = Gen<String>.choose(from: blendNames)
        let visible = Gen<Bool>.bool

        return Gen<WESceneObject> { rng in
            let oid = id.run(&rng)
            let w = width.run(&rng)
            let h = height.run(&rng)
            let a = alpha.run(&rng)
            let bn = blendName.run(&rng)
            let v = visible.run(&rng)

            // Stash blend mode in `extras` rather than abusing one of
            // the typed fields. The renderer reads blend off material;
            // for generator-invariant testing what matters is that we
            // surface a parseable blend name in the obj-shape input.
            var extras: [String: WESceneSettingValue] = [:]
            extras["__test_blend"] = .string(bn)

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

/// Generates a `WESceneObject` representing the hair-edge AA scenario
/// targeted by Property 6 (effect-quad-edge-seam-fix 51ec1bf
/// non-regression):
///   - blend = translucent
///   - alpha < AlphaCoverageThreshold (we use 0.5 as the hair-AA
///     domain — phase0-baseline.md §4.2 shows objAlpha=0.25 for
///     526/622 'translucent' edge cases)
private extension Gen where T == WESceneObject {
    static var hairEdgeTranslucentObject: Gen<WESceneObject> {
        let id = Gen<Int>.int(in: 1...10_000)
            .filter({ !SpecBugConditionIds.contains($0) }, maxAttempts: 50)
        // ClosedRange used because Gen<Double>.double takes ClosedRange. The
        // 0.0...0.499 upper bound keeps us strictly below the
        // AlphaCoverageThreshold = 0.5 used by the seam-fix shader.
        let alpha = Gen<Double>.double(in: 0.0...0.499)  // < AlphaCoverageThreshold
        let width = Gen<Double>.double(in: 1.0...4096.0)
        let height = Gen<Double>.double(in: 1.0...4096.0)

        return Gen<WESceneObject> { rng in
            let oid = id.run(&rng)
            let a = alpha.run(&rng)
            let w = width.run(&rng)
            let h = height.run(&rng)
            var extras: [String: WESceneSettingValue] = [:]
            extras["__test_blend"] = .string(WEBlendMode.translucent.rawValue)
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

// MARK: - Tests

final class MagentaFallbackPreservationTests: XCTestCase {

    // MARK: - Property 2 (Tier 2 — generator invariants)

    func test_P2_preservation_generatorInvariants_holdAcrossNonBugConditionObjects() {
        forAllXCT(
            Gen<WESceneObject>.nonBugConditionImageObject,
            iterations: 100
        ) { obj in
            // Universe predicate (design.md §2 Glossary, §6 Property 2).
            XCTAssertFalse(
                isInMagentaFallback(obj),
                "generator emitted bug-condition id=\(obj.id); generator filter is broken"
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
        }
    }

    // MARK: - Property 6 (Tier 2 — hair-edge AA generator invariants)

    func test_P6_seamFix_hairEdgeTranslucent_generatorInvariants() {
        forAllXCT(
            Gen<WESceneObject>.hairEdgeTranslucentObject,
            iterations: 100
        ) { obj in
            XCTAssertFalse(
                isInMagentaFallback(obj),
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
            "preservation baseline wallpaper list drifted from design.md §7 / bugfix.md §4"
        )

        XCTAssertEqual(
            actual.seamFixRegressionWallpapers,
            [
                "场景/67",
                "场景/115",
                "场景/116",
            ],
            "seam-fix regression wallpaper list drifted from design.md §7 / bugfix.md §4"
        )

        XCTAssertEqual(
            actual.seamFixCommit,
            "51ec1bf",
            "Property 6 reference commit drifted; design.md §6 Property 6 specifies 51ec1bf"
        )
    }

    func test_bugConditionPredicate_matchesCanonicalIds() {
        XCTAssertEqual(SpecBugConditionIds, [526, 622],
            "bug-condition id set drifted from bugfix.md §1 / phase0-baseline.md §3")

        for chainId in [469, 477, 481, 492, 512] {
            let stub = WESceneObject(id: chainId, image: "models/chain-\(chainId).json")
            XCTAssertFalse(
                isInMagentaFallback(stub),
                "chain id=\(chainId) must NOT be classified as bug-condition"
            )
        }

        // Concrete bug-condition ids — must be flagged.
        for bugId in [526, 622] {
            let stub = WESceneObject(id: bugId, image: "models/bug-\(bugId).json")
            XCTAssertTrue(
                isInMagentaFallback(stub),
                "id=\(bugId) must be classified as bug-condition per bugfix.md §1"
            )
        }
    }
}
