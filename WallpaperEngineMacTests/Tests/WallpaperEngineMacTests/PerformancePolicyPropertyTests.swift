
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PerformancePolicyPropertyTests: XCTestCase {

    // MARK: - Inline generator: ProcessInfo.ThermalState
    //
    // `ProcessInfo.ThermalState` is a Foundation enum that is not
    // `CaseIterable`, so we list the four documented cases explicitly.
    // The `@unknown default` arm in `PerformancePolicy.resolve` takes
    // care of any future Apple-added cases — it is not exercised by
    // generators here on purpose.
    private static var genThermalState: Gen<ProcessInfo.ThermalState> {
        Gen<ProcessInfo.ThermalState>.choose(
            from: [.nominal, .fair, .serious, .critical]
        )
    }

    // Test-local rank helper because `RenderQuality.rank` is fileprivate
    // in the production type and not accessible from the SPM test
    // target. Mirrors the production order
    // `low(0) < medium(1) < high(2) < ultra(3)`.
    private func rankOf(_ q: RenderQuality) -> Int {
        switch q {
        case .low:    return 0
        case .medium: return 1
        case .high:   return 2
        case .ultra:  return 3
        }
    }

    // MARK: - Property 2 — effectiveTargetFPS within [30, settings.targetFPS]

    /// Validates: Property 2 (Requirements R8.8, R9.6, R13.2)
    ///
    /// For all `(settings, thermal, lowPower, focus)` with
    /// `settings.targetFPS ∈ [30, 60]`,
    /// `30 <= cfg.effectiveTargetFPS <= settings.targetFPS`.
    func test_property02_effectiveTargetFPSWithinRange() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((s, t), lp), f) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: f
            )

            if cfg.effectiveTargetFPS < 30 || cfg.effectiveTargetFPS > s.targetFPS {
                struct FPSOutOfRange: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let thermal: ProcessInfo.ThermalState
                    let lowPower: Bool
                    let focus: FocusState
                    let actualFPS: Int
                    var description: String {
                        """
                        effectiveTargetFPS=\(actualFPS) outside \
                        [30, \(settings.targetFPS)] for inputs \
                        (settings=\(settings), thermal=\(thermal), \
                        lowPower=\(lowPower), focus=\(focus))
                        """
                    }
                }
                throw FPSOutOfRange(
                    settings: s, thermal: t, lowPower: lp, focus: f,
                    actualFPS: cfg.effectiveTargetFPS
                )
            }
        }
    }

    // MARK: - Property 3 — effectiveRenderQuality bounded above

    /// Validates: Property 3 (Requirements R8.8, R9.6, R13.3)
    ///
    /// For all `(settings, thermal, lowPower, focus)`,
    /// `rank(cfg.effectiveRenderQuality) <= rank(settings.renderQuality)`.
    func test_property03_effectiveRenderQualityBoundedAbove() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((s, t), lp), f) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: f
            )

            let cfgRank = self.rankOf(cfg.effectiveRenderQuality)
            let settingsRank = self.rankOf(s.renderQuality)
            if cfgRank > settingsRank {
                struct QualityOverCap: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfgQuality: RenderQuality
                    var description: String {
                        """
                        effectiveRenderQuality=\(cfgQuality) exceeds \
                        settings.renderQuality=\(settings.renderQuality) \
                        for settings=\(settings)
                        """
                    }
                }
                throw QualityOverCap(
                    settings: s, cfgQuality: cfg.effectiveRenderQuality
                )
            }
        }
    }

    // MARK: - Property 4 — particleQuality pass-through

    /// Validates: Property 4 (Requirements R7.9, R13.4)
    ///
    /// For all inputs (including the `otherAppFocused × .stop` branch
    /// where `shouldRender == false`), `cfg.particleQuality ==
    /// settings.particleQuality`.
    func test_property04_particleQualityPassThrough() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((s, t), lp), f) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: f
            )
            if cfg.particleQuality != s.particleQuality {
                struct ParticleMutation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfg: EffectivePerformanceConfig
                    var description: String {
                        """
                        particleQuality changed: \
                        settings.particleQuality=\(settings.particleQuality) \
                        cfg.particleQuality=\(cfg.particleQuality)
                        """
                    }
                }
                throw ParticleMutation(settings: s, cfg: cfg)
            }
        }
    }

    // MARK: - Property 5 — appOrFinderFocused invariant

    /// Validates: Property 5 (Requirements R7.8, R13.5)
    ///
    /// For all `(settings, thermal, lowPower)`, fixing `focusState =
    /// .appOrFinderFocused`, `(shouldMute, shouldPause, shouldRender)
    /// == (false, false, true)` regardless of `focusLostBehavior`.
    func test_property05_appOrFinderFocusedInvariant() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)

        forAllXCT(gen, iterations: 200) { tuple in
            let ((s, t), lp) = tuple
            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: .appOrFinderFocused
            )
            if cfg.shouldMute != false
                || cfg.shouldPause != false
                || cfg.shouldRender != true {
                struct FocusInvariantViolation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfg: EffectivePerformanceConfig
                    var description: String {
                        """
                        appOrFinderFocused must give (false,false,true), \
                        got (mute=\(cfg.shouldMute), pause=\(cfg.shouldPause), \
                        render=\(cfg.shouldRender)) for settings=\(settings)
                        """
                    }
                }
                throw FocusInvariantViolation(settings: s, cfg: cfg)
            }
        }
    }

    // MARK: - Property 6 — otherAppFocused × .stop ⇒ !shouldRender

    /// Validates: Property 6 (Requirements R7.7, R13.6)
    ///
    /// For all `(settings, thermal, lowPower)` with `focusLostBehavior`
    /// overridden to `.stop` and `focusState = .otherAppFocused`,
    /// `(shouldMute, shouldPause, shouldRender) == (true, true, false)`.
    func test_property06_otherAppStopShouldNotRender() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)

        forAllXCT(gen, iterations: 200) { tuple in
            let ((generated, t), lp) = tuple
            // Override focusLostBehavior on the generated settings so we
            // exercise the .stop branch deterministically without
            // throwing away the rest of the random sample.
            var s = generated
            s.focusLostBehavior = .stop

            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: .otherAppFocused
            )
            if cfg.shouldMute != true
                || cfg.shouldPause != true
                || cfg.shouldRender != false {
                struct StopBranchViolation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfg: EffectivePerformanceConfig
                    var description: String {
                        """
                        otherAppFocused × .stop must give (true,true,false), \
                        got (mute=\(cfg.shouldMute), pause=\(cfg.shouldPause), \
                        render=\(cfg.shouldRender)) for settings=\(settings)
                        """
                    }
                }
                throw StopBranchViolation(settings: s, cfg: cfg)
            }
        }
    }

    // MARK: - Property 7 — no-throttle invariant

    /// Validates: Property 7 (Requirements R8.2, R13.7)
    ///
    /// For all `(settings, thermal, lowPower, focus)` with both
    /// auto-throttle flags `false`, `cfg.effectiveTargetFPS ==
    /// settings.targetFPS && cfg.effectiveRenderQuality ==
    /// settings.renderQuality`. (The mute/pause/render bits depend on
    /// the focus branch and are deliberately not constrained here.)
    func test_property07_noThrottleInvariant() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((generated, t), lp), f) = tuple
            // Force both auto-throttle flags off without rerolling the
            // rest of the sample.
            var s = generated
            s.autoThrottleOnThermal = false
            s.autoThrottleOnLowPower = false

            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: f
            )
            if cfg.effectiveTargetFPS != s.targetFPS
                || cfg.effectiveRenderQuality != s.renderQuality {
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
                throw NoThrottleViolation(settings: s, cfg: cfg)
            }
        }
    }

    // MARK: - Property 8 — thermal .critical collapses

    /// Validates: Property 8 (Requirements R8.6, R13.8)
    ///
    /// For all `(settings, lowPower, focus)` with
    /// `autoThrottleOnThermal = true` and `thermalState = .critical`,
    /// `cfg.effectiveTargetFPS <= 30 && cfg.effectiveRenderQuality ==
    /// .low`.
    func test_property08_thermalCriticalCollapses() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let ((generated, lp), f) = tuple
            var s = generated
            s.autoThrottleOnThermal = true

            let cfg = PerformancePolicy.resolve(
                settings: s, thermalState: .critical,
                lowPowerMode: lp, focusState: f
            )
            if cfg.effectiveTargetFPS > 30
                || cfg.effectiveRenderQuality != .low {
                struct CriticalCollapseViolation: Error, CustomStringConvertible {
                    let settings: PowerControlSettings
                    let cfg: EffectivePerformanceConfig
                    var description: String {
                        """
                        thermal .critical with throttle-on must collapse to \
                        (≤30, .low); got (effFPS=\(cfg.effectiveTargetFPS), \
                        effQuality=\(cfg.effectiveRenderQuality)) for \
                        settings=\(settings)
                        """
                    }
                }
                throw CriticalCollapseViolation(settings: s, cfg: cfg)
            }
        }
    }

    // MARK: - Property 9 — determinism / idempotence

    /// Validates: Property 9 (Requirements R7.3, R13.9)
    ///
    /// `resolve(...)` is a pure function: invoking it twice with equal
    /// inputs returns equal `EffectivePerformanceConfig` values.
    func test_property09_determinism() {
        let gen = Gen<PowerControlSettings>.powerControlSettings
            .zip(Self.genThermalState)
            .zip(Gen<Bool>.bool)
            .zip(Gen<FocusState>.focusState)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((s, t), lp), f) = tuple
            let cfg1 = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: f
            )
            let cfg2 = PerformancePolicy.resolve(
                settings: s, thermalState: t,
                lowPowerMode: lp, focusState: f
            )
            if cfg1 != cfg2 {
                struct DeterminismViolation: Error, CustomStringConvertible {
                    let cfg1: EffectivePerformanceConfig
                    let cfg2: EffectivePerformanceConfig
                    var description: String {
                        "resolve(...) returned distinct outputs for equal inputs: \(cfg1) vs \(cfg2)"
                    }
                }
                throw DeterminismViolation(cfg1: cfg1, cfg2: cfg2)
            }
        }
    }

    // MARK: - Property 11 — default baseline anchor

    /// Validates: Property 11 (Requirements R1.2, R13.11)
    ///
    /// Anchors both halves: the field-by-field defaults of
    /// `PowerControlSettings()` (R1.2) AND the `resolve(...)` baseline
    /// against `(.nominal, lowPower=false, .appOrFinderFocused)`
    /// (R13.11). A regression in either half fails this test
    /// immediately.
    func test_property11_defaultBaseline() {
        let s = PowerControlSettings()
        XCTAssertEqual(s.targetFPS, 30)
        XCTAssertEqual(s.renderQuality, .high)
        XCTAssertEqual(s.particleQuality, .high)
        XCTAssertEqual(s.focusLostBehavior, .pause)
        XCTAssertEqual(s.autoThrottleOnThermal, false)
        XCTAssertEqual(s.autoThrottleOnLowPower, true)
        XCTAssertEqual(s.pauseWhenOccluded, true)

        let cfg = PerformancePolicy.resolve(
            settings: s,
            thermalState: .nominal,
            lowPowerMode: false,
            focusState: .appOrFinderFocused
        )
        XCTAssertEqual(cfg, EffectivePerformanceConfig(
            effectiveTargetFPS: 30,
            effectiveRenderQuality: .high,
            particleQuality: .high,
            shouldMute: false,
            shouldPause: false,
            shouldRender: true
        ))
    }
}
