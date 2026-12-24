//
//  WETextureError.swift
//  Wallpaper Engine for macOS
//
//  Errors thrown by the TEX texture decoder.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 2.2
//

import Foundation

public enum WETextureError: Error, LocalizedError, Equatable {
    /// File magic / sub-magic does not match TEXV0005 / TEXI0001.
    case invalidHeader(String)

    /// Format code is outside the known WETextureFormat enum.
    case unsupportedFormat(rawValue: UInt32)

    /// Container magic is not TEXB0001..0004.
    case unsupportedContainer(String)

    /// LZ4 decompression returned the wrong byte count or failed.
    case decompressionFailed(String)

    /// Truncation, sizes out of range, or otherwise structurally wrong bytes.
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHeader(let s):
            return "Invalid TEX header: \(s)"
        case .unsupportedFormat(let v):
            return "Unsupported TEX format code: \(v)"
        case .unsupportedContainer(let v):
            return "Unsupported TEX container: \(v)"
        case .decompressionFailed(let s):
            return "TEX decompression failed: \(s)"
        case .malformed(let s):
            return "Malformed TEX: \(s)"
        }
    }
}
