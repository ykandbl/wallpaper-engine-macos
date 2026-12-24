//
//  WEContentReader.swift
//  Wallpaper Engine for macOS
//
//  Unified protocol for reading files from a Wallpaper Engine
//  content source — either a `.pkg` container (WEPackageReader)
//  or an unpacked folder (WEFolderReader). Downstream code
//  (AssetResolver, SceneLoader) programs against this protocol
//  and never distinguishes the backing store.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 1.6, 1.7
//

import Foundation

/// Abstraction over Wallpaper Engine content sources.
public protocol WEContentReader {
    /// All file paths available in this content source (POSIX-style,
    /// e.g. `"scene.json"`, `"materials/Splash.json"`).
    var fileNames: [String] { get }

    /// Returns `true` if the given path exists in this source.
    func contains(_ name: String) -> Bool

    /// Reads the raw bytes of the file at `name`.
    /// Throws `WEPackageError.notFound` (or equivalent) if absent.
    func read(_ name: String) throws -> Data
}
