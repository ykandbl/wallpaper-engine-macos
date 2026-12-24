//
//  PlaylistPauseResolutionPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `PlaylistPauseResolution.resolve(...)`.
//
//    Property 16 — `resolvePauseStateForPriority` truth-table
//                  (Validates: Requirements 13.12, 16.1)
//
//  The property re-states R13.12 in code: for any
//  `(power, focus, priority)` triple drawn from
//  `Gen.bool ⨯ Gen.bool ⨯ Gen.pausePriority`, the function's return
//  value MUST equal the value dictated by R13.12's 12-row truth table.
//
//  All 12 input combinations are exercised across 200 iterations
//  (sampling with replacement); each case branch in the expected
//  computation mirrors a single row of the documented truth table.
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistPauseResolutionPropertyTests: XCTestCase {

    // MARK: - Generators

    /// `(power, focus, priority)` triples drawn uniformly. Bundled
    /// into a single struct so the call site reads cleanly and
    /// counter-examples print all three inputs together.
    private struct Inputs: CustomStringConvertible {
        let power: Bool
        let focus: Bool
        let priority: PausePriority

        var description: String {
            "(power=\(power), focus=\(focus), priority=\(priority))"
        }
    }

    private static var genInputs: Gen<Inputs> {
        Gen<Inputs> { rng in
            let power = Gen<Bool>.bool.run(&rng)
            let focus = Gen<Bool>.bool.run(&rng)
            let priority = Gen<PausePriority>.pausePriority.run(&rng)
            return Inputs(power: power, focus: focus, priority: priority)
        }
    }

    // MARK: - Property 16 — resolve truth-table

    // Validates: Property 16 (Requirements 13.12, 16.1)
    //
    // For every `(power, focus, priority)` triple, `resolve` returns
    // the value dictated by R13.12's 12-row truth table:
    //
    //     (false, false, *)               → nil
    //     (true,  false, *)               → .pausedByPowerControl
    //     (false, true,  *)               → .pausedByFocus
    //     (true,  true,  .powerFirst)     → .pausedByPowerControl
    //     (true,  true,  .focusFirst)     → .pausedByFocus
    //     (true,  true,  .bothShown)      → .pausedByPowerControl
    func test_property16_resolveTruthTable() {
        forAllXCT(Self.genInputs, iterations: 200) { inputs in
            let actual = PlaylistPauseResolution.resolve(
                power: inputs.power,
                focus: inputs.focus,
                priority: inputs.priority
            )

            let expected: SchedulerActiveState?
            switch (inputs.power, inputs.focus) {
            case (false, false):
                expected = nil
            case (true, false):
                expected = .pausedByPowerControl
            case (false, true):
                expected = .pausedByFocus
            case (true, true):
                switch inputs.priority {
                case .powerFirst, .bothShown:
                    expected = .pausedByPowerControl
                case .focusFirst:
                    expected = .pausedByFocus
                }
            }

            if actual != expected {
                struct TruthTableViolation: Error, CustomStringConvertible {
                    let inputs: Inputs
                    let actual: SchedulerActiveState?
                    let expected: SchedulerActiveState?
                    var description: String {
                        """
                        resolve returned \(String(describing: actual)), \
                        expected \(String(describing: expected)) for inputs \(inputs)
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
