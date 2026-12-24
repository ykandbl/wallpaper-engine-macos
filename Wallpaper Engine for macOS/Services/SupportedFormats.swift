//
//  SupportedFormats.swift
//  Wallpaper Engine for macOS
//
//  Pure foundation module for the static-image-wallpaper feature.
//  Declares the closed set of static-image extensions accepted by the
//  Image_Wallpaper subsystem and the matching `UTType` list used to
//  constrain `NSOpenPanel.allowedContentTypes`.
//
//  Per design (Components and Interfaces → SupportedFormats), this file
//  must not depend on AppKit/SwiftUI. `UniformTypeIdentifiers` is part
//  of macOS 13+ Foundation surface and is acceptable.
//
//  Validates: Requirements R1.1, R1.3, R3.1
//

import Foundation
import UniformTypeIdentifiers

/// Closed set of static-image formats accepted as wallpaper sources.
///
/// All public surface is `static`; the enum is uninhabited and serves
/// only as a namespace.
public enum SupportedFormats {
    /// Lower-cased file extensions accepted as static images.
    ///
    /// Order in the underlying set is irrelevant; callers that need a
    /// stable sequence (e.g. `NSOpenPanel.allowedContentTypes`) should
    /// use `utTypes` instead. Membership is the only operation defined
    /// on this collection.
    public static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp"
    ]

    /// `UTType`s parallel to `extensions`, in a stable, test-friendly
    /// order matching how the design enumerates formats:
    /// `png, jpeg, heic, heif, webp`.
    ///
    /// The order is deliberately stable so unit tests can assert
    /// `NSOpenPanel.allowedContentTypes == SupportedFormats.utTypes`.
    ///
    /// Note: We use `UTType(filenameExtension:)` for heif and webp
    /// because `UTType.heif` and `UTType.webP` are only available on
    /// macOS 14+. The dynamic lookup works on macOS 13+ as long as
    /// the system has the type registered (which it does for heif/webp).
    public static let utTypes: [UTType] = {
        var types: [UTType] = [.png, .jpeg, .heic]
        if let heif = UTType(filenameExtension: "heif") {
            types.append(heif)
        }
        if let webp = UTType(filenameExtension: "webp") {
            types.append(webp)
        }
        return types
    }()

    /// Case-insensitive extension match. `path` may be a bare filename,
    /// a relative path, or an absolute path; only the trailing extension
    /// is consulted.
    ///
    /// Implementation note: we deliberately do not delegate to
    /// `(path as NSString).pathExtension` to keep this module free of
    /// `Foundation.NSString` semantics that have caused subtle Linux
    /// vs. macOS divergence in past projects. We extract the substring
    /// after the last `.` ourselves and lower-case it for membership
    /// against `extensions`.
    public static func isSupported(path: String) -> Bool {
        guard let dotIndex = path.lastIndex(of: ".") else {
            return false
        }
        let extStart = path.index(after: dotIndex)
        // A trailing dot with no extension chars ("foo.") is not
        // supported. Also, a dot at the very end gives an empty range.
        guard extStart < path.endIndex else { return false }
        let ext = path[extStart..<path.endIndex].lowercased()
        return extensions.contains(ext)
    }
}
