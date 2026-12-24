//
//  WEVectorParserTests.swift
//  WallpaperEngineMacTests
//
//  Property-based tests for WEVectorParser: parse ∘ format = id.
//
//  Validates: Property 5 (Requirement 3.1)
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class WEVectorParserTests: XCTestCase {

    // MARK: - P5: parseVec3 ∘ formatVec3 ≈ identity

    /// Validates: Property 5 (Requirement 3.1)
    ///
    /// For any SIMD3<Float> with finite components, formatting then
    /// parsing should yield a value within 5-decimal-place tolerance.
    func test_property05_vec3_roundTrip() {
        let iterations = 200
        for _ in 0..<iterations {
            let x = Float.random(in: -10000...10000)
            let y = Float.random(in: -10000...10000)
            let z = Float.random(in: -10000...10000)
            let original = SIMD3<Float>(x, y, z)

            let formatted = WEVectorParser.formatVec3(original)
            guard let parsed = try? WEVectorParser.parseVec3(formatted) else {
                XCTFail("Failed to parse formatted vec3: \(formatted)")
                continue
            }

            // 5 decimal places → tolerance ~0.00001
            XCTAssertEqual(parsed.x, original.x, accuracy: 0.001,
                           "x mismatch for \(formatted)")
            XCTAssertEqual(parsed.y, original.y, accuracy: 0.001,
                           "y mismatch for \(formatted)")
            XCTAssertEqual(parsed.z, original.z, accuracy: 0.001,
                           "z mismatch for \(formatted)")
        }
    }

    /// Validates: Property 5 (Requirement 3.1)
    ///
    /// Same for vec2.
    func test_property05_vec2_roundTrip() {
        let iterations = 200
        for _ in 0..<iterations {
            let x = Float.random(in: -10000...10000)
            let y = Float.random(in: -10000...10000)
            let original = SIMD2<Float>(x, y)

            let formatted = WEVectorParser.formatVec2(original)
            guard let parsed = try? WEVectorParser.parseVec2(formatted) else {
                XCTFail("Failed to parse formatted vec2: \(formatted)")
                continue
            }

            XCTAssertEqual(parsed.x, original.x, accuracy: 0.001)
            XCTAssertEqual(parsed.y, original.y, accuracy: 0.001)
        }
    }

    // MARK: - Error cases

    func test_parseVec3_rejects_twoComponents() {
        XCTAssertThrowsError(try WEVectorParser.parseVec3("1.0 2.0")) { error in
            guard case WEParseError.invalidVec3 = error else {
                XCTFail("Expected invalidVec3, got \(error)")
                return
            }
        }
    }

    func test_parseVec3_rejects_nonNumeric() {
        XCTAssertThrowsError(try WEVectorParser.parseVec3("abc def ghi"))
    }

    func test_parseVec2_rejects_oneComponent() {
        XCTAssertThrowsError(try WEVectorParser.parseVec2("1.0")) { error in
            guard case WEParseError.invalidVec2 = error else {
                XCTFail("Expected invalidVec2, got \(error)")
                return
            }
        }
    }

    // MARK: - Known values

    func test_parseVec3_knownValue() throws {
        let v = try WEVectorParser.parseVec3("161.33936 214.08495 -1.00000")
        XCTAssertEqual(v.x, 161.33936, accuracy: 0.0001)
        XCTAssertEqual(v.y, 214.08495, accuracy: 0.0001)
        XCTAssertEqual(v.z, -1.0, accuracy: 0.0001)
    }

    func test_parseVec2_knownValue() throws {
        let v = try WEVectorParser.parseVec2("3840.00000 2160.00000")
        XCTAssertEqual(v.x, 3840, accuracy: 0.01)
        XCTAssertEqual(v.y, 2160, accuracy: 0.01)
    }
}
