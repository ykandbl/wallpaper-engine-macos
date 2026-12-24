//
//  PlaylistLibrary.swift
//  Wallpaper Engine for macOS
//
//  Top-level Wallpaper_Playlist persistence container: zero or more
//  `Playlist`s plus an optional `activePlaylistID` pointing at the
//  currently-driving entry. Persisted as JSON under
//  `UserDefaults["PlaylistLibrary"]`.
//
//  Launch reconciliation (R11.3): if a persisted blob references an
//  `activePlaylistID` that no longer corresponds to any playlist (e.g.
//  the playlist was removed, or the blob was hand-edited), the
//  `Playlist_Library_View_Model` calls `reconciledForLaunch()` to clear
//  the dangling id before exposing the library to readers. Pure-function
//  shape so the reconciliation invariant is property-testable.
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness.
//
//  Validates: Requirements 1.5, 1.7, 11.3
//

import Foundation

public struct PlaylistLibrary: Codable, Equatable {
    public var playlists: [Playlist]
    public var activePlaylistID: UUID?

    /// R1.7 — the default-constructed library used at first launch and
    /// after a corrupt-bytes fallback (R2.4).
    public static let empty = PlaylistLibrary(playlists: [], activePlaylistID: nil)

    public init(playlists: [Playlist] = [], activePlaylistID: UUID? = nil) {
        self.playlists = playlists
        self.activePlaylistID = activePlaylistID
    }

    /// Convenience accessor — `nil` if there is no active playlist or if
    /// `activePlaylistID` is dangling (the latter SHOULD have been cleared
    /// by `reconciledForLaunch()` at construction time, but the lookup
    /// is defensive).
    public var activePlaylist: Playlist? {
        guard let id = activePlaylistID else { return nil }
        return playlists.first(where: { $0.id == id })
    }

    /// R11.3 — if `activePlaylistID` is non-nil but does not match any
    /// playlist in `playlists`, return a copy with `activePlaylistID`
    /// cleared. Otherwise return `self` unchanged. Idempotent.
    public func reconciledForLaunch() -> PlaylistLibrary {
        guard let id = activePlaylistID else { return self }
        if playlists.contains(where: { $0.id == id }) { return self }
        var copy = self
        copy.activePlaylistID = nil
        return copy
    }
}
