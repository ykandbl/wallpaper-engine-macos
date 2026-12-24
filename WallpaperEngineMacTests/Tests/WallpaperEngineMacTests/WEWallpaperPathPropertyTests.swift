//
//  WEWallpaperPathPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `WEWallpaper.resolvedURL`: path composition
//  must be observationally equivalent to `dir.appending(path: file)`.
//
//  Validates: Property 4 (Requirement R2.2)
//
//  Schema mirror:
//  Production `WEWallpaper` lives in a SwiftUI-importing source file
//  that the SPM harness deliberately does not link in (see
//  `Fixtures/WEProjectFixtureModel.swift`). The mirror reproduces the
//  exact field set and the `resolvedURL` definition; this test exercises
//  the same path-composition contract that the production extension
//  satisfies.
//

import XCTest
import Foundation

final class WEWallpaperPathPropertyTests: XCTestCase {

    // MARK: - Generators

    /// Generator for the `file: String` value used by `WEProject.file`.
    /// Constraints (per task description and R2.2):
    ///   - non-empty;
    ///   - no leading `/` (would otherwise be interpreted as absolute on
    ///     POSIX-style URL appending);
    ///   - printable ASCII drawn from a small safe alphabet so the
    ///     filename has a single supported extension on the end.
    private static var fileGen: Gen<String> {
        // Reuse the same supported-extension pool that the production
        // SupportedFormats enum defines so generated names look like real
        // image files.
        let supportedExts = ["png", "jpg", "jpeg", "heic", "heif", "webp"]
        return Gen<String>.filename(
            extensions: supportedExts,
            caseStrategy: .lower,
            stemLength: 1...12
        )
    }

    /// Generator for the parent directory `URL`. Builds a file URL from
    /// 1–5 path components, each drawn from a safe alphabet.
    private static var dirGen: Gen<URL> {
        let componentAlphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-"
        let componentGen = Gen<String>.string(alphabet: componentAlphabet, length: 1...16)
        let componentsGen = Gen<String>.array(of: componentGen, length: 1...5)

        return componentsGen.map { components in
            // Build a file URL rooted at /tmp to ensure the resulting URL
            // is a deterministic file URL even when components contain
            // spaces / dashes. `appending(path:)` percent-encodes as
            // needed so equality below is not affected by encoding drift.
            var url = URL(fileURLWithPath: "/tmp", isDirectory: true)
            for component in components {
                url = url.appending(path: component, directoryHint: .isDirectory)
            }
            return url
        }
    }

    private static var inputGen: Gen<(URL, String)> {
        dirGen.zip(fileGen)
    }

    // MARK: - Property 4

    /// Validates: Property 4 (Requirement R2.2)
    ///
    /// For any `dir: URL` and `file: String` (printable, no leading `/`),
    /// the wallpaper's `resolvedURL` equals `dir.appending(path: file)`
    /// after `standardizedFileURL` normalization.
    func test_property04_resolvedURL() {
        forAllXCT(Self.inputGen, iterations: 200) { (dir, file) in
            let project = FixtureWEProject(
                file: file,
                preview: file,
                title: file,
                type: "image"
            )
            let wallpaper = FixtureWEWallpaper(using: project, where: dir)

            let actual = wallpaper.resolvedURL.standardizedFileURL
            let expected = dir.appending(path: file).standardizedFileURL

            if actual != expected {
                struct Mismatch: Error, CustomStringConvertible {
                    let dir: URL
                    let file: String
                    let actual: URL
                    let expected: URL
                    var description: String {
                        """
                        resolvedURL mismatch for dir=\(dir.path) file=\(file.debugDescription):
                          actual:   \(actual.path)
                          expected: \(expected.path)
                        """
                    }
                }
                throw Mismatch(dir: dir, file: file, actual: actual, expected: expected)
            }
        }
    }
}
