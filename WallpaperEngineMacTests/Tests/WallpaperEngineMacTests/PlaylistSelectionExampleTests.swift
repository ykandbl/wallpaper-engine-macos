//
//  PlaylistSelectionExampleTests.swift
//  WallpaperEngineMacTests
//
//  Example-style anchors for `PlaylistSelection.nextEntry(...)` that
//  pin down individual requirement clauses without depending on the
//  wider PBT harness:
//
//    test_R3_3_emptyEntryCountReturnsNil    — R3.3
//    test_R14_2_singleEntryShuffleNoRepeat — R14.2
//    test_R3_6_shuffleAllowsConsecutiveRepeat — R3.6
//
//  R3.3 is the empty-playlist short-circuit. R14.2 covers the single-
//  entry corner case for `.shuffleNoRepeat` where the sole legal pick
//  is index `0` for every tick (the cycle resets every iteration).
//  R3.6 verifies that `.shuffle` is allowed to pick the same index two
//  ticks in a row — distinct from `.shuffleNoRepeat` which forbids it
//  within a single cycle.
//
//  We use a small seeded RNG defined here (`FixedSeedRNG`) to make
//  R3.6 deterministic. The chosen seed visits a `pick == currentIndex`
//  state at least once over 64 iterations on a 2-entry playlist
//  (probabilistic argument: probability of *never* repeating once
//  across 63 transitions on a 2-entry uniform pick is 2^-63 ≈ 10^-19).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

// MARK: - Test-local seedable RNG
//
// Same `splitmix64` mixer used by `PlaylistSelectionPropertyTests`,
// duplicated here so each test file is self-contained. The two copies
// could share a helper, but the harness intentionally avoids cross-file
// coupling for tiny utilities like this.
private struct FixedSeedRNG: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z &>> 31)
    }
}

final class PlaylistSelectionExampleTests: XCTestCase {

    // MARK: - R3.3 — empty playlist short-circuits to nil

    /// Validates: Requirement 3.3
    ///
    /// `entryCount = 0` returns `nil` for every cycle mode and any
    /// combination of `currentIndex` / `history`.
    func test_R3_3_emptyEntryCountReturnsNil() {
        var rng = FixedSeedRNG(seed: 0xDEAD_BEEF_CAFE_F00D)
        for mode in CycleMode.allCases {
            let result = PlaylistSelection.nextEntry(
                entryCount: 0,
                currentIndex: nil,
                history: [],
                mode: mode,
                using: &rng
            )
            XCTAssertNil(
                result,
                "entryCount=0 must return nil for mode=\(mode)"
            )

            // Also exercise the case with a non-nil currentIndex and a
            // non-empty history, to make sure the early-out really is
            // unconditional on entryCount alone.
            let resultWithState = PlaylistSelection.nextEntry(
                entryCount: 0,
                currentIndex: 5,
                history: [0, 1, 2],
                mode: mode,
                using: &rng
            )
            XCTAssertNil(
                resultWithState,
                "entryCount=0 must return nil for mode=\(mode) regardless of state"
            )
        }
    }

    // MARK: - R14.2 — single-entry .shuffleNoRepeat

    /// Validates: Requirement 14.2
    ///
    /// `entryCount = 1` in `.shuffleNoRepeat` always picks index `0`,
    /// because the only legal pick is `0` and the cycle resets every
    /// iteration once history has been exhausted. We thread `newHistory`
    /// across 5 ticks to confirm the cycle-reset path is exercised.
    func test_R14_2_singleEntryShuffleNoRepeat() {
        var rng = FixedSeedRNG(seed: 0x0123_4567_89AB_CDEF)
        var history = Set<Int>()
        var currentIndex: Int? = nil

        for tick in 0..<5 {
            guard let result = PlaylistSelection.nextEntry(
                entryCount: 1,
                currentIndex: currentIndex,
                history: history,
                mode: .shuffleNoRepeat,
                using: &rng
            ) else {
                XCTFail("nextEntry returned nil at tick=\(tick) for entryCount=1")
                return
            }
            XCTAssertEqual(
                result.nextIndex, 0,
                "tick=\(tick): single-entry .shuffleNoRepeat must pick 0"
            )
            history = result.newHistory
            currentIndex = result.nextIndex
        }
    }

    // MARK: - R3.6 — .shuffle allows consecutive repeats

    /// Validates: Requirement 3.6
    ///
    /// `.shuffle` on a 2-entry playlist must, given an unbiased RNG,
    /// occasionally pick the same index two ticks in a row. Across 64
    /// iterations from a fixed seed we expect at least one such
    /// transition (the alternative — 63 successive distinct picks on a
    /// 2-entry uniform draw — has probability 2^-63 and would be
    /// observed only on a degenerate RNG).
    func test_R3_6_shuffleAllowsConsecutiveRepeat() {
        var rng = FixedSeedRNG(seed: 0x1357_9BDF_2468_ACE0)
        var currentIndex: Int? = nil
        var sawConsecutiveRepeat = false

        for _ in 0..<64 {
            guard let result = PlaylistSelection.nextEntry(
                entryCount: 2,
                currentIndex: currentIndex,
                history: [],
                mode: .shuffle,
                using: &rng
            ) else {
                XCTFail(".shuffle returned nil for entryCount=2")
                return
            }
            if let prev = currentIndex, prev == result.nextIndex {
                sawConsecutiveRepeat = true
                break
            }
            currentIndex = result.nextIndex
        }

        XCTAssertTrue(
            sawConsecutiveRepeat,
            ".shuffle must allow consecutive repeats; saw none over 64 iterations"
        )
    }
}
