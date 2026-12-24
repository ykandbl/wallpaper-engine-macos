//
//  PlaylistSelection.swift
//  Wallpaper Engine for macOS
//
//  Pure entry-selection function for the Wallpaper_Playlist scheduler.
//  Given the current cycle mode, the size of the playlist, the previously
//  played index (if any), and the set of indices already consumed in the
//  current `.shuffleNoRepeat` cycle, return the next index to play and
//  the updated history. The function is stateless: callers (the
//  scheduler / view model) own the history and thread the result back
//  in on each tick.
//
//  Returns `nil` when `entryCount <= 0`, signalling that there is
//  nothing to play (R3.3 — empty playlist short-circuits).
//
//  Branch summary:
//
//    • `.sequential`        — wrap-around on `currentIndex + 1`. Starts
//                              at index `0` when `currentIndex == nil`
//                              (R3.4 / R3.5).
//    • `.shuffle`           — uniform pick from `[0, entryCount)`.
//                              `history` is returned unchanged because
//                              `.shuffle` does not track a no-repeat
//                              cycle (R3.6).
//    • `.shuffleNoRepeat`   — uniform pick from `{0..<entryCount} \
//                              history`. When the remaining pool empties
//                              the cycle resets: pool becomes the full
//                              universe and `effectiveHistory` becomes
//                              `[]` so the picked index seeds a fresh
//                              cycle (R3.7, R3.9, R3.10).
//
//  Determinism (R3.11) — `.shuffleNoRepeat` MUST sort the candidate pool
//  before sampling. `Set<Int>` iteration order is not specified by the
//  Swift standard library, so picking an index-into-set position would
//  produce results that depend on Set's internal hash order in addition
//  to RNG state. Sorting the pool gives `(history, entryCount, rng
//  state)` as the only inputs that determine the result, which is what
//  P8 (RNG determinism) and P3 (cycle-reset across two periods) need to
//  hold.
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness alongside the other Pure-layer modules.
//
//  Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7, 3.8, 3.9,
//             3.10, 3.11
//

import Foundation

public enum PlaylistSelection {
    /// Compute the next playlist index and updated history for one
    /// scheduler tick.
    ///
    /// - Parameters:
    ///   - entryCount: Number of entries in the active playlist. Values
    ///     `<= 0` short-circuit to `nil` (R3.3).
    ///   - currentIndex: The index played on the previous tick, or `nil`
    ///     if no entry has been played yet. Only consulted by the
    ///     `.sequential` branch.
    ///   - history: Set of indices already consumed in the current
    ///     `.shuffleNoRepeat` cycle. Ignored by `.sequential` and
    ///     `.shuffle`, returned unchanged in those branches.
    ///   - mode: Cycle mode controlling the branch taken.
    ///   - rng: Random source used by the shuffle branches. Passed
    ///     `inout` so seeded test RNGs can advance state across calls.
    /// - Returns: `(nextIndex, newHistory)` or `nil` when there is
    ///   nothing to play.
    public static func nextEntry(
        entryCount: Int,
        currentIndex: Int?,
        history: Set<Int>,
        mode: CycleMode,
        using rng: inout some RandomNumberGenerator
    ) -> (nextIndex: Int, newHistory: Set<Int>)? {
        // R3.3 — empty playlist short-circuit.
        guard entryCount > 0 else { return nil }

        switch mode {
        case .sequential:
            // R3.4 / R3.5 — wrap-around on currentIndex + 1, starting at
            // index 0 when no prior index exists. The double-modulo
            // expression normalises hostile inputs (e.g. a negative
            // currentIndex forced in by a future caller) into
            // `[0, entryCount)`.
            if let cur = currentIndex {
                let n = entryCount
                let nextIndex = ((cur + 1) % n + n) % n
                return (nextIndex, history)
            } else {
                return (0, history)
            }

        case .shuffle:
            // R3.6 — uniform pick from `[0, entryCount)`. Consecutive
            // repeats are allowed; history is left untouched because
            // `.shuffle` does not maintain a no-repeat cycle.
            let nextIndex = Int.random(in: 0..<entryCount, using: &rng)
            return (nextIndex, history)

        case .shuffleNoRepeat:
            // R3.7 / R3.9 / R3.10 — pick from `universe \ history`; on
            // exhaustion, reset the cycle to the full universe with an
            // empty `effectiveHistory`. The picked index seeds the new
            // cycle.
            let universe = Set(0..<entryCount)
            let pool: Set<Int>
            let effectiveHistory: Set<Int>
            let remaining = universe.subtracting(history)
            if remaining.isEmpty {
                pool = universe
                effectiveHistory = []
            } else {
                pool = remaining
                effectiveHistory = history
            }
            // R3.11 — `Set<Int>` iteration order is unspecified, so we
            // sort the pool before sampling. Without this, the pick
            // position would index into a non-deterministically-ordered
            // sequence and the result would depend on Set internals as
            // well as RNG state, breaking P8 (RNG determinism) and the
            // two-period permutation property (P3).
            let sortedPool = pool.sorted()
            let pickPosition = Int.random(in: 0..<sortedPool.count, using: &rng)
            let nextIndex = sortedPool[pickPosition]
            return (nextIndex, effectiveHistory.union([nextIndex]))
        }
    }
}
