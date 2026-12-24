//
//  PowerControlBehaviorFix_BugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition exploration test for the power-control-behavior-fix spec.
//
//  **Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5**
//
//  Property 1: Bug Condition — New System Conditions Ignored by resolve()
//
//  This test encodes the EXPECTED behavior after the fix is implemented.
//  It constructs `SystemConditions` with each new flag active (fullscreen,
//  audio, display sleep, external power) paired with corresponding
//  user-configured behavior, and asserts the output reflects that behavior.
//
//  On UNFIXED code this test MUST FAIL — the `SystemConditions` struct
//  does not exist yet, so the test will fail to compile. This compilation
//  failure IS the counterexample: `PerformancePolicy.resolve()` has no
//  overload that accepts system conditions, confirming the bug that these
//  conditions are entirely ignored.
//
//  DO NOT attempt to fix the test or the code when it fails.
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

// Gate removed: Task 3 landed the data model (SystemConditions + new
// settings fields) and Task 4 implements the extended resolve() overload.
// This test is now unconditionally compiled.

final class PowerControlBehaviorFix_BugConditionTests: XCTestCase {

    // MARK: - Property 1: Bug Condition — New System Conditions Ignored by resolve()

    /// **Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5**
    ///
    /// Property-based test: for any `PowerControlSettings` with new fields
    /// configured and any `SystemConditions` with at least one new flag
    /// true, `PerformancePolicy.resolve(settings:thermalState:lowPowerMode:
    /// conditions:)` returns an `EffectivePerformanceConfig` that reflects
    /// the user's configured behavior for the active condition.
    ///
    /// On unfixed code: `SystemConditions` does not exist, so this test
    /// fails to compile — confirming the bug.
    func test_property01_bugCondition_newSystemConditionsIgnored() {

        // Generator: random PowerControlSettings with new fields
        let settingsGen = Gen<PowerControlSettings> { rng in
            var s = Gen<PowerControlSettings>.powerControlSettings.run(&rng)
            // Set new fields that will be added in Task 3.2
            s.fullscreenBehavior = Gen<FocusLostBehavior>.focusLostBehavior.run(&rng)
            s.otherAudioMuteBehavior = Gen<Bool>.bool.run(&rng)
            s.displaySleepBehavior = Gen<FocusLostBehavior>.focusLostBehavior.run(&rng)
            s.onExternalPowerContinue = Gen<Bool>.bool.run(&rng)
            s.mouseFocusLostBehavior = Gen<FocusLostBehavior>.focusLostBehavior.run(&rng)
            return s
        }

        // Generator: SystemConditions with at least one new flag true
        let conditionsGen = Gen<SystemConditions> { rng in
            let focus = Gen<FocusState>.focusState.run(&rng)
            // Ensure at least one new flag is true
            var fullscreen = Gen<Bool>.bool.run(&rng)
            var audio = Gen<Bool>.bool.run(&rng)
            var displaySleep = Gen<Bool>.bool.run(&rng)
            var externalPower = Gen<Bool>.bool.run(&rng)

            // If none are true, force one on
            if !fullscreen && !audio && !displaySleep && !externalPower {
                let pick = Int.random(in: 0..<4, using: &rng)
                switch pick {
                case 0: fullscreen = true
                case 1: audio = true
                case 2: displaySleep = true
                default: externalPower = true
                }
            }

            return SystemConditions(
                focusState: focus,
                isOtherAppFullscreen: fullscreen,
                isOtherAppPlayingAudio: audio,
                isDisplayAsleep: displaySleep,
                isOnExternalPower: externalPower
            )
        }

        let thermalGen = Gen<ProcessInfo.ThermalState>.choose(
            from: [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical]
        )

        let gen = settingsGen
            .zip(thermalGen)
            .zip(Gen<Bool>.bool)
            .zip(conditionsGen)

        forAllXCT(gen, iterations: 200) { tuple in
            let (((settings, thermal), lowPower), conditions) = tuple

            // Call the NEW overload that accepts SystemConditions
            let config = PerformancePolicy.resolve(
                settings: settings,
                thermalState: thermal,
                lowPowerMode: lowPower,
                conditions: conditions
            )

            // Verify: each active condition produces the expected behavior
            // per the current production precedence order (display sleep >
            // fullscreen > other audio > mouse focus lost). External power
            // is intentionally a no-op so it cannot override explicit user
            // fullscreen/focus choices.

            // 2.3: Display sleep is highest priority
            if conditions.isDisplayAsleep {
                let expected = self.expectedBehaviorForFocusLost(settings.displaySleepBehavior)
                if expected.shouldRender == false {
                    XCTAssertFalse(config.shouldRender,
                        "displaySleep + \(settings.displaySleepBehavior) must stop rendering")
                }
                if settings.displaySleepBehavior == .stop {
                    XCTAssertTrue(config.shouldFreeMemory,
                        "displaySleep + .stop must set shouldFreeMemory=true")
                }
                return // highest priority — skip lower checks
            }

            // 2.1: Fullscreen app detection
            if conditions.isOtherAppFullscreen {
                let expected = self.expectedBehaviorForFocusLost(settings.fullscreenBehavior)
                XCTAssertEqual(config.shouldPause, expected.shouldPause,
                    "fullscreen + \(settings.fullscreenBehavior) pause mismatch")
                XCTAssertEqual(config.shouldMute, expected.shouldMute,
                    "fullscreen + \(settings.fullscreenBehavior) mute mismatch")
                XCTAssertEqual(config.shouldRender, expected.shouldRender,
                    "fullscreen + \(settings.fullscreenBehavior) render mismatch")
                return
            }

            // 2.2: Other app audio (additive mute)
            if conditions.isOtherAppPlayingAudio && settings.otherAudioMuteBehavior {
                XCTAssertTrue(config.shouldMute,
                    "otherAudioPlaying + otherAudioMuteBehavior must mute")
                // Don't return — lower priority conditions may also apply
            }

            // 2.5: Mouse focus lost (distinct from general focus lost)
            if conditions.focusState == .otherAppFocused && !conditions.isOtherAppFullscreen {
                let expected = self.expectedBehaviorForFocusLost(settings.mouseFocusLostBehavior)
                XCTAssertEqual(config.shouldPause, expected.shouldPause,
                    "mouseFocusLost + \(settings.mouseFocusLostBehavior) pause mismatch")
                XCTAssertEqual(config.shouldRender, expected.shouldRender,
                    "mouseFocusLost + \(settings.mouseFocusLostBehavior) render mismatch")
            }
        }
    }

