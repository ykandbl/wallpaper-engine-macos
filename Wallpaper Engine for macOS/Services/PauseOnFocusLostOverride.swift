//
//  PauseOnFocusLostOverride.swift
//  Wallpaper Engine for macOS
//
//  Per-playlist override for the focus-lost pause behaviour. `useGlobal`
//  defers to `Global_Settings.powerControl.focusLostBehavior`; the other
//  two cases force the playlist into the matching deterministic branch
//  regardless of the global setting (R9).
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness.
//
//  Validates: Requirement 1.4
//

import Foundation

public enum PauseOnFocusLostOverride: String, Codable, CaseIterable, Equatable {
    case useGlobal
    case forcePause
    case forceContinue
}
