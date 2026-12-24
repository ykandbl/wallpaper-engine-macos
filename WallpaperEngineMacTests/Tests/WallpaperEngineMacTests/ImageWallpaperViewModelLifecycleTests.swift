
import XCTest
import Foundation
import CoreGraphics
import WallpaperEngineMacSourcesUnderTest

@MainActor
final class ImageWallpaperViewModelLifecycleTests: XCTestCase {

    /// Fabricate a fresh, unique 1×1 `CGImage`. Mirrors the helper in
    /// `ImageWallpaperViewModelPropertyTests` so the test's intent
    /// (object identity check on a known bitmap) stays explicit.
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
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }

    /// Loader that returns a fresh `CGImage` for every call, ignoring
    /// the URL/threshold arguments.
    private func freshImageLoader() -> ImageWallpaperViewModelCore.Loader {
        return { @Sendable _, _ in
            // Constructed inline so each call yields a distinct
            // `CGImage`; weak-ref tracking depends on the bitmap
            // being uniquely owned by the Core under test.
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
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            let image = context.makeImage()!
            return DecodedImage(
                cgImage: image,
                pixelSize: CGSize(width: 1, height: 1)
            )
        }
    }

    /// Validates: Property 12 (substantive R4.4 / R8.4 surface).
    ///
    /// Scenario: instantiate a `Core`, await its first decode, capture
    /// a `weak` reference to the stored `CGImage`, drop the Core, drain
    /// autorelease, assert the weak ref is `nil`. Repeat several times
    /// to surface any non-deterministic retain (e.g. an async task
    /// that escaped capture).
    func test_property12_dismantleReleasesBitmap_corePath() async {
        let iterations = 5

        for iter in 0..<iterations {
            try? await runIteration(iter)
        }
    }

    private func runIteration(_ iter: Int) async throws {
        let defaults = TestPreferences()

        // Fabricate the loader closure outside the autoreleasepool so
        // its captured state is not pinned to the pool's lifetime.
        let loader = freshImageLoader()

        // Use `weak var` to observe whether the bitmap is still alive
        // after the Core's deinit. Wrap the Core itself in
        // autoreleasepool so Swift's autorelease-by-default behaviour
        // for objects returned from unannotated frames doesn't keep
        // it alive across our weak read.
        weak var weakImage: CGImage?

        // Build the Core in a nested scope; the let binding goes out
        // of scope at the end of the block, dropping the strong ref.
        do {
            let core = ImageWallpaperViewModelCore(
                resolvedURL: URL(fileURLWithPath: "/tmp/dummy-p12.png"),
                directoryPath: "/tmp",
                defaults: defaults,
                loader: loader,
                threshold: 8192
            )

            // Wait for the initial decode to land.
            await core.awaitInflightLoadForTesting()

            // Capture weak reference. The Core holds the only strong
            // ref to this bitmap (via `@Published var image`).
            autoreleasepool {
                weakImage = core.image
            }

            XCTAssertNotNil(
                weakImage,
                "Iter \(iter): expected `core.image` to be populated after the initial decode"
            )

            // `core` is dropped at end-of-block; the strong reference
            // chain `core → @Published image → CGImage` is severed.
        }

        // Drain any pending autorelease-pool retentions before
        // observing the weak reference.
        autoreleasepool { /* drain */ }
        // Yield once so any deferred Task continuations run.
        await Task.yield()
        autoreleasepool { /* drain again to catch released objects */ }

        if weakImage != nil {
            XCTFail(
                "Property 12 violation [iter \(iter)]: CGImage still strongly "
                + "held after the owning Core was dropped — bitmap leak."
            )
        }
    }
}
