//
//  WallpaperLibrary.swift
//  Wallpaper Engine for macOS
//
//  Centralised path resolver for the wallpaper library. Replaces the
//  scattered `FileManager.urls(for: .documentDirectory, ...)` calls
//  with a single source of truth that:
//
//    1. Stores wallpapers under `~/Library/Application Support/
//       <bundle-id>/Wallpapers/`. Application Support is reachable by
//       any non-sandboxed app without TCC prompts (unlike `~/Documents`
//       on modern macOS, which silently denies access for ad-hoc
//       signed debug builds without an explicit user grant).
//
//    2. Optionally migrates any pre-existing `~/Documents/<wallpaper>` folders
//       on first launch (idempotent) so users that imported wallpapers
//       under the old layout don't lose their library.
//
//  Validates: privacy-and-permissions hardening sub-task (no spec
//  requirement; introduced as part of the post-static-image-wallpaper
//  bugfix that removed the unused `network.client` entitlement and
//  centralised library access).
//

import Foundation

public enum WallpaperLibrary {
    static var namespace: String { Bundle.main.bundleIdentifier ?? "org.openwallpaperengine.mac" }

    static var snapshotDirectory: URL {
        let fm = FileManager.default
        let folder = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(namespace).appendingPathComponent("DesktopSnapshots")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }


    /// Canonical wallpaper library directory. Created on first access.
    /// Lives under Application Support so it survives across app
    /// updates and is reachable without TCC user grants.
    public static var directoryURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory,
                           in: .userDomainMask)[0]
        let bundleId = namespace
        let libraryURL = base
            .appending(path: bundleId, directoryHint: .isDirectory)
            .appending(path: "Wallpapers", directoryHint: .isDirectory)
        if !fm.fileExists(atPath: libraryURL.path) {
            try? fm.createDirectory(at: libraryURL,
                                    withIntermediateDirectories: true)
        }
        return libraryURL
    }

    /// One-shot migration from the legacy `~/Documents` location to
    /// the new Application Support library. Idempotent: a wallpaper
    /// folder already present at the destination is skipped, not
    /// overwritten.
    ///
    /// Only requested explicitly for migration from older releases. Never
    /// move the original folders or replace a newer library entry.
    public static func migrateLegacyDocumentsIfNeeded() {
        let fm = FileManager.default

        // Sticky-completion guard. Sentinel lives next to the wallpaper
        // library directory inside Application Support — same storage
        // domain, no extra TCC surface.
        let sentinelURL = directoryURL
            .deletingLastPathComponent()  // …/<bundle-id>/
            .appending(path: ".legacy-documents-migration-attempted",
                       directoryHint: .notDirectory)
        if fm.fileExists(atPath: sentinelURL.path) {
            // Migration was already attempted on a previous launch.
            // Skip the `~/Documents` access entirely — that's the path
            // that triggers the TCC prompt on macOS 14+.
            return
        }

        let docsURL = fm.urls(for: .documentDirectory,
                              in: .userDomainMask)[0]

        // Bail early if Documents isn't readable. Don't even try, to
        // avoid spurious permission prompts on stricter macOS versions.
        // (NB: on macOS 14+ this guard fires AFTER the user sees the
        // prompt; the sentinel above is what actually prevents prompts
        // on launches 2+.)
        guard let entries = try? fm.contentsOfDirectory(
            at: docsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            // Even when read fails, mark the attempt as done so the
            // user is never prompted again.
            try? Data().write(to: sentinelURL, options: .atomic)
            return
        }

        let target = directoryURL  // ensures the dir exists
        for legacyURL in entries {
            // Only migrate directories that look like wallpaper folders
            // (have a project.json inside). Other Documents content is
            // left alone.
            let projectJSON = legacyURL.appending(path: "project.json")
            guard fm.fileExists(atPath: projectJSON.path) else { continue }

            let dest = target.appending(path: legacyURL.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { continue }

            // Use copy + leave original in place for safety. If the
            // copy succeeds the user can manually delete the legacy
            // folder later; we never delete user data automatically.
            try? fm.copyItem(at: legacyURL, to: dest)
        }

        // Drop sentinel — successful or partial migration both count
        // as "attempted", and we never want to read `~/Documents`
        // again from this app's process.
        try? Data().write(to: sentinelURL, options: .atomic)
    }
}
