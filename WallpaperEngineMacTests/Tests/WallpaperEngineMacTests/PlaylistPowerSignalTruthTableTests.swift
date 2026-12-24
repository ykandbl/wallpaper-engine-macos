//
//  PlaylistPowerSignalTruthTableTests.swift
//  WallpaperEngineMacTests
//
//  16-row example-style truth table for
//  `PlaylistPowerSignal.shouldPauseScheduler(...)` (R6.2 / R13.8).
//
//  The full input domain is
//
//      (autoThermal ∈ {false, true})
//          ⨯ (autoLowPower ∈ {false, true})
//          ⨯ (thermalState ∈ {.nominal, .fair, .serious, .critical})
//          ⨯ (lowPowerMode ∈ {false, true})
//
//  i.e. 2 × 2 × 4 × 2 = 32 input combinations. The truth table
//  collapses cleanly into 16 rows when indexed by
//  `(autoThermal, autoLowPower, thermalState)` because:
//
//    - When `autoThermal == false && autoLowPower == false`, the
//      result is `false` regardless of `(thermalState, lowPowerMode)`
//      (R13.8 rule 1).
//    - When `autoThermal == true && thermalState ∈ {.serious, .critical}`,
//      the result is `true` regardless of `(autoLowPower, lowPowerMode)`
//      (R13.8 rule 2).
//    - When `autoLowPower == true && lowPowerMode == true`, the result
//      is `true` regardless of `(autoThermal, thermalState)` (R13.8
//      rule 3).
//
//  Each test method below pins one
//  `(autoThermal, autoLowPower, thermalState)` triple and asserts the
//  expected result for both values of `lowPowerMode`. This gives
//  exactly 16 named tests covering all 32 input combinations.
//
//  Validates: Requirements 6.2, 13.8
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistPowerSignalTruthTableTests: XCTestCase {

    // MARK: - Helpers

    /// Asserts `shouldPauseScheduler` returns `expected` for both
    /// `lowPowerMode = false` AND `lowPowerMode = true`. Used by the
    /// rows in R13.8 rule 1 and rule 2 where `lowPowerMode` is
    /// irrelevant to the result.
    private func assertShouldPause(
        autoThermal: Bool,
        autoLowPower: Bool,
        thermalState: ProcessInfo.ThermalState,
        expectedForBothLowPower expected: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for lp in [false, true] {
            let actual = PlaylistPowerSignal.shouldPauseScheduler(
                autoThermal: autoThermal,
                autoLowPower: autoLowPower,
                thermalState: thermalState,
                lowPowerMode: lp
            )
            XCTAssertEqual(
                actual, expected,
                """
                shouldPauseScheduler(autoThermal=\(autoThermal), \
                autoLowPower=\(autoLowPower), thermalState=\(thermalState), \
                lowPowerMode=\(lp)) returned \(actual), expected \(expected)
                """,
                file: file, line: line
            )
        }
    }

    /// Asserts `shouldPauseScheduler` returns
    /// `(expectedAtLowPowerFalse, expectedAtLowPowerTrue)` for the two
    /// values of `lowPowerMode`. Used by rows where the result depends
    /// on `lowPowerMode`.
    private func assertShouldPauseSplit(
        autoThermal: Bool,
        autoLowPower: Bool,
        thermalState: ProcessInfo.ThermalState,
        atLowPowerFalse expectedFalse: Bool,
        atLowPowerTrue expectedTrue: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actualFalse = PlaylistPowerSignal.shouldPauseScheduler(
            autoThermal: autoThermal,
            autoLowPower: autoLowPower,
            thermalState: thermalState,
            lowPowerMode: false
        )
        XCTAssertEqual(
            actualFalse, expectedFalse,
            """
            shouldPauseScheduler(autoThermal=\(autoThermal), \
            autoLowPower=\(autoLowPower), thermalState=\(thermalState), \
            lowPowerMode=false) returned \(actualFalse), expected \(expectedFalse)
            """,
            file: file, line: line
        )
        let actualTrue = PlaylistPowerSignal.shouldPauseScheduler(
            autoThermal: autoThermal,
            autoLowPower: autoLowPower,
            thermalState: thermalState,
            lowPowerMode: true
        )
        XCTAssertEqual(
            actualTrue, expectedTrue,
            """
            shouldPauseScheduler(autoThermal=\(autoThermal), \
            autoLowPower=\(autoLowPower), thermalState=\(thermalState), \
            lowPowerMode=true) returned \(actualTrue), expected \(expectedTrue)
            """,
            file: file, line: line
        )
    }

    // MARK: - (autoThermal=false, autoLowPower=false) — R13.8 rule 1

    // R13.8 rule 1: when both auto-throttle flags are off, the result
    // is `false` for every (thermalState, lowPowerMode). Four rows
    // (one per thermal state), each covering both `lowPowerMode`
    // values.

    /// Validates: Requirements 6.2, 13.8 (rule 1, .nominal)
    func test_R13_8_autoThermalFalse_autoLowPowerFalse_nominalThermal_returnsFalse() {
        assertShouldPause(
            autoThermal: false,
            autoLowPower: false,
            thermalState: .nominal,
            expectedForBothLowPower: false
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 1, .fair)
    func test_R13_8_autoThermalFalse_autoLowPowerFalse_fairThermal_returnsFalse() {
        assertShouldPause(
            autoThermal: false,
            autoLowPower: false,
            thermalState: .fair,
            expectedForBothLowPower: false
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 1, .serious)
    func test_R13_8_autoThermalFalse_autoLowPowerFalse_seriousThermal_returnsFalse() {
        assertShouldPause(
            autoThermal: false,
            autoLowPower: false,
            thermalState: .serious,
            expectedForBothLowPower: false
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 1, .critical)
    func test_R13_8_autoThermalFalse_autoLowPowerFalse_criticalThermal_returnsFalse() {
        assertShouldPause(
            autoThermal: false,
            autoLowPower: false,
            thermalState: .critical,
            expectedForBothLowPower: false
        )
    }

    // MARK: - (autoThermal=true, autoLowPower=false)

    // Thermal trigger is the only path that can fire here; lowPower
    // path is gated by `autoLowPower=false`. Result is true iff
    // thermalState ∈ {.serious, .critical} (R13.8 rule 2 narrowed to
    // autoLowPower=false). All four rows cover both `lowPowerMode`
    // values.

    /// Validates: Requirements 6.2, 13.8 (.nominal does not trip thermal)
    func test_R13_8_autoThermalTrue_autoLowPowerFalse_nominalThermal_returnsFalse() {
        assertShouldPause(
            autoThermal: true,
            autoLowPower: false,
            thermalState: .nominal,
            expectedForBothLowPower: false
        )
    }

    /// Validates: Requirements 6.2, 13.8 (.fair does not trip thermal)
    func test_R13_8_autoThermalTrue_autoLowPowerFalse_fairThermal_returnsFalse() {
        assertShouldPause(
            autoThermal: true,
            autoLowPower: false,
            thermalState: .fair,
            expectedForBothLowPower: false
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 2, .serious)
    func test_R13_8_autoThermalTrue_autoLowPowerFalse_seriousThermal_returnsTrue() {
        assertShouldPause(
            autoThermal: true,
            autoLowPower: false,
            thermalState: .serious,
            expectedForBothLowPower: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 2, .critical)
    func test_R13_8_autoThermalTrue_autoLowPowerFalse_criticalThermal_returnsTrue() {
        assertShouldPause(
            autoThermal: true,
            autoLowPower: false,
            thermalState: .critical,
            expectedForBothLowPower: true
        )
    }

    // MARK: - (autoThermal=false, autoLowPower=true)

    // Thermal path is gated off; result is true iff lowPowerMode is
    // true (R13.8 rule 3 narrowed to autoThermal=false). thermalState
    // is irrelevant here, but each thermal row still asserts both
    // values of `lowPowerMode` so a regression in any branch trips.

    /// Validates: Requirements 6.2, 13.8 (rule 3, .nominal)
    func test_R13_8_autoThermalFalse_autoLowPowerTrue_nominalThermal_dependsOnLowPower() {
        assertShouldPauseSplit(
            autoThermal: false,
            autoLowPower: true,
            thermalState: .nominal,
            atLowPowerFalse: false,
            atLowPowerTrue: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 3, .fair)
    func test_R13_8_autoThermalFalse_autoLowPowerTrue_fairThermal_dependsOnLowPower() {
        assertShouldPauseSplit(
            autoThermal: false,
            autoLowPower: true,
            thermalState: .fair,
            atLowPowerFalse: false,
            atLowPowerTrue: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 3 with autoThermal=false,
    /// .serious)
    func test_R13_8_autoThermalFalse_autoLowPowerTrue_seriousThermal_dependsOnLowPower() {
        // autoThermal=false gates thermal trigger off even at .serious;
        // result depends solely on lowPowerMode.
        assertShouldPauseSplit(
            autoThermal: false,
            autoLowPower: true,
            thermalState: .serious,
            atLowPowerFalse: false,
            atLowPowerTrue: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 3 with autoThermal=false,
    /// .critical)
    func test_R13_8_autoThermalFalse_autoLowPowerTrue_criticalThermal_dependsOnLowPower() {
        // autoThermal=false gates thermal trigger off even at .critical.
        assertShouldPauseSplit(
            autoThermal: false,
            autoLowPower: true,
            thermalState: .critical,
            atLowPowerFalse: false,
            atLowPowerTrue: true
        )
    }

    // MARK: - (autoThermal=true, autoLowPower=true)

    // Both paths are armed. Result is true when either trips. The four
    // thermal rows split by whether thermal trigger fires:
    //   - .nominal / .fair: thermal does not trip; result == lowPowerMode
    //   - .serious / .critical: thermal trips; result is true regardless
    //                           of lowPowerMode (R13.8 rule 2 fully
    //                           applies even under autoLowPower=true).

    /// Validates: Requirements 6.2, 13.8 (.nominal, both flags on,
    /// result follows lowPowerMode)
    func test_R13_8_autoThermalTrue_autoLowPowerTrue_nominalThermal_dependsOnLowPower() {
        assertShouldPauseSplit(
            autoThermal: true,
            autoLowPower: true,
            thermalState: .nominal,
            atLowPowerFalse: false,
            atLowPowerTrue: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (.fair, both flags on,
    /// result follows lowPowerMode)
    func test_R13_8_autoThermalTrue_autoLowPowerTrue_fairThermal_dependsOnLowPower() {
        assertShouldPauseSplit(
            autoThermal: true,
            autoLowPower: true,
            thermalState: .fair,
            atLowPowerFalse: false,
            atLowPowerTrue: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 2, .serious dominates
    /// lowPowerMode)
    func test_R13_8_autoThermalTrue_autoLowPowerTrue_seriousThermal_returnsTrue() {
        assertShouldPause(
            autoThermal: true,
            autoLowPower: true,
            thermalState: .serious,
            expectedForBothLowPower: true
        )
    }

    /// Validates: Requirements 6.2, 13.8 (rule 2, .critical dominates
    /// lowPowerMode)
    func test_R13_8_autoThermalTrue_autoLowPowerTrue_criticalThermal_returnsTrue() {
        assertShouldPause(
            autoThermal: true,
            autoLowPower: true,
            thermalState: .critical,
            expectedForBothLowPower: true
        )
    }
}
