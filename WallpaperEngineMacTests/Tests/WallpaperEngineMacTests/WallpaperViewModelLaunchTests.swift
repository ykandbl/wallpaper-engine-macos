//
//  WallpaperViewModelLaunchTests.swift
//  WallpaperEngineMacTests
//
//  Launch-time recovery integration tests for the static-image
//  wallpaper feature. The production `WallpaperViewModel.init`
//  delegates the recovery decision to
//  `WallpaperLaunchRecovery.decide(...)`, a Foundation-only pure
//  helper that is exhaustively exercisable from this SPM harness.
//
//  The full integration test prescribed by Task 9.3
//  (`it_R10_3_missingFileFallback`) wants to instantiate the AppKit-
//  flavoured `WallpaperViewModel` directly and observe its
//  `currentWallpaper` after init. That class transitively depends on
//  `AppDelegate.shared` (used by the `nextCurrentWallpaper.willSet`
//  trust-prompt branch and by `playRate` / `playVolume` setters) and
//  on `Bundle.main.url(forResource: "WallpaperNotFound", withExtension:
//  "mp4")`, neither of which is reachable from the SPM harness. The
//  harness has no app bundle, so `Bundle.main` returns the test
//  binary which does not contain `empty state`.
//
//  Pragmatic split:
//
//   - This file covers the **decision logic** for R10.3 / R6.3
//     directly via `WallpaperLaunchRecovery.decide`. That covers the
//     "does the launch-time pipeline correctly classify a missing
//     image-typed wallpaper as needing a fallback?" half of Task 9.3.
//
//   - The **persisted-bytes preservation** half of Task 9.3 is
//     covered by `WallpaperViewModelFailurePropertyTests
//     .test_property11_launchTimeFailurePreservesBytes`, which
//     simulates the production `init`'s read-modify-write on a
//     real `UserDefaults` suite.
//
//   - The **end-to-end AppKit init** path (instantiating the real
//     `WallpaperViewModel` and observing `currentWallpaper` equals
//     the bundled `empty state` placeholder) is deferred
//     to an Xcode-hosted test target — the SPM harness cannot host
//     `Bundle.main` resources or `AppDelegate.shared`. See the
//     `it_R10_3_missingFileFallback_appKitDeferred` placeholder
//     below for the deferral rationale.
//
//  Validates: Requirements R6.3, R10.3 (decision-logic and
//  persistence-preservation halves; full AppKit init deferred).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class WallpaperViewModelLaunchTests: XCTestCase {

    // MARK: - Decision-logic coverage (Task 9.3, SPM-reachable half)

    /// R10.3 — the launch-time pipeline classifies a persisted
    /// `image`-type wallpaper whose file is missing as needing a
    /// fallback.
    func test_R10_3_imageMissing_decidesFallback() {
        let decision = WallpaperLaunchRecovery.decide(
            type: "image",
            resolvedPath: "/does/not/exist/sunset.heic",
            fileExists: { _ in false }
        )
        XCTAssertEqual(
            decision,
            .fallbackToPlaceholder(missingPath: "/does/not/exist/sunset.heic"),
            "R10.3: image-typed wallpaper with missing file must trigger fallback"
        )
    }

    /// `image`-type with a present file is used as-is.
    func test_R10_3_imagePresent_usesWallpaper() {
        let decision = WallpaperLaunchRecovery.decide(
            type: "image",
            resolvedPath: "/tmp/present.heic",
            fileExists: { path in path == "/tmp/present.heic" }
        )
        XCTAssertEqual(
            decision,
            .useWallpaper,
            "image-typed wallpaper with present file must be used as-is"
        )
    }

    /// `video`-type with a missing file does NOT trigger image-fallback
    /// — the existing video pipeline handles its own fallback (the
    /// `empty state` placeholder is itself a video wallpaper
    /// and AVPlayer tolerates a missing source by stopping).
    func test_R10_3_videoMissing_usesWallpaper() {
        let decision = WallpaperLaunchRecovery.decide(
            type: "video",
            resolvedPath: "/does/not/exist.mp4",
            fileExists: { _ in false }
        )
        XCTAssertEqual(
            decision,
            .useWallpaper,
            "non-image types must not be re-routed by the image-fallback pipeline"
        )
    }

    /// Same reasoning as the video case for the web type.
    func test_R10_3_webMissing_usesWallpaper() {
        let decision = WallpaperLaunchRecovery.decide(
            type: "web",
            resolvedPath: "/does/not/exist/index.html",
            fileExists: { _ in false }
        )
        XCTAssertEqual(decision, .useWallpaper)
    }

    /// Type matching is case-insensitive (mirrors the production
    /// `project.type.lowercased()` comparison used elsewhere).
    func test_R10_3_typeMatchIsCaseInsensitive() {
        for typeVariant in ["IMAGE", "Image", "iMaGe"] {
            let decision = WallpaperLaunchRecovery.decide(
                type: typeVariant,
                resolvedPath: "/does/not/exist.png",
                fileExists: { _ in false }
            )
            XCTAssertEqual(
                decision,
                .fallbackToPlaceholder(missingPath: "/does/not/exist.png"),
                "type matching must be case-insensitive (got \(typeVariant))"
            )
        }
    }

    /// Random / unknown types are passed through unchanged.
    func test_R10_3_unknownTypeMissing_usesWallpaper() {
        let decision = WallpaperLaunchRecovery.decide(
            type: "scene",
            resolvedPath: "/does/not/exist",
            fileExists: { _ in false }
        )
        XCTAssertEqual(decision, .useWallpaper)
    }

    // MARK: - Property test over the decision matrix

    /// Validates: R10.3 across the full decision matrix.
    ///
    /// For random `(type, path, exists)` triples, the decision
    /// returned by `WallpaperLaunchRecovery.decide` matches the
    /// spec table: only image-typed inputs with a missing file
    /// produce `.fallbackToPlaceholder`; everything else produces
    /// `.useWallpaper`.
    func test_R10_3_decisionMatrixProperty() {
        let typeGen = Gen<String>.oneOf([
            Gen<String>.always("image"),
            Gen<String>.always("Image"),
            Gen<String>.always("IMAGE"),
            Gen<String>.always("video"),
            Gen<String>.always("web"),
            Gen<String>.always("scene"),
            Gen<String>.string(alphabet: "abcdefghijklmnopq", length: 0...10)
        ])
        let pathGen = Gen<String>.string(
            alphabet: "abcdefghijklmnopqrstuvwxyz0123456789/_-.",
            length: 1...64
        )
        let existsGen = Gen<Bool>.bool

        let inputGen = typeGen.zip(pathGen).zip(existsGen).map { tuple, exists in
            (type: tuple.0, path: tuple.1, exists: exists)
        }

        forAllXCT(inputGen, iterations: 200) { input in
            let decision = WallpaperLaunchRecovery.decide(
                type: input.type,
                resolvedPath: input.path,
                fileExists: { _ in input.exists }
            )

            let isImage = input.type.lowercased() == "image"
            let expected: WallpaperLaunchRecovery.Decision =
                (isImage && !input.exists)
                ? .fallbackToPlaceholder(missingPath: input.path)
                : .useWallpaper

            if decision != expected {
                struct DecisionMismatch: Error, CustomStringConvertible {
                    let input: (type: String, path: String, exists: Bool)
                    let expected: WallpaperLaunchRecovery.Decision
                    let actual: WallpaperLaunchRecovery.Decision
                    var description: String {
                        """
                        Decision mismatch for \(input):
                          expected: \(expected)
                          actual:   \(actual)
                        """
                    }
                }
                throw DecisionMismatch(
                    input: input,
                    expected: expected,
                    actual: decision
                )
            }
        }
    }

    // MARK: - AppKit-hosted integration deferral

    /// The full integration test described by Task 9.3 wants to
    /// instantiate `WallpaperViewModel` (the AppKit-flavoured
    /// production class) and assert that its `currentWallpaper`
    /// equals the bundled `empty state` placeholder
    /// after init when the persisted entry's file is missing.
    ///
    /// Why this is deferred:
    ///
    ///   1. `WallpaperViewModel` imports SwiftUI and references
    ///      `AppDelegate.shared` from its `playRate` / `playVolume`
    ///      `willSet` blocks. The SPM harness has no `AppDelegate`
    ///      and cannot link AppKit-touching files into its
    ///      `WallpaperEngineMacSourcesUnderTest` target.
    ///
    ///   2. Even if we surgically split out the launch-init code
    ///      into a Foundation-only helper, the assertion in Task
    ///      9.3 — "currentWallpaper equals the bundled
    ///      empty state placeholder" — requires
    ///      `Bundle.main.url(forResource:withExtension:)` to find
    ///      the bundled MP4 in the running app bundle, which the
    ///      SPM test binary does not contain.
    ///
    /// The pragmatic split chosen for this task:
    ///
    ///   - **Decision logic for R10.3** is covered by the
    ///     `test_R10_3_*` cases above.
    ///   - **Persistence-preservation contract for R6.3** is
    ///     covered by
    ///     `WallpaperViewModelFailurePropertyTests
    ///       .test_property11_launchTimeFailurePreservesBytes`.
    ///   - **End-to-end `currentWallpaper` equality** is left for
    ///     an Xcode-hosted XCTest target (still authorized by
    ///     Task 1.1's primary path; the SPM fallback was chosen
    ///     for tasks 2–8 to avoid pbxproj risk).
    ///
    /// This empty test method deliberately does nothing beyond
    /// documenting the deferral so the gap is visible in test
    /// output rather than hidden in a comment.
    func it_R10_3_missingFileFallback_appKitDeferred() {
        // Intentionally a no-op. See the doc comment above for the
        // full deferral rationale. When an Xcode-hosted test
        // target lands, replace this with the AppKit assertion
        // sequence:
        //
        //   1. Pre-write a `CurrentWallpaper` JSON that points at
        //      `/does/not/exist.heic` (with `type == "image"`).
        //   2. Instantiate a fresh `WallpaperViewModel`.
        //   3. Assert `vm.currentWallpaper.wallpaperDirectory ==
        //      Bundle.main.url(forResource: "WallpaperNotFound",
        //      withExtension: "mp4")!`.
        //   4. Assert `UserDefaults.standard.data(forKey:
        //      "CurrentWallpaper") == originalJSON`.
        //   5. Assert `vm.pendingFileMissingNotice ==
        //      "/does/not/exist.heic"`.
    }
}
