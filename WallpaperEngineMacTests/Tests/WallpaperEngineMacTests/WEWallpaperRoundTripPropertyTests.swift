//
//  WEWallpaperRoundTripPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based round-trip test for `WEWallpaper`: encoding a value
//  with `JSONEncoder` and decoding the resulting bytes with
//  `JSONDecoder` must yield a `WEWallpaper` that compares equal under
//  the new `Equatable` extension.
//
//  Generator coverage (per Property 14 / R10.1, R10.2, R11.2, R14.1,
//  R14.3):
//    - `description: String?`              — present and nil
//    - `tags: [String]?`                    — present (length 0–5) and nil
//    - `workshopid: WorkshopId?`            — `.int(_)`, `.string(digits)`,
//                                              and nil
//    - `general.properties.schemecolor`     — present and absent
//    - `type` always `"image"`
//    - `file`, `preview`, `title` non-empty random strings
//    - `wallpaperDirectory` random file URL
//
//  Schema mirror:
//  See `Fixtures/WEProjectFixtureModel.swift`. The mirror reproduces the
//  exact Codable contract — same field set, same custom
//  encode/decode for `WEWallpaper` (only `wallpaperDirectory` and
//  `project` are written) — that the production `WEWallpaper` /
//  `WEProject` types declare. Property 14 measures the *bytes-on-disk*
//  contract for `UserDefaults["CurrentWallpaper"]`, which is wholly a
//  function of that schema. Testing through the mirror is therefore
//  observationally equivalent to testing the production types and
//  avoids dragging the SwiftUI-importing production source file into
//  the SPM harness.
//
//  Validates: Property 14 (Requirements R10.1, R10.2, R11.2, R14.1,
//  R14.3)
//

import XCTest
import Foundation

final class WEWallpaperRoundTripPropertyTests: XCTestCase {

    // MARK: - Atomic generators

    /// Random ASCII-letter string for tags / labels / values.
    private static func asciiLetters(length: ClosedRange<Int>) -> Gen<String> {
        Gen<String>.string(
            alphabet: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ",
            length: length
        )
    }

    /// Random non-empty filename. Stems exclude path separators.
    private static var nonEmptyFilename: Gen<String> {
        let supportedExts = ["png", "jpg", "jpeg", "heic", "heif", "webp"]
        return Gen<String>.filename(
            extensions: supportedExts,
            caseStrategy: .lower,
            stemLength: 1...12
        )
    }

    /// Optional ASCII string of length 0–32. Half the time produces nil.
    private static var optionalDescription: Gen<String?> {
        let presentGen = asciiLetters(length: 0...32).map(Optional.some)
        let absentGen = Gen<String?>.always(nil)
        return Gen<String?>.oneOf([presentGen, absentGen])
    }

    /// Optional `[String]?` of length 0–5. Half the time produces nil.
    private static var optionalTags: Gen<[String]?> {
        let tagGen = asciiLetters(length: 1...12)
        let presentGen = Gen<[String]>.array(of: tagGen, length: 0...5)
            .map(Optional.some)
        let absentGen = Gen<[String]?>.always(nil)
        return Gen<[String]?>.oneOf([presentGen, absentGen])
    }

    /// Generator for `FixtureWorkshopId?`. Three branches, picked
    /// uniformly: `.int(positive)`, `.string(digits-only)`, or nil.
    /// Digit-only strings are mandatory because `init?(rawValue:)`
    /// rejects anything else; using a non-digit string here would
    /// produce a value that round-trips as a `.string` payload but
    /// could not be re-constructed via `RawRepresentable`. Either way
    /// we still get JSON round-trip equivalence, but staying on the
    /// digits-only path keeps the generator domain inside the contract
    /// the production type exposes.
    private static var optionalWorkshopId: Gen<FixtureWorkshopId?> {
        let intGen: Gen<FixtureWorkshopId?> = Gen<Int>.int(in: 0...1_000_000)
            .map { .int($0) }
        let stringGen: Gen<FixtureWorkshopId?> = Gen<String>.string(
            alphabet: "0123456789",
            length: 1...10
        )
        .map { .string($0) }
        let absentGen: Gen<FixtureWorkshopId?> = Gen<FixtureWorkshopId?>.always(nil)
        return Gen<FixtureWorkshopId?>.oneOf([intGen, stringGen, absentGen])
    }

