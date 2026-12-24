//
//  WallpaperLaunchRecovery.swift
//  Wallpaper Engine for macOS
//
//  Foundation-only decision helper for the launch-time fallback path
//  required by R10.3: when `WallpaperViewModel.init` decodes a
//  persisted `CurrentWallpaper` whose `project.type == "image"` but
//  whose `resolvedURL` no longer exists on disk, fall back to the
//  bundled `empty state` invalid template **without
//  overwriting** the persisted bytes (R6.3).
//
//  The decision is a pure function of two inputs:
//    - `type`         — `WEProject.type` (any case).
//    - `resolvedPath` — `WEWallpaper.resolvedURL.path`.
//  …plus an injected `fileExists` closure so tests don't touch the
//  real filesystem.
//
//  Splitting the decision out as its own pure helper:
//    1. Lets the SPM property-test harness exercise every branch of
//       the launch-time logic without needing to instantiate
//       `WallpaperViewModel` (which transitively pulls in AppKit /
//       SwiftUI via `WEWallpaper`'s production module).
//    2. Keeps `WallpaperViewModel.init` minimal — the AppKit wrapper
//       just calls `decide(...)` with `FileManager.default.fileExists`
//       as the closure and routes on the result.
//
//  Validates: Requirements R6.3, R10.3
//

import Foundation

/// Pure decision helper for the launch-time recovery path. Determines
/// whether the persisted wallpaper can be used as-is or whether the
/// view model must fall back to the bundled placeholder.
public enum WallpaperLaunchRecovery {

    /// Result of a launch-time recovery decision.
    public enum Decision: Equatable, Sendable {
        /// Use the decoded wallpaper as-is.
        case useWallpaper

        /// Replace the decoded wallpaper with the bundled placeholder
        /// (`empty state`). The associated value is the
        /// resolved path that triggered the fallback so the AppKit
        /// wrapper can surface a localized `.fileMissing` notice.
        case fallbackToPlaceholder(missingPath: String)
    }

    /// Decide whether to use the persisted wallpaper or fall back to
    /// the placeholder.
    ///
    /// Fallback fires only for `type.lowercased() == "image"` whose
    /// `resolvedPath` does not exist. Non-image types are unchanged
    /// by this helper — video / web / unknown types preserve the
    /// pre-existing launch behaviour (which already tolerates missing
    /// files on its own paths).
    ///
    /// - Parameters:
    ///   - type: `WEProject.type`. Compared case-insensitively.
    ///   - resolvedPath: Filesystem path of `WEWallpaper.resolvedURL`.
    ///   - fileExists: Closure mapping a path to its existence flag.
    ///     In production this is `FileManager.default.fileExists(atPath:)`;
    ///     tests inject a stub.
    /// - Returns: `.useWallpaper` if the persisted entry should be used
    ///   as-is, `.fallbackToPlaceholder(missingPath:)` otherwise.
    public static func decide(
        type: String,
        resolvedPath: String,
        fileExists: (String) -> Bool
    ) -> Decision {
        if type.lowercased() == "image" && !fileExists(resolvedPath) {
            return .fallbackToPlaceholder(missingPath: resolvedPath)
        }
        return .useWallpaper
    }
}
