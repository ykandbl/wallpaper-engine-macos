//
//  Playlist.swift
//  Wallpaper Engine for macOS
//
//  A named playlist: an ordered list of `PlaylistEntry` plus the
//  scheduler-driving knobs (interval, cycle mode, focus-lost override,
//  advanced preferences). Persisted as part of `PlaylistLibrary` under
//  `UserDefaults["PlaylistLibrary"]`.
//
//  Interval invariant (R1.8 / R1.9): `interval` exposed to readers is
//  always within `[1, 86_400]`. Both the memberwise `init(...)` and the
//  custom `init(from:)` clamp on the way in via `clampInterval(_:)`,
//  so every legal construction path enforces the bound.
//
//  Codable policy (R1.10 / R2.7): `entries`, `interval`, `cycleMode`,
//  `pauseOnFocusLost`, and `advanced` use `decodeIfPresent` with their
//  respective defaults so older persisted blobs that lack any of these
//  fields decode cleanly. `id` and `name` remain required.
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness.
//
//  Validates: Requirements 1.1, 1.6, 1.8, 1.9, 1.10, 2.7
//

import Foundation

public struct Playlist: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var entries: [PlaylistEntry]
    public var interval: TimeInterval
    public var cycleMode: CycleMode
    public var pauseOnFocusLost: PauseOnFocusLostOverride
    public var advanced: AdvancedPreferences

    public static let minIntervalSeconds: TimeInterval = 1
    public static let maxIntervalSeconds: TimeInterval = 86_400
    public static let defaultIntervalSeconds: TimeInterval = 300

    /// R1.6 — default playlist used by "+ New Playlist" with no further
    /// input. `advanced = AdvancedPreferences()` reproduces the pre-R16
    /// scheduler behaviour, so an untouched playlist behaves identically
    /// to the historical baseline.
    public static func makeDefault(
        name: String = String(localized: "Untitled Playlist")
    ) -> Playlist {
        Playlist(
            id: UUID(),
            name: name,
            entries: [],
            interval: defaultIntervalSeconds,
            cycleMode: .sequential,
            pauseOnFocusLost: .useGlobal,
            advanced: AdvancedPreferences()
        )
    }

    public init(
        id: UUID = UUID(),
        name: String,
        entries: [PlaylistEntry] = [],
        interval: TimeInterval = defaultIntervalSeconds,
        cycleMode: CycleMode = .sequential,
        pauseOnFocusLost: PauseOnFocusLostOverride = .useGlobal,
        advanced: AdvancedPreferences = AdvancedPreferences()
    ) {
        self.id = id
        self.name = name
        self.entries = entries
        self.interval = Playlist.clampInterval(interval)
        self.cycleMode = cycleMode
        self.pauseOnFocusLost = pauseOnFocusLost
        self.advanced = advanced
    }

    /// R1.9 — clamp `interval` to `[1, 86_400]`. `NaN` and ±Inf values
    /// fall back to the default `300`.
    public static func clampInterval(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite else { return defaultIntervalSeconds }
        return min(max(raw, minIntervalSeconds), maxIntervalSeconds)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case entries
        case interval
        case cycleMode
        case pauseOnFocusLost
        case advanced
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.entries = try container.decodeIfPresent(
            [PlaylistEntry].self, forKey: .entries
        ) ?? []
        let rawInterval = try container.decodeIfPresent(
            TimeInterval.self, forKey: .interval
        ) ?? Playlist.defaultIntervalSeconds
        self.interval = Playlist.clampInterval(rawInterval)
        self.cycleMode = try container.decodeIfPresent(
            CycleMode.self, forKey: .cycleMode
        ) ?? .sequential
        self.pauseOnFocusLost = try container.decodeIfPresent(
            PauseOnFocusLostOverride.self, forKey: .pauseOnFocusLost
        ) ?? .useGlobal
        self.advanced = try container.decodeIfPresent(
            AdvancedPreferences.self, forKey: .advanced
        ) ?? AdvancedPreferences()
    }
}
