//
//  WEPackageError.swift
//  Wallpaper Engine for macOS
//
//  Error types for the PKGV container reader and folder reader.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 1.1
//

import Foundation

public enum WEPackageError: Error, LocalizedError, Equatable {
    /// The file header does not start with "PKGV".
    case invalidHeader(String)

    /// The container structure is malformed (e.g. file count too large,
    /// offset out of bounds, truncated data).
    case malformed(String)

    /// The requested file name does not exist in the container.
    case notFound(String)

    /// An I/O error occurred while reading the backing file.
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHeader(let detail):
            return "Invalid PKGV header: \(detail)"
        case .malformed(let detail):
            return "Malformed package: \(detail)"
        case .notFound(let name):
            return "File not found in package: \(name)"
        case .ioError(let detail):
            return "I/O error reading package: \(detail)"
        }
    }
}
