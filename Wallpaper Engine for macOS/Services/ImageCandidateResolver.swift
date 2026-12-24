//
//  ImageCandidateResolver.swift
//  Wallpaper Engine for macOS
//
//  Pure resolver for "which file inside a folder should be the image
//  candidate?" given a `WEProject.file` field and a list of file names
//  observed in that folder. No file-system access; purely a function
//  of its inputs (R12.4).
//
//  Validates: Requirements R12.1, R12.2, R12.3
//

import Foundation

/// Pure namespace for the candidate-file selection rule. The enum is
/// uninhabited.
public enum ImageCandidateResolver {

    /// Resolves which file inside a folder should be treated as the
    /// image candidate.
    ///
    /// Rules:
    ///
    /// 1. If `declaredFile` is non-empty, return the **first** entry
    ///    in `entries` whose lower-cased value equals the lower-cased
    ///    `declaredFile`. The original casing from `entries` is
    ///    preserved in the return value. (R12.1)
    ///
    /// 2. If `declaredFile` is empty, filter `entries` through
    ///    `SupportedFormats.isSupported`; return the single supported
    ///    entry if exactly one survives. (R12.2)
    ///
    /// 3. Otherwise return `nil`. (R12.3)
    ///
    /// - Parameters:
    ///   - declaredFile: value of `WEProject.file` (may be empty).
    ///   - entries: file names contained in the folder, in arbitrary
    ///     order.
    /// - Returns: the matched file name, or `nil` if no unambiguous
    ///   match.
    public static func resolve(declaredFile: String, entries: [String]) -> String? {
        if !declaredFile.isEmpty {
            let target = declaredFile.lowercased()
            for entry in entries where entry.lowercased() == target {
                return entry
            }
            return nil
        }

        let supported = entries.filter { SupportedFormats.isSupported(path: $0) }
        return supported.count == 1 ? supported[0] : nil
    }
}
