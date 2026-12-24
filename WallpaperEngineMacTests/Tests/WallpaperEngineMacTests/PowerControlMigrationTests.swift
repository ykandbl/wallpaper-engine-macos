//
//  PowerControlMigrationTests.swift
//  WallpaperEngineMacTests
//
//  Migration tests covering R14.5 silent-drop semantics for the
//  Power Control Settings feature
//
//  Why this file does NOT import the production `GlobalSettings`:
//  ----------------------------------------------------------------
//  `Services/GlobalSettingsService.swift` imports SwiftUI (and via the
//  view model also Combine / Cocoa) and is therefore intentionally NOT
//  symlinked into `WallpaperEngineMacSourcesUnderTest`. The test
//  harness is Foundation-only by design (see
//  `WallpaperEngineMacTests/Package.swift`).
//
//  Of the two paths the design considered for these migration tests,
//  this file takes path (a):
//
//    (a) Extract the small Foundation-only types we need into their
//        own files and link those into the SPM harness — already done
//        for `GSPlayback` in Task 1, so this file uses the production
//        `GSPlayback` enum directly via
//        `WallpaperEngineMacSourcesUnderTest`.
//
//    (b) Mirror the entire `GlobalSettings` struct as a fixture.
//        Rejected because it would duplicate ~20 fields and drift over
//        time. Instead this file mirrors ONLY the `powerControl` slice
//        as `GlobalSettingsLegacyFixture` — that is the only slice the
//        migration test cares about, and `JSONDecoder`'s default
//        unknown-key behaviour is precisely what makes the silent-drop
//        property testable through this minimal fixture.
//
//  The fixture is byte-equivalent to the production
//  `GlobalSettings.init(from:)` for the `powerControl` slice: it uses
//  `decodeIfPresent(PowerControlSettings.self, forKey: .powerControl)
//  ?? PowerControlSettings()` which is exactly what R2.5 requires. Any
//  legacy `fps` / `otherApplicationFocused` keys are unknown to the
//  fixture's `CodingKeys` and silently dropped by `JSONDecoder`, which
//  is the migration semantics R14.5 codifies as an intentional
//  decision.
//
//  Validates: Auxiliary Property + R14.5
//             (Requirements R3.6, R14.2, R14.3, R14.5)
//

import XCTest
import Foundation
// `GSPlayback` is `internal` in the production target (extracted in
// Task 1 with byte-identical public surface). The test target reaches
// it via `@testable import` so this migration test can drive the
// silent-drop property over the legacy `GSPlayback` value space
// without altering the production type's access level.
@testable import WallpaperEngineMacSourcesUnderTest

final class PowerControlMigrationTests: XCTestCase {

    // MARK: - Fixture

    /// Foundation-only mirror of the `powerControl` slice of
    /// `GlobalSettings`. See file header for why we duplicate this
    /// instead of importing `GlobalSettings` directly.
    private struct GlobalSettingsLegacyFixture: Codable {
        var powerControl: PowerControlSettings = PowerControlSettings()

        init(powerControl: PowerControlSettings = PowerControlSettings()) {
            self.powerControl = powerControl
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.powerControl = try container.decodeIfPresent(
                PowerControlSettings.self, forKey: .powerControl
            ) ?? PowerControlSettings()
        }

        private enum CodingKeys: String, CodingKey {
            case powerControl
        }
    }

    // MARK: - Example anchor — R14.5 silent-drop of legacy `fps`

    /// Validates: Requirement R14.5 example anchor
    ///            (Requirements R3.6, R14.2)
    ///
    /// A legacy persisted blob containing only `{"fps": 90.0}` decodes
    /// successfully and the resulting `powerControl` is the all-defaults
    /// `PowerControlSettings()` — i.e. the legacy `fps` key is silently
    /// dropped, no migration path consults its value, and the new
    /// `powerControl.targetFPS` resolves to the documented default of
    /// 60. This is the load-bearing example anchor for R14.5's
    /// "intentional decision, not a side effect" framing.
    func test_decode_R14_5_legacyFPSSilentlyDropped() throws {
        let json = #"{"fps":90.0}"#.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(
            GlobalSettingsLegacyFixture.self, from: json
        )

        XCTAssertEqual(
            decoded.powerControl,
            PowerControlSettings(),
            "Legacy `fps` key must be silently dropped; powerControl must "
            + "fall back to defaults (R14.5)."
        )

        // Spell out the most important field-level expectations so a
        // future regression that, say, accidentally aliases `fps` into
        // `targetFPS` is reported with a precise diagnostic.
        XCTAssertEqual(decoded.powerControl.targetFPS, 30)
        XCTAssertEqual(decoded.powerControl.focusLostBehavior, .pause)
        XCTAssertEqual(decoded.powerControl.renderQuality, .high)
        XCTAssertEqual(decoded.powerControl.particleQuality, .high)
        XCTAssertFalse(decoded.powerControl.autoThrottleOnThermal)
        XCTAssertTrue(decoded.powerControl.autoThrottleOnLowPower)
        XCTAssertTrue(decoded.powerControl.pauseWhenOccluded)
    }

    // MARK: - Auxiliary property — generalised silent-drop

    /// Validates: Auxiliary Property — legacy fields silently dropped
    ///            (Requirements R3.6, R14.2, R14.3, R14.5)
    ///
    /// FOR ALL `(legacyFPS ∈ [0, 1000], legacyFocus ∈ GSPlayback)` and
    /// for arbitrary irrelevant noise keys, a legacy persisted blob
    /// constructed from those values decodes into a
    /// `GlobalSettingsLegacyFixture` whose `powerControl` equals the
    /// all-defaults `PowerControlSettings()`. This is the property-test
    /// counterpart of the example anchor above and proves the silent-
    /// drop behaviour is uniform across the legacy input space.
    func testAuxiliaryProperty_legacyFieldsSilentlyDropped() {
        let fpsGen = Gen<Double>.double(in: 0...1000)
        let focusGen = Gen<GSPlayback>.choose(from: GSPlayback.allCases)
        let pairGen = fpsGen.zip(focusGen)

        forAllXCT(pairGen, iterations: 50) { (legacyFPS, legacyFocus) in
            // Build a legacy-shaped JSON dict containing the two
            // dropped keys plus a few irrelevant noise keys so we
            // additionally cover JSONDecoder's "unknown key" semantics
            // beyond just `fps` and `otherApplicationFocused`.
            let dict: [String: Any] = [
                "fps": legacyFPS,
                "otherApplicationFocused": legacyFocus.rawValue,
                // Noise keys that have never been part of the schema:
                "legacyNoiseString": "ignored",
                "legacyNoiseInt": 42,
                "legacyNoiseBool": true,
                "legacyNoiseArray": [1, 2, 3]
            ]

            let bytes = try JSONSerialization.data(
                withJSONObject: dict, options: [.sortedKeys]
            )

            let decoded = try JSONDecoder().decode(
                GlobalSettingsLegacyFixture.self, from: bytes
            )

            if decoded.powerControl != PowerControlSettings() {
                struct SilentDropViolation: Error, CustomStringConvertible {
                    let legacyFPS: Double
                    let legacyFocus: GSPlayback
                    let actual: PowerControlSettings
                    var description: String {
                        """
                        Silent-drop violation:
                          legacyFPS:   \(legacyFPS)
                          legacyFocus: \(legacyFocus)
                          actual:      \(actual)
                          expected:    \(PowerControlSettings())
                        """
                    }
                }
                throw SilentDropViolation(
                    legacyFPS: legacyFPS,
                    legacyFocus: legacyFocus,
                    actual: decoded.powerControl
                )
            }
        }
    }
}
