//
//  WEContentReaderFactory.swift
//  Wallpaper Engine for macOS
//
//  Convenience factory that inspects a wallpaper URL and returns the
//  appropriate WEContentReader implementation:
//    - If the URL is a directory containing `scene.pkg`, use WEPackageReader
//    - If the URL is a directory without `scene.pkg`, use WEFolderReader
//    - If the URL points directly to a `.pkg` file, use WEPackageReader
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 1.5
//

import Foundation

public enum WEContentReaderFactory {

    /// Creates the appropriate content reader for the given wallpaper URL.
    ///
    /// - Parameter wallpaperURL: Either a directory (containing scene.pkg
    ///   or loose files) or a direct path to a `.pkg` file.
    /// - Returns: A `WEContentReader` ready to serve file reads.
    public static func makeReader(for wallpaperURL: URL) throws -> WEContentReader {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: wallpaperURL.path, isDirectory: &isDir) else {
            throw WEPackageError.ioError("Path does not exist: \(wallpaperURL.path)")
        }

        if isDir.boolValue {
            // Directory: check for scene.pkg inside
            let pkgURL = wallpaperURL.appending(path: "scene.pkg")
            if fm.fileExists(atPath: pkgURL.path) {
                return try WEPackageReader(url: pkgURL)
            }
            // No .pkg — treat as unpacked folder
            return try WEFolderReader(root: wallpaperURL)
        } else {
            // Direct file — must be .pkg
            let ext = wallpaperURL.pathExtension.lowercased()
            guard ext == "pkg" else {
                throw WEPackageError.malformed(
                    "Expected a .pkg file or directory, got: \(wallpaperURL.lastPathComponent)"
                )
            }
            return try WEPackageReader(url: wallpaperURL)
        }
    }
}
