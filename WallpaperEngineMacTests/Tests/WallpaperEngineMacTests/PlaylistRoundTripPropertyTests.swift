//
//  PlaylistRoundTripPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based round-trip tests for the Wallpaper_Playlist data
//  model:
//
//    Property 5  — `PlaylistLibrary` JSON round trip
//                  (Validates: Requirements 2.6, 13.6)
//    Property 6  — Single `Playlist` round trip
//                  (Validates: Requirements 2.6, 13.7)
//    Property 15 — `AdvancedPreferences` round trip + missing-key
//                  fallback (Validates: Requirements 1.10, 13.11)
//    Property 17 — `Playlist.advanced` preserved on round trip
//                  (Validates: Requirements 1.10, 13.11)
//
//  Generators live at file scope in
//  `PBT/PlaylistGenerators.swift` so the same shapes drive every
//  Wallpaper_Playlist PBT file in the suite.
//
//  All generated `Playlist.interval` values lie in `[1, 86_400]` and
//  all generated `AdvancedPreferences.maxRetriesPerTick` values lie in
//  `[-1, 1000]`, matching the round-trip precondition stated by R2.6 /
//  R13.7. Out-of-range decode behaviour is covered by
//  `PlaylistDecodeClampTests`.
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistRoundTripPropertyTests: XCTestCase {

    // MARK: - Property 5 — PlaylistLibrary round trip

    /// Validates: Property 5 (Requirements 2.6, 13.6)
    ///
    /// For any `PlaylistLibrary l` produced by `Gen.playlistLibrary`
    /// (every contained `Playlist.interval ∈ [1, 86_400]` and every
    /// `AdvancedPreferences.maxRetriesPerTick ∈ [-1, 1000]`),
    /// `JSONDecoder().decode(PlaylistLibrary.self, from:
    /// JSONEncoder().encode(l)) == l`.
    func test_property05_playlistLibraryRoundTrip() {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        forAllXCT(Gen<PlaylistLibrary>.playlistLibrary, iterations: 200) { library in
            let data = try encoder.encode(library)
            let decoded = try decoder.decode(PlaylistLibrary.self, from: data)
            if decoded != library {
                struct LibraryRoundTripMismatch: Error, CustomStringConvertible {
                    let original: PlaylistLibrary
                    let decoded: PlaylistLibrary
                    let json: String
                    var description: String {
                        """
                        PlaylistLibrary round-trip mismatch:
                          original: \(original)
                          decoded:  \(decoded)
                          json:     \(json)
                        """
                    }
                }
                throw LibraryRoundTripMismatch(
                    original: library,
                    decoded: decoded,
                    json: String(data: data, encoding: .utf8) ?? "<non-utf8>"
                )
            }
        }
    }

    // MARK: - Property 6 — Single Playlist round trip

    /// Validates: Property 6 (Requirements 2.6, 13.7)
    ///
    /// For any `Playlist p` produced by `Gen.playlist` (with
    /// `interval ∈ [1, 86_400]` and `advanced.maxRetriesPerTick ∈
    /// [-1, 1000]`),
    /// `JSONDecoder().decode(Playlist.self, from:
    /// JSONEncoder().encode(p)) == p`.
    func test_property06_playlistRoundTrip() {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        forAllXCT(Gen<Playlist>.playlist, iterations: 200) { playlist in
            let data = try encoder.encode(playlist)
            let decoded = try decoder.decode(Playlist.self, from: data)
            if decoded != playlist {
                struct PlaylistRoundTripMismatch: Error, CustomStringConvertible {
                    let original: Playlist
                    let decoded: Playlist
                    let json: String
                    var description: String {
                        """
                        Playlist round-trip mismatch:
                          original: \(original)
                          decoded:  \(decoded)
                          json:     \(json)
                        """
                    }
                }
                throw PlaylistRoundTripMismatch(
                    original: playlist,
                    decoded: decoded,
                    json: String(data: data, encoding: .utf8) ?? "<non-utf8>"
                )
            }
        }
    }

    // MARK: - Property 15 — AdvancedPreferences round trip + missing-key fallback

    /// Validates: Property 15 (Requirements 1.10, 13.11)
    ///
    /// Two halves:
    ///
    /// (a) For any `AdvancedPreferences a` with
    ///     `maxRetriesPerTick ∈ [-1, 1000]`,
    ///     `JSONDecoder().decode(AdvancedPreferences.self, from:
    ///     JSONEncoder().encode(a)) == a`.
    ///
    /// (b) Hand-built `Playlist` JSON blobs that omit the `advanced`
    ///     key (simulating pre-R16 persisted bytes) decode with
    ///     `decoded.advanced == AdvancedPreferences()` per the R13.11
    ///     missing-key fallback.
    func test_property15_advancedPreferencesRoundTrip() {
        // (a) — round-trip property
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        forAllXCT(Gen<AdvancedPreferences>.advancedPreferences, iterations: 200) { prefs in
            let data = try encoder.encode(prefs)
            let decoded = try decoder.decode(AdvancedPreferences.self, from: data)
            if decoded != prefs {
                struct AdvancedRoundTripMismatch: Error, CustomStringConvertible {
                    let original: AdvancedPreferences
                    let decoded: AdvancedPreferences
                    let json: String
                    var description: String {
                        """
                        AdvancedPreferences round-trip mismatch:
                          original: \(original)
                          decoded:  \(decoded)
                          json:     \(json)
                        """
                    }
                }
                throw AdvancedRoundTripMismatch(
                    original: prefs,
                    decoded: decoded,
                    json: String(data: data, encoding: .utf8) ?? "<non-utf8>"
                )
            }
        }

        // (b) — missing-key fallback for pre-R16 persisted blobs.
        // A Playlist blob that has every required key except `advanced`.
        let preR16Json = """
        {
            "id": "00000000-0000-0000-0000-000000000001",
            "name": "Pre-R16",
            "entries": [],
            "interval": 300,
            "cycleMode": "sequential",
            "pauseOnFocusLost": "useGlobal"
        }
        """
        let preR16Data = Data(preR16Json.utf8)
        let preR16 = try? JSONDecoder().decode(Playlist.self, from: preR16Data)
        XCTAssertNotNil(preR16, "pre-R16 JSON without `advanced` should decode")
        XCTAssertEqual(
            preR16?.advanced,
            AdvancedPreferences(),
            "missing `advanced` key must fall back to AdvancedPreferences()"
        )
    }

    // MARK: - Property 17 — Playlist.advanced preserved on round trip

    /// Validates: Property 17 (Requirements 1.10, 13.11)
    ///
    /// For any `Playlist p` produced by `Gen.playlist`, `decoded.advanced
    /// == p.advanced`. Logically subsumed by Property 6 but kept as a
    /// dedicated test so a regression in `Playlist`-level `advanced`
    /// round-tripping fails with a tightly-scoped diagnostic instead of
    /// being conflated with a full-struct mismatch.
    func test_property17_advancedPreservedInPlaylistRoundTrip() {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        forAllXCT(Gen<Playlist>.playlist, iterations: 200) { playlist in
            let data = try encoder.encode(playlist)
            let decoded = try decoder.decode(Playlist.self, from: data)
            if decoded.advanced != playlist.advanced {
                struct AdvancedSubsetMismatch: Error, CustomStringConvertible {
                    let original: AdvancedPreferences
                    let decoded: AdvancedPreferences
                    var description: String {
                        """
                        Playlist.advanced changed across round trip:
                          original: \(original)
                          decoded:  \(decoded)
                        """
                    }
                }
                throw AdvancedSubsetMismatch(
                    original: playlist.advanced,
                    decoded: decoded.advanced
                )
            }
        }
    }
}
