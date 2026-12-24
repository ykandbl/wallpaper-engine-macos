//
//  PlaylistGenerators.swift
//  WallpaperEngineMacTests / PBT
//
//  File-scope `Gen<T>` generators for the Wallpaper_Playlist data
//  model and its companion enums. Mirrors the convention established
//  by the generators at the bottom of
//  `PowerControlSettingsRoundTripPropertyTests.swift`: each generator
//  is a `static var` (or `static func`) on a `where T == X` extension
//  of `Gen` so callers can write e.g. `Gen<CycleMode>.cycleMode`.
//
//  Coverage:
//    - leaf enums:    `Gen<CycleMode>.cycleMode`,
//                     `Gen<PauseOnFocusLostOverride>.pauseOnFocusLostOverride`,
//                     `Gen<PausePriority>.pausePriority`,
//                     `Gen<ManualOverrideBehavior>.manualOverrideBehavior`
//    - composites:    `Gen<AdvancedPreferences>.advancedPreferences`,
//                     `Gen<PlaylistEntry>.playlistEntry`,
//                     `Gen<Playlist>.playlist`,
//                     `Gen<PlaylistLibrary>.playlistLibrary`
//    - utility:       `Gen<Set<Int>>.subsetOfRange(_:)`
//
//  `maxRetriesPerTick` is generated strictly within the legal `[-1, 1000]`
//  domain so round-trip property tests are not perturbed by the clamp
//  branch in `AdvancedPreferences.init(from:)` (the out-of-range path
//  is exercised separately by `PlaylistDecodeClampTests`).
//
//  `Gen<PlaylistLibrary>.playlistLibrary` only ever produces libraries
//  that are R11.3-clean — `activePlaylistID` is drawn from
//  `[nil] ∪ playlists.map(\.id)` so generated values pass
//  `reconciledForLaunch()` unchanged. That is the only invariant we
//  need for round-trip tests; the dangling-id reconciliation branch
//  has its own dedicated PBT in a later task.
//

import Foundation
import WallpaperEngineMacSourcesUnderTest

// MARK: - Leaf enum generators

extension Gen where T == CycleMode {
    /// Uniform over `CycleMode.allCases`.
    static var cycleMode: Gen<CycleMode> {
        Gen<CycleMode>.choose(from: CycleMode.allCases)
    }
}

extension Gen where T == PauseOnFocusLostOverride {
    /// Uniform over `PauseOnFocusLostOverride.allCases`.
    static var pauseOnFocusLostOverride: Gen<PauseOnFocusLostOverride> {
        Gen<PauseOnFocusLostOverride>.choose(from: PauseOnFocusLostOverride.allCases)
    }
}

extension Gen where T == PausePriority {
    /// Uniform over `PausePriority.allCases`.
    static var pausePriority: Gen<PausePriority> {
        Gen<PausePriority>.choose(from: PausePriority.allCases)
    }
}

extension Gen where T == ManualOverrideBehavior {
    /// Uniform over `ManualOverrideBehavior.allCases`.
    static var manualOverrideBehavior: Gen<ManualOverrideBehavior> {
        Gen<ManualOverrideBehavior>.choose(from: ManualOverrideBehavior.allCases)
    }
}

// MARK: - AdvancedPreferences

extension Gen where T == AdvancedPreferences {
    /// `AdvancedPreferences` with every field randomly chosen and
    /// `maxRetriesPerTick` drawn strictly from the in-range domain
    /// `[-1, 1000]` so round-trip tests do not trip the clamp branch.
    static var advancedPreferences: Gen<AdvancedPreferences> {
        Gen<AdvancedPreferences> { rng in
            let pp = Gen<PausePriority>.pausePriority.run(&rng)
            let auto = Gen<Bool>.bool.run(&rng)
            let retries = Gen<Int>.int(in: -1...1_000).run(&rng)
            let mob = Gen<ManualOverrideBehavior>.manualOverrideBehavior.run(&rng)
            return AdvancedPreferences(
                pausePriority: pp,
                autoResumeOnLaunch: auto,
                maxRetriesPerTick: retries,
                manualOverrideBehavior: mob
            )
        }
    }
}

