//
//  CycleMode.swift
//  Wallpaper Engine for macOS
//
//  Cycle mode for the Wallpaper_Playlist scheduler. Each value selects
//  one of the three rotation behaviours defined in R3:
//
//  - `.sequential`        — advance through entries in declaration order
//                           (R3.4 / R3.5).
//  - `.shuffle`           — uniform pick from `[0, entryCount)`; allows
//                           consecutive repeats (R3.6).
//  - `.shuffleNoRepeat`   — uniform pick from the unconsumed pool, with
//                           cycle reset when the pool empties; no repeats
//                           within a single cycle (R3.7, R3.9, R3.10).
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness alongside the other Pure-layer modules.
//
//  Validates: Requirement 1.3
//

import Foundation

public enum CycleMode: String, Codable, CaseIterable, Equatable {
    case sequential
    case shuffle
    case shuffleNoRepeat
}
