//
//  WallpaperRoutePropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `WallpaperRouting.routeKind(forType:)`.
//  The router must depend only on `type.lowercased()` and map the
//  three known types to their dedicated cases, with everything else
//  falling through to `.empty`.
//
//  The full SwiftUI seam is `WallpaperView.routeKind(for: WEWallpaper)`,
//  which is a thin wrapper around `WallpaperRouting.routeKind` — see
//  `Wallpaper Engine for macOS/WallpaperView/WallpaperView.swift`. We test
//  the underlying pure function here so the SPM harness does not have
//  to compile SwiftUI.
//
//  Validates: Property 6 (Requirements R4.1, R4.2, R11.4, R15.1)
//

import XCTest
import WallpaperEngineMacSourcesUnderTest

final class WallpaperRoutePropertyTests: XCTestCase {

    // The three "known" routing keys, in canonical lower-case form.
    private static let knownLowerCaseTypes: [String] = ["image", "video", "web"]

    // Per-character random case mutator. Modeled after `Gen.filename`'s
    // `.random` strategy but applied to whole arbitrary strings so the
    // generator can inhabit both clauses of Property 6 (known types
    // routed by case-insensitive match, unknown types routed to
    // `.empty`).
    private static func randomlyRecase(
        _ s: String,
        rng: inout any RandomNumberGenerator
    ) -> String {
        String(s.map { ch -> Character in
            // Non-letters survive unchanged; letters are flipped
            // independently per character.
            guard ch.isLetter else { return ch }
            return Bool.random(using: &rng)
                ? Character(ch.uppercased())
                : Character(ch.lowercased())
        })
    }

    // Expected route from a raw (any-case) `type` value, derived from
    // the spec rather than from the SUT. Used as ground truth in the
    // property body.
    private static func expectedRoute(for type: String) -> WallpaperRouteKind {
        switch type.lowercased() {
        case "image": return .image
        case "video": return .video
        case "web":   return .web
        default:      return .empty
        }
    }

    // Validates: Property 6 (Requirements R4.1, R4.2, R11.4, R15.1)
    //
    // For any `type` string drawn from a mix of:
    //   - the three known routing keys with random per-character case,
    //   - and arbitrary unrelated strings (length 0–16, mixed case),
    // `WallpaperRouting.routeKind(forType: type)` matches the expected
    // route derived from `type.lowercased()`.
    func test_property06_routingByLowercasedType() {
        // Branch 1: known types with random case mutation. We sample a
        // canonical key, then re-case every letter independently.
        let knownGen = Gen<String> { rng in
            let key = Self.knownLowerCaseTypes[
                Int.random(in: 0..<Self.knownLowerCaseTypes.count, using: &rng)
            ]
            return Self.randomlyRecase(key, rng: &rng)
        }

        // Branch 2: arbitrary unrelated strings, length 0–16 over a
        // mixed-case ASCII letter alphabet plus a few separators that
        // can appear in real-world `type` payloads. The empty string
        // is intentionally reachable so the `.empty` branch gets
        // explicit coverage.
        let arbitraryGen = Gen<String>.string(
            alphabet: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_ ",
            length: 0...16
        )

        // Mix: roughly half/half. `Gen.oneOf` picks uniformly between
        // the two branches per draw.
        let typeGen = Gen<String>.oneOf([knownGen, arbitraryGen])

        forAllXCT(typeGen, iterations: 200) { type in
            let actual = WallpaperRouting.routeKind(forType: type)
            let expected = Self.expectedRoute(for: type)

            if actual != expected {
                struct Mismatch: Error, CustomStringConvertible {
                    let type: String
                    let expected: WallpaperRouteKind
                    let actual: WallpaperRouteKind
                    var description: String {
                        "routeKind(forType: \"\(type)\") = \(actual), "
                            + "expected \(expected) (lowercased: \"\(type.lowercased())\")"
                    }
                }
                throw Mismatch(type: type, expected: expected, actual: actual)
            }

            // Spot-check: the router must depend only on the
            // lower-cased input. Re-running with the lower-case form
            // must yield the same routing kind.
            let lowered = WallpaperRouting.routeKind(forType: type.lowercased())
            if lowered != actual {
                struct CaseDependencyViolation: Error, CustomStringConvertible {
                    let type: String
                    let mixedCaseRoute: WallpaperRouteKind
                    let lowerCaseRoute: WallpaperRouteKind
                    var description: String {
                        "routeKind diverged across case: "
                            + "\"\(type)\" → \(mixedCaseRoute) but "
                            + "\"\(type.lowercased())\" → \(lowerCaseRoute)"
                    }
                }
                throw CaseDependencyViolation(
                    type: type,
                    mixedCaseRoute: actual,
                    lowerCaseRoute: lowered
                )
            }
        }
    }

    // Sanity examples — guard rails against silent misclassification
    // of the canonical types when the property generator happens to
    // miss a corner. These assertions are cheap and self-documenting.
    func test_property06_canonicalExamples() {
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "image"), .image)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "Image"), .image)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "IMAGE"), .image)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "video"), .video)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "Video"), .video)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "web"), .web)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "Web"), .web)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: ""), .empty)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "scene"), .scene)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "application"), .empty)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "imagex"), .empty)
        XCTAssertEqual(WallpaperRouting.routeKind(forType: "  image"), .empty)
    }

    // Identity-key sanity: directory + lower-cased type round-trip
    // through `identityKey`, and case in `type` is normalised away
    // (so type-only case differences don't yield distinct keys).
    func test_identityKey_normalisesTypeCase() {
        let dir = "/tmp/walls/sunset"

        XCTAssertEqual(
            WallpaperRouting.identityKey(directoryPath: dir, type: "image"),
            WallpaperRouting.identityKey(directoryPath: dir, type: "IMAGE")
        )
        XCTAssertEqual(
            WallpaperRouting.identityKey(directoryPath: dir, type: "Image"),
            "/tmp/walls/sunset::image"
        )

        // Distinct directory ⇒ distinct key (drives `.id(...)`-based
        // teardown when the wallpaper folder changes even within the
        // same `type`).
        XCTAssertNotEqual(
            WallpaperRouting.identityKey(directoryPath: dir, type: "image"),
            WallpaperRouting.identityKey(directoryPath: "/tmp/walls/dawn", type: "image")
        )

        // Distinct type ⇒ distinct key (drives `.id(...)`-based
        // teardown when the wallpaper directory stays put but the
        // type flips, e.g. swapping a `project.json` in place).
        XCTAssertNotEqual(
            WallpaperRouting.identityKey(directoryPath: dir, type: "image"),
            WallpaperRouting.identityKey(directoryPath: dir, type: "video")
        )
    }
}
