//
//  WEProject.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/6/5.
//

import SwiftUI
import ImageIO

struct WEProjectPropertyOption: Codable, Equatable, Hashable {
    var label: String
    var value: String
}

struct WEProjectProperty: Codable, Equatable, Hashable {
    // optional
    var condition: String?
    var index: Int?
    var options: [WEProjectPropertyOption]?
    var order: Int?
    
    // must have
    var text: String
    var type: String
    var value: String
}

struct WEProjectProperties: Codable, Equatable, Hashable {
    var schemecolor: WEProjectProperty?
}

struct WEProjectGeneral: Codable, Equatable, Hashable {
    var properties: WEProjectProperties
}

enum WorkshopId: Codable, Equatable, Hashable, RawRepresentable {
    case int(Int)
    case string(String)
    
    var rawValue: String {
        switch self {
        case .int(let x):
            return String(x)
        case .string(let x):
            return x
        }
    }
    
    init?(rawValue: String) {
        guard rawValue.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self = .string(rawValue)
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let x = try? container.decode(Int.self) {
            self = .int(x)
            return
        }
        if let x = try? container.decode(String.self) {
            self = .string(x)
            return
        }
        throw DecodingError.typeMismatch(Self.self, DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Wrong type for Workshop ID"))
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let x):
            try container.encode(x)
        case .string(let x):
            try container.encode(x)
        }
    }
}

struct WEProject: Codable, Equatable, Hashable {
    var approved: Bool?
    var contentrating: String?
    var description: String?
    var file: String
    var general: WEProjectGeneral?
    var preview: String
    var tags: [String]?
    var title: String
    var visibility: String?
    var workshopid: WorkshopId?
    var workshopurl: String?
    var type: String
    var version: Int?
    
    static let invalid = Self(file: "",
                              preview: "",
                              title: "",
                              type: "empty")

    /// Workshop exports do not include a dedicated author field. Prefer the
    /// explicit production credit commonly embedded in the description, then
    /// fall back to the author suffix used by workshop titles.
    var displayAuthor: String? {
        let creditLabels = [
            "动态壁纸作者",
            "动态制作",
            "Dynamic production",
            "制作"
        ]

        if let description {
            for line in description.components(separatedBy: .newlines) {
                let trimmedLine = line.trimmingCharacters(in: .whitespaces)
                for label in creditLabels {
                    guard trimmedLine.range(
                        of: label,
                        options: [.anchored, .caseInsensitive]
                    ) != nil else { continue }

                    let suffix = trimmedLine.dropFirst(label.count)
                    if let author = Self.normalizedAuthor(String(suffix)) {
                        return author
                    }
                }
            }
        }

        guard let separator = title.range(of: "——", options: .backwards)
        else { return nil }
        return Self.normalizedAuthor(String(title[separator.upperBound...]))
    }

    private static func normalizedAuthor(_ rawValue: String) -> String? {
        let leadingSeparators = CharacterSet.whitespaces
            .union(CharacterSet(charactersIn: ":：-–—"))
        var author = rawValue.trimmingCharacters(in: leadingSeparators)

        if let annotation = author.firstIndex(where: { "（(【[".contains($0) }) {
            author = String(author[..<annotation])
        }
        author = author.trimmingCharacters(in: .whitespacesAndNewlines)

        if author.hasPrefix("b站") {
            author.removeFirst(2)
            author = author.trimmingCharacters(in: .whitespaces)
        }
        return author.isEmpty ? nil : author
    }
}

struct WEWallpaper: Codable, RawRepresentable, Identifiable {
    
    var id: Int { self.project.hashValue }
    var rawValue: String {
        do {
            let rawValueData = try JSONEncoder().encode(self)
            return String(data: rawValueData, encoding: .utf8)!
        } catch {
            print(error)
            return ""
        }
    }
    
    var wallpaperDirectory: URL
    var project: WEProject
    private var cachedWallpaperSize: Int?

    /// Preview metadata is already decoded when the library entry is built.
    /// Reusing it avoids reopening and decoding project.json every time SwiftUI
    /// recomputes a wallpaper tile or the selected-wallpaper panel.
    var previewURL: URL? {
        guard !project.preview.isEmpty else { return nil }
        return wallpaperDirectory.appending(path: project.preview)
    }

