
import XCTest
import Foundation
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class RemapValueOperatorPropertyTests: XCTestCase {

    // MARK: - Algorithm under test
    //
    // Mirror of `WEParticleSimulator.applyRemapValue`'s per-particle
    // inner loop — kept as a separate function so the property test
    // can iterate over an arbitrary number of (slot, age) samples
    // without spinning up a full simulator.
    //
    // Any change to `applyRemapValue` MUST be mirrored here, or these
    // tests stop reflecting reality. The mirror is intentionally close
    // to verbatim (same constants, same phase offsets, same Y flip).

    private static let phaseX: Float = 0
    private static let phaseY: Float = 100
    private static let phaseZ: Float = 200
    private static let noiseFrequencyHz: Float = 1.5  // matches simulator constant

    private static func remapVelocity(
        slotIndex: Int,
        age: Float,
        rangeMin: SIMD3<Float>,
        rangeMax: SIMD3<Float>
    ) -> SIMD3<Float> {
        let slotPhase = Float(slotIndex) * 17.0
        let baseT = age * noiseFrequencyHz
        let nx = WESimplexNoise.noise3D(baseT + phaseX + slotPhase, slotPhase, 0)
        let ny = WESimplexNoise.noise3D(slotPhase, baseT + phaseY + slotPhase, 0)
        let nz = WESimplexNoise.noise3D(slotPhase, 0, baseT + phaseZ + slotPhase)
        let tx = (nx + 1) * 0.5
        let ty = (ny + 1) * 0.5
        let tz = (nz + 1) * 0.5
        let newX = rangeMin.x + (rangeMax.x - rangeMin.x) * tx
        let newY = -(rangeMin.y + (rangeMax.y - rangeMin.y) * ty)  // WE Y-up → screen Y-down
        let newZ = rangeMin.z + (rangeMax.z - rangeMin.z) * tz
        return SIMD3<Float>(newX, newY, newZ)
    }

    private struct TrajectoryStats {
        var totalDriftX: Float = 0
        var totalDriftY: Float = 0
        var vxSignChanges: Int = 0
        var vxMin: Float = 0
        var vxMax: Float = 0
    }

    /// Numerically integrate a particle's trajectory over `lifetime`
    /// seconds at `fps` fps under the remapvalue algorithm.
    private static func simulateOneParticle(
        slotIndex: Int,
        rangeMin: SIMD3<Float>,
        rangeMax: SIMD3<Float>,
        lifetime: Float,
        fps: Float = 60
    ) -> TrajectoryStats {
        let dt = 1.0 / fps
        var stats = TrajectoryStats()
        var age: Float = 0
        var lastSign: Int = 0
        while age < lifetime {
            let v = remapVelocity(slotIndex: slotIndex, age: age, rangeMin: rangeMin, rangeMax: rangeMax)
            stats.totalDriftX += v.x * dt
            stats.totalDriftY += v.y * dt
            stats.vxMin = min(stats.vxMin, v.x)
            stats.vxMax = max(stats.vxMax, v.x)
            // Track vx sign changes (treat |vx| < 1px/s as no-op so
            // floating-point noise around zero doesn't produce phantom
            // sign-changes).
            if abs(v.x) > 1 {
                let curSign = v.x > 0 ? 1 : -1
                if lastSign != 0 && curSign != lastSign {
                    stats.vxSignChanges += 1
                }
                lastSign = curSign
            }
            age += dt
        }
        return stats
    }

    // MARK: - P1: fast_4k visible curvature

    /// Property: under `rain_screen_fast_4k` config (X∈[-200,200],
    /// Y∈[-2400,-400], lifetime=2s, maxcount=8), the algorithm produces
    /// visible curvature — not dead-straight diagonals — averaged across
    /// all 8 slots.
    ///
    /// Failure modes this test catches (offline-measured regression
    /// signatures from earlier algorithm iterations):
    ///   - baseT=age*0.5  → mean sign_changes ≈ 0.4, mean |dx| ≈ 165
    ///     → "skewed straight line, looks like wind not curl"
    ///   - baseT=age*1.0  → mean sign_changes ≈ 1.0, mean |dx| ≈ 90
    ///     → still mostly diagonal, only 1 inflection
    ///   - baseT=age*1.5  → mean sign_changes ≈ 1.9, mean |dx| ≈ 45
    ///     → "subtle curl like real water droplet" ✓
    ///
    /// _Validates: visual nit identified during eventfollow visual
    ///  validation — fast_4k droplets need slight curl per WPE PC visual._
    func test_P1_fast4k_visibleCurvature() throws {
        let rangeMin = SIMD3<Float>(-200, -400, 0)
        let rangeMax = SIMD3<Float>(200, -2400, 1)
        let lifetime: Float = 2.0
        let slotCount = 8

        var driftAbsValues: [Float] = []
        var signChangeCounts: [Int] = []

        for slot in 0..<slotCount {
            let s = Self.simulateOneParticle(
                slotIndex: slot,
                rangeMin: rangeMin,
                rangeMax: rangeMax,
                lifetime: lifetime
            )
            driftAbsValues.append(abs(s.totalDriftX))
            signChangeCounts.append(s.vxSignChanges)
        }

        let meanDriftAbs = driftAbsValues.reduce(0, +) / Float(slotCount)
        let meanSignChanges = Float(signChangeCounts.reduce(0, +)) / Float(slotCount)

        // Lower bound: mean |X drift| ≥ 20px ensures the curl is
        // visible at all (true straight-line fall would give ≈ 0 drift).
        XCTAssertGreaterThanOrEqual(meanDriftAbs, 20,
            "fast_4k mean |X drift| must be ≥ 20px to be visible — got \(meanDriftAbs)px. "
            + "Sub-20 likely means noise frequency is too low (period > lifetime).")

        // Upper bound: mean |X drift| ≤ 100px keeps the curl subtle —
        // the user's visual reference is "lightly curved like real
        // water", not "diagonal flight". > 100 means the bug condition
        // returned (frequency too low → directionally biased flight
        // dominates curvature).
        XCTAssertLessThanOrEqual(meanDriftAbs, 100,
            "fast_4k mean |X drift| must be ≤ 100px to stay subtle — got \(meanDriftAbs)px. "
            + "Over 100 means the trajectory looks like skewed flight, not curl. "
            + "Likely root cause: noise frequency too low.")

        // Sign-change count is the direct "is it curving" signature:
        // 0 = straight line, ≥1 = curl. Mean ≥ 1.0 ensures at least
        // half the slots show at least one inflection per lifetime.
        XCTAssertGreaterThanOrEqual(meanSignChanges, 1.0,
            "fast_4k mean vx sign-changes per 2s lifetime must be ≥ 1.0 to qualify "
            + "as curl — got \(meanSignChanges). 0 = pure diagonal, fails visual.")
    }

    // MARK: - P2: Determinism

    /// Property: same (slot, age) inputs produce identical velocity —
    /// the simplex noise is deterministic, no hidden RNG state. Critical
    /// because `applyRemapValue` is called every frame and any
    /// non-determinism would manifest as flickering.
    func test_P2_determinism() throws {
        let rangeMin = SIMD3<Float>(-200, -400, 0)
        let rangeMax = SIMD3<Float>(200, -2400, 1)
        for slot in 0..<16 {
            for ageMs in stride(from: 0, to: 2000, by: 17) {
                let age = Float(ageMs) / 1000.0
                let v1 = Self.remapVelocity(slotIndex: slot, age: age, rangeMin: rangeMin, rangeMax: rangeMax)
                let v2 = Self.remapVelocity(slotIndex: slot, age: age, rangeMin: rangeMin, rangeMax: rangeMax)
                XCTAssertEqual(v1.x, v2.x, accuracy: 0)
                XCTAssertEqual(v1.y, v2.y, accuracy: 0)
                XCTAssertEqual(v1.z, v2.z, accuracy: 0)
            }
        }
    }

    // MARK: - P3: Slot decorrelation

    /// Property: slotPhase decorrelation actually decorrelates — adjacent
    /// slots at the same age have measurably different vx most of the
    /// time. Catches a regression where slotPhase = 0 (banding bug) or
    /// slotPhase too small (visible periodicity across slots).
    func test_P3_slotsAreDecorrelated() throws {
        let rangeMin = SIMD3<Float>(-200, -400, 0)
        let rangeMax = SIMD3<Float>(200, -2400, 1)

        // At a fixed age, slot-to-slot vx values should span a
        // substantial range (not all near the same value).
        let age: Float = 1.0
        var vxs: [Float] = []
        for slot in 0..<32 {
            let v = Self.remapVelocity(slotIndex: slot, age: age, rangeMin: rangeMin, rangeMax: rangeMax)
            vxs.append(v.x)
        }
        let span = (vxs.max() ?? 0) - (vxs.min() ?? 0)
        // Output range is 400 wide (-200..200). A well-decorrelated
        // sample over 32 slots should span at least 60% of the range.
        XCTAssertGreaterThanOrEqual(span, 240,
            "Slot-to-slot vx span must be ≥ 240 (60% of output range). "
            + "Got \(span). Smaller means slotPhase isn't decorrelating "
            + "particles → visible banding bug.")
    }

    // MARK: - P4: Y-axis falls downward

    /// Property: the WE Y-up → screen Y-down flip is preserved.
    /// `outputrangemin/max y` are negative in WE convention (downward
    /// fall), and we negate the lerped result so screen-space y becomes
    /// positive (screen Y-down = downward). For fast_4k (Y∈[-2400, -400])
    /// every sample must produce vy > 0.
    func test_P4_fast4k_yIsAlwaysDownward() throws {
        let rangeMin = SIMD3<Float>(-200, -400, 0)
        let rangeMax = SIMD3<Float>(200, -2400, 1)
        for slot in 0..<8 {
            for ageMs in stride(from: 0, to: 2000, by: 50) {
                let age = Float(ageMs) / 1000.0
                let v = Self.remapVelocity(slotIndex: slot, age: age, rangeMin: rangeMin, rangeMax: rangeMax)
                XCTAssertGreaterThan(v.y, 0,
                    "vy must be positive (screen Y-down = falling) for fast_4k. "
                    + "Got vy=\(v.y) at slot=\(slot) age=\(age). "
                    + "Negative means Y-up→Y-down flip regressed.")
                // Magnitude bounds: lerp of [-2400, -400] negated is [400, 2400].
                XCTAssertGreaterThanOrEqual(v.y, 400)
                XCTAssertLessThanOrEqual(v.y, 2400)
            }
        }
    }
}
