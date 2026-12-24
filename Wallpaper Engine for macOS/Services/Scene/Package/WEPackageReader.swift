//
//  WEPackageReader.swift
//  Wallpaper Engine for macOS
//
//  Reads files from a Wallpaper Engine `.pkg` container (PKGV0022 /
//  PKGV0023). The binary layout is:
//
//    4 bytes LE: header string length N
//    N bytes:    header (e.g. "PKGV0022")
//    4 bytes LE: file count
//    For each file:
//      4 bytes LE: filename length M
//      M bytes:    filename (UTF-8, may have trailing null)
//      4 bytes LE: offset (relative to baseOffset)
//      4 bytes LE: length
//    [baseOffset = current position]
//    Raw concatenated file blobs
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 1.1, 1.2, 1.3, 1.4, 1.5
//

import Foundation

public final class WEPackageReader: WEContentReader, @unchecked Sendable {

    // MARK: - Public

    public let fileNames: [String]

    public func contains(_ name: String) -> Bool {
        entries[name] != nil
    }

    public func read(_ name: String) throws -> Data {
        guard let entry = entries[name] else {
            throw WEPackageError.notFound(name)
        }
        let absoluteOffset = baseOffset + UInt64(entry.offset)
        let length = Int(entry.length)

        // For small packages (< 4 MB) we already have the full data in memory.
        if let inMemory = inMemoryData {
            let start = inMemory.startIndex + Int(absoluteOffset)
            let end = start + length
            guard end <= inMemory.endIndex else {
                throw WEPackageError.malformed("read beyond EOF for \(name)")
            }
            return Data(inMemory[start..<end])
        }

        // Large packages: seek + read via FileHandle.
        guard let fh = fileHandle else {
            throw WEPackageError.ioError("FileHandle unavailable")
        }
        do {
            try fh.seek(toOffset: absoluteOffset)
            guard let data = try fh.read(upToCount: length), data.count == length else {
                throw WEPackageError.malformed("short read for \(name)")
            }
            return data
        } catch let e as WEPackageError {
            throw e
        } catch {
            throw WEPackageError.ioError(error.localizedDescription)
        }
    }

    // MARK: - Init

    /// Initialize from a URL pointing to a `.pkg` file.
    public convenience init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    /// Initialize from raw bytes (useful for testing).
    public init(data: Data) throws {
        let totalSize = data.count
        var cursor = 0

        func readUInt32() throws -> UInt32 {
            guard cursor + 4 <= totalSize else {
                throw WEPackageError.malformed("unexpected EOF at offset \(cursor)")
            }
            let b0 = UInt32(data[data.startIndex + cursor])
            let b1 = UInt32(data[data.startIndex + cursor + 1])
            let b2 = UInt32(data[data.startIndex + cursor + 2])
            let b3 = UInt32(data[data.startIndex + cursor + 3])
            cursor += 4
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }

        func readString() throws -> String {
            let len = Int(try readUInt32())
            guard len > 0, len <= 4096 else {
                throw WEPackageError.malformed("string length \(len) out of range at \(cursor)")
            }
            guard cursor + len <= totalSize else {
                throw WEPackageError.malformed("string extends beyond EOF")
            }
            let startIdx = data.startIndex + cursor
            let raw = data[startIdx..<startIdx + len]
            cursor += len
            // Strip trailing null bytes
            let trimmed = raw.prefix(while: { $0 != 0 })
            guard let s = String(bytes: trimmed, encoding: .utf8) else {
                throw WEPackageError.malformed("non-UTF8 string at \(cursor - len)")
            }
            return s
        }

        // 1. Parse header
        let header = try readString()
        guard header.hasPrefix("PKGV") else {
            throw WEPackageError.invalidHeader(header)
        }

        // 2. File count
        let fileCount = Int(try readUInt32())
        guard fileCount <= 100_000 else {
            throw WEPackageError.malformed("file count \(fileCount) exceeds 100,000")
        }

        // 3. Parse file table
        var entryMap: [String: Entry] = [:]
        entryMap.reserveCapacity(fileCount)
        var names: [String] = []
        names.reserveCapacity(fileCount)

        for _ in 0..<fileCount {
            let name = try readString()
            let offset = try readUInt32()
            let length = try readUInt32()
            entryMap[name] = Entry(offset: offset, length: length)
            names.append(name)
        }

        let base = UInt64(cursor)

        // 4. Validate offsets don't exceed file size
        for (name, entry) in entryMap {
            let end = base + UInt64(entry.offset) + UInt64(entry.length)
            guard end <= UInt64(totalSize) else {
                throw WEPackageError.malformed(
                    "entry \(name) extends beyond EOF (end=\(end), size=\(totalSize))"
                )
            }
        }

        self.entries = entryMap
        self.fileNames = names
        self.baseOffset = base

        // For packages < 4 MB, keep in memory for fast random access.
        if totalSize < 4_000_000 {
            self.inMemoryData = data
            self.fileHandle = nil
        } else {
            self.inMemoryData = data  // M1 simplification: always keep in memory
            self.fileHandle = nil
            // Future optimization: for very large .pkg, use FileHandle + seek.
        }
    }

    // MARK: - Private

    private let entries: [String: Entry]
    private let baseOffset: UInt64
    private let inMemoryData: Data?
    private let fileHandle: FileHandle?

    private struct Entry {
        let offset: UInt32
        let length: UInt32
    }

    deinit {
        try? fileHandle?.close()
    }
}
