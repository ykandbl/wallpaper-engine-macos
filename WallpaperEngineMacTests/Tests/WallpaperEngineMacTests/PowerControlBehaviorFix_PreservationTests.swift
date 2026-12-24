//
//  PowerControlBehaviorFix_PreservationTests.swift
//  WallpaperEngineMacTests
//
//  Preservation property tests for the power-control-behavior-fix spec.
//
//  **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 3.6**
//
//  Property 2: Preservation — Existing Behavior Unchanged When No New
//  Conditions Active
//
//  These tests encode the CURRENT behavior of `PerformancePolicy.resolve()`
//  on UNFIXED code. They MUST PASS now and continue to pass after the fix
//  is implemented, confirming no regressions in:
//    - appOrFinderFocused invariant (always false/false/true)
//    - effectiveTargetFPS never exceeds settings.targetFPS
//    - effectiveRenderQuality never exceeds settings.renderQuality
//    - Thermal caps produce expected reductions
//    - focusLostBehavior dispatch works correctly for each case
//    - particleQuality pass-through
//    - Determinism (same inputs → same outputs)
//
//  After the fix lands, these same tests will be re-run with the NEW
//  overload `resolve(..., conditions: SystemConditions(focusState: f))`
//  (all new flags false) to confirm the new path produces IDENTICAL
//  output to the old path.
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PowerControlBehaviorFix_PreservationTests: XCTestCase {

    // MARK: - Generators

    /// Generator for `ProcessInfo.ThermalState` — reused across all
    /// preservation properties.
    private static var genThermalState: Gen<ProcessInfo.ThermalState> {
        Gen<ProcessInfo.ThermalState>.choose(
            from: [.nominal, .fair, .serious, .critical]
        )
    }

    /// Generator for `PerformanceCapSettings` with randomized but valid
    /// values. fpsCap ∈ [30, 60], qualityCap ∈ RenderQuality.allCases.
    private static var genCapSettings: Gen<PerformanceCapSettings> {
        Gen<PerformanceCapSettings> { rng in
            let fps = Gen<Int>.int(
                in: PowerControlSettings.minimumTargetFPS...PowerControlSettings.maximumTargetFPS
            ).run(&rng)
            let quality = Gen<RenderQuality>.renderQuality.run(&rng)
            return PerformanceCapSettings(fpsCap: fps, qualityCap: quality)
        }
    }

    /// Generator for `PerformanceCaps` with randomized per-trigger caps.
    private static var genCaps: Gen<PerformanceCaps> {
        Gen<PerformanceCaps> { rng in
            PerformanceCaps(
                thermalFair: Self.genCapSettings.run(&rng),
                thermalSerious: Self.genCapSettings.run(&rng),
                thermalCritical: Self.genCapSettings.run(&rng),
                lowPower: Self.genCapSettings.run(&rng)
            )
        }
    }

    /// Extended generator for `PowerControlSettings` that also randomizes
    /// `caps` for broader coverage of thermal/low-power cap composition.
    private static var genSettingsWithCaps: Gen<PowerControlSettings> {
        Gen<PowerControlSettings> { rng in
            let targetFPS = Gen<Int>.int(
                in: PowerControlSettings.minimumTargetFPS...PowerControlSettings.maximumTargetFPS
            ).run(&rng)
            let render = Gen<RenderQuality>.renderQuality.run(&rng)
            let particle = Gen<ParticleQuality>.particleQuality.run(&rng)
            let focus = Gen<FocusLostBehavior>.focusLostBehavior.run(&rng)
            let thermal = Gen<Bool>.bool.run(&rng)
            let lowPower = Gen<Bool>.bool.run(&rng)
            let caps = Self.genCaps.run(&rng)
            return PowerControlSettings(
                targetFPS: targetFPS,
                renderQuality: render,
                particleQuality: particle,
                focusLostBehavior: focus,
                autoThrottleOnThermal: thermal,
                autoThrottleOnLowPower: lowPower,
                caps: caps
            )
        }
    }

    /// Test-local rank helper because `RenderQuality.rank` is fileprivate
    /// in the production type.
    private func rankOf(_ q: RenderQuality) -> Int {
        switch q {
        case .low:    return 0
        case .medium: return 1
        case .high:   return 2
        case .ultra:  return 3
        }
    }

    // MARK: - Property 2a: appOrFinderFocused invariant

    /// **Validates: Requirements 3.1**
    ///
    /// For all `(settings, thermalState, lowPowerMode)` with
    /// `focusState = .appOrFinderFocused`, the result is always
    /// `(shouldMute=false, shouldPause=false, shouldRender=true)`.
    func test_preservation_appOrFinderFocused_alwaysFullRender() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)

        forAllXCT(gen, iterations: 200) { tuple in
            let ((settings, thermal), lowPower) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: .appOrFinderFocused
            )

            if cfg.shouldMute != false
                || cfg.shouldPause != false
                || cfg.shouldRender != true {
                struct AppFocusInvariantViolation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let thermal: ProcessInfo.ThermalState
                    let lowPower: Bool
                    let cfg: EffectivePerformanceConfig
                    var description: String {
                        """
                        appOrFinderFocused must always give \
                        (mute=false, pause=false, render=true), got \
                        (mute=\(cfg.shouldMute), pause=\(cfg.shouldPause), \
                        render=\(cfg.shouldRender)) for \
                        thermal=\(thermal), lowPower=\(lowPower), \
                        settings=\(settings)
                        """
                    }
                }
                throw AppFocusInvariantViolation(
                    settings: settings, thermal: thermal,
                    lowPower: lowPower, cfg: cfg
                )
            }
        }
    }

    // MARK: - Property 2b: effectiveTargetFPS never exceeds settings.targetFPS

    /// **Validates: Requirements 3.3, 3.4**
    ///
    /// For all inputs, `cfg.effectiveTargetFPS <= settings.targetFPS`.
    func test_preservation_effectiveTargetFPS_neverExceedsSettings() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((settings, thermal), lowPower), focus) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: focus
            )

            if cfg.effectiveTargetFPS > settings.targetFPS {
                struct FPSExceedsSettings: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let thermal: ProcessInfo.ThermalState
                    let lowPower: Bool
                    let focus: FocusState
                    let actualFPS: Int
                    var description: String {
                        """
                        effectiveTargetFPS=\(actualFPS) exceeds \
                        settings.targetFPS=\(settings.targetFPS) for \
                        thermal=\(thermal), lowPower=\(lowPower), \
                        focus=\(focus)
                        """
                    }
                }
                throw FPSExceedsSettings(
                    settings: settings, thermal: thermal,
                    lowPower: lowPower, focus: focus,
                    actualFPS: cfg.effectiveTargetFPS
                )
            }
        }
    }

    // MARK: - Property 2c: effectiveRenderQuality never exceeds settings.renderQuality

    /// **Validates: Requirements 3.3, 3.4**
    ///
    /// For all inputs, `rank(cfg.effectiveRenderQuality) <=
    /// rank(settings.renderQuality)`.
    func test_preservation_effectiveRenderQuality_neverExceedsSettings() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((settings, thermal), lowPower), focus) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: focus
            )

            if self.rankOf(cfg.effectiveRenderQuality) > self.rankOf(settings.renderQuality) {
                struct QualityExceedsSettings: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfgQuality: RenderQuality
                    var description: String {
                        """
                        effectiveRenderQuality=\(cfgQuality) exceeds \
                        settings.renderQuality=\(settings.renderQuality)
                        """
                    }
                }
                throw QualityExceedsSettings(
                    settings: settings,
                    cfgQuality: cfg.effectiveRenderQuality
                )
            }
        }
    }

    // MARK: - Property 2d: Thermal caps produce expected reductions

    /// **Validates: Requirements 3.3**
    ///
    /// When `autoThrottleOnThermal == true` and thermal state is non-nominal,
    /// the effective FPS is capped at the configured cap value (or lower if
    /// settings.targetFPS is already below the cap).
    func test_preservation_thermalCaps_produceExpectedReductions() {
        let gen = Self.genSettingsWithCaps
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let ((generated, lowPower), focus) = tuple
            var settings = generated
            settings.autoThrottleOnThermal = true

            // Test each non-nominal thermal state
            let thermalStates: [(ProcessInfo.ThermalState, KeyPath<PerformanceCaps, PerformanceCapSettings>)] = [
                (.fair, \.thermalFair),
                (.serious, \.thermalSerious),
                (.critical, \.thermalCritical)
            ]

            for (thermal, capPath) in thermalStates {
                let cfg = PerformancePolicy.resolve(
                    settings: settings,
                    thermalState: thermal,
                    lowPowerMode: lowPower,
                    focusState: focus
                )

                let expectedFPSCap = settings.caps[keyPath: capPath].fpsCap
                let expectedQualityCap = settings.caps[keyPath: capPath].qualityCap

                // FPS should be at most min(settings.targetFPS, capFPS)
                let maxAllowedFPS = min(settings.targetFPS, expectedFPSCap)
                if cfg.effectiveTargetFPS > maxAllowedFPS {
                    struct ThermalFPSCapViolation: Error, CustomStringConvertible {
                        let thermal: ProcessInfo.ThermalState
                        let settings: PowerControlSettings
                        let actualFPS: Int
                        let maxAllowed: Int
                        var description: String {
                            """
                            thermal=\(thermal): effectiveTargetFPS=\(actualFPS) \
                            exceeds maxAllowed=\(maxAllowed) \
                            (settings.targetFPS=\(settings.targetFPS), \
                            cap=\(maxAllowed))
                            """
                        }
                    }
                    throw ThermalFPSCapViolation(
                        thermal: thermal, settings: settings,
                        actualFPS: cfg.effectiveTargetFPS,
                        maxAllowed: maxAllowedFPS
                    )
                }

                // Quality should be at most min(settings.renderQuality, capQuality)
                let maxAllowedQualityRank = min(
                    self.rankOf(settings.renderQuality),
                    self.rankOf(expectedQualityCap)
                )
                if self.rankOf(cfg.effectiveRenderQuality) > maxAllowedQualityRank {
                    struct ThermalQualityCapViolation: Error, CustomStringConvertible {
                        let thermal: ProcessInfo.ThermalState
                        let settings: PowerControlSettings
                        let cfgQuality: RenderQuality
                        let capQuality: RenderQuality
                        var description: String {
                            """
                            thermal=\(thermal): effectiveRenderQuality=\(cfgQuality) \
                            exceeds cap=\(capQuality) (settings.renderQuality=\(settings.renderQuality))
                            """
                        }
                    }
                    throw ThermalQualityCapViolation(
                        thermal: thermal, settings: settings,
                        cfgQuality: cfg.effectiveRenderQuality,
                        capQuality: expectedQualityCap
                    )
                }
            }
        }
    }

    // MARK: - Property 2e: focusLostBehavior dispatch correctness

    /// **Validates: Requirements 3.2**
    ///
    /// For each `FocusLostBehavior` case with `focusState == .otherAppFocused`,
    /// the (shouldMute, shouldPause, shouldRender) triple matches the
    /// expected dispatch per R7.4–R7.7.
    func test_preservation_focusLostBehavior_dispatchCorrectness() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)

        // Test each focusLostBehavior case
        let behaviors: [(FocusLostBehavior, Bool, Bool, Bool)] = [
            // (behavior, expectedMute, expectedPause, expectedRender)
            (.continueRunning, false, false, true),
            (.mute,            true,  false, true),
            (.pause,           false, true,  true),
            (.stop,            true,  true,  false),
        ]

        for (behavior, expectedMute, expectedPause, expectedRender) in behaviors {
            forAllXCT(gen, iterations: 100) { tuple in
                let ((generated, thermal), lowPower) = tuple
                var settings = generated
                settings.focusLostBehavior = behavior

                let cfg = PerformancePolicy.resolve(
                    settings: settings,
                    thermalState: thermal,
                    lowPowerMode: lowPower,
                    focusState: .otherAppFocused
                )

                if cfg.shouldMute != expectedMute
                    || cfg.shouldPause != expectedPause
                    || cfg.shouldRender != expectedRender {
                    struct FocusLostDispatchViolation: Error, CustomStringConvertible {
                        let behavior: FocusLostBehavior
                        let settings: PowerControlSettings
                        let cfg: EffectivePerformanceConfig
                        let expectedMute: Bool
                        let expectedPause: Bool
                        let expectedRender: Bool
                        var description: String {
                            """
                            focusLostBehavior=\(behavior) with otherAppFocused: \
                            expected (mute=\(expectedMute), pause=\(expectedPause), \
                            render=\(expectedRender)), got (mute=\(cfg.shouldMute), \
                            pause=\(cfg.shouldPause), render=\(cfg.shouldRender))
                            """
                        }
                    }
                    throw FocusLostDispatchViolation(
                        behavior: behavior, settings: settings, cfg: cfg,
                        expectedMute: expectedMute,
                        expectedPause: expectedPause,
                        expectedRender: expectedRender
                    )
                }
            }
        }
    }

    // MARK: - Property 2f: particleQuality always equals settings.particleQuality

    /// **Validates: Requirements 3.5**
    ///
    /// For all inputs, `cfg.particleQuality == settings.particleQuality`.
    func test_preservation_particleQuality_alwaysPassedThrough() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((settings, thermal), lowPower), focus) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: focus
            )

            if cfg.particleQuality != settings.particleQuality {
                struct ParticleQualityMismatch: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfgParticle: ParticleQuality
                    var description: String {
                        """
                        particleQuality mismatch: settings=\(settings.particleQuality), \
                        cfg=\(cfgParticle)
                        """
                    }
                }
                throw ParticleQualityMismatch(
                    settings: settings,
                    cfgParticle: cfg.particleQuality
                )
            }
        }
    }

    // MARK: - Property 2g: Low-power caps produce expected reductions

    /// **Validates: Requirements 3.3**
    ///
    /// When `autoThrottleOnLowPower == true` and `lowPowerMode == true`,
    /// the effective FPS is capped at the configured low-power cap value.
    func test_preservation_lowPowerCaps_produceExpectedReductions() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let ((generated, thermal), focus) = tuple
            var settings = generated
            settings.autoThrottleOnLowPower = true

            let cfg = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: true,
                focusState: focus
            )

            // FPS should be at most min(settings.targetFPS, lowPower.fpsCap,
            // thermalCap if thermal throttle is on)
            let lowPowerFPSCap = settings.caps.lowPower.fpsCap
            var maxAllowedFPS = min(settings.targetFPS, lowPowerFPSCap)

            // If thermal throttle is also on, it compounds
            if settings.autoThrottleOnThermal {
                let thermalCap: Int
                switch thermal {
                case .nominal: thermalCap = settings.targetFPS
                case .fair: thermalCap = settings.caps.thermalFair.fpsCap
                case .serious: thermalCap = settings.caps.thermalSerious.fpsCap
                case .critical: thermalCap = settings.caps.thermalCritical.fpsCap
                @unknown default: thermalCap = settings.caps.thermalCritical.fpsCap
                }
                maxAllowedFPS = min(maxAllowedFPS, thermalCap)
            }

            if cfg.effectiveTargetFPS > maxAllowedFPS {
                struct LowPowerFPSCapViolation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let thermal: ProcessInfo.ThermalState
                    let actualFPS: Int
                    let maxAllowed: Int
                    var description: String {
                        """
                        lowPower+thermal=\(thermal): effectiveTargetFPS=\(actualFPS) \
                        exceeds maxAllowed=\(maxAllowed)
                        """
                    }
                }
                throw LowPowerFPSCapViolation(
                    settings: settings, thermal: thermal,
                    actualFPS: cfg.effectiveTargetFPS,
                    maxAllowed: maxAllowedFPS
                )
            }
        }
    }

    // MARK: - Property 2h: No-throttle invariant preserved

    /// **Validates: Requirements 3.4**
    ///
    /// When both `autoThrottleOnThermal == false` and
    /// `autoThrottleOnLowPower == false`, the effective FPS and quality
    /// equal the settings values exactly (no caps applied).
    func test_preservation_noThrottle_settingsPassedThrough() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((generated, thermal), lowPower), focus) = tuple
            var settings = generated
            settings.autoThrottleOnThermal = false
            settings.autoThrottleOnLowPower = false

            let cfg = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: focus
            )

            if cfg.effectiveTargetFPS != settings.targetFPS
                || cfg.effectiveRenderQuality != settings.renderQuality {
                struct NoThrottleViolation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfg: EffectivePerformanceConfig
                    var description: String {
                        """
                        no-throttle invariant violated: \
                        settings(targetFPS=\(settings.targetFPS), \
                        renderQuality=\(settings.renderQuality)) \
                        cfg(effFPS=\(cfg.effectiveTargetFPS), \
                        effQuality=\(cfg.effectiveRenderQuality))
                        """
                    }
                }
                throw NoThrottleViolation(settings: settings, cfg: cfg)
            }
        }
    }

    // MARK: - Property 2i: Determinism — same inputs produce same outputs

    /// **Validates: Requirements 3.6**
    ///
    /// `resolve(...)` is a pure function: invoking it twice with equal
    /// inputs returns equal `EffectivePerformanceConfig` values.
    func test_preservation_determinism_sameInputsSameOutputs() {
        let gen = Self.genSettingsWithCaps
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((settings, thermal), lowPower), focus) = tuple
            let cfg1 = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: focus
            )
            let cfg2 = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                focusState: focus
            )

            if cfg1 != cfg2 {
                struct DeterminismViolation: Error, CustomStringConvertible {
                    let cfg1: EffectivePerformanceConfig
                    let cfg2: EffectivePerformanceConfig
                    var description: String {
                        "resolve() non-deterministic: \(cfg1) vs \(cfg2)"
                    }
                }
                throw DeterminismViolation(cfg1: cfg1, cfg2: cfg2)
            }
        }
    }
}
