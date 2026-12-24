//
//  WallpaperImportError.swift
//  Wallpaper Engine for macOS
//
//  Reason codes for static-image-wallpaper import failures, mirroring
//  R6.5 verbatim. The enum is `Codable` so it can be embedded in
//  non-fatal log records and `Equatable`/`CaseIterable` to support
//  exhaustive table-driven tests.
//
//  Validates: Requirement R6.5
//
//  ── Note on the `asWPImportError` mapping ─────────────────────────
//  The mapping into the existing `WPImportError` (declared in
//  `ContentView/ImportPanels.swift`, which imports `Cocoa`) lives in
//  `WallpaperImportError+WPImportError.swift`. Splitting the extension
//  out keeps this file pure-Foundation so it can be compiled into the
//  SPM-based property-test harness alongside `Geometry`,
//  `ImageCandidateResolver`, `SupportedFormats`, and `ScalingMode`
//  without dragging AppKit into the test build. See that file for the
//  intent of the mapping.
//

import Foundation

/// Classifies why a static-image wallpaper import was rejected.
public enum WallpaperImportError: String, Error, Codable, Equatable, CaseIterable {
    /// File extension is outside `SupportedFormats.extensions`.
    case unsupportedFormat

    /// Image bytes exist but `CGImageSource` reports an incomplete /
    /// invalid status.
    case corrupt

    /// Resolved image path does not exist on disk.
    case fileMissing

    /// Sandbox or POSIX permission prevented reading the bytes.
    case permissionDenied

    /// Bytes parsed but `CGImageSource` returned `nil` when asked for
    /// a `CGImage` or thumbnail.
    case decodeFailed

    /// Concise English message for surfacing through `alertImportModal`.
    /// Strings are intentionally stable (English-first); localization
    /// extraction is left for a later task once the import wiring lands.
    public var localizedDescription: String {
        switch self {
        case .unsupportedFormat:
            return "Unsupported image format."
        case .corrupt:
            return "Image data is corrupt."
        case .fileMissing:
            return "Image file is missing."
        case .permissionDenied:
            return "Permission denied while reading the image."
        case .decodeFailed:
            return "Image could not be decoded."
        }
    }
}
