//
//  ManualOverrideBehavior.swift
//  Wallpaper Engine for macOS
//
//  Controls how the Playlist_Scheduler reacts when a Manual_Override is
//  detected on `wallpaperViewModel.currentWallpaper` while the active
//  state is `.running` (R16.4).
//
//  - `.keepRhythm`  — default, sustains the in-flight timer (matches
//                     pre-R16 behaviour described in R7.1–R7.3).
//  - `.resetTimer`  — re-arm the in-flight timer to a fresh `interval`.
//  - `.deactivate`  — transition `Active_State` back to `.idle`.
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness.
//
//  Validates: Requirements 1.10, 16.4
//

import Foundation

public enum ManualOverrideBehavior: String, Codable, CaseIterable, Equatable {
    case keepRhythm
    case resetTimer
    case deactivate
}
