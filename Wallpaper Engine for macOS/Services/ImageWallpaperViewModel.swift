//
//  ImageWallpaperViewModel.swift
//  Wallpaper Engine for macOS
//
//  AppKit-flavoured wrapper around `ImageWallpaperViewModelCore`. Owns
//  the `WEWallpaper` reference, computes the decode threshold from
//  `NSScreen.main`, and forwards AppKit / NSWorkspace / NSWindow
//  notifications into the Core. Exists as a separate file because the
//  Core is linked into the SPM property-test harness (which cannot
//  import AppKit), while this file is Xcode-only.
//
//  Validates: Requirements R5.8, R5.9, R7.3, R8.3, R8.4, R8.5, R8.6,
//  R9.1, R10.4
//

import AppKit
import Combine

@MainActor
final class ImageWallpaperViewModel: ObservableObject {

    /// Foundation-only core that owns the decode pipeline,
    /// scaling-mode persistence, and the redraw-counter test seam.
    let core: ImageWallpaperViewModelCore

    /// Currently active `WEWallpaper`. Tracked so SwiftUI bindings
    /// against `wallpaperViewModel.currentWallpaper` keep working
    /// without needing to import the SwiftUI-flavoured schema into
    /// the Core.
    private(set) var currentWallpaper: WEWallpaper

    private var cancellables: Set<AnyCancellable> = []
    private var occlusionToken: NSObjectProtocol?
    private var screenParamsToken: NSObjectProtocol?
    private var didWakeToken: NSObjectProtocol?

    init(wallpaper: WEWallpaper) {
        self.currentWallpaper = wallpaper
        let threshold = Self.computeThreshold()
        self.core = ImageWallpaperViewModelCore(
            resolvedURL: wallpaper.resolvedURL,
            directoryPath: wallpaper.wallpaperDirectory.path,
            threshold: threshold
        )

        // Republish the core's `objectWillChange` so existing SwiftUI
        // observers of this wrapper see the same change events.
        core.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // R7.3 — re-layout on screen parameter changes. Posted on
        // resolution change, display reconfiguration, and similar.
        screenParamsToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.core.screenParametersDidChange()
            }
        }

        // R9.1 — wake from sleep. NSWorkspace's notification center,
        // not NSApplication's.
        didWakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.core.screenParametersDidChange()
            }
        }

        // R8.5 — occlusion gating. The wallpaper window is created in
        // AppDelegate.applicationWillFinishLaunching before any
        // wallpaper view model is constructed, so the lookup here is
        // expected to succeed in production. In test contexts where
        // AppDelegate.shared.wallpaperWindow is nil, the wrapper
        // simply does not subscribe and the Core stays in its default
        // visible-true state.
        if let window = AppDelegate.shared.wallpaperWindow {
            occlusionToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] note in
                guard
                    let self,
                    let win = note.object as? NSWindow
                else { return }
                let visible = win.occlusionState.contains(.visible)
                Task { @MainActor [weak self] in
                    self?.core.setOcclusionVisible(visible)
                }
            }
        }
    }

    deinit {
        for token in [occlusionToken, screenParamsToken] {
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        if let didWakeToken {
            NSWorkspace.shared.notificationCenter.removeObserver(didWakeToken)
        }
    }

    /// Switch to a new wallpaper, forwarding to the Core which cancels
    /// any in-flight decode and starts a fresh one.
    func setWallpaper(_ wallpaper: WEWallpaper) {
        currentWallpaper = wallpaper
        core.setWallpaper(
            resolvedURL: wallpaper.resolvedURL,
            directoryPath: wallpaper.wallpaperDirectory.path
        )
    }

    /// Compute the longer-side threshold used by `ImageLoader` for the
    /// thumbnail-vs-full-resolution decode branch. Mirrors the formula
    /// from "Multi-Display & HiDPI" in the design.
    static func computeThreshold() -> Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 1.0
        let frame = NSScreen.main?.frame
            ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let longerSide = Int(max(frame.width, frame.height) * scale)
        return min(8192, max(longerSide, 256))
    }
}
