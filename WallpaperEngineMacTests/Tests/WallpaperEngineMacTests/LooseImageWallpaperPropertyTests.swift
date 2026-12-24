//
//  LooseImageWallpaperPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for the loose-image-file synthesis helper used
//  by `AppDelegate.makeLooseImageWallpaper(from:)` in
//  `ContentView/ImportPanels.swift`.
//
//  The production AppKit method is a thin wrapper that calls
//  `LooseImageWallpaperSynthesis.fields(from:)` and feeds the result
//  into `WEProject(file:preview:title:type:)` plus
//  `WEWallpaper(using:where:)`. Property 2 fixes the field-mapping
//  contract:
//
//    - `project.file`     == `fileURL.lastPathComponent`
//    - `project.preview`  == `fileURL.lastPathComponent`
//    - `project.title`    == `fileURL.deletingPathExtension().lastPathComponent`
//    - `project.type`     == "image"
//    - `wallpaperDirectory` == `fileURL.deletingLastPathComponent()`
//
//  The first four assertions live in this file (they exercise pure
//  field synthesis, no AppKit). The fifth is delegated to
//  `LooseImageWallpaperSynthesis.Fields.directory`, also asserted
//  here.
//
//  Validates: Property 2 (Requirements R1.2, R3.2)
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class LooseImageWallpaperPropertyTests: XCTestCase {

    // MARK: - Generators

    /// Generator for the parent directory `URL`. Mirrors the
    /// task-description recipe: 1–5 path components drawn from a small
    /// safe alphabet (Latin letters, digits, space, underscore, hyphen)
    /// of length 1–16. Rooted at `/tmp` so the resulting URL is a
    /// deterministic file URL.
    private static var parentDirGen: Gen<URL> {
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

    /// Generator for the file stem. The stem is the leading portion of
    /// the file name before the extension; the production
    /// `deletingPathExtension().lastPathComponent` recovers it.
    /// Length 1–12, drawn from the same safe alphabet as parent
    /// components but excluding `.` (so the synthesized name has a
    /// single trailing extension).
    private static var stemGen: Gen<String> {
        let stemAlphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        return Gen<String>.string(alphabet: stemAlphabet, length: 1...12)
    }

    /// Generator for the file extension. Drawn from the supported
    /// format pool with random per-character case (so the property
    /// also exercises the case-insensitivity of supported-format
    /// matching at the import-panel layer; see Property 1 for the
    /// dedicated `isSupported` test).
    private static var extensionGen: Gen<String> {
        let supportedExts = Array(SupportedFormats.extensions)
        return Gen<String> { rng in
            let raw = supportedExts[Int.random(in: 0..<supportedExts.count, using: &rng)]
            return String(raw.map { ch -> Character in
                Bool.random(using: &rng)
                    ? Character(ch.uppercased())
                    : Character(ch.lowercased())
            })
        }
    }

    /// Composite generator producing a `(parentDir, stem, ext)` triple
    /// from which both the file URL and the expected synthesized
    /// fields are derived in the property body.
    private static var inputGen: Gen<(URL, String, String)> {
        Gen<(URL, String, String)> { rng in
            let dir = parentDirGen.run(&rng)
            let stem = stemGen.run(&rng)
            let ext = extensionGen.run(&rng)
            return (dir, stem, ext)
        }
    }

    // MARK: - Property 2

    /// Validates: Property 2 (Requirements R1.2, R3.2)
    ///
    /// For any (parent directory, stem, supported-extension) triple,
    /// the field bundle synthesized from the corresponding file URL
    /// preserves identity:
    ///
    ///   - `fields.file`      == fileURL.lastPathComponent
    ///   - `fields.preview`   == fileURL.lastPathComponent
    ///   - `fields.title`     == fileURL.deletingPathExtension().lastPathComponent
    ///   - `fields.directory` == fileURL.deletingLastPathComponent()
    ///
    /// The `type == "image"` invariant is asserted at the AppKit
    /// wrapper layer; this property only checks the pure field
    /// synthesis, which is the part the SPM harness can compile.
    func test_property02_synthesisPreservesIdentity() {
        forAllXCT(Self.inputGen, iterations: 200) { (dir, stem, ext) in
            let fileName = "\(stem).\(ext)"
            let fileURL = dir.appending(path: fileName)

            let fields = LooseImageWallpaperSynthesis.fields(from: fileURL)

            // R3.2 — file == lastPathComponent
            let expectedFile = fileURL.lastPathComponent
            if fields.file != expectedFile {
                throw FieldMismatch(
                    field: "file",
                    expected: expectedFile,
                    actual: fields.file,
                    fileURL: fileURL
                )
            }

            // R3.2 — preview mirrors file (no separate preview asset
            // for loose files).
            if fields.preview != expectedFile {
                throw FieldMismatch(
                    field: "preview",
                    expected: expectedFile,
                    actual: fields.preview,
                    fileURL: fileURL
                )
            }

            // R3.2 — title is the file stem (extension stripped).
            let expectedTitle = fileURL.deletingPathExtension().lastPathComponent
            if fields.title != expectedTitle {
                throw FieldMismatch(
                    field: "title",
                    expected: expectedTitle,
                    actual: fields.title,
                    fileURL: fileURL
                )
            }

            // R3.2 — directory is the file's parent. Compare via
            // `standardizedFileURL` to neutralise any encoding drift
            // introduced by `appending(path:)`.
            let expectedDir = fileURL.deletingLastPathComponent().standardizedFileURL
            let actualDir = fields.directory.standardizedFileURL
            if actualDir != expectedDir {
                throw URLMismatch(
                    field: "directory",
                    expected: expectedDir,
                    actual: actualDir,
                    fileURL: fileURL
                )
            }
        }
    }

    // MARK: - Diagnostic types

    private struct FieldMismatch: Error, CustomStringConvertible {
        let field: String
        let expected: String
        let actual: String
        let fileURL: URL
        var description: String {
            """
            Field '\(field)' mismatch for fileURL=\(fileURL.path):
              expected: \(expected.debugDescription)
              actual:   \(actual.debugDescription)
            """
        }
    }

    private struct URLMismatch: Error, CustomStringConvertible {
        let field: String
        let expected: URL
        let actual: URL
        let fileURL: URL
        var description: String {
            """
            URL field '\(field)' mismatch for fileURL=\(fileURL.path):
              expected: \(expected.path)
              actual:   \(actual.path)
            """
        }
    }
}
