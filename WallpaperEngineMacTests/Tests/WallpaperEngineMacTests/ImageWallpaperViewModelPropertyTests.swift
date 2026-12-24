//
//  ImageWallpaperViewModelPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based tests for `ImageWallpaperViewModelCore`. The
//  `Core` half of the split view model is Foundation-only, so it
//  links into this SPM harness; the AppKit wrapper that subscribes
//  to NSWindow/NSWorkspace notifications is out of scope here.
//
//  Validates:
//   - Property 9  (Requirements R5.8, R10.4, R14.2) — scaling-mode
//                  persistence round-trip.
//   - Property 10 (Requirements R5.9, R8.3, R8.6) — single-bitmap
//                  invariant under arbitrary operation sequences.
//   - Property 13 (Requirement R8.5) — occlusion suppresses redraws.
//

import XCTest
import Foundation
import CoreGraphics
import WallpaperEngineMacSourcesUnderTest

// MARK: - Test fixtures

/// Wrap an `Int` in a reference type so closures can mutate a
/// counter without import shenanigans.
private final class Counter: @unchecked Sendable {
    var value: Int = 0
}

/// Fabricate a fresh, unique 1×1 `CGImage`. Each call produces a new
/// bitmap so Property 10 can assert object-identity invariants.
private func makeUniqueCGImage() -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    let context = CGContext(
        data: nil,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    )!
    // Paint a single pixel; the colour content doesn't matter — we
    // only care about object identity.
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    return context.makeImage()!
}

/// Synchronous stub `Loader` that returns a fresh `CGImage` for every
/// call and increments a counter, ignoring the input URL/threshold.
/// `@Sendable` so it conforms to `ImageWallpaperViewModelCore.Loader`.
private func makeUniqueImageLoader(counter: Counter) -> ImageWallpaperViewModelCore.Loader {
    return { @Sendable _, _ in
        let image = makeUniqueCGImage()
        let pixelSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        // Track call count for diagnostics. Unsynchronised access is
        // fine because `Core` is `@MainActor`-bound and the loader
        // closure is invoked on a single hop per call.
        counter.value += 1
        return DecodedImage(cgImage: image, pixelSize: pixelSize)
    }
}

/// Loader that throws `.decodeFailed` synchronously. Used by Property
/// 9 — persistence-only tests don't need a successful decode.
private let throwingLoader: ImageWallpaperViewModelCore.Loader = { @Sendable _, _ in
    throw WallpaperImportError.decodeFailed
}

/// Build a deterministic file URL inside `/tmp` from 1–3 path
/// components. Used as `resolvedURL` for the Core under test.
private func makeFakeURL(rng: inout any RandomNumberGenerator) -> URL {
    let alphabet = "abcdefghijklmnopqrstuvwxyz0123456789"
    let chars = Array(alphabet)
    let componentCount = Int.random(in: 1...3, using: &rng)
    var url = URL(fileURLWithPath: "/tmp", isDirectory: true)
    for _ in 0..<componentCount {
        let n = Int.random(in: 1...8, using: &rng)
        var name = ""
        for _ in 0..<n {
            name.append(chars[Int.random(in: 0..<chars.count, using: &rng)])
        }
        url = url.appending(path: name, directoryHint: .isDirectory)
    }
    // Append a final filename so `resolvedURL` looks like a file URL.
    let n = Int.random(in: 1...8, using: &rng)
    var stem = ""
    for _ in 0..<n {
        stem.append(chars[Int.random(in: 0..<chars.count, using: &rng)])
    }
    return url.appending(path: "\(stem).png")
}

// MARK: - Operation sequence definitions for Properties 10 / 13

private enum P10Op {
    case setWallpaper
    case setScalingMode(ScalingMode)
    case screenParametersDidChange
}

private enum P13Op {
    case setScalingMode(ScalingMode)
    case screenParametersDidChange
}

@MainActor
final class ImageWallpaperViewModelPropertyTests: XCTestCase {

    // MARK: - Property 9 — scaling-mode persistence round-trip

