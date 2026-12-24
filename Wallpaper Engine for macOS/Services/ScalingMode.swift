//
//  ScalingMode.swift
//  Wallpaper Engine for macOS
//
//  Per-wallpaper layout mode for static images. Persisted under
//  "ImageScalingMode.<wallpaperDirectory.path>" in `UserDefaults`
//  (the design intentionally keeps this off `WEProject` so the
//  WEWallpaper round-trip remains unchanged).
//
//  Validates: Requirements R5.1, R5.2
//

import Foundation

/// Enumerates the five layout modes a static-image wallpaper supports.
///
/// `Codable` rawValues are the same as the case names so the persisted
/// `UserDefaults` strings are stable and human-readable.
public enum ScalingMode: String, Codable, CaseIterable, Equatable {
    /// Aspect-preserving cover; clip overflow. (R5.3)
    case fill

    /// Aspect-preserving contain; black letterbox. (R5.4)
    case fit

    /// Non-uniform stretch to window. (R5.5)
    case stretch

    /// Natural pixel size, centered, black background. (R5.6)
    case center

    /// Repeat at natural size from top-left. (R5.7)
    case tile

    /// Default mode applied when no `UserDefaults` value is set for a
    /// wallpaper. (R5.2)
    public static let `default`: ScalingMode = .fill
}
