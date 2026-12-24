//
//  PlaylistTimerArithmetic.swift
//  Wallpaper Engine for macOS
//
//  Pure helper providing the saturating remaining-time calculation
//  used by the Wallpaper_Playlist scheduler when handling sleep /
//  wake / power-saving / focus-loss pauses (R10.1 / R10.2 / R10.3).
//
//  When the scheduler is `.running` and a pause signal fires, we
//  record the elapsed share of the current tick interval and re-arm
//  the timer with the remaining slice once the pause clears. The
//  arithmetic is trivial in the common case but has two interesting
//  edge clauses:
//
//    * If `pausedAt < armedAt` (clock skew), elapsed is negative and
//      the raw remainder exceeds `armedInterval`. We saturate to
//      `armedInterval` so a re-armed timer never fires later than the
//      original schedule.
//
//    * If `pausedAt > armedAt + armedInterval` (the pause arrived
//      after the tick should have fired but before the run loop
//      delivered it), the raw remainder is negative. We saturate to
//      `0` so the re-armed timer fires immediately on resume rather
//      than scheduling a negative interval.
//
//  Result is therefore guaranteed to lie in `[0, armedInterval]` for
//  any non-negative `armedInterval`.
//
//  This function is stateless and has no side effects. Pure
//  Foundation type — safe to compile into the SPM property-test
//  harness alongside the other Pure-layer modules.
//
//  Validates: Requirements 10.1, 10.2, 10.3
//

import Foundation

public enum PlaylistTimerArithmetic {
    /// Saturating remaining-time calculation used when the scheduler
    /// transitions from `.running` to a paused substate
    /// (`.pausedByPowerControl`, `.pausedByFocus`, or system sleep).
    ///
    /// - Parameters:
    ///   - armedAt: The instant the current tick timer was armed.
    ///   - armedInterval: The interval the timer was armed with
    ///     (typically `Active_Playlist.interval`, R5.5). Expected to
    ///     be non-negative; the saturation logic still produces a
    ///     well-defined result for `armedInterval == 0`.
    ///   - pausedAt: The instant the pause signal fired.
    /// - Returns: The remaining time in `[0, armedInterval]`. The
    ///   caller re-arms the timer with this value once the pause
    ///   clears (R10.4).
    ///
    /// Validates: Requirements 10.1, 10.2, 10.3
    public static func remainingAfterPause(
        armedAt: Date,
        armedInterval: TimeInterval,
        pausedAt: Date
    ) -> TimeInterval {
        let elapsed = pausedAt.timeIntervalSince(armedAt)
        let raw = armedInterval - elapsed
        return max(0, min(armedInterval, raw))
    }
}