    /// Validates: Property 9 (Requirements R5.8, R10.4, R14.2)
    ///
    /// For any random `directoryPath` and any `mode ∈ ScalingMode`,
    /// instantiating a Core, calling `setScalingMode(mode)`, then
    /// instantiating a *second* Core with the same `UserDefaults`
    /// suite + same `directoryPath` reads back the same mode.
    func test_property09_scalingModeRoundTrip() {
        // Generator emits a (path, mode) pair. Path alphabet is
        // deliberately broader than just letters/digits so the test
        // exercises spaces, slashes, and dashes that show up in real
        // wallpaper directory paths.
        let pathAlphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-/"
        let pathGen = Gen<String>.string(alphabet: pathAlphabet, length: 1...64)
        let modeGen: Gen<ScalingMode> = Gen<ScalingMode>.choose(from: ScalingMode.allCases)
        let pairGen = pathGen.zip(modeGen)

        forAllXCT(pairGen, iterations: 200) { (path, mode) in
            // Per-iteration suite to keep the test idempotent.
            let defaults = TestPreferences()

            // First Core writes the mode. URL value doesn't affect
            // persistence; pick a fixed sentinel.
            let url = URL(fileURLWithPath: "/tmp/dummy.png")
            let writer = ImageWallpaperViewModelCore(
                resolvedURL: url,
                directoryPath: path,
                defaults: defaults,
                loader: throwingLoader,
                threshold: 8192
            )
            writer.setScalingMode(mode)

            // Second Core reads back. The init path is exactly what
            // the design spec exercises (R5.8 / R10.4).
            let reader = ImageWallpaperViewModelCore(
                resolvedURL: url,
                directoryPath: path,
                defaults: defaults,
                loader: throwingLoader,
                threshold: 8192
            )

            if reader.scalingMode != mode {
                struct Mismatch: Error, CustomStringConvertible {
                    let path: String
                    let written: ScalingMode
                    let read: ScalingMode
                    var description: String {
                        "ScalingMode round-trip mismatch on path=\(path.debugDescription): wrote \(written), read \(read)"
                    }
                }
                throw Mismatch(path: path, written: mode, read: reader.scalingMode)
            }
        }
    }

    // MARK: - Property 10 — single-bitmap invariant

    /// Validates: Property 10 (Requirements R5.9, R8.3, R8.6)
    ///
    /// Across an arbitrary sequence of `setWallpaper`,
    /// `setScalingMode`, and `screenParametersDidChange` operations,
    /// the model:
    ///   - never replaces `image` via `setScalingMode` or
    ///     `screenParametersDidChange` (object identity preserved);
    ///   - holds at most one decoded `CGImage` strongly between
    ///     `setWallpaper` calls (verified via a weak reference that
    ///     transitions to `nil` once the next decode replaces the
    ///     previous bitmap).
    func test_property10_singleBitmapInvariant() async {
        // 50 async iterations. The Core's load Task is detached; we
        // use `awaitInflightLoadForTesting()` between operations to
        // settle the queue.
        let iterations = 50
        var rng: any RandomNumberGenerator = SystemRandomNumberGenerator()

        for iter in 0..<iterations {
            try? await runProperty10Iteration(iteration: iter, rng: &rng)
        }
    }

    /// One iteration body, factored out so we can `await` cleanly.
    private func runProperty10Iteration(
        iteration: Int,
        rng: inout any RandomNumberGenerator
    ) async throws {
        let counter = Counter()
        let loader = makeUniqueImageLoader(counter: counter)

        let initialURL = makeFakeURL(rng: &rng)
        let initialPath = initialURL.deletingLastPathComponent().path

        // Use an isolated UserDefaults suite so this test never
        // touches `.standard`.
        let defaults = TestPreferences()

        let core = ImageWallpaperViewModelCore(
            resolvedURL: initialURL,
            directoryPath: initialPath,
            defaults: defaults,
            loader: loader,
            threshold: 8192
        )

        // Settle the initial load before observing identity.
        await core.awaitInflightLoadForTesting()

        // Build a random op sequence of length 0...16.
        let opCount = Int.random(in: 0...16, using: &rng)
        var ops: [P10Op] = []
        ops.reserveCapacity(opCount)
        for _ in 0..<opCount {
            let pick = Int.random(in: 0..<3, using: &rng)
            switch pick {
            case 0:
                ops.append(.setWallpaper)
            case 1:
                let mode = ScalingMode.allCases[
                    Int.random(in: 0..<ScalingMode.allCases.count, using: &rng)
                ]
                ops.append(.setScalingMode(mode))
            default:
                ops.append(.screenParametersDidChange)
            }
        }

        // Track the previous decoded image as a weak ref so we can
        // confirm release-on-replace (R8.3 — single bitmap held).
        // The reference is rebound after each `setWallpaper` op so it
        // always points at the most-recently-replaced bitmap; the
        // final-quiescence assertion below uses an independent weak
        // ref to drive the strict release check.
        weak var previousImage: CGImage? = core.image
        _ = previousImage

        for (opIdx, op) in ops.enumerated() {
            // Identity captured before the op so the post-op assert
            // can compare references for non-decode operations.
            let preOpImage = core.image

            switch op {
            case .setWallpaper:
                let newURL = makeFakeURL(rng: &rng)
                let newPath = newURL.deletingLastPathComponent().path
                core.setWallpaper(resolvedURL: newURL, directoryPath: newPath)
                await core.awaitInflightLoadForTesting()

                // After a setWallpaper completes, the previous bitmap
                // (held only by `core.image` and by `previousImage`'s
                // weak reference) should be eligible for release. We
                // can't assert weak nil-ness mid-sequence reliably
                // because ARC release timing is autoreleasepool
                // dependent; we just refresh `previousImage` to point
                // at the new bitmap. The strongest single-bitmap
                // assertion lives at the end of this iteration.
                previousImage = core.image

            case .setScalingMode(let mode):
                core.setScalingMode(mode)
                if core.image !== preOpImage {
                    XCTFail(
                        "Property 10 violation [iter \(iteration), op \(opIdx)]: "
                        + "setScalingMode(\(mode)) changed image identity"
                    )
                    return
                }

            case .screenParametersDidChange:
                core.screenParametersDidChange()
                if core.image !== preOpImage {
                    XCTFail(
                        "Property 10 violation [iter \(iteration), op \(opIdx)]: "
                        + "screenParametersDidChange changed image identity"
                    )
                    return
                }
            }
        }

        // Final single-bitmap check: capture a weak ref to the
        // currently-held bitmap, drive a fresh setWallpaper, then
        // confirm the weak ref is nil. Wrap in autoreleasepool so any
        // bridged ARC-held references (DecodedImage struct copies in
        // local variables) get released before we observe the weak.
        weak var weakBeforeReplace: CGImage?
        autoreleasepool {
            weakBeforeReplace = core.image
        }

        let replacementURL = makeFakeURL(rng: &rng)
        let replacementPath = replacementURL.deletingLastPathComponent().path
        core.setWallpaper(resolvedURL: replacementURL, directoryPath: replacementPath)
        await core.awaitInflightLoadForTesting()

        // After the new bitmap settles, the previous one should have
        // no remaining strong references. Drain the autorelease pool
        // before reading the weak.
        autoreleasepool { /* no-op; just drain */ }

        if weakBeforeReplace != nil {
            XCTFail(
                "Property 10 violation [iter \(iteration)]: previous CGImage "
                + "still strongly held after a successful setWallpaper "
                + "(loader call count: \(counter.value))"
            )
            return
        }
    }

