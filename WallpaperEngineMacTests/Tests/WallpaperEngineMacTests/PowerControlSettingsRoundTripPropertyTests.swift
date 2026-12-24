//
//  PowerControlSettingsRoundTripPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based tests for `PowerControlSettings` Codable behaviour:
//
//    Property 1  — `targetFPS` clamp on decode (R1.7).
//    Property 10 — JSON round-trip equality for any in-range value
//                  (R2.8, R13.10).
//
//  The generators at the bottom of the file are reused by the policy
//  test file (`PerformancePolicyPropertyTests.swift`) once Task 3.4
//  fills in the `resolve(...)`-based properties.
//
//  Validates: Property 1 (Requirement R1.7),
//             Property 10 (Requirements R2.8, R13.10)
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PowerControlSettingsRoundTripPropertyTests: XCTestCase {

    func test_60FPSProductCeiling_appliesToInitializersAndPersistedValues() throws {
        XCTAssertEqual(PowerControlSettings(targetFPS: 120).targetFPS, 60)
        XCTAssertEqual(
            PerformanceCapSettings(fpsCap: 120, qualityCap: .ultra).fpsCap,
            60
        )

        let persisted = Data(#"{"targetFPS":120}"#.utf8)
        let decoded = try JSONDecoder().decode(
            PowerControlSettings.self,
            from: persisted
        )
        XCTAssertEqual(decoded.targetFPS, 60)
    }

    // MARK: - Property 1 — targetFPS clamp on decode

    /// Validates: Property 1 (Requirement R1.7)
    ///
    /// For any integer `raw ∈ [-10_000, 10_000]` spliced into a
    /// `PowerControlSettings` JSON object as the `targetFPS` value,
    /// the decoded `targetFPS` equals `min(max(raw, 30), 60)` and
    /// therefore lies within the canonical `[30, 60]` range.
    func test_property01_targetFPSClampOnDecode() {
        let rawGen = Gen<Int>.int(in: -10_000...10_000)
        let pairGen = rawGen.zip(Gen.powerControlSettings)

        forAllXCT(pairGen, iterations: 200) { raw, baseline in
            // Encode the in-range baseline first so every key is present.
            let encoder = JSONEncoder()
            let originalBytes = try encoder.encode(baseline)

            // Re-parse to a mutable dictionary, splice the raw `targetFPS`,
            // and re-serialise. `JSONSerialization` accepts negative and
            // out-of-range Int values without complaint, which is exactly
            // what we want to feed the decoder.
            guard var dict = try JSONSerialization.jsonObject(
                with: originalBytes, options: []
            ) as? [String: Any] else {
                struct NotADictionary: Error {}
                throw NotADictionary()
            }
            dict["targetFPS"] = raw
            let mutatedBytes = try JSONSerialization.data(
                withJSONObject: dict,
                options: [.sortedKeys]
            )

            // Decode and verify the clamp.
            let decoded = try JSONDecoder().decode(
                PowerControlSettings.self,
                from: mutatedBytes
            )

            let expected = PowerControlSettings.clampTargetFPS(raw)
            if decoded.targetFPS != expected {
                struct ClampMismatch: Error, CustomStringConvertible {
                    let raw: Int
                    let expected: Int
                    let actual: Int
                    var description: String {
                        "Clamp violation: raw=\(raw) expected=\(expected) actual=\(actual)"
                    }
                }
                throw ClampMismatch(
                    raw: raw, expected: expected, actual: decoded.targetFPS
                )
            }

            // Range invariant.
            if decoded.targetFPS < PowerControlSettings.minimumTargetFPS
                || decoded.targetFPS > PowerControlSettings.maximumTargetFPS {
                struct RangeViolation: Error, CustomStringConvertible {
                    let raw: Int
                    let actual: Int
                    var description: String {
                        "Decoded targetFPS=\(actual) out of [30,60] for raw=\(raw)"
                    }
                }
                throw RangeViolation(raw: raw, actual: decoded.targetFPS)
            }
        }
    }

    // MARK: - Property 10 — JSON round-trip

    /// Validates: Property 10 (Requirements R2.8, R13.10)
    ///
    /// For any `PowerControlSettings s` with `targetFPS ∈ [30, 60]`,
    /// `JSONDecoder().decode(PowerControlSettings.self, from:
    /// JSONEncoder().encode(s)) == s`.
    func test_property10_jsonRoundTrip() {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        forAllXCT(Gen.powerControlSettings, iterations: 200) { settings in
            let data = try encoder.encode(settings)
            let decoded = try decoder.decode(
                PowerControlSettings.self, from: data
            )
            if decoded != settings {
                struct RoundTripMismatch: Error, CustomStringConvertible {
                    let original: PowerControlSettings
                    let decoded: PowerControlSettings
                    let json: String
                    var description: String {
                        """
                        Round-trip mismatch:
                          original: \(original)
                          decoded:  \(decoded)
                          json:     \(json)
                        """
                    }
                }
                throw RoundTripMismatch(
                    original: settings,
                    decoded: decoded,
                    json: String(data: data, encoding: .utf8) ?? "<non-utf8>"
                )
            }
        }
    }
}

// MARK: - Generators
//
// Defined at file scope (rather than inside the test class) so the
// `PerformancePolicyPropertyTests` file (Task 3.4) can reuse them
// without duplication. They sit on `Gen<T>` extensions keyed on
// `T`-where-clauses, mirroring the convention established by the
// existing PBT harness in `PBT/Gen.swift`.

extension Gen where T == RenderQuality {
    /// Uniform over the four `RenderQuality` cases.
    static var renderQuality: Gen<RenderQuality> {
        Gen<RenderQuality>.choose(from: RenderQuality.allCases)
    }
}

extension Gen where T == ParticleQuality {
    /// Uniform over the four `ParticleQuality` cases.
    static var particleQuality: Gen<ParticleQuality> {
        Gen<ParticleQuality>.choose(from: ParticleQuality.allCases)
    }
}

extension Gen where T == FocusLostBehavior {
    /// Uniform over the four `FocusLostBehavior` cases.
    static var focusLostBehavior: Gen<FocusLostBehavior> {
        Gen<FocusLostBehavior>.choose(from: FocusLostBehavior.allCases)
    }
}

extension Gen where T == FocusState {
    /// Uniform over the two `FocusState` cases.
    static var focusState: Gen<FocusState> {
        Gen<FocusState>.choose(from: FocusState.allCases)
    }
}

extension Gen where T == PowerControlSettings {
    /// Generator for `PowerControlSettings` with `targetFPS ∈ [30, 60]`
    /// so Property 10 is not perturbed by the clamp branch (Property 1
    /// covers the out-of-range path explicitly via JSON splicing).
    static var powerControlSettings: Gen<PowerControlSettings> {
        Gen<PowerControlSettings> { rng in
            let targetFPS = Gen<Int>.int(
                in: PowerControlSettings.minimumTargetFPS...PowerControlSettings.maximumTargetFPS
            ).run(&rng)
            let render = Gen<RenderQuality>.renderQuality.run(&rng)
            let particle = Gen<ParticleQuality>.particleQuality.run(&rng)
            let focus = Gen<FocusLostBehavior>.focusLostBehavior.run(&rng)
            let thermal = Gen<Bool>.bool.run(&rng)
            let lowPower = Gen<Bool>.bool.run(&rng)
            let pauseWhenOccluded = Gen<Bool>.bool.run(&rng)
            return PowerControlSettings(
                targetFPS: targetFPS,
                renderQuality: render,
                particleQuality: particle,
                focusLostBehavior: focus,
                autoThrottleOnThermal: thermal,
                autoThrottleOnLowPower: lowPower,
                pauseWhenOccluded: pauseWhenOccluded
            )
        }
    }
}
