//
//  AdvancedPreferences.swift
//  Wallpaper Engine for macOS
//
//  Per-playlist advanced behaviour switches introduced by R16. A
//  default-constructed `AdvancedPreferences()` holds the fields that
//  reproduce the pre-R16 scheduler behaviour bit-for-bit, so embedding
//  this struct on every `Playlist` does not perturb existing semantics
//  for users who never interact with the advanced section.
//
//  Persistence policy: every field decodes via `decodeIfPresent` with
//  the corresponding default as the fallback (R1.10) so that older
//  persisted `Playlist` blobs predating R16 round-trip into
//  `AdvancedPreferences()`. The synthesised `encode(to:)` always emits
//  every key.
//
//  Validates: Requirements 1.10, 16.1, 16.2, 16.3, 16.4
//

import Foundation

public struct AdvancedPreferences: Codable, Equatable {
    public var pausePriority: PausePriority
    public var autoResumeOnLaunch: Bool
    public var maxRetriesPerTick: Int
    public var manualOverrideBehavior: ManualOverrideBehavior

    /// Sentinel meaning "auto = `entries.count - 1` additional retries"
    /// — i.e., a tick attempts every entry exactly once before giving up
    /// (matches pre-R16 R5.7 behaviour).
    public static let maxRetriesPerTickAuto: Int = -1

    /// Hard upper bound exposed to callers; values above this clamp down.
    public static let maxRetriesPerTickUpperBound: Int = 1_000

    public init(
        pausePriority: PausePriority = .powerFirst,
        autoResumeOnLaunch: Bool = false,
        maxRetriesPerTick: Int = -1,
        manualOverrideBehavior: ManualOverrideBehavior = .keepRhythm
    ) {
        self.pausePriority = pausePriority
        self.autoResumeOnLaunch = autoResumeOnLaunch
        self.maxRetriesPerTick = AdvancedPreferences.clampMaxRetries(maxRetriesPerTick)
        self.manualOverrideBehavior = manualOverrideBehavior
    }

    /// R1.10 — clamps `maxRetriesPerTick` into `[-1, 1000]`:
    ///  - `-1` is the sentinel and passes through unchanged.
    ///  - any other negative value clamps to `-1`.
    ///  - values above `1000` clamp to `1000`.
    public static func clampMaxRetries(_ raw: Int) -> Int {
        if raw == maxRetriesPerTickAuto { return raw }
        if raw < 0 { return maxRetriesPerTickAuto }
        if raw > maxRetriesPerTickUpperBound { return maxRetriesPerTickUpperBound }
        return raw
    }

    private enum CodingKeys: String, CodingKey {
        case pausePriority
        case autoResumeOnLaunch
        case maxRetriesPerTick
        case manualOverrideBehavior
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.pausePriority = try container.decodeIfPresent(
            PausePriority.self, forKey: .pausePriority
        ) ?? .powerFirst
        self.autoResumeOnLaunch = try container.decodeIfPresent(
            Bool.self, forKey: .autoResumeOnLaunch
        ) ?? false
        let rawRetries = try container.decodeIfPresent(
            Int.self, forKey: .maxRetriesPerTick
        ) ?? AdvancedPreferences.maxRetriesPerTickAuto
        self.maxRetriesPerTick = AdvancedPreferences.clampMaxRetries(rawRetries)
        self.manualOverrideBehavior = try container.decodeIfPresent(
            ManualOverrideBehavior.self, forKey: .manualOverrideBehavior
        ) ?? .keepRhythm
    }
}
