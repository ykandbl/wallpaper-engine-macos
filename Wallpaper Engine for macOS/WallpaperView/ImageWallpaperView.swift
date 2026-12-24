//
//  ImageWallpaperView.swift
//  Wallpaper Engine for macOS
//
//  SwiftUI bridge that mounts the static-image wallpaper renderer in
//  the desktop window. Owns an `ImageWallpaperViewModel` keyed by
//  the active `WEWallpaper`; forwards wallpaper / scaling-mode /
//  bitmap changes to the underlying AppKit views and tears the
//  bitmap reference down on dismantle.
//
//  Architecture:
//   - `ImageWallpaperHostView` is a single `NSView` host kept in
//     place across the lifetime of the SwiftUI view. It internally
//     swaps between an `NSImageView` child (used for `.fit` /
//     `.stretch` / `.center` modes — these map cleanly to
//     `NSImageView.imageScaling`) and a custom `TiledImageNSView`
//     child (used for `.fill` / `.tile`, which `NSImageView` cannot
//     express directly). Returning a single concrete `NSView`
//     subclass from `makeNSView(context:)` is required by
//     `NSViewRepresentable`; we switch strategy by re-parenting
//     children rather than swapping the host.
//   - `TiledImageNSView` does the custom drawing for `.fill` (uses
//     `Geometry.aspectFillRect` and clips the overflow) and `.tile`
//     (steps the natural pixel rect from top-left until the bounds
//     are covered).
//
//  Validates: Requirements R4.3, R4.4, R5.3, R5.4, R5.5, R5.6, R5.7,
//  R7.2, R8.4, R8.5
//

import AppKit
import SwiftUI
import Combine

// MARK: - SwiftUI bridge

struct ImageWallpaperView: NSViewRepresentable {
    /// Shared wallpaper state owned by `AppDelegate`. Observed so a
    /// new `currentWallpaper` triggers `updateNSView`, which forwards
    /// the change into our `ImageWallpaperViewModel`.
    @ObservedObject var wallpaperViewModel: WallpaperViewModel

    /// Per-mount view model. `@StateObject` keeps the same instance
    /// alive across SwiftUI re-renders for as long as this
    /// `ImageWallpaperView` exists in the hierarchy. When
    /// `WallpaperView`'s `.id(...)` modifier (added in Task 7) flips,
    /// SwiftUI tears down this view and the view model deinits,
    /// cancelling any in-flight decode and releasing the bitmap.
    @StateObject var viewModel: ImageWallpaperViewModel

    init(wallpaperViewModel: WallpaperViewModel) {
        self.wallpaperViewModel = wallpaperViewModel
        self._viewModel = StateObject(
            wrappedValue: ImageWallpaperViewModel(
                wallpaper: wallpaperViewModel.currentWallpaper
            )
        )
    }

    func makeNSView(context: Context) -> ImageWallpaperHostView {
        let host = ImageWallpaperHostView()
        host.wantsLayer = true
        // R7.2: 1 image pixel = 1 device pixel on HiDPI screens.
        host.layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 1.0
        // R5.4 / R5.6: opaque black backdrop for letterbox / center
        // padding.
        host.layer?.backgroundColor = NSColor.black.cgColor
        applyState(to: host)
        return host
    }

    func updateNSView(_ host: ImageWallpaperHostView, context: Context) {
        // Forward `WallpaperViewModel.currentWallpaper` changes into
        // our scoped `ImageWallpaperViewModel`. Comparison on
        // `resolvedURL` is sufficient — the wrapper re-reads the
        // persisted scaling mode and kicks a fresh decode whenever
        // the URL changes.
        let selected = wallpaperViewModel.currentWallpaper
        if selected.resolvedURL != viewModel.currentWallpaper.resolvedURL {
            viewModel.setWallpaper(selected)
        }

        applyState(to: host)
    }

    static func dismantleNSView(_ host: ImageWallpaperHostView, coordinator: ()) {
        // R4.4 / R8.4: drop the bitmap reference held by the AppKit
        // children. The `ImageWallpaperViewModel` itself is a
        // `@StateObject`; SwiftUI tears it down separately, which
        // cancels the load Task and lets the `CGImage` go.
        host.releaseBitmap()
    }

    // MARK: - Private state plumbing

    /// Snapshot of everything the host view needs to render one
    /// frame. Built fresh each `updateNSView` pass and applied to
    /// the host.
    private func applyState(to host: ImageWallpaperHostView) {
        host.apply(
            image: viewModel.core.image,
            pixelSize: viewModel.core.pixelSize,
            scalingMode: viewModel.core.scalingMode,
            isWindowVisible: viewModel.core.isWindowVisible
        )
    }
}

