//
//  AssetResolverError.swift
//  Wallpaper Engine for macOS
//
//  Errors thrown by AssetResolver when a requested asset cannot
//  be found in either the wallpaper package or the engine assets.
//
//  Validates: Requirement 4.1
//

import Foundation

public enum AssetResolverError: Error, LocalizedError, Equatable {
    /// The requested asset path was not found in any source.
    case notFound(String)
    /// An I/O error occurred reading from the engine assets folder.
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "Asset not found: \(path)"
        case .ioError(let detail):
            return "Asset I/O error: \(detail)"
        }
    }
}
