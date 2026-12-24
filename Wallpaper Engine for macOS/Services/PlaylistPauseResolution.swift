//
//  PlaylistPauseResolution.swift
//  Wallpaper Engine for macOS
//
//  Pure helper resolving the Wallpaper_Playlist scheduler's pause
//  substate from the two live pause signals (`power`, `focus`) and
//  the active playlist's `AdvancedPreferences.pausePriority` (R16.1).
//
//  This file is also the single source of truth for
//  `SchedulerActiveState`, the four-case enum shared by the Pure layer
//  (this resolver) and the Scheduling layer (`PlaylistScheduler`):
//
//      .idle | .running | .pausedByPowerControl | .pausedByFocus
//
//  Truth table (R13.12 / R16.1):
//
//      (false, false, *)               → nil
//      (true,  false, *)               → .pausedByPowerControl
//      (false, true,  *)               → .pausedByFocus
//      (true,  true,  .powerFirst)     → .pausedByPowerControl
//      (true,  true,  .focusFirst)     → .pausedByFocus
//      (true,  true,  .bothShown)      → .pausedByPowerControl
//
//  Note on `.bothShown`: the state machine always resolves to a single
//  substate so timer arithmetic remains unambiguous; UI separately
//  reads `(power, focus)` to render the combined "Paused (power
//  saving + focus)" label per R16.1.
//
//  The function is stateless and has no side effects. Pure Foundation
//  type — safe to compile into the SPM property-test harness alongside
//  the other Pure-layer modules.
//
//  Validates: Requirements 13.12, 16.1
//

import Foundation

/// State machine for the Wallpaper_Playlist scheduler. Single source of
/// truth shared by Pure (`PlaylistPauseResolution`) and Scheduling
/// (`PlaylistScheduler`) layers.
public enum SchedulerActiveState: Equatable {
    case idle
    case running
    case pausedByPowerControl
    case pausedByFocus
}

public enum PlaylistPauseResolution {
    /// Resolve the scheduler's pause substate from the two pause
    /// signals and the active playlist's `pausePriority`.
    ///
    /// - Parameters:
    ///   - power: The current `Should_Pause_Scheduler` signal
    ///     (R6.2 / R13.8). `true` means a power-saving pause is
    ///     active.
    ///   - focus: The current focus-pause signal (R9.3). `true` means
    ///     the front-most application is not Wallpaper Engine for macOS
    ///     AND the active playlist's effective `pauseOnFocusLost`
    ///     resolves to `.forcePause`.
    ///   - priority: The active playlist's
    ///     `AdvancedPreferences.pausePriority` (R16.1).
    /// - Returns: The resolved pause substate, or `nil` when neither
    ///   pause signal is active (caller decides whether to enter
    ///   `.idle` or `.running`).
    ///
    /// Validates: Requirements 13.12, 16.1
    public static func resolve(
        power: Bool,
        focus: Bool,
        priority: PausePriority
    ) -> SchedulerActiveState? {
        switch (power, focus) {
        case (false, false):
            return nil
        case (true, false):
            return .pausedByPowerControl
        case (false, true):
            return .pausedByFocus
        case (true, true):
            switch priority {
            case .powerFirst, .bothShown:
                return .pausedByPowerControl
            case .focusFirst:
                return .pausedByFocus
            }
        }
    }
}