// MARK: - PlaylistEntry

extension Gen where T == PlaylistEntry {
    /// `PlaylistEntry` with a fresh `UUID` and a path drawn from a
    /// safe POSIX-ish alphabet (lowercase letters + digits + `-`),
    /// length 1...24. The path domain matches typical wallpaper
    /// directory names (numeric IDs, dashed slugs).
    static var playlistEntry: Gen<PlaylistEntry> {
        Gen<PlaylistEntry> { rng in
            let path = Gen<String>.string(
                alphabet: "abcdefghijklmnopqrstuvwxyz0123456789-",
                length: 1...24
            ).run(&rng)
            return PlaylistEntry(id: UUID(), wallpaperDirectoryPath: path)
        }
    }
}

// MARK: - Playlist

extension Gen where T == Playlist {
    /// `Playlist` with all fields populated. `interval` is drawn
    /// strictly from `[1, 86_400]` so round-trip tests are not
    /// perturbed by the clamp branch in `Playlist.init(from:)`.
    static var playlist: Gen<Playlist> {
        Gen<Playlist> { rng in
            let id = UUID()
            let name = Gen<String>.string(
                alphabet: "abcdefghijklmnopqrstuvwxyz0123456789 ",
                length: 1...16
            ).run(&rng)
            let entries = Gen<[PlaylistEntry]>.array(
                of: Gen<PlaylistEntry>.playlistEntry,
                length: 0...4
            ).run(&rng)
            let interval = Gen<Double>.double(in: 1...86_400).run(&rng)
            let cycleMode = Gen<CycleMode>.cycleMode.run(&rng)
            let pauseOnFocusLost = Gen<PauseOnFocusLostOverride>
                .pauseOnFocusLostOverride.run(&rng)
            let advanced = Gen<AdvancedPreferences>.advancedPreferences.run(&rng)
            return Playlist(
                id: id,
                name: name,
                entries: entries,
                interval: interval,
                cycleMode: cycleMode,
                pauseOnFocusLost: pauseOnFocusLost,
                advanced: advanced
            )
        }
    }
}

// MARK: - PlaylistLibrary

extension Gen where T == PlaylistLibrary {
    /// `PlaylistLibrary` with `playlists.count ∈ [0, 4]` and
    /// `activePlaylistID` drawn from `{nil} ∪ playlists.map(\.id)`,
    /// guaranteeing R11.3-cleanliness (no dangling active id).
    static var playlistLibrary: Gen<PlaylistLibrary> {
        Gen<PlaylistLibrary> { rng in
            let playlists = Gen<[Playlist]>.array(
                of: Gen<Playlist>.playlist,
                length: 0...4
            ).run(&rng)
            let candidates: [UUID?] = [nil] + playlists.map { Optional($0.id) }
            let pick = Int.random(in: 0..<candidates.count, using: &rng)
            let active = candidates[pick]
            return PlaylistLibrary(
                playlists: playlists,
                activePlaylistID: active
            )
        }
    }
}

// MARK: - Subset utility (consumed by P1 / P2 / P12 in later tasks)

extension Gen where T == Set<Int> {
    /// For each index in `range`, independently flip a coin and
    /// include it in the resulting set. Used by selection-function
    /// PBT (Properties 1, 2, 12) to generate arbitrary `history`
    /// subsets of `0..<entryCount`.
    static func subsetOfRange(_ range: Range<Int>) -> Gen<Set<Int>> {
        Gen<Set<Int>> { rng in
            var out = Set<Int>()
            for i in range {
                if Bool.random(using: &rng) {
                    out.insert(i)
                }
            }
            return out
        }
    }
}