// MARK: - Host NSView

/// Single concrete `NSView` returned from `makeNSView`. Internally
/// owns both an `NSImageView` and a `TiledImageNSView` child; only
/// one is in the hierarchy at any time. Strategy swap happens via
/// `apply(...)` which re-parents children when `scalingMode`
/// transitions across the `{fit, stretch, center}` ↔ `{fill, tile}`
/// boundary.
final class ImageWallpaperHostView: NSView {

    private enum Strategy {
        /// Use `NSImageView` (covers `.fit`, `.stretch`, `.center`).
        case nsImageView
        /// Use `TiledImageNSView` (covers `.fill`, `.tile`).
        case tiled
    }

    private let imageView: NSImageView
    private let tiledView: TiledImageNSView
    private var currentStrategy: Strategy = .nsImageView

    /// Last-applied snapshot. Used to skip work when neither the
    /// bitmap, the pixel size, nor the scaling mode has changed
    /// (R8.5 — coalesce redundant updates).
    private var lastImage: CGImage?
    private var lastPixelSize: CGSize = .zero
    private var lastScalingMode: ScalingMode = .fill

    override init(frame frameRect: NSRect) {
        self.imageView = NSImageView(frame: frameRect)
        self.tiledView = TiledImageNSView(frame: frameRect)
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        // Start with the NSImageView strategy; the first `apply` call
        // may swap it out.
        addSubview(imageView)
        pinToBounds(imageView)
    }

    required init?(coder: NSCoder) {
        // Storyboards / NIBs aren't used in this app; a hard fail here
        // is intentional and surfaces wiring mistakes loudly.
        fatalError("ImageWallpaperHostView is not loadable from a coder")
    }

    /// Apply a fresh state snapshot. Caller is `ImageWallpaperView`'s
    /// `applyState(to:)`.
    func apply(
        image: CGImage?,
        pixelSize: CGSize,
        scalingMode: ScalingMode,
        isWindowVisible: Bool
    ) {
        let desiredStrategy: Strategy =
            (scalingMode == .fill || scalingMode == .tile) ? .tiled : .nsImageView

        // 1. Swap strategy if the scaling mode crossed the boundary.
        if desiredStrategy != currentStrategy {
            switch desiredStrategy {
            case .nsImageView:
                tiledView.removeFromSuperview()
                addSubview(imageView)
                pinToBounds(imageView)
            case .tiled:
                imageView.removeFromSuperview()
                addSubview(tiledView)
                pinToBounds(tiledView)
            }
            currentStrategy = desiredStrategy
        }

        // 2. Push the bitmap + parameters into whichever child is
        //    active.
        switch currentStrategy {
        case .nsImageView:
            // NSImageView holds a strong ref to the `NSImage`, which
            // in turn retains the `CGImage`. Setting `nil` releases it.
            if let cg = image {
                imageView.image = NSImage(cgImage: cg, size: .zero)
            } else {
                imageView.image = nil
            }
            imageView.imageScaling = nsScaling(for: scalingMode)
            imageView.imageAlignment = .alignCenter
            // Opaque black background behind letterbox / center pad.
            imageView.wantsLayer = true
            imageView.layer?.backgroundColor = NSColor.black.cgColor

        case .tiled:
            tiledView.cgImage = image
            tiledView.pixelSize = pixelSize
            tiledView.scalingMode = scalingMode
        }

        // 3. R8.5 — only request a redraw when the window is
        //    visible. While occluded we just stash the new state in
        //    the children; the next visibility flip will trigger a
        //    redraw via the view model's coalesced redraw counter
        //    (which the SwiftUI re-render path will observe).
        let stateChanged = (image !== lastImage)
            || (pixelSize != lastPixelSize)
            || (scalingMode != lastScalingMode)

        if stateChanged && isWindowVisible {
            switch currentStrategy {
            case .nsImageView: imageView.needsDisplay = true
            case .tiled:       tiledView.needsDisplay = true
            }
        }

        lastImage = image
        lastPixelSize = pixelSize
        lastScalingMode = scalingMode
    }

    /// Drop the strong references to the decoded bitmap held by both
    /// possible child views. Called from
    /// `ImageWallpaperView.dismantleNSView`.
    func releaseBitmap() {
        imageView.image = nil
        tiledView.cgImage = nil
        lastImage = nil
    }

    // MARK: - Helpers

