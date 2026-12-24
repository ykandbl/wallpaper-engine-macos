//
//  PlaylistPauseResolutionTruthTableTests.swift
//  WallpaperEngineMacTests
//
//  12-row example-style truth table for
//  `PlaylistPauseResolution.resolve(power:focus:priority:)`
//  (R13.12 / R16.1).
//
//  The full input domain is
//
//      (power ∈ {false, true})
//          ⨯ (focus ∈ {false, true})
//          ⨯ (priority ∈ {.powerFirst, .focusFirst, .bothShown})
//
//  i.e. 2 × 2 × 3 = 12 input combinations. Each test method below
//  pins one `(power, focus, priority)` triple and asserts the
//  expected resolved `SchedulerActiveState?` against R13.12's truth
//  table.
//
//  Validates: Requirements 13.12, 16.1
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistPauseResolutionTruthTableTests: XCTestCase {

    // MARK: - Helper

    /// Asserts `resolve(power:focus:priority:)` returns `expected`
    /// for the supplied triple. Failures include the full input
    /// triple and both observed / expected return values.
    private func assertResolve(
        power: Bool,
        focus: Bool,
        priority: PausePriority,
        expected: SchedulerActiveState?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actual = PlaylistPauseResolution.resolve(
            power: power,
            focus: focus,
            priority: priority
        )
        XCTAssertEqual(
            actual, expected,
            """
            resolve(power=\(power), focus=\(focus), priority=\(priority)) \
            returned \(String(describing: actual)), \
            expected \(String(describing: expected))
            """,
            file: file, line: line
        )
    }

    // MARK: - (power=false, focus=false) — three rows, all → nil

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_falseFalse_powerFirst_returnsNil() {
        assertResolve(
            power: false, focus: false, priority: .powerFirst,
            expected: nil
        )
    }

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_falseFalse_focusFirst_returnsNil() {
        assertResolve(
            power: false, focus: false, priority: .focusFirst,
            expected: nil
        )
    }

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_falseFalse_bothShown_returnsNil() {
        assertResolve(
            power: false, focus: false, priority: .bothShown,
            expected: nil
        )
    }

    // MARK: - (power=true, focus=false) — three rows, all → .pausedByPowerControl

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_trueFalse_powerFirst_returnsPausedByPowerControl() {
        assertResolve(
            power: true, focus: false, priority: .powerFirst,
            expected: .pausedByPowerControl
        )
    }

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_trueFalse_focusFirst_returnsPausedByPowerControl() {
        assertResolve(
            power: true, focus: false, priority: .focusFirst,
            expected: .pausedByPowerControl
        )
    }

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_trueFalse_bothShown_returnsPausedByPowerControl() {
        assertResolve(
            power: true, focus: false, priority: .bothShown,
            expected: .pausedByPowerControl
        )
    }

    // MARK: - (power=false, focus=true) — three rows, all → .pausedByFocus

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_falseTrue_powerFirst_returnsPausedByFocus() {
        assertResolve(
            power: false, focus: true, priority: .powerFirst,
            expected: .pausedByFocus
        )
    }

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_falseTrue_focusFirst_returnsPausedByFocus() {
        assertResolve(
            power: false, focus: true, priority: .focusFirst,
            expected: .pausedByFocus
        )
    }

    /// Validates: Requirements 13.12, 16.1
    func test_R13_12_falseTrue_bothShown_returnsPausedByFocus() {
        assertResolve(
            power: false, focus: true, priority: .bothShown,
            expected: .pausedByFocus
        )
    }

    // MARK: - (power=true, focus=true) — three rows, priority decides

    /// Validates: Requirements 13.12, 16.1
    /// `.powerFirst` → power wins.
    func test_R13_12_trueTrue_powerFirst_returnsPausedByPowerControl() {
        assertResolve(
            power: true, focus: true, priority: .powerFirst,
            expected: .pausedByPowerControl
        )
    }

    /// Validates: Requirements 13.12, 16.1
    /// `.focusFirst` → focus wins.
    func test_R13_12_trueTrue_focusFirst_returnsPausedByFocus() {
        assertResolve(
            power: true, focus: true, priority: .focusFirst,
            expected: .pausedByFocus
        )
    }

    /// Validates: Requirements 13.12, 16.1
    /// `.bothShown` → state machine still resolves to a single
    /// substate (`.pausedByPowerControl`); the "show both" semantics
    /// only affect the UI label.
    func test_R13_12_trueTrue_bothShown_returnsPausedByPowerControl() {
        assertResolve(
            power: true, focus: true, priority: .bothShown,
            expected: .pausedByPowerControl
        )
    }
}
