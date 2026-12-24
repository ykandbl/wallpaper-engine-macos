//
//  WEFolderReader.swift
//  Wallpaper Engine for macOS
//
//  Reads files from an unpacked Wallpaper Engine wallpaper folder.
//  Scans the directory tree once at init; subsequent reads are direct
//  file I/O.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 1.6
//

import Foundation

public final class WEFolderReader: WEContentReader, @unchecked Sendable {

    public let fileNames: [String]

    private let rootURL: URL

    /// Initialize by recursively scanning `root` for all files.
    /// Paths are stored relative to `root` using POSIX separators.
    public init(root: URL) throws {
        self.rootURL = root
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else {
            throw WEPackageError.ioError("Directory does not exist: \(root.path)")
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw WEPackageError.ioError("Cannot enumerate: \(root.path)")
        }

        var names: [String] = []
        let rootPath = root.path + "/"
        for case let fileURL as URL in enumerator {
            let resourceValues = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard resourceValues?.isRegularFile == true else { continue }
            let fullPath = fileURL.path
            if fullPath.hasPrefix(rootPath) {
                names.append(String(fullPath.dropFirst(rootPath.count)))
            }
        }
        self.fileNames = names.sorted()
    }

    /// Both a project and a shared library have a directory boundary.
    /// Compare path components, not string prefixes (e.g. art vs. art-old).
    static func file(named name: String, under root: URL) -> URL? {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.utf8.contains(0),
              !name.split(separator: "/").contains("..") else { return nil }
        let candidate = root.appendingPathComponent(name)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &directory),
              !directory.boolValue else { return nil }
        let base = root.resolvingSymlinksInPath().pathComponents
        let file = candidate.resolvingSymlinksInPath()
        guard file.pathComponents.starts(with: base) else { return nil }
        return file
    }

    public func contains(_ name: String) -> Bool {
        Self.file(named: name, under: rootURL) != nil
    }

    public func read(_ name: String) throws -> Data {
        guard let url = Self.file(named: name, under: rootURL) else {
            throw WEPackageError.notFound(name)
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw WEPackageError.ioError(error.localizedDescription)
        }
    }
}