    /// Never open a media player or enumerate the wallpaper library for this value.
    static var empty: WEWallpaper {
        WEWallpaper(using: .invalid,
                    where: WallpaperLibrary.directoryURL.appendingPathComponent(".empty"),
                    cachedWallpaperSize: 0)
    }

    var wallpaperSize: Int {
        if let cachedWallpaperSize {
            return cachedWallpaperSize
        }
        guard let sizeBytes = try? self.wallpaperDirectory.directoryTotalAllocatedSize(includingSubfolders: true)
        else { return 0 }
        return sizeBytes
    }

    /// Import creates the library directory, so its creation date is the
    /// closest stable local equivalent of Wallpaper Engine's subscription
    /// date. Modification date covers filesystems that omit creation dates.
    var importDate: Date {
        let keys: Set<URLResourceKey> = [
            .creationDateKey,
            .contentModificationDateKey
        ]
        guard let values = try? wallpaperDirectory.resourceValues(
            forKeys: keys
        ) else {
            return .distantPast
        }
        return values.creationDate ?? values.contentModificationDate
            ?? .distantPast
    }
    
    init(
        using project: WEProject,
        where url: URL,
        cachedWallpaperSize: Int? = nil
    ) {
        self.wallpaperDirectory = url
        self.project = project
        self.cachedWallpaperSize = cachedWallpaperSize
    }
    
    enum CodingKeys: CodingKey {
        case wallpaperDirectory
        case project
        // <all the other elements too>
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.wallpaperDirectory = try container.decode(URL.self, forKey: .wallpaperDirectory)
        self.project = try container.decode(WEProject.self, forKey: .project)
        self.cachedWallpaperSize = nil
        // <and so on>
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(wallpaperDirectory, forKey: .wallpaperDirectory)
        try container.encode(project, forKey: .project)
        // <and so on>
    }
    
    init?(rawValue: String) {
        if let rawValueData = rawValue.data(using: .utf8),
           let wallpaper = try? JSONDecoder().decode(WEWallpaper.self, from: rawValueData) {
            self = wallpaper
        } else {
            return nil
        }
    }
}

enum WEWallpaperSortingMethod: String, CaseIterable, Identifiable {
    
    var id: Self { self }
    
    case name = "Name"
    case rating = "Rating"
//    case favorite = "Favorite"
    case fileSize = "File Size"
    case importDate = "Import Date"
//    case lastUpdated = "Last Updated"
}

enum WEWallpaperSortingSequence: Int {
    case decrease = 0, increase = 1
}

enum WEInitError: Error {
    enum WEJSONProjectInitError: Error {
        case notFound, corrupted, mismatched, unkownError
    }
    
    enum WEResourcesInitError: Error {
        case notFound, mismatchedFormat, corrupted, unkownError
    }
    
    enum WEPreviewInitError: Error {
        case notFound, notImage, unkownError
    }
    
    case badDirectoryPath
    case JSONProject(was: WEJSONProjectInitError)
    case resources(was: WEResourcesInitError)
    case preview(was: WEPreviewInitError)
}

// MARK: - WEWallpaper: Equatable + resolvedURL (static-image-wallpaper / Task 3.1)
//
// `WEWallpaper` defines a custom `init(from:)` and `encode(to:)` that only
// touch `wallpaperDirectory` and `project`. The custom Codable
// implementation suppresses `Equatable` synthesis, so we add an explicit
// `==` covering exactly the two fields persisted to UserDefaults. This
// makes Property 14 (round-trip equality, R14.1) expressible.
//
// `WEProject` retains its synthesized `Equatable` conformance (declared on
// the struct above) — auto-synthesis is still available there because
// `WEProject` does not provide a custom Codable implementation.
extension WEWallpaper: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wallpaperDirectory == rhs.wallpaperDirectory && lhs.project == rhs.project
    }
}

extension WEWallpaper {
    /// Absolute URL of the wallpaper's primary file, resolved by appending
    /// `project.file` to `wallpaperDirectory`. Pure path composition; does
    /// not touch the file system. Used by Property 4 (R2.2) and by the
    /// import / load pipeline for `type == "image"`.
    var resolvedURL: URL { wallpaperDirectory.appending(path: project.file) }
}
