//
//  PlaylistPowerSignalPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `PlaylistPowerSignal.shouldPauseScheduler(...)`.
//
//    Property 7 — `shouldPauseScheduler` truth-table
//                  (Validates: Requirements 6.2, 6.8, 13.8)
//
//  The property re-states R6.2 in code: for any
//  `(autoThermal, autoLowPower, thermalState, lowPowerMode)` quadruple,
//  the function's return value MUST equal the boolean
//
//      (autoThermal && (thermalState == .serious || thermalState == .critical))
//      || (autoLowPower && lowPowerMode)
//
//  `ProcessInfo.ThermalState` is a Foundation enum and is NOT
//  `CaseIterable`, so we list its four documented cases explicitly via
//  `Gen.choose(from: [.nominal, .fair, .serious, .critical])`. This
//  matches the inline generator established in
//  `PerformancePolicyPropertyTests.genThermalState`.
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistPowerSignalPropertyTests: XCTestCase {

    // MARK: - Generators

    /// File-local generator over `ProcessInfo.ThermalState`. Apple's
    /// enum is not `CaseIterable`, so we enumerate the four documented
    /// cases. Any future Apple-added case would compile (the generator
    /// just wouldn't sample it) but is not exercised here on purpose.
    private static var genThermalState: Gen<ProcessInfo.ThermalState> {
        Gen<ProcessInfo.ThermalState>.choose(
            from: [.nominal, .fair, .serious, .critical]
        )
    }

    /// `(autoThermal, autoLowPower, thermalState, lowPowerMode)`
    /// quadruples drawn uniformly. Bundled into a single generator so
    /// the call site reads cleanly and counter-examples print all four
    /// inputs together.
    private struct Inputs: CustomStringConvertible {
        let autoThermal: Bool
        let autoLowPower: Bool
        let thermalState: ProcessInfo.ThermalState
        let lowPowerMode: Bool

        var description: String {
            """
            (autoThermal=\(autoThermal), autoLowPower=\(autoLowPower), \
            thermalState=\(thermalState), lowPowerMode=\(lowPowerMode))
            """
        }
    }

    private static var genInputs: Gen<Inputs> {
        Gen<Inputs> { rng in
            let autoThermal = Gen<Bool>.bool.run(&rng)
            let autoLowPower = Gen<Bool>.bool.run(&rng)
            let thermalState = Self.genThermalState.run(&rng)
            let lowPowerMode = Gen<Bool>.bool.run(&rng)
            return Inputs(
                autoThermal: autoThermal,
                autoLowPower: autoLowPower,
                thermalState: thermalState,
                lowPowerMode: lowPowerMode
            )
        }
    }

    // MARK: - Property 7 — shouldPauseScheduler truth-table

    /// Validates: Property 7 (Requirements 6.2, 6.8, 13.8)
    ///
    /// For every quadruple, `shouldPauseScheduler` returns the boolean
    /// dictated by R6.2's formula. This re-states the requirement as a
    /// universally-quantified property and exercises all 32 input
    /// combinations across 200 iterations (sampling with replacement).
    func test_property07_shouldPauseSchedulerTruthTable() {
        forAllXCT(Self.genInputs, iterations: 200) { inputs in
            let actual = PlaylistPowerSignal.shouldPauseScheduler(
                autoThermal: inputs.autoThermal,
                autoLowPower: inputs.autoLowPower,
                thermalState: inputs.thermalState,
                lowPowerMode: inputs.lowPowerMode
            )

            let thermalTrigger = inputs.autoThermal
                && (inputs.thermalState == .serious
                    || inputs.thermalState == .critical)
            let lowPowerTrigger = inputs.autoLowPower && inputs.lowPowerMode
            let expected = thermalTrigger || lowPowerTrigger

            if actual != expected {
                struct TruthTableViolation: Error, CustomStringConvertible {
                    let inputs: Inputs
                    let actual: Bool
                    let expected: Bool
                    var description: String {
                        """
                        shouldPauseScheduler returned \(actual), expected \(expected) \
                        for inputs \(inputs)
                        """
                    }
                }
                throw TruthTableViolation(
                    inputs: inputs,
                    actual: actual,
                    expected: expected
                )
            }
        }
    }
}
