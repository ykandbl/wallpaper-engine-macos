//
//  ImageCandidateResolverPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Total-specification property test for `ImageCandidateResolver.resolve`.
//  The resolver is a pure function of `(declaredFile, entries)`; the
//  property body re-implements the specification verbatim and asserts
//  observational equivalence.
//
//  Validates: Property 5 (Requirements R2.4 resolver branch, R2.5, R2.6,
//  R12.1, R12.2, R12.3)
//

import XCTest
import WallpaperEngineMacSourcesUnderTest

final class ImageCandidateResolverPropertyTests: XCTestCase {

    // Mixed extension pool: some supported, some not. The unsupported
    // half mirrors the disjoint pool used by Property 1 so the two tests
    // explore the same space.
    private static let mixedExtensions: [String] = [
        "png", "jpg", "jpeg", "heic", "heif", "webp",
        "txt", "pdf", "mp4", "mov", "gif", "bmp", "tiff"
    ]

    // Generator for an entries list of length 0–8, drawn from
    // `Gen.filename(extensions:.random)`. Mixed case so the resolver's
    // case-insensitive matching gets exercised.
    private static var entriesGen: Gen<[String]> {
        let nameGen = Gen<String>.filename(
            extensions: mixedExtensions,
            caseStrategy: .random
        )
        return Gen<String>.array(of: nameGen, length: 0...8)
    }

    // Generator for `declaredFile` driven off a sampled `entries` list.
    // Three sub-strategies, picked uniformly per sample:
    //
    //   1. Empty string                                — exercises the
    //      single-supported / 0-or-many supported branches.
    //   2. A permuted-case copy of one of the entries — exercises the
    //      "first such e" tie-breaker and the case-insensitive match.
    //   3. A random unrelated string                   — exercises the
    //      "no match" branch.
    //
    // Returning a `(declaredFile, entries)` tuple keeps both halves of
    // the input visible to the property body for assertion and for
    // shrinker output.
    private static var inputGen: Gen<(String, [String])> {
        let fallbackName = Gen<String>.filename(
            extensions: mixedExtensions,
            caseStrategy: .random
        )

        return Gen<(String, [String])> { rng in
            let entries = entriesGen.run(&rng)
            let pick = Int.random(in: 0..<3, using: &rng)
            switch pick {
            case 0:
                return ("", entries)
            case 1:
                if let pickedIndex = entries.indices.randomElement(using: &rng) {
                    let original = entries[pickedIndex]
                    let permuted = String(original.map { ch -> Character in
                        Bool.random(using: &rng)
                            ? Character(ch.uppercased())
                            : Character(ch.lowercased())
                    })
                    return (permuted, entries)
                } else {
                    // No entries to copy from; fall through to a random
                    // unrelated name so the resolver returns nil.
                    return (fallbackName.run(&rng), entries)
                }
            default:
                return (fallbackName.run(&rng), entries)
            }
        }
    }

    /// Reference implementation of the spec. The property body asserts
    /// that this matches the SUT for every generated input. Keeping the
    /// reference here (rather than calling the SUT a second time) makes
    /// the spec text the actual oracle.
    private static func specifiedResolve(
        declaredFile: String,
        entries: [String]
    ) -> String? {
        if !declaredFile.isEmpty {
            // First entry whose lower-cased value matches.
            let target = declaredFile.lowercased()
            for entry in entries where entry.lowercased() == target {
                return entry
            }
            return nil
        }
        // declaredFile is empty: filter by SupportedFormats.isSupported.
        // Exactly one survivor → that one; otherwise nil.
        let supported = entries.filter { SupportedFormats.isSupported(path: $0) }
        return supported.count == 1 ? supported[0] : nil
    }

    // Validates: Property 5 (Requirements R2.4 resolver branch, R2.5,
    // R2.6, R12.1, R12.2, R12.3)
    func test_property05_totalSpec() {
        forAllXCT(Self.inputGen, iterations: 200) { (declaredFile, entries) in
            let actual = ImageCandidateResolver.resolve(
                declaredFile: declaredFile,
                entries: entries
            )
            let expected = Self.specifiedResolve(
                declaredFile: declaredFile,
                entries: entries
            )
            if actual != expected {
                struct Mismatch: Error, CustomStringConvertible {
                    let declaredFile: String
                    let entries: [String]
                    let expected: String?
                    let actual: String?
                    var description: String {
                        """
                        resolve(declaredFile: \(declaredFile.debugDescription), \
                        entries: \(entries)) = \(actual.debugDescription), \
                        expected \(expected.debugDescription)
                        """
                    }
                }
                throw Mismatch(
                    declaredFile: declaredFile,
                    entries: entries,
                    expected: expected,
                    actual: actual
                )
            }
        }
    }
}
