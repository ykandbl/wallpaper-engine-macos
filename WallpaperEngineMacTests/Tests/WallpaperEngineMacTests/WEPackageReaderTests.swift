//
//  WEPackageReaderTests.swift
//  WallpaperEngineMacTests
//
//  Property-based + example tests for `WEPackageReader`:
//
//    P1: PKGV round-trip — construct a valid PKGV byte stream,
//        parse it, read every file, assert bytes match.
//    P2: PKGV malformed rejection — invalid headers, oversized
//        file counts, and out-of-bounds offsets throw
//        WEPackageError without crashing.
//
//  Also includes integration tests against the real sample .pkg
//  files (if available on the dev machine).
//
//  Validates: Requirements 1.1, 1.2, 1.3
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class WEPackageReaderTests: XCTestCase {

    // MARK: - Helpers: build a valid PKGV byte stream

    /// Constructs a minimal valid PKGV container from a list of
    /// (filename, payload) pairs.
    private func buildPKGV(files: [(String, Data)]) -> Data {
        var data = Data()

        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }

        func appendSizedString(_ s: String) {
            let bytes = Array(s.utf8)
            appendUInt32(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }

        // Header
        appendSizedString("PKGV0022")

        // File count
        appendUInt32(UInt32(files.count))

        // File table: compute offsets sequentially
        var offset: UInt32 = 0
        for (name, payload) in files {
            appendSizedString(name)
            appendUInt32(offset)
            appendUInt32(UInt32(payload.count))
            offset += UInt32(payload.count)
        }

        // Blob data
        for (_, payload) in files {
            data.append(payload)
        }

        return data
    }

    // MARK: - P1: Round-trip

    /// Validates: Property 1 (Requirement 1.2)
    ///
    /// For any set of (filename, payload) pairs, constructing a PKGV
    /// byte stream and parsing it back yields the same filenames and
    /// payloads.
    func test_property01_roundTrip() {
        // Generate a few deterministic test cases
        let testCases: [[(String, Data)]] = [
            // Empty container
            [],
            // Single file
            [("scene.json", Data("hello world".utf8))],
            // Multiple files
            [
                ("scene.json", Data("{\"camera\":{}}".utf8)),
                ("materials/Splash.json", Data("{\"passes\":[]}".utf8)),
                ("materials/Splash.tex", Data(repeating: 0xAB, count: 256)),
            ],
            // File with empty payload
            [("empty.txt", Data())],
        ]

        for files in testCases {
            let pkgData = buildPKGV(files: files)
            do {
                let reader = try WEPackageReader(data: pkgData)
                XCTAssertEqual(reader.fileNames.count, files.count)
                for (name, expectedPayload) in files {
                    XCTAssertTrue(reader.contains(name), "should contain \(name)")
                    let actual = try reader.read(name)
                    XCTAssertEqual(actual, expectedPayload,
                                   "payload mismatch for \(name)")
                }
            } catch {
                XCTFail("Unexpected error for \(files.count)-file PKGV: \(error)")
            }
        }
    }

    /// Validates: Property 1 (Requirement 1.2) — PBT variant
    ///
    /// Generate random filenames and payloads, build PKGV, parse,
    /// assert round-trip.
    func test_property01_roundTrip_random() {
        forAllXCT(Gen<Int>.int(in: 1...10), iterations: 50) { fileCount in
            var files: [(String, Data)] = []
            var rng: any RandomNumberGenerator = SystemRandomNumberGenerator()
            for i in 0..<fileCount {
                let name = "file_\(i).dat"
                let size = Int.random(in: 0...512, using: &rng)
                let payload = Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &rng) })
                files.append((name, payload))
            }
            let pkgData = self.buildPKGV(files: files)
            let reader = try WEPackageReader(data: pkgData)
            if reader.fileNames.count != files.count {
                struct CountMismatch: Error, CustomStringConvertible {
                    let expected: Int, actual: Int
                    var description: String { "file count: expected \(expected), got \(actual)" }
                }
                throw CountMismatch(expected: files.count, actual: reader.fileNames.count)
            }
            for (name, expected) in files {
                let actual = try reader.read(name)
                if actual != expected {
                    struct PayloadMismatch: Error, CustomStringConvertible {
                        let name: String
                        var description: String { "payload mismatch for \(name)" }
                    }
                    throw PayloadMismatch(name: name)
                }
            }
        }
    }

    // MARK: - P2: Malformed rejection

    /// Validates: Property 2 (Requirement 1.3)
    func test_property02_invalidHeader() {
        // Not starting with PKGV
        var data = Data()
        var len: UInt32 = 8
        data.append(Data(bytes: &len, count: 4))
        data.append(Data("NOTAPKGV".utf8))
        // file count
        var zero: UInt32 = 0
        data.append(Data(bytes: &zero, count: 4))

        XCTAssertThrowsError(try WEPackageReader(data: data)) { error in
            guard case WEPackageError.invalidHeader = error else {
                XCTFail("Expected invalidHeader, got \(error)")
                return
            }
        }
    }

    /// Validates: Property 2 (Requirement 1.3)
    func test_property02_fileCountTooLarge() {
        var data = Data()
        func appendUInt32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        // Valid header
        let header = "PKGV0022"
        appendUInt32(UInt32(header.utf8.count))
        data.append(Data(header.utf8))
        // Absurd file count
        appendUInt32(200_000)

        XCTAssertThrowsError(try WEPackageReader(data: data)) { error in
            guard case WEPackageError.malformed = error else {
                XCTFail("Expected malformed, got \(error)")
                return
            }
        }
    }

    /// Validates: Property 2 (Requirement 1.3)
    func test_property02_offsetBeyondEOF() {
        // Build a PKGV with one file whose offset+length exceeds data size
        var data = Data()
        func appendUInt32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func appendSizedString(_ s: String) {
            let bytes = Array(s.utf8)
            appendUInt32(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }
        appendSizedString("PKGV0022")
        appendUInt32(1) // 1 file
        appendSizedString("test.txt")
        appendUInt32(0)     // offset 0
        appendUInt32(9999)  // length way beyond actual data
        // Only append 10 bytes of blob
        data.append(Data(repeating: 0, count: 10))

        XCTAssertThrowsError(try WEPackageReader(data: data)) { error in
            guard case WEPackageError.malformed = error else {
                XCTFail("Expected malformed, got \(error)")
                return
            }
        }
    }

    /// Validates: Requirement 1.1 — notFound for missing file
    func test_notFoundForMissingFile() throws {
        let pkgData = buildPKGV(files: [("a.txt", Data("hello".utf8))])
        let reader = try WEPackageReader(data: pkgData)
        XCTAssertFalse(reader.contains("b.txt"))
        XCTAssertThrowsError(try reader.read("b.txt")) { error in
            guard case WEPackageError.notFound = error else {
                XCTFail("Expected notFound, got \(error)")
                return
            }
        }
    }

    // MARK: - Integration: real sample .pkg files

    /// Validates: Requirement 1.2 — parse real Workshop .pkg files
    /// (only runs if the test samples are present on the dev machine)
    func test_integration_realSamples() throws {
        let sampleDir = TestEnvironment.path("OWE_SCENES", "")
        let fm = FileManager.default
        guard fm.fileExists(atPath: sampleDir) else {
            throw XCTSkip("Set OWE_SCENES to a local fixture library")
        }

        let sampleIDs = ["3506891460", "3563908623", "3660265917"]
        for sid in sampleIDs {
            let pkgPath = "\(sampleDir)/\(sid)/scene.pkg"
            guard fm.fileExists(atPath: pkgPath) else { continue }

            let reader = try WEPackageReader(url: URL(fileURLWithPath: pkgPath))
            XCTAssertTrue(reader.fileNames.count > 0, "\(sid) should have files")
            XCTAssertTrue(reader.contains("scene.json"), "\(sid) should contain scene.json")

            let sceneData = try reader.read("scene.json")
            XCTAssertTrue(sceneData.count > 0, "\(sid) scene.json should be non-empty")

            // Verify it's valid JSON
            let json = try JSONSerialization.jsonObject(with: sceneData)
            XCTAssertTrue(json is [String: Any], "\(sid) scene.json should be a dict")
        }
    }
}
