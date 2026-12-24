//
//  SupportedFormatsPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `SupportedFormats.isSupported`. The predicate
//  must be closed under per-character case mutation of the extension and
//  must reject extensions outside the closed `extensions` set.
//
//  Validates: Property 1 (Requirements R1.1, R1.3)
//

import XCTest
import WallpaperEngineMacSourcesUnderTest

final class SupportedFormatsPropertyTests: XCTestCase {

    // Disjoint extension pool — explicitly NOT members of
    // `SupportedFormats.extensions`. We intentionally include `gif` (R1.4
    // says GIFs are not supported as animated; here we only care that
    // `isSupported` returns `false` for the bare extension predicate).
    private static let unsupportedExtensions: [String] = [
        "txt", "pdf", "mp4", "mov", "gif", "bmp", "tiff"
    ]

    // Validates: Property 1 (Requirements R1.1, R1.3)
    //
    // For any path whose extension (case-insensitive) is in
    // `SupportedFormats.extensions`, `isSupported` returns `true`. For any
    // path whose extension is in a disjoint set, it returns `false`.
    func test_property01_isSupportedClosedUnderCase() {
        let supported = Array(SupportedFormats.extensions)
        let unsupported = Self.unsupportedExtensions

        // Sanity: the two pools must not overlap; otherwise the property
        // is vacuously satisfiable. (Defensive — guards the test, not the
        // SUT.)
        for ext in unsupported {
            XCTAssertFalse(
                SupportedFormats.extensions.contains(ext.lowercased()),
                "Test pool overlap: '\(ext)' is in both supported and unsupported sets"
            )
        }

        // Build a generator that emits a (filename, expectedSupported)
        // pair. Half the time we sample from the supported pool with
        // random per-character case; half the time from the disjoint pool
        // with the same case strategy. The expected-supported flag rides
        // alongside the filename so the property body has a ground truth
        // independent of the SUT.
        let supportedFilename = Gen<String>.filename(
            extensions: supported,
            caseStrategy: .random
        ).map { ($0, true) }

        let unsupportedFilename = Gen<String>.filename(
            extensions: unsupported,
            caseStrategy: .random
        ).map { ($0, false) }

        let pairGen = Gen<(String, Bool)>.oneOf([supportedFilename, unsupportedFilename])

        forAllXCT(pairGen, iterations: 200) { (path, expected) in
            let actual = SupportedFormats.isSupported(path: path)
            if actual != expected {
                struct Mismatch: Error, CustomStringConvertible {
                    let path: String
                    let expected: Bool
                    let actual: Bool
                    var description: String {
                        "isSupported(\"\(path)\") = \(actual), expected \(expected)"
                    }
                }
                throw Mismatch(path: path, expected: expected, actual: actual)
            }
        }
    }
}
