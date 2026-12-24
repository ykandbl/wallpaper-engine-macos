//
//  WEProjectFixtureModel.swift
//  WallpaperEngineMacTests
//
//  Mirrors the production WEProject schema for round-trip testing
//  (static-image-wallpaper Tasks 3.2 / 3.3, Properties 4 and 14).
//
//  Why a mirror?
//  -------------
//  The production `WEProject` / `WEWallpaper` value types live in
//  `Wallpaper Engine for macOS/Services/WEProject.swift`, which imports
//  `SwiftUI`. The SPM harness in this package compiles only on
//  Foundation/CoreGraphics so that `swift test` runs on macOS 13+
//  without dragging in app frameworks. Pulling `WEProject.swift` in via
//  the existing `WallpaperEngineMacSourcesUnderTest` symlink set would
//  break that compile target boundary (see `../../../../README.md`,
//  "Production source wiring").
//
//  Instead, this file mirrors the public Codable shape and the custom
//  encode/decode behaviour of the production types. Property 14
//  measures the *schema contract* — i.e. what bytes get written to and
//  read back from `UserDefaults["CurrentWallpaper"]` — and that contract
//  is wholly determined by the field set, the field names, and the
//  custom `WEWallpaper.encode(to:)` / `init(from:)` that touch only
//  `wallpaperDirectory` and `project`. None of that depends on Swift
//  type identity, so testing the contract through these mirrored types
//  is observationally equivalent to testing the production types.
//
//  Maintenance: if the production schema gains, drops, or renames a
//  field, this file must be updated to match. The mirror is
//  intentionally narrow (no helper methods, no SwiftUI imports) so the
//  diff is mechanical.
//

import Foundation

// MARK: - WEProject mirror

struct FixtureWEProjectPropertyOption: Codable, Equatable, Hashable {
    var label: String
    var value: String
}

struct FixtureWEProjectProperty: Codable, Equatable, Hashable {
    // optional
    var condition: String?
    var index: Int?
    var options: [FixtureWEProjectPropertyOption]?
    var order: Int?

    // must have
    var text: String
    var type: String
    var value: String
}

struct FixtureWEProjectProperties: Codable, Equatable, Hashable {
    var schemecolor: FixtureWEProjectProperty?
}

struct FixtureWEProjectGeneral: Codable, Equatable, Hashable {
    var properties: FixtureWEProjectProperties
}

/// Mirrors production `WorkshopId`. Decodes from either Int or String
/// scalar form; `init?(rawValue:)` accepts only ASCII-digits-only strings.
enum FixtureWorkshopId: Codable, Equatable, Hashable, RawRepresentable {
    case int(Int)
    case string(String)

    var rawValue: String {
        switch self {
        case .int(let x): return String(x)
        case .string(let x): return x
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
        throw DecodingError.typeMismatch(
            Self.self,
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Wrong type for Workshop ID"
            )
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let x): try container.encode(x)
        case .string(let x): try container.encode(x)
        }
    }
}

struct FixtureWEProject: Codable, Equatable, Hashable {
    var approved: Bool?
    var contentrating: String?
    var description: String?
    var file: String
    var general: FixtureWEProjectGeneral?
    var preview: String
    var tags: [String]?
    var title: String
    var visibility: String?
    var workshopid: FixtureWorkshopId?
    var workshopurl: String?
    var type: String
    var version: Int?
}

// MARK: - WEWallpaper mirror

/// Mirrors `WEWallpaper`'s custom Codable behaviour: only the two fields
/// `wallpaperDirectory` and `project` are encoded/decoded, regardless of
/// what other fields exist on the struct. The Equatable conformance
/// follows the production extension and compares only those two fields.
struct FixtureWEWallpaper: Codable, Equatable {
    var wallpaperDirectory: URL
    var project: FixtureWEProject

    init(using project: FixtureWEProject, where url: URL) {
        self.wallpaperDirectory = url
        self.project = project
    }

    enum CodingKeys: CodingKey {
        case wallpaperDirectory
        case project
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.wallpaperDirectory = try container.decode(URL.self, forKey: .wallpaperDirectory)
        self.project = try container.decode(FixtureWEProject.self, forKey: .project)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(wallpaperDirectory, forKey: .wallpaperDirectory)
        try container.encode(project, forKey: .project)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wallpaperDirectory == rhs.wallpaperDirectory && lhs.project == rhs.project
    }

    /// Mirrors the production `resolvedURL` extension (R2.2).
    var resolvedURL: URL { wallpaperDirectory.appending(path: project.file) }
}
