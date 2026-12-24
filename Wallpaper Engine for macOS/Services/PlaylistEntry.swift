//
//  PlaylistEntry.swift
//  Wallpaper Engine for macOS
//
//  Single entry in a `Playlist`. Stores the wallpaper directory path
//  *relative to* `WallpaperLibrary.directoryURL` (POSIX-style separators,
//  typically a single segment such as `"my-scene"` or `"123456789"`)
//  rather than a serialized `WEWallpaper`, so renaming or relocating
//  the playlist library blob does not embed stale wallpaper metadata.
//  The `WEWallpaper` is reconstructed at tick time from the path.
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness.
//
//  Validates: Requirements 1.2, 1.11
//

import Foundation

public struct PlaylistEntry: Codable, Equatable, Identifiable {
    public var id: UUID
    public var wallpaperDirectoryPath: String

    public init(id: UUID = UUID(), wallpaperDirectoryPath: String) {
        self.id = id
        self.wallpaperDirectoryPath = wallpaperDirectoryPath
    }
}
