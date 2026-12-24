//
//  WEVectorParser.swift
//  Wallpaper Engine for macOS
//
//  Parses Wallpaper Engine's space-separated vector strings
//  (e.g. "1.00000 2.00000 3.00000") into SIMD types, and formats
//  them back for round-trip encoding.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.1
//

import Foundation
import simd

public enum WEParseError: Error, LocalizedError, Equatable {
    case invalidVec2(String)
    case invalidVec3(String)

    public var errorDescription: String? {
        switch self {
        case .invalidVec2(let s): return "Invalid vec2: \(s)"
        case .invalidVec3(let s): return "Invalid vec3: \(s)"
        }
    }
}

public enum WEVectorParser {

    public static func parseVec3(_ s: String) throws -> SIMD3<Float> {
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3,
              let x = Float(parts[0]),
              let y = Float(parts[1]),
              let z = Float(parts[2]) else {
            throw WEParseError.invalidVec3(s)
        }
        return SIMD3<Float>(x, y, z)
    }

    public static func parseVec2(_ s: String) throws -> SIMD2<Float> {
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2,
              let x = Float(parts[0]),
              let y = Float(parts[1]) else {
            throw WEParseError.invalidVec2(s)
        }
        return SIMD2<Float>(x, y)
    }

    public static func formatVec3(_ v: SIMD3<Float>) -> String {
        "\(formatFloat(v.x)) \(formatFloat(v.y)) \(formatFloat(v.z))"
    }

    public static func formatVec2(_ v: SIMD2<Float>) -> String {
        "\(formatFloat(v.x)) \(formatFloat(v.y))"
    }

    /// Formats a float with 5 decimal places (matching WE's output style).
    private static func formatFloat(_ f: Float) -> String {
        String(format: "%.5f", f)
    }
}
