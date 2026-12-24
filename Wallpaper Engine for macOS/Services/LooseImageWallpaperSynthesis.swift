//
//  LooseImageWallpaperSynthesis.swift
//  Wallpaper Engine for macOS
//
//  Foundation-only synthesis of the (file, preview, title, directory)
//  tuple used to construct a `WEWallpaper` from a loose image file URL.
//  The AppKit-flavoured `AppDelegate.makeLooseImageWallpaper(from:)` in
//  `ContentView/ImportPanels.swift` calls into this helper and wraps
//  the resulting fields in a `WEProject` / `WEWallpaper` value (those
//  schema types live in the SwiftUI-importing `Services/WEProject.swift`
//  and therefore can't be linked into the SPM property-test harness).
//
//  Splitting the field synthesis out keeps Property 2 testable in the
//  SPM harness without dragging AppKit into the test target.
//
//  Validates: Requirements R1.2, R3.2 (Property 2 — synthesis preserves
//  identity).
//

import Foundation

/// Pure synthesis of `WEProject`-shaped fields from a loose image file
/// URL. The AppKit-flavoured caller wraps these into a `WEProject` /
/// `WEWallpaper` pair; this enum only deals in `String` / `URL` values
/// so the same code compiles into the SPM-based property-test harness.
public enum LooseImageWallpaperSynthesis {

    /// Field bundle synthesized from a file URL. The values map 1:1
    /// onto a `WEProject(file:preview:title:type:)` invocation
    /// (`type = "image"`) and the `WEWallpaper(using:where:)` directory.
    public struct Fields: Equatable, Sendable {
        /// `project.file` — the bare last path component, e.g.
        /// `"sunset.heic"`.
        public var file: String

        /// `project.preview` — same as `file`. The loose-file flow has
        /// no separate preview, so the wallpaper's own image doubles
        /// as its preview.
        public var preview: String

        /// `project.title` — the file stem (extension removed), e.g.
        /// `"sunset"`.
        public var title: String

        /// `wallpaperDirectory` — the parent directory containing the
        /// file. Stored as a `URL` so callers can pass it straight
        /// into `WEWallpaper(using:where:)`.
        public var directory: URL

        public init(file: String, preview: String, title: String, directory: URL) {
            self.file = file
            self.preview = preview
            self.title = title
            self.directory = directory
        }
    }

    /// Synthesizes the field bundle described by R3.2:
    ///   - `file`      = `fileURL.lastPathComponent`
    ///   - `preview`   = `fileURL.lastPathComponent`
    ///   - `title`     = `fileURL.deletingPathExtension().lastPathComponent`
    ///   - `directory` = `fileURL.deletingLastPathComponent()`
    ///
    /// Pure: no filesystem access, no validation. The AppKit caller is
    /// responsible for filtering by `SupportedFormats.isSupported`
    /// before invoking this helper (R1.3).
    public static func fields(from fileURL: URL) -> Fields {
        let fileName = fileURL.lastPathComponent
        let title = fileURL.deletingPathExtension().lastPathComponent
        let directory = fileURL.deletingLastPathComponent()
        return Fields(
            file: fileName,
            preview: fileName,
            title: title,
            directory: directory
        )
    }
}
