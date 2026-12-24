//
//  PausePriority.swift
//  Wallpaper Engine for macOS
//
//  Resolution priority when both Power_Control and focus-lost pause
//  signals are active simultaneously (R16.1). The scheduler state machine
//  always resolves to a single `SchedulerActiveState` substate; UI may
//  separately consult `(power, focus)` to render a combined label when
//  `pausePriority == .bothShown`.
//
//  Truth table (consumed by `PlaylistPauseResolution.resolve(...)`):
//
//      (true, true, .powerFirst)  → .pausedByPowerControl
//      (true, true, .focusFirst)  → .pausedByFocus
//      (true, true, .bothShown)   → .pausedByPowerControl
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness.
//
//  Validates: Requirements 1.10, 16.1
//

import Foundation

public enum PausePriority: String, Codable, CaseIterable, Equatable {
    case powerFirst
    case focusFirst
    case bothShown
}
