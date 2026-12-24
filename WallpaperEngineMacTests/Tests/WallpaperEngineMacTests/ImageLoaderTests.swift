//
//  ImageLoaderTests.swift
//  WallpaperEngineMacTests
//
//  Example-based tests for `ImageLoader`. Two scenarios are covered
//  here; the corrupt-bytes property test lives in
//  `ImageLoaderPropertyTests.swift`.
//
//  Validates: Requirements R1.4, R6.2
//

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import WallpaperEngineMacSourcesUnderTest

final class ImageLoaderTests: XCTestCase {

    // MARK: - Helpers

    /// Creates a fresh empty directory under the system temp area for
    /// the duration of one test. Caller is responsible for cleanup; we
    /// expose `tearDown`-friendly state via a per-test `tempDir`.
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageLoaderTests-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        tempDir = dir
    }

    override func tearDownWithError() throws {
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
        try super.tearDownWithError()
    }

    /// Fills a CGContext-backed bitmap with a single colour and returns
    /// it as a CGImage. Used to stamp out solid-colour GIF frames.
    private func makeSolidColorImage(
        width: Int, height: Int,
        red: CGFloat, green: CGFloat, blue: CGFloat
    ) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "ImageLoaderTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ctx init"])
        }
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw NSError(domain: "ImageLoaderTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "makeImage"])
        }
        return image
    }

    /// Writes a 2-frame animated GIF (red frame 0, blue frame 1) to
    /// `url` using `CGImageDestination`. We build the fixture
    /// programmatically rather than checking a binary into the repo so
    /// the test stays self-contained.
    private func writeTwoFrameGIF(at url: URL,
                                  width: Int = 16,
                                  height: Int = 16) throws {
        let frame0 = try makeSolidColorImage(
            width: width, height: height,
            red: 1.0, green: 0.0, blue: 0.0  // red
        )
        let frame1 = try makeSolidColorImage(
            width: width, height: height,
            red: 0.0, green: 0.0, blue: 1.0  // blue
        )

        let utType = UTType.gif.identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, utType, 2, nil
        ) else {
            throw NSError(domain: "ImageLoaderTests", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "dest create"])
        }
        // Loop forever on the container; per-frame delay is 100ms.
        let containerProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, containerProps as CFDictionary)
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 0.1
            ]
        ]
        CGImageDestinationAddImage(dest, frame0, frameProps as CFDictionary)
        CGImageDestinationAddImage(dest, frame1, frameProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "ImageLoaderTests", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "finalize"])
        }
    }

    /// Reads the top-left pixel of a CGImage by drawing a 1×1 sub-rect
    /// of the image into an RGBA8 bitmap context and returning the
    /// (R, G, B, A) byte tuple. Used to assert "frame 0 is red".
    private func topLeftPixel(of image: CGImage) -> (UInt8, UInt8, UInt8, UInt8) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &bytes,
            width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // CGContext draws bottom-up; sample the top-left pixel by
        // translating the source so its top-left lands at (0,0) of the
        // destination context. We sample exactly 1 device pixel from
        // the top row.
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        ctx.draw(
            image,
            in: CGRect(x: 0, y: -(srcH - 1), width: srcW, height: srcH)
        )
        return (bytes[0], bytes[1], bytes[2], bytes[3])
    }

    // MARK: - R1.4 — GIF first-frame extraction

    /// Validates: Requirement R1.4 — `gif` files load only the first
    /// frame as a static image; loading is deterministic across
    /// invocations.
    func test_R1_4_gifRendersFirstFrame() async throws {
        // Note: GIF is not in `SupportedFormats.extensions`. R1.4 is a
        // policy on rendering ("only first frame as a static image,
        // and SHALL NOT animate") rather than a guarantee that the GIF
        // extension is accepted by the import path. To exercise the
        // first-frame guarantee we stage the GIF under a `.png`
        // extension — the bytes still parse via `CGImageSource` (which
        // identifies images by magic, not extension) and the loader's
        // extension gate is satisfied.
        let url = tempDir.appendingPathComponent("two_frame.png")
        try writeTwoFrameGIF(at: url)

        let decoded1 = try await ImageLoader.load(url: url, threshold: 4096)

        // Frame 0 was rendered: 16×16 dimensions match the fixture.
        XCTAssertEqual(decoded1.pixelSize, CGSize(width: 16, height: 16))

        // Top-left pixel is (approximately) red. GIF's palette + LZW
        // round-trip can wobble the byte values by a few units, so we
        // check dominance rather than exact equality.
        let (r, g, b, _) = topLeftPixel(of: decoded1.cgImage)
        XCTAssertGreaterThan(r, 200, "first frame should be predominantly red")
        XCTAssertLessThan(g, 50,  "first frame should be predominantly red")
        XCTAssertLessThan(b, 50,  "first frame should be predominantly red")

        // Determinism: a second decode must yield the same first-pixel
        // bytes. The CGImage object identity will differ (each call
        // produces a fresh decoded bitmap), but the pixel value must
        // be stable.
        let decoded2 = try await ImageLoader.load(url: url, threshold: 4096)
        XCTAssertEqual(decoded2.pixelSize, decoded1.pixelSize)
        let (r2, g2, b2, _) = topLeftPixel(of: decoded2.cgImage)
        XCTAssertEqual(r2, r)
        XCTAssertEqual(g2, g)
        XCTAssertEqual(b2, b)
    }

    // MARK: - R6.2 — Missing-file rejection

    /// Validates: Requirement R6.2 — an absent file produces
    /// `WallpaperImportError.fileMissing`.
    func test_R6_2_missingFile() async {
        let url = URL(fileURLWithPath:
            "/tmp/this-file-definitely-does-not-exist-\(UUID().uuidString).png"
        )

        do {
            _ = try await ImageLoader.load(url: url, threshold: 4096)
            XCTFail("expected WallpaperImportError.fileMissing, got success")
        } catch let error as WallpaperImportError {
            XCTAssertEqual(error, .fileMissing)
        } catch {
            XCTFail("expected WallpaperImportError.fileMissing, got \(error)")
        }
    }
}