    // MARK: - Property 13 — occlusion suppresses redraws

    /// Validates: Property 13 (Requirement R8.5)
    ///
    /// While the wallpaper window is occluded, neither `setScalingMode`
    /// nor `screenParametersDidChange` advances the redraw counter.
    /// Flipping back to visible flushes exactly one coalesced redraw.
    func test_property13_occlusionSuppressesRedraws() {
        let iterations = 50
        var rng: any RandomNumberGenerator = SystemRandomNumberGenerator()

        for _ in 0..<iterations {
            // Use a throwing loader so we don't depend on the initial
            // decode succeeding; the property only inspects the
            // counter, not `image`.
            let defaults = TestPreferences()

            let url = URL(fileURLWithPath: "/tmp/dummy-p13.png")
            let core = ImageWallpaperViewModelCore(
                resolvedURL: url,
                directoryPath: "/tmp",
                defaults: defaults,
                loader: throwingLoader,
                threshold: 8192
            )

            // Force occlusion BEFORE running the sequence. The Core
            // starts in the visible state; we explicitly transition.
            core.setOcclusionVisible(false)

            // Capture the counter post-occlusion. Nothing should have
            // advanced it from the occlusion call itself, but a stray
            // initial decode could have. Sample so the property
            // measures only the sequence's contribution.
            let baseline = core.redrawRequestCount

            let opCount = Int.random(in: 0...16, using: &rng)
            for _ in 0..<opCount {
                let pick = Int.random(in: 0..<2, using: &rng)
                switch pick {
                case 0:
                    let mode = ScalingMode.allCases[
                        Int.random(in: 0..<ScalingMode.allCases.count, using: &rng)
                    ]
                    core.setScalingMode(mode)
                default:
                    core.screenParametersDidChange()
                }
            }

            if core.redrawRequestCount != baseline {
                XCTFail(
                    "Property 13 violation: redrawRequestCount advanced from "
                    + "\(baseline) to \(core.redrawRequestCount) while occluded "
                    + "(opCount=\(opCount))"
                )
                continue
            }

            // Flip to visible and assert exactly one redraw is emitted
            // (the coalesced flush), regardless of how many ops ran.
            core.setOcclusionVisible(true)
            let afterFlush = core.redrawRequestCount
            // If the sequence was empty AND no decode landed during
            // the occluded window, no redraw was pending and the
            // counter stays at baseline. Otherwise we expect exactly
            // one increment.
            if opCount == 0 {
                if afterFlush != baseline {
                    XCTFail(
                        "Property 13 violation: zero-op sequence still flushed "
                        + "a redraw on visibility flip (\(baseline) → \(afterFlush))"
                    )
                }
            } else {
                if afterFlush != baseline + 1 {
                    XCTFail(
                        "Property 13 violation: visibility flip should flush "
                        + "exactly one coalesced redraw, got "
                        + "\(baseline) → \(afterFlush) (opCount=\(opCount))"
                    )
                }
            }
        }
    }
}
