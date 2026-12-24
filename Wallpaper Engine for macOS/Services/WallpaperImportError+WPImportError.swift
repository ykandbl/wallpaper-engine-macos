//
//  WallpaperImportError+WPImportError.swift
//  Wallpaper Engine for macOS
//
//  AppKit-flavoured bridge from `WallpaperImportError` (pure-Foundation
//  reason codes per R6.5) to the existing `WPImportError` value used by
//  `ContentView.alertImportModal`. Lives in its own file so the pure
//  enum can compile inside the SPM test harness without dragging
//  `Cocoa`/`WPImportError` along.
//
//  Validates: Requirement R6.5 (mapping branch)
//

import Foundation

extension WallpaperImportError {
    /// Maps to the existing `WPImportError` used by
    /// `alertImportModal`. The current `WPImportError` (declared in
    /// `ContentView/ImportPanels.swift`) has only three cases:
    /// `permissionDenied`, `doesNotContainWallpaper`, `unkown`.
    ///
    /// Mapping rationale:
    ///
    /// - `.permissionDenied` → existing `permissionDenied` (exact).
    /// - `.fileMissing`      → existing `doesNotContainWallpaper`
    ///   (closest semantic match — folder/file lacks a usable wallpaper).
    /// - everything else     → a fresh `WPImportError` value carrying
    ///   our `localizedDescription` so the user still sees a meaningful
    ///   message; `helpAnchor` is set to the rawValue for diagnostic
    ///   round-tripping.
    ///
    /// TODO(static-image-wallpaper): When tasks 8–9 wire the import
    /// flow, extend `WPImportError` with dedicated cases
    /// (`unsupportedFormat`, `corrupt`, `decodeFailed`) and tighten
    /// this mapping. The placeholder values keep the surface stable
    /// in the meantime.
    ///
    /// Note: declared `internal` (not `public`) because `WPImportError`
    /// itself is internal to the app target. Marking the property
    /// `public` while its return type is internal triggers a
    /// `cannot be declared public because its type uses an internal type`
    /// diagnostic; internal access is sufficient for callers in the
    /// same target.
    var asWPImportError: WPImportError {
        switch self {
        case .permissionDenied:
            return .permissionDenied
        case .fileMissing:
            return .doesNotContainWallpaper
        case .unsupportedFormat, .corrupt, .decodeFailed:
            return WPImportError(
                errorDescription: localizedDescription,
                failureReason: nil,
                helpAnchor: rawValue,
                recoverySuggestion: nil
            )
        }
    }
}