    private func pinToBounds(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor),
            child.leadingAnchor.constraint(equalTo: leadingAnchor),
            child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func nsScaling(for mode: ScalingMode) -> NSImageScaling {
        switch mode {
        case .fit:     return .scaleProportionallyUpOrDown    // R5.4
        case .stretch: return .scaleAxesIndependently          // R5.5
        case .center:  return .scaleNone                       // R5.6
        case .fill, .tile:
            // These are routed to `TiledImageNSView`, never to
            // `NSImageView`. Returning `.scaleNone` is a safe default
            // for the unreachable case.
            return .scaleNone
        }
    }
}

// MARK: - Custom-drawn fill / tile view

/// Custom `NSView` used by `ImageWallpaperHostView` for the two
/// scaling modes that `NSImageView` cannot express directly:
///
/// - `.fill` (R5.3): aspect-preserving cover — image is drawn into
///   `Geometry.aspectFillRect` and overflow is clipped to `bounds`.
/// - `.tile` (R5.7): natural-pixel-size repetition — image is drawn
///   from the top-left in steps of `pixelSize` until `bounds` is
///   fully covered.
///
/// The view holds a `CGImage` directly (rather than an `NSImage`) so
/// the host view's `releaseBitmap()` can drop the reference cleanly
/// during dismantle.
final class TiledImageNSView: NSView {

    /// Bitmap to draw. Wrapped in a fresh `NSImage` per `draw(_:)`
    /// call; `NSImage.init(cgImage:size:)` is cheap and avoids
    /// accidentally pinning a stale `NSImage` reference across
    /// wallpaper swaps.
    var cgImage: CGImage? {
        didSet { needsDisplay = true }
    }

    /// Natural pixel dimensions of `cgImage`. Used as the tile step
    /// for `.tile` and as the unscaled image size for
    /// `Geometry.aspectFillRect` in `.fill` mode.
    var pixelSize: CGSize = .zero {
        didSet { needsDisplay = true }
    }

    /// Active layout mode. Only `.fill` and `.tile` are exercised
    /// here; the host view routes `.fit` / `.stretch` / `.center` to
    /// `NSImageView`.
    var scalingMode: ScalingMode = .fill {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool {
        // Standard AppKit coordinate space — origin at bottom-left.
        // `.tile` starts from top-left in *visible* terms; we account
        // for that explicitly when computing the start row.
        false
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("TiledImageNSView is not loadable from a coder")
    }

    override func draw(_ dirtyRect: NSRect) {
        // Black backdrop ensures any clipped or padding region paints
        // opaque even when the image hasn't loaded yet.
        NSColor.black.setFill()
        bounds.fill()

        guard
            let cg = cgImage,
            pixelSize.width > 0,
            pixelSize.height > 0,
            bounds.width > 0,
            bounds.height > 0
        else { return }

        let nsImage = NSImage(cgImage: cg, size: .zero)

        switch scalingMode {
        case .fill:
            // R5.3 — aspect-preserving cover. The aspect-fill rect
            // may extend beyond `bounds`; AppKit clips drawing to the
            // view's bounds automatically.
            let target = Geometry.aspectFillRect(
                imageSize: pixelSize,
                container: bounds
            )
            nsImage.draw(
                in: target,
                from: .zero,
                operation: .copy,
                fraction: 1.0,
                respectFlipped: true,
                hints: nil
            )

        case .tile:
            // R5.7 — repeat at natural pixel size starting at the
            // top-left. In AppKit's bottom-left coordinate space,
            // "top-left" means we step the y-axis from
            // `bounds.height` downward; we compute the first row
            // origin and walk down.
            let stepW = max(pixelSize.width, 1)
            let stepH = max(pixelSize.height, 1)

            // Number of rows needed so the first tile's top edge
            // aligns with `bounds.maxY`. `ceil` would also work; an
            // explicit Int conversion keeps the loop bounds simple.
            let rowCount = Int((bounds.height / stepH).rounded(.up)) + 1
            let colCount = Int((bounds.width / stepW).rounded(.up)) + 1

            for r in 0..<rowCount {
                // Top-left → bottom-right walk in visible terms.
                let yTop = bounds.maxY - CGFloat(r) * stepH
                let yBottom = yTop - stepH
                if yTop <= bounds.minY { break }

                for c in 0..<colCount {
                    let xLeft = bounds.minX + CGFloat(c) * stepW
                    if xLeft >= bounds.maxX { break }
                    let tile = NSRect(
                        x: xLeft,
                        y: yBottom,
                        width: stepW,
                        height: stepH
                    )
                    nsImage.draw(
                        in: tile,
                        from: .zero,
                        operation: .copy,
                        fraction: 1.0,
                        respectFlipped: true,
                        hints: nil
                    )
                }
            }

        case .fit, .stretch, .center:
            // Unreachable: the host view routes these modes to
            // `NSImageView` and never installs us.
            break
        }
    }
}