    // MARK: - Targeted unit tests (also fail on unfixed code)

    /// 2.1: Fullscreen app → pause
    func test_bugCondition_fullscreen_pause() {
        var settings = PowerControlSettings()
        settings.fullscreenBehavior = .pause

        let conditions = SystemConditions(
            focusState: .otherAppFocused,
            isOtherAppFullscreen: true
        )

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: conditions
        )

        XCTAssertTrue(config.shouldPause,
            "fullscreen + .pause must set shouldPause=true")
    }

    /// 2.2: Other app audio → mute
    func test_bugCondition_otherAudio_mute() {
        var settings = PowerControlSettings()
        settings.otherAudioMuteBehavior = true

        let conditions = SystemConditions(
            focusState: .appOrFinderFocused,
            isOtherAppPlayingAudio: true
        )

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: conditions
        )

        XCTAssertTrue(config.shouldMute,
            "otherAudioPlaying + otherAudioMuteBehavior must mute")
    }

    /// 2.3: Display sleep → stop + free memory
    func test_bugCondition_displaySleep_stop() {
        var settings = PowerControlSettings()
        settings.displaySleepBehavior = .stop

        let conditions = SystemConditions(
            focusState: .appOrFinderFocused,
            isDisplayAsleep: true
        )

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: conditions
        )

        XCTAssertFalse(config.shouldRender,
            "displaySleep + .stop must stop rendering")
        XCTAssertTrue(config.shouldFreeMemory,
            "displaySleep + .stop must set shouldFreeMemory=true")
    }

    func test_fullscreenStopSetsFreeMemory() {
        var settings = PowerControlSettings()
        settings.fullscreenBehavior = .stop

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: SystemConditions(
                focusState: .otherAppFocused,
                isOtherAppFullscreen: true
            )
        )

        XCTAssertFalse(config.shouldRender)
        XCTAssertTrue(config.shouldFreeMemory)
    }

    func test_focusStopSetsFreeMemory() {
        var settings = PowerControlSettings()
        settings.mouseFocusLostBehavior = .stop

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: SystemConditions(focusState: .otherAppFocused)
        )

        XCTAssertFalse(config.shouldRender)
        XCTAssertTrue(config.shouldFreeMemory)
    }

    func test_occludedWallpaperDoesNotOverrideExplicitContinueRunning() {
        var settings = PowerControlSettings()
        settings.mouseFocusLostBehavior = .continueRunning
        settings.pauseWhenOccluded = true

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: SystemConditions(
                focusState: .otherAppFocused,
                isWallpaperVisible: false
            )
        )

        XCTAssertFalse(config.shouldPause)
        XCTAssertTrue(config.shouldRender)
        XCTAssertFalse(config.shouldFreeMemory)
    }

    func test_occludedWallpaperPausesWhenFocusPolicyAllowsPausing() {
        var settings = PowerControlSettings()
        settings.mouseFocusLostBehavior = .mute
        settings.pauseWhenOccluded = true

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: SystemConditions(
                focusState: .otherAppFocused,
                isWallpaperVisible: false
            )
        )

        XCTAssertTrue(config.shouldMute)
        XCTAssertTrue(config.shouldPause)
        XCTAssertTrue(config.shouldRender)
        XCTAssertFalse(config.shouldFreeMemory)
    }

    func test_occludedWallpaperKeepsRunningWhenDisabled() {
        var settings = PowerControlSettings()
        settings.mouseFocusLostBehavior = .continueRunning
        settings.pauseWhenOccluded = false

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: SystemConditions(
                focusState: .otherAppFocused,
                isWallpaperVisible: false
            )
        )

        XCTAssertFalse(config.shouldPause)
        XCTAssertTrue(config.shouldRender)
    }

    /// External power must not override an explicit focus behavior.
    func test_externalPower_doesNotOverrideFocusBehavior() {
        var settings = PowerControlSettings()
        settings.mouseFocusLostBehavior = .pause
        settings.onExternalPowerContinue = true

        let conditions = SystemConditions(
            focusState: .otherAppFocused,
            isOnExternalPower: true
        )

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: conditions
        )

        XCTAssertTrue(config.shouldPause,
            "external power must not override mouseFocusLostBehavior=.pause")
        XCTAssertTrue(config.shouldRender,
            "pause keeps the renderer allocated and render-capable")
    }

    /// 2.5: Mouse focus lost → distinct behavior
    func test_bugCondition_mouseFocusLost_distinctBehavior() {
        var settings = PowerControlSettings()
        settings.focusLostBehavior = .pause  // general focus lost = pause
        settings.mouseFocusLostBehavior = .mute  // mouse focus lost = mute only

        let conditions = SystemConditions(
            focusState: .otherAppFocused,
            isOtherAppFullscreen: false
        )

        let config = PerformancePolicy.resolve(
            settings: settings,
            thermalState: .nominal,
            lowPowerMode: false,
            conditions: conditions
        )

        // Mouse focus lost should use mouseFocusLostBehavior (.mute),
        // NOT the general focusLostBehavior (.pause)
        XCTAssertTrue(config.shouldMute,
            "mouseFocusLost should apply mouseFocusLostBehavior=.mute")
        XCTAssertFalse(config.shouldPause,
            "mouseFocusLost should NOT apply general focusLostBehavior=.pause")
    }

    // MARK: - Helpers

    /// Maps a `FocusLostBehavior` to the expected (shouldMute, shouldPause, shouldRender) tuple.
    private func expectedBehaviorForFocusLost(
        _ behavior: FocusLostBehavior
    ) -> (shouldMute: Bool, shouldPause: Bool, shouldRender: Bool) {
        switch behavior {
        case .continueRunning: return (false, false, true)
        case .mute:            return (true, false, true)
        case .pause:           return (false, true, true)
        case .stop:            return (true, true, false)
        }
    }
}
