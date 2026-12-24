
import Foundation
import CoreGraphics
import Combine

/// Type-erased URL+path API surface so this file does not need to
/// import the SwiftUI-flavoured `WEWallpaper` schema. The AppKit
/// wrapper translates between `WEWallpaper` and the `(URL, String)`
/// pair on every public call.
@MainActor
public final class ImageWallpaperViewModelCore: ObservableObject {

    /// Async loader closure. The default routes to `ImageLoader.load`,
    /// but tests inject a synchronous stub returning fresh `CGImage`
    /// instances so they can probe object-identity invariants without
    /// touching disk.
    public typealias Loader = @Sendable (URL, Int) async throws -> DecodedImage

    // MARK: - Outputs

    /// Most recently decoded bitmap, or `nil` before the first decode
    /// completes. Replaced atomically on success (R8.3, R8.6); never
    /// nulled by `setScalingMode` or `screenParametersDidChange`
    /// (R5.9, Property 10).
    @Published public private(set) var image: CGImage?

    /// Natural pixel dimensions of the bitmap currently held in
    /// `image`. Defaults to `.zero` until the first decode completes.
    @Published public private(set) var pixelSize: CGSize = .zero

    /// Active layout mode. Setting this fires `didSet` which persists
    /// to `UserDefaults` and requests a redraw (R5.9 — apply mode
    /// changes without re-decoding).
    @Published public var scalingMode: ScalingMode {
        didSet {
            persistScalingMode()
            requestRedraw()
        }
    }

    /// Most recently observed load failure. Cleared to `nil` on the
    /// next successful decode (R6.4 — failure preserves prior bitmap).
    @Published public private(set) var lastError: WallpaperImportError?

    /// Window-visibility flag mirrored from
    /// `NSWindow.didChangeOcclusionStateNotification` by the AppKit
    /// wrapper. While `false`, redraw requests are coalesced into
    /// `pendingRedraw` instead of advancing `redrawRequestCount`
    /// (Property 13).
    public private(set) var isWindowVisible: Bool = true

    /// Resolved file URL of the wallpaper currently being decoded.
    public private(set) var resolvedURL: URL

    /// Directory path used to scope the scaling-mode persistence key.
    /// Stored separately from `resolvedURL` because the AppKit wrapper
    /// already has both pieces in hand (`wallpaperDirectory.path`),
    /// and re-deriving from `resolvedURL` would lose information when
    /// the file lives several levels deep.
    public private(set) var directoryPath: String

    /// Test seam — incremented whenever the model would request a
    /// redraw (visible operations only). While `isWindowVisible`
    /// is `false` the counter does not advance; instead
    /// `pendingRedraw` is set, and is flushed by exactly one
    /// increment when visibility flips back on. Property 13 inspects
    /// this counter directly.
    public private(set) var redrawRequestCount: Int = 0

    // MARK: - Private state

    private var pendingRedraw: Bool = false
    private let defaults: UserDefaults
    private let loader: Loader
    private let threshold: Int
    private var loadTask: Task<Void, Never>?

    // MARK: - Init

    /// Designated initializer.
    ///
    /// - Parameters:
    ///   - resolvedURL: Absolute file URL of the wallpaper image.
    ///   - directoryPath: Path used to scope the scaling-mode
    ///     persistence key (`ImageScalingMode.<directoryPath>`).
    ///   - defaults: Injected `UserDefaults` instance — defaults to
    ///     `.standard` in production; tests pass an isolated suite.
    ///   - loader: Closure routed to `ImageLoader.load` by default;
    ///     tests inject a stub returning unique `CGImage` instances.
    ///   - threshold: Maximum permitted longer-side pixel count
    ///     before a thumbnail is generated (R8.1, R8.2). Computed by
    ///     the AppKit wrapper from the primary screen.
    public init(
        resolvedURL: URL,
        directoryPath: String,
        defaults: UserDefaults = .standard,
        loader: @escaping Loader = { try await ImageLoader.load(url: $0, threshold: $1) },
        threshold: Int = 8192
    ) {
        self.resolvedURL = resolvedURL
        self.directoryPath = directoryPath
        self.defaults = defaults
        self.loader = loader
        self.threshold = threshold

        // R5.2 + R10.4: read the persisted mode for this directory,
        // falling back to `.fill` when absent or unrecognised.
        let key = Self.scalingModeKey(forDirectoryPath: directoryPath)
        if let raw = defaults.string(forKey: key),
           let mode = ScalingMode(rawValue: raw) {
            self.scalingMode = mode
        } else {
            self.scalingMode = .default
        }

        // Kick off the initial load via the same path as setWallpaper.
        // Capturing `self` in the Task is safe: the closure runs on
        // MainActor (the class is @MainActor) and the model owns the
        // task, cancelling it in deinit.
        startLoad()
    }

