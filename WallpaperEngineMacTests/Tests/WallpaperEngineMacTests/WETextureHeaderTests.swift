//
//  WETextureHeaderTests.swift
//  WallpaperEngineMacTests
//
//  Tests for `WETextureDecoder` covering header parsing, error paths,
//  and decoding of real Workshop-extracted samples.
//
//    P3: TEX header round-trip — build a minimal valid TEX byte stream
//        with chosen (format, flags, w, h, container), decode it, and
//        assert the parsed fields match.
//
//  Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class WETextureHeaderTests: XCTestCase {

    // MARK: - Helpers

    /// Builds a minimal valid TEXB0002 byte stream with one mipmap,
    /// uncompressed (compression flag = 0).
    private func buildMinimalTEX(
        format: WETextureFormat,
        flags: WETextureFlags = [],
        width: Int,
        height: Int,
        payload: Data
    ) -> Data {
        var data = Data()
        func u32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func i32(_ v: Int32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func fixedStr(_ s: String, _ len: Int) {
            var bytes = Array(s.utf8)
            while bytes.count < len { bytes.append(0) }
            data.append(contentsOf: bytes.prefix(len))
        }

        // File header
        fixedStr("TEXV0005", 9)
        fixedStr("TEXI0001", 9)
        u32(format.rawValue)
        u32(flags.rawValue)
        u32(UInt32(width))
        u32(UInt32(height))
        u32(UInt32(width))
        u32(UInt32(height))
        u32(0)  // unknown

        // Container header (TEXB0002, no extras)
        fixedStr("TEXB0002", 9)
        u32(1)  // imageCount

        // Image 0 mipmap chain
        u32(1)               // mipmapCount = 1
        u32(UInt32(width))   // mip width
        u32(UInt32(height))  // mip height
        u32(0)               // compression = 0 (raw)
        i32(Int32(payload.count))  // uncompressedSize
        i32(Int32(payload.count))  // compressedSize
        data.append(payload)

        return data
    }

    // MARK: - P3: header round-trip

    /// Validates: Property 3 (Requirement 2.2)
    ///
    /// For a representative set of (format, flags, w, h, payload) tuples,
    /// build a TEX byte stream, decode, assert all fields match.
    func test_property03_headerRoundTrip() {
        struct Case {
            let format: WETextureFormat
            let flags: WETextureFlags
            let width: Int
            let height: Int
            let payloadSize: Int
        }
        let cases: [Case] = [
            Case(format: .argb8888, flags: [.clampUVs], width: 64, height: 64, payloadSize: 64*64*4),
            Case(format: .r8, flags: [.clampUVs], width: 32, height: 32, payloadSize: 32*32),
            Case(format: .rg88, flags: [], width: 16, height: 16, payloadSize: 16*16*2),
            Case(format: .dxt5, flags: [.interpolation, .clampUVs], width: 256, height: 128, payloadSize: 256*128),
            Case(format: .argb8888, flags: [.isGif], width: 1, height: 1, payloadSize: 4),
        ]

        for c in cases {
            let payload = Data((0..<c.payloadSize).map { UInt8($0 & 0xff) })
            let bytes = buildMinimalTEX(
                format: c.format,
                flags: c.flags,
                width: c.width,
                height: c.height,
                payload: payload
            )
            do {
                let img = try WETextureDecoder.decode(bytes)
                XCTAssertEqual(img.format, c.format)
                XCTAssertEqual(img.flags, c.flags)
                XCTAssertEqual(img.textureWidth, c.width)
                XCTAssertEqual(img.textureHeight, c.height)
                XCTAssertEqual(img.imageWidth, c.width)
                XCTAssertEqual(img.imageHeight, c.height)
                XCTAssertEqual(img.containerVersion, .texb0002)
                XCTAssertEqual(img.mipmaps.count, 1)
                XCTAssertEqual(img.mipmaps[0].width, c.width)
                XCTAssertEqual(img.mipmaps[0].height, c.height)
                XCTAssertEqual(img.mipmaps[0].pixels, payload)
                XCTAssertEqual(img.isVideo, c.flags.contains(.video))
            } catch {
                XCTFail("Unexpected error for \(c): \(error)")
            }
        }
    }

    func testVideoTextureFlagAndMP4SignatureAreRecognized() throws {
        var mp4Payload = Data([0, 0, 0, 20])
        mp4Payload.append(Data("ftypisom".utf8))

        let flagged = try WETextureDecoder.decode(buildMinimalTEX(
            format: .argb8888,
            flags: [.video, .clampUVs],
            width: 3840,
            height: 2160,
            payload: mp4Payload
        ))
        XCTAssertTrue(flagged.isVideo)

        let signatureOnly = try WETextureDecoder.decode(buildMinimalTEX(
            format: .argb8888,
            width: 3840,
            height: 2160,
            payload: mp4Payload
        ))
        XCTAssertTrue(signatureOnly.isVideo)
    }

    // MARK: - Error paths

    /// Validates: Requirement 2.2 — invalid file magic
    func test_rejects_bad_file_magic() {
        var data = Data()
        data.append(contentsOf: Array("BADX0005\0".utf8))   // 9 bytes
        data.append(contentsOf: Array("TEXI0001\0".utf8))   // 9 bytes
        data.append(Data(repeating: 0, count: 32))
        XCTAssertThrowsError(try WETextureDecoder.decode(data)) { error in
            guard case WETextureError.invalidHeader = error else {
                XCTFail("Expected invalidHeader, got \(error)")
                return
            }
        }
    }

    /// Validates: Requirement 2.2 — invalid sub-magic
    func test_rejects_bad_sub_magic() {
        var data = Data()
        data.append(contentsOf: Array("TEXV0005\0".utf8))
        data.append(contentsOf: Array("WRONG001\0".utf8))
        data.append(Data(repeating: 0, count: 32))
        XCTAssertThrowsError(try WETextureDecoder.decode(data)) { error in
            guard case WETextureError.invalidHeader = error else {
                XCTFail("Expected invalidHeader, got \(error)")
                return
            }
        }
    }

    /// Validates: Requirement 2.2 — unknown texture format code
    func test_rejects_unknown_format() {
        var data = Data()
        func u32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func fixedStr(_ s: String, _ len: Int) {
            var bytes = Array(s.utf8)
            while bytes.count < len { bytes.append(0) }
            data.append(contentsOf: bytes.prefix(len))
        }
        fixedStr("TEXV0005", 9)
        fixedStr("TEXI0001", 9)
        u32(999)  // bogus format
        XCTAssertThrowsError(try WETextureDecoder.decode(data)) { error in
            guard case WETextureError.unsupportedFormat = error else {
                XCTFail("Expected unsupportedFormat, got \(error)")
                return
            }
        }
    }

    /// Validates: Requirement 2.4 — unknown container magic
    func test_rejects_unknown_container() {
        var data = Data()
        func u32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func fixedStr(_ s: String, _ len: Int) {
            var bytes = Array(s.utf8)
            while bytes.count < len { bytes.append(0) }
            data.append(contentsOf: bytes.prefix(len))
        }
        fixedStr("TEXV0005", 9)
        fixedStr("TEXI0001", 9)
        u32(0)        // format = ARGB8888
        u32(0)        // flags
        u32(64); u32(64); u32(64); u32(64); u32(0)  // dims + unknown
        fixedStr("TEXB9999", 9)  // bogus container
        XCTAssertThrowsError(try WETextureDecoder.decode(data)) { error in
            guard case WETextureError.unsupportedContainer = error else {
                XCTFail("Expected unsupportedContainer, got \(error)")
                return
            }
        }
    }

    // MARK: - Integration: real Workshop samples

    /// Validates: Requirement 2.4 — TEXB0004 with ARGB8888 4K background
    func test_integration_argb8888_4k() throws {
        let pkgPath = TestEnvironment.path("OWE_SCENES", "3506891460/scene.pkg")
        guard FileManager.default.fileExists(atPath: pkgPath) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }
        let reader = try WEPackageReader(url: URL(fileURLWithPath: pkgPath))
        guard reader.contains("materials/Splash.tex") else {
            XCTFail("Sample missing Splash.tex")
            return
        }
        let texData = try reader.read("materials/Splash.tex")
        let img = try WETextureDecoder.decode(texData)

        XCTAssertEqual(img.format, .argb8888)
        XCTAssertEqual(img.containerVersion, .texb0004)
        XCTAssertEqual(img.textureWidth, 3840)
        XCTAssertEqual(img.textureHeight, 2160)
        XCTAssertGreaterThanOrEqual(img.mipmaps.count, 1)
        XCTAssertGreaterThan(img.mipmaps[0].pixels.count, 0)
        // Verify we got a reasonable amount of pixel data (at least 1MB
        // for a 4K ARGB texture after LZ4 decompression).
        XCTAssertGreaterThan(img.mipmaps[0].pixels.count, 1_000_000)
    }

    /// Validates: Requirement 2.3 — TEXB0004 with R8 mask
    func test_integration_r8_mask() throws {
        let pkgPath = TestEnvironment.path("OWE_SCENES", "3506891460/scene.pkg")
        guard FileManager.default.fileExists(atPath: pkgPath) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }
        let reader = try WEPackageReader(url: URL(fileURLWithPath: pkgPath))
        guard reader.contains("materials/masks/foliagesway_mask_9761bbba.tex") else {
            return
        }
        let texData = try reader.read("materials/masks/foliagesway_mask_9761bbba.tex")
        let img = try WETextureDecoder.decode(texData)

        XCTAssertEqual(img.format, .r8)
        XCTAssertEqual(img.containerVersion, .texb0004)
        XCTAssertEqual(img.textureWidth, 1920)
        XCTAssertEqual(img.textureHeight, 1080)
        XCTAssertGreaterThanOrEqual(img.mipmaps.count, 1)
    }

    /// Validates: Requirement 2.4 — TEXB0003 small audio bar texture
    func test_integration_texb0003_small() throws {
        let pkgPath = TestEnvironment.path("OWE_SCENES", "3660265917/scene.pkg")
        guard FileManager.default.fileExists(atPath: pkgPath) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }
        let reader = try WEPackageReader(url: URL(fileURLWithPath: pkgPath))
        guard reader.contains("materials/workshop/2727665642/bar.tex") else {
            return
        }
        let texData = try reader.read("materials/workshop/2727665642/bar.tex")
        let img = try WETextureDecoder.decode(texData)

        XCTAssertEqual(img.format, .argb8888)
        XCTAssertEqual(img.containerVersion, .texb0003)
        XCTAssertEqual(img.textureWidth, 4)
        XCTAssertEqual(img.textureHeight, 4)
    }

    /// Sanity: every sample texture in our 3 Workshop wallpapers should
    /// decode without crashing.
    func test_integration_all_samples_decode() throws {
        let sampleDir = TestEnvironment.path("OWE_SCENES", "")
        let fm = FileManager.default
        guard fm.fileExists(atPath: sampleDir) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }

        for sid in ["3506891460", "3563908623", "3660265917"] {
            let pkgPath = "\(sampleDir)/\(sid)/scene.pkg"
            guard fm.fileExists(atPath: pkgPath) else { continue }
            let reader = try WEPackageReader(url: URL(fileURLWithPath: pkgPath))
            for name in reader.fileNames where name.hasSuffix(".tex") {
                let bytes = try reader.read(name)
                _ = try WETextureDecoder.decode(bytes)
            }
        }
    }
}
