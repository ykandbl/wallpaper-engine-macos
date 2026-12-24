//
//  ImageLoader.swift
//  Wallpaper Engine for macOS
//
//  ImageIO-backed loader for static-image wallpapers, performing IO and
//  decoding off the calling actor. Source bytes flow through
//  `Data(contentsOf:)` so we can distinguish sandbox/permission failures
//  from generic decode errors before handing bytes to ImageIO.
//
//  Per design (Components and Interfaces → ImageLoader, Performance
//  Design → Decoding Pipeline) and the error-classification table in
//  "Error Handling".
//
//  Validates: Requirements R1.5, R6.1, R6.2, R8.1, R8.2, R8.6
//
//  ── Deviation note: `backingScaleFactor` parameter dropped ─────────
//  The design's interface listed `backingScaleFactor: CGFloat` on the
//  signature, but inspection of the design's "Multi-Display & HiDPI"
//  section shows the scale factor is consumed *only* by the threshold
//  formula at the caller (`threshold = min(MaxPixelDimension,
//  Int(max(displayW, displayH) * backingScaleFactor))`). Since the
//  caller computes `threshold` and passes it in, the loader has no
//  remaining use for the scale factor. We drop the parameter to avoid
//  an unused-parameter warning. The Task-5 call site
//  (`ImageWallpaperViewModel.setWallpaper`) computes the threshold and
//  passes it in directly. This deviation does not affect any
//  acceptance criterion (R7.2 is enforced at the NSView layer via
//  `layer?.contentsScale`, not in the decoder).
//

import Foundation
import CoreGraphics
import ImageIO

/// Decoded image result. Ref-counted reference to a `CGImage` plus the
/// natural pixel dimensions of *that decoded bitmap* (post-thumbnail,
/// not the source dimensions). The `pixelSize` is read from the
/// `CGImage` itself rather than the source's `kCGImagePropertyPixelWidth`
/// so callers can rely on `pixelSize` matching the bytes they hold.
public struct DecodedImage: @unchecked Sendable {
    /// Decoded bitmap. Already cached (`kCGImageSourceShouldCacheImmediately`).
    public let cgImage: CGImage
    /// Natural pixel dimensions of `cgImage`.
    public let pixelSize: CGSize

    public init(cgImage: CGImage, pixelSize: CGSize) {
        self.cgImage = cgImage
        self.pixelSize = pixelSize
    }
}

/// Pure namespace for the ImageIO-backed loader. The enum is uninhabited.
public enum ImageLoader {

    /// Decodes an image from disk, downsampling when the longer side
    /// exceeds `threshold` pixels. Performs IO + decoding on a detached
    /// background `Task`; the caller resumes on whichever actor it
    /// awaited from.
    ///
    /// - Parameters:
    ///   - url: File URL of the image on disk.
    ///   - threshold: Maximum permitted longer-side pixel count before
    ///     a thumbnail is generated. When the source's longer side is
    ///     ≤ threshold the full-resolution path is used (R8.2);
    ///     otherwise `CGImageSourceCreateThumbnailAtIndex` produces a
    ///     downsampled bitmap whose longer side ≈ threshold (R8.1).
    /// - Throws: `WallpaperImportError` per the table in the design's
    ///   Error Handling section.
    public static func load(url: URL, threshold: Int) async throws -> DecodedImage {
        // R8.6: decoding runs off the calling actor on a detached
        // user-initiated task. The caller awaits the result via
        // `.value`, which surfaces both the decoded image and any
        // thrown `WallpaperImportError`.
        return try await Task.detached(priority: .userInitiated) {
            try Self.loadSync(url: url, threshold: threshold)
        }.value
    }

    /// Synchronous worker, deliberately separated so the error-mapping
    /// path is testable without the actor-hop ceremony of `Task`. This
    /// is exposed as `public` purely as a test seam — production
    /// callers must go through the async `load(url:threshold:)`
    /// surface (R8.6 requires off-main decoding).
    public static func loadSync(url: URL, threshold: Int) throws -> DecodedImage {
        // 1. R6.2 — `fileExists` precedes everything. We use `path`
        //    (not `path(percentEncoded:)`) so non-file URLs trigger the
        //    same code path; `FileManager.fileExists` returns false on
        //    paths that don't resolve, which is the correct outcome.
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw WallpaperImportError.fileMissing
        }

        // 2. Extension gate. `SupportedFormats.isSupported` is
        //    case-insensitive and bare-name safe.
        guard SupportedFormats.isSupported(path: url.path) else {
            throw WallpaperImportError.unsupportedFormat
        }

        // 3. Read bytes. Using `Data(contentsOf:)` here (rather than
        //    `CGImageSourceCreateWithURL`) lets us cleanly catch the
        //    sandbox/POSIX permission errors and distinguish them from
        //    decode failures. On any non-Cocoa error or unrecognized
        //    Cocoa code we fall through to `.corrupt` rather than
        //    leaking the underlying domain.
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain {
                switch nsError.code {
                case 257:
                    // NSFileReadNoPermissionError — sandbox/POSIX denial.
                    throw WallpaperImportError.permissionDenied
                case 260:
                    // NSFileReadNoSuchFileError — race with deletion.
                    // Defensive fallback: report as missing rather than
                    // permission-denied. (The fileExists check above
                    // handles the common case; this catches a TOCTOU.)
                    throw WallpaperImportError.fileMissing
                default:
                    throw WallpaperImportError.corrupt
                }
            }
            throw WallpaperImportError.corrupt
        }

        // 4. Build a `CGImageSource` with caching disabled so the raw
        //    bytes aren't held twice in memory. R8.1 cache toggle is
        //    deferred to the actual decode call below.
        let srcOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            srcOpts as CFDictionary
        ) else {
            throw WallpaperImportError.corrupt
        }

        // R1.5: incomplete sources are corrupt by definition.
        guard CGImageSourceGetStatus(source) == .statusComplete else {
            throw WallpaperImportError.corrupt
        }

        // 5. Query source dimensions (used only to decide the threshold
        //    branch; the eventual `pixelSize` is read from the decoded
        //    `CGImage` instead).
        guard
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
            let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
            let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
        else {
            throw WallpaperImportError.corrupt
        }

        let longerSide = max(pixelWidth, pixelHeight)

        // 6. Branch on threshold.
        let decoded: CGImage
        if longerSide > threshold {
            // R8.1 — thumbnail downsample path.
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: threshold
            ]
            guard let img = CGImageSourceCreateThumbnailAtIndex(
                source, 0, opts as CFDictionary
            ) else {
                throw WallpaperImportError.decodeFailed
            }
            decoded = img
        } else {
            // R8.2 — full resolution path. Cache the decoded bitmap
            // immediately so the first draw doesn't pay decode cost.
            let opts: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let img = CGImageSourceCreateImageAtIndex(
                source, 0, opts as CFDictionary
            ) else {
                throw WallpaperImportError.decodeFailed
            }
            decoded = img
        }

        // The decoded `CGImage`'s `width`/`height` reflect the actual
        // pixel dimensions of the bytes we'll draw. After the thumbnail
        // path these can differ from the source's `PixelWidth`/`Height`,
        // so we read them off the bitmap rather than carrying the
        // source dims forward.
        let pixelSize = CGSize(
            width: CGFloat(decoded.width),
            height: CGFloat(decoded.height)
        )
        return DecodedImage(cgImage: decoded, pixelSize: pixelSize)
    }
}