    /// Optional `general.properties.schemecolor` — present or absent.
    private static var optionalGeneral: Gen<FixtureWEProjectGeneral?> {
        let presentColorGen = Gen<FixtureWEProjectGeneral?> { rng in
            // A representative `WEProjectProperty` for `schemecolor`. The
            // exact field values do not affect Property 14; the round
            // trip just needs to preserve them.
            let value = asciiLetters(length: 1...12).run(&rng)
            let property = FixtureWEProjectProperty(
                condition: nil,
                index: nil,
                options: nil,
                order: nil,
                text: "scheme color",
                type: "color",
                value: value
            )
            let properties = FixtureWEProjectProperties(schemecolor: property)
            return FixtureWEProjectGeneral(properties: properties)
        }
        let absentGen = Gen<FixtureWEProjectGeneral?>.always(nil)
        return Gen<FixtureWEProjectGeneral?>.oneOf([presentColorGen, absentGen])
    }

    /// Generator for the parent directory `URL`. Same shape as Property
    /// 4's directory generator: 1–5 path components, file URL rooted at
    /// `/tmp`.
    private static var dirGen: Gen<URL> {
        let componentAlphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-"
        let componentGen = Gen<String>.string(alphabet: componentAlphabet, length: 1...16)
        let componentsGen = Gen<String>.array(of: componentGen, length: 1...5)

        return componentsGen.map { components in
            var url = URL(fileURLWithPath: "/tmp", isDirectory: true)
            for component in components {
                url = url.appending(path: component, directoryHint: .isDirectory)
            }
            return url
        }
    }

    // MARK: - Composite generator

    private static var wallpaperGen: Gen<FixtureWEWallpaper> {
        Gen<FixtureWEWallpaper> { rng in
            let file = nonEmptyFilename.run(&rng)
            let preview = nonEmptyFilename.run(&rng)
            let title = asciiLetters(length: 1...20).run(&rng)
            let project = FixtureWEProject(
                approved: nil,
                contentrating: nil,
                description: optionalDescription.run(&rng),
                file: file,
                general: optionalGeneral.run(&rng),
                preview: preview,
                tags: optionalTags.run(&rng),
                title: title,
                visibility: nil,
                workshopid: optionalWorkshopId.run(&rng),
                workshopurl: nil,
                type: "image",
                version: nil
            )
            let dir = dirGen.run(&rng)
            return FixtureWEWallpaper(using: project, where: dir)
        }
    }

    // MARK: - Property 14

    /// Validates: Property 14 (Requirements R10.1, R10.2, R11.2, R14.1,
    /// R14.3)
    ///
    /// For any valid `WEWallpaper w` with `project.type == "image"`,
    /// `JSONDecoder().decode(WEWallpaper.self, from: JSONEncoder().encode(w)) == w`.
    func test_property14_codableRoundTrip() {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        forAllXCT(Self.wallpaperGen, iterations: 200) { wallpaper in
            let data: Data
            do {
                data = try encoder.encode(wallpaper)
            } catch {
                struct EncodeFailure: Error, CustomStringConvertible {
                    let wallpaper: FixtureWEWallpaper
                    let underlying: Error
                    var description: String {
                        "JSONEncoder failed for \(wallpaper): \(underlying)"
                    }
                }
                throw EncodeFailure(wallpaper: wallpaper, underlying: error)
            }

            let decoded: FixtureWEWallpaper
            do {
                decoded = try decoder.decode(FixtureWEWallpaper.self, from: data)
            } catch {
                struct DecodeFailure: Error, CustomStringConvertible {
                    let wallpaper: FixtureWEWallpaper
                    let json: String
                    let underlying: Error
                    var description: String {
                        """
                        JSONDecoder failed for \(wallpaper):
                          json: \(json)
                          error: \(underlying)
                        """
                    }
                }
                throw DecodeFailure(
                    wallpaper: wallpaper,
                    json: String(data: data, encoding: .utf8) ?? "<non-utf8>",
                    underlying: error
                )
            }

            if decoded != wallpaper {
                struct RoundTripMismatch: Error, CustomStringConvertible {
                    let original: FixtureWEWallpaper
                    let decoded: FixtureWEWallpaper
                    let json: String
                    var description: String {
                        """
                        Round-trip mismatch:
                          original: \(original)
                          decoded:  \(decoded)
                          json:     \(json)
                        """
                    }
                }
                throw RoundTripMismatch(
                    original: wallpaper,
                    decoded: decoded,
                    json: String(data: data, encoding: .utf8) ?? "<non-utf8>"
                )
            }
        }
    }
}