    deinit {
        // Cancel any in-flight decode so its completion handler does
        // not race with `image = nil` (R8.4 — release within 1s).
        loadTask?.cancel()
        // Note: cannot touch `image` here directly because deinit on
        // a `@MainActor` class isn't main-isolated in Swift 6.
        // Dropping the class drops the `@Published` storage anyway,
        // which releases the bitmap.
    }

    // MARK: - Public API

    /// Switches the view model to a new wallpaper. Cancels the
    /// in-flight load (if any), updates `resolvedURL` and
    /// `directoryPath`, re-reads the persisted scaling mode for the
    /// new path (R10.4), and starts a fresh decode. The previous
    /// bitmap remains in `image` until the new decode finishes
    /// (avoids blink — see "Performance Design → Bitmap Lifetime").
    public func setWallpaper(resolvedURL: URL, directoryPath: String) {
        loadTask?.cancel()
        loadTask = nil

        self.resolvedURL = resolvedURL
        self.directoryPath = directoryPath

        // R10.4 — re-read the per-path persisted mode. The assignment
        // re-fires `didSet`, which writes the just-read value back to
        // defaults (idempotent) and bumps `redrawRequestCount` if the
        // window is visible. Property 10 only checks identity
        // invariants at quiescent points, so the extra redraw is
        // benign.
        let key = Self.scalingModeKey(forDirectoryPath: directoryPath)
        if let raw = defaults.string(forKey: key),
           let mode = ScalingMode(rawValue: raw) {
            self.scalingMode = mode
        } else {
            self.scalingMode = .default
        }

        startLoad()
    }

    /// Convenience setter; mirrors the design's public `setScalingMode`.
    /// The persistence + redraw side effect is driven by the
    /// `scalingMode` `didSet`.
    public func setScalingMode(_ mode: ScalingMode) {
        self.scalingMode = mode
    }

    /// Notify the model that screen parameters changed. Re-layouts the
    /// existing bitmap; does not trigger a re-decode (Property 10).
    public func screenParametersDidChange() {
        requestRedraw()
    }

    /// Update the cached window-visibility flag. When the value
    /// transitions `false → true` and a redraw was suppressed during
    /// the occluded window, exactly one redraw is dispatched
    /// (Property 13).
    public func setOcclusionVisible(_ visible: Bool) {
        guard visible != isWindowVisible else { return }
        if visible {
            isWindowVisible = true
            if pendingRedraw {
                pendingRedraw = false
                redrawRequestCount += 1
            }
        } else {
            isWindowVisible = false
        }
    }

    /// Test seam: await the in-flight load Task (if any). Returns
    /// immediately when no task is in flight. Used by Property 10 to
    /// reach a quiescent point between operations.
    public func awaitInflightLoadForTesting() async {
        await loadTask?.value
    }

    // MARK: - Private

    /// Persistence key shape matches the design's "Persistence Layout"
    /// table.
    static func scalingModeKey(forDirectoryPath directoryPath: String) -> String {
        "ImageScalingMode.\(directoryPath)"
    }

    private func persistScalingMode() {
        let key = Self.scalingModeKey(forDirectoryPath: directoryPath)
        defaults.set(scalingMode.rawValue, forKey: key)
    }

    private func requestRedraw() {
        if isWindowVisible {
            redrawRequestCount += 1
        } else {
            pendingRedraw = true
        }
    }

    private func startLoad() {
        let url = resolvedURL
        let threshold = self.threshold
        let loader = self.loader
        loadTask = Task { [weak self] in
            do {
                let decoded = try await loader(url, threshold)
                if Task.isCancelled { return }
                guard let self else { return }
                self.applyDecoded(decoded)
            } catch {
                if Task.isCancelled { return }
                guard let self else { return }
                self.applyLoadError(error)
            }
        }
    }

    private func applyDecoded(_ decoded: DecodedImage) {
        self.image = decoded.cgImage
        self.pixelSize = decoded.pixelSize
        self.lastError = nil
        // R8.5 gating: gated by `requestRedraw`'s visibility check.
        requestRedraw()
    }

    private func applyLoadError(_ error: Error) {
        // R6.4: preserve the previous bitmap and pixelSize. We only
        // surface the classified error; never null `image` here.
        if let classified = error as? WallpaperImportError {
            self.lastError = classified
        } else {
            self.lastError = .decodeFailed
        }
    }
}
