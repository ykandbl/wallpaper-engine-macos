//
//  PerformancePolicyExampleTests.swift
//  WallpaperEngineMacTests
//
//  Anchor (example) tests for `PerformancePolicy.resolve(...)`. While
//  Properties 2/3/8 in `PerformancePolicyPropertyTests` already enforce
//  the upper-bound semantics across the cross product, R8.3–R8.6 each
//  define a precise `(effectiveTargetFPS, effectiveRenderQuality)`
//  tuple for a specific thermal state, and R9.3 / R9.5 anchor the
//  low-power-mode map and the strictest-cap-wins rule. Locking those
//  exact tuples down here gives a regression-detectable signal whenever
//  the design table is touched.
//
//  Each test fixes `focusState = .appOrFinderFocused` so the focus
//  branch trivially passes through `(false, false, true)` and the
//  thermal / low-power layers are isolated.
//
//  Validates: R8.3, R8.4, R8.5, R8.6, R9.3, R9.5
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PerformancePolicyExampleTests: XCTestCase {

    // Common high-headroom baseline that lets each thermal cap actually
    // bite. `targetFPS = 60` and `renderQuality = .ultra` provide the
    // highest user-selectable baseline.
    private func baseline(
        autoThrottleOnThermal: Bool = false,
        autoThrottleOnLowPower: Bool = false
    ) -> PowerControlSettings {
        PowerControlSettings(
            targetFPS: 60,
            renderQuality: .ultra,
            particleQuality: .high,
            focusLostBehavior: .pause,
            autoThrottleOnThermal: autoThrottleOnThermal,
            autoThrottleOnLowPower: autoThrottleOnLowPower
        )
    }

    // MARK: - Thermal map (R8.3 – R8.6)

    /// Validates: R8.3
    ///
    /// `autoThrottleOnThermal = true` AND `thermalState = .nominal`
    /// preserves the user's settings.
    func test_thermalMap_R8_3_nominalKeepsSettings() {
        let cfg = PerformancePolicy.resolve(
            settings: baseline(autoThrottleOnThermal: true),
            thermalState: .nominal,
            lowPowerMode: false,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg.effectiveTargetFPS, 60)
        XCTAssertEqual(cfg.effectiveRenderQuality, .ultra)
    }

    /// Validates: R8.4
    ///
    /// `.fair` caps to `(min(targetFPS, 60), renderQuality.cappedAt(.high))`.
    func test_thermalMap_R8_4_fairCaps60High() {
        let cfg = PerformancePolicy.resolve(
            settings: baseline(autoThrottleOnThermal: true),
            thermalState: .fair,
            lowPowerMode: false,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg.effectiveTargetFPS, 60)
        XCTAssertEqual(cfg.effectiveRenderQuality, .high)
    }

    /// Validates: R8.5
    ///
    /// `.serious` caps to `(min(targetFPS, 30), renderQuality.cappedAt(.medium))`.
    func test_thermalMap_R8_5_seriousCaps30Medium() {
        let cfg = PerformancePolicy.resolve(
            settings: baseline(autoThrottleOnThermal: true),
            thermalState: .serious,
            lowPowerMode: false,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg.effectiveTargetFPS, 30)
        XCTAssertEqual(cfg.effectiveRenderQuality, .medium)
    }

    /// Validates: R8.6
    ///
    /// `.critical` collapses to `(min(targetFPS, 30), .low)`
    /// regardless of the user's `renderQuality` ceiling.
    func test_thermalMap_R8_6_criticalCaps30Low() {
        let cfg = PerformancePolicy.resolve(
            settings: baseline(autoThrottleOnThermal: true),
            thermalState: .critical,
            lowPowerMode: false,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg.effectiveTargetFPS, 30)
        XCTAssertEqual(cfg.effectiveRenderQuality, .low)
    }

    // MARK: - Low-power map (R9.3)

    /// Validates: R9.3
    ///
    /// `autoThrottleOnLowPower = true && lowPowerMode = true` (with
    /// thermal throttling off and `thermalState = .nominal`) caps to
    /// `(min(targetFPS, 30), renderQuality.cappedAt(.medium))`.
    func test_lowPowerMode_R9_3_caps30Medium() {
        let cfg = PerformancePolicy.resolve(
            settings: baseline(
                autoThrottleOnThermal: false,
                autoThrottleOnLowPower: true
            ),
            thermalState: .nominal,
            lowPowerMode: true,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg.effectiveTargetFPS, 30)
        XCTAssertEqual(cfg.effectiveRenderQuality, .medium)
    }

    // MARK: - Strictest cap wins (R9.5)

    /// Validates: R9.5
    ///
    /// Both auto-throttle flags on, `thermalState = .fair` (would yield
    /// `(60, .high)` alone) and `lowPowerMode = true` (further caps to
    /// `(30, .medium)`). Final config must be `(30, .medium)` —
    /// elementwise minimum / strictest-cap-wins.
    func test_R9_5_strictestCapWins() {
        let cfg = PerformancePolicy.resolve(
            settings: baseline(
                autoThrottleOnThermal: true,
                autoThrottleOnLowPower: true
            ),
            thermalState: .fair,
            lowPowerMode: true,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg.effectiveTargetFPS, 30)
        XCTAssertEqual(cfg.effectiveRenderQuality, .medium)
    }
}
