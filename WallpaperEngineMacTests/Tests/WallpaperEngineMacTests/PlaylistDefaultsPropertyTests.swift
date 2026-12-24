//
//  PlaylistDefaultsPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Default-value regression anchors for the Wallpaper_Playlist data
//  model:
//
//    Property 9 — Default `Playlist` regression anchor
//                 (Validates: Requirements 1.6, 13.10)
//
//  These tests pin down two invariants that complement the round-trip
//  PBT in `PlaylistRoundTripPropertyTests`:
//
//    1. The default-constructed `Playlist` (returned by
//       `Playlist.makeDefault()`) holds exactly the field values
//       enumerated in R1.6, including `advanced == AdvancedPreferences()`.
//    2. `Playlist.makeDefault()` round-trips through `JSONEncoder`
//       /`JSONDecoder` to an equal value (UUID stable across the trip).
//
//  We also check the parameterless construction of `PlaylistLibrary`
//  via the `.empty` static against the explicit memberwise call, since
//  R1.7 demands they coincide.
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistDefaultsPropertyTests: XCTestCase {

    // MARK: - Property 9 — Default Playlist regression anchor

    /// Validates: Property 9 (Requirements 1.6, 13.10)
    ///
    /// Encoding `Playlist.makeDefault()` and decoding the result
    /// returns an equal value (UUID, name, all field defaults
    /// preserved). Held against a single reference instance so the
    /// freshly-generated `UUID` is shared by both sides of the
    /// comparison.
    func test_property09_defaultPlaylistRoundTrip() throws {
        let reference = Playlist.makeDefault()

        let encoded = try JSONEncoder().encode(reference)
        let decoded = try JSONDecoder().decode(Playlist.self, from: encoded)

        XCTAssertEqual(decoded, reference, "default Playlist must round-trip")

        // Field-by-field assertions so a regression localises to the
        // mutated field instead of a holistic Equatable mismatch.
        XCTAssertEqual(decoded.id, reference.id)
        XCTAssertEqual(decoded.name, reference.name)
        XCTAssertEqual(decoded.entries, [])
        XCTAssertEqual(decoded.interval, 300)
        XCTAssertEqual(decoded.cycleMode, .sequential)
        XCTAssertEqual(decoded.pauseOnFocusLost, .useGlobal)
        XCTAssertEqual(decoded.advanced, AdvancedPreferences())
    }

    // MARK: - R1.6 / R1.7 default-construction regression anchors
    //
    // These are example-style assertions sitting alongside the round-trip
    // test above so the file documents the entire R1.6/R1.7 default
    // tableau in one place.

    /// `Playlist.makeDefault()` must reproduce the R1.6 field values
    /// without depending on JSON round-tripping.
    func test_R1_6_makeDefault_fieldValues() {
        let p = Playlist.makeDefault()
        XCTAssertEqual(p.entries, [])
        XCTAssertEqual(p.interval, 300)
        XCTAssertEqual(p.cycleMode, .sequential)
        XCTAssertEqual(p.pauseOnFocusLost, .useGlobal)
        XCTAssertEqual(p.advanced, AdvancedPreferences())
    }

    /// `PlaylistLibrary.empty` must equal the explicit memberwise call.
    func test_R1_7_emptyLibraryEqualsMemberwise() {
        XCTAssertEqual(
            PlaylistLibrary.empty,
            PlaylistLibrary(playlists: [], activePlaylistID: nil)
        )
    }

    /// `AdvancedPreferences()` parameterless init must be bit-for-bit
    /// equal to the explicit memberwise default tableau (R1.10).
    func test_R1_10_advancedPreferencesDefaultsTableau() {
        XCTAssertEqual(
            AdvancedPreferences(),
            AdvancedPreferences(
                pausePriority: .powerFirst,
                autoResumeOnLaunch: false,
                maxRetriesPerTick: -1,
                manualOverrideBehavior: .keepRhythm
            )
        )
    }
}
