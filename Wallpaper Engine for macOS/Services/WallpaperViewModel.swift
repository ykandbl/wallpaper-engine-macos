//
//  WallpaperViewModel.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/14.
//

import SwiftUI

/// Provide Wallpaper Database for WallpaperView and ContentView etc.
class WallpaperViewModel: ObservableObject {
    /// `true` only while a Power Control `.stop` rule owns the runtime.
    /// WallpaperView removes its renderer subtree in this state so AVPlayer,
    /// WKWebView and decoded image resources can deallocate. Scene resources
    /// are also released eagerly by `suspendRendererResources()`.
    @Published private(set) var rendererResourcesSuspended = false

    /// Power Control projection consumed by WebWallpaperView. WebKit's
    /// public suspension API covers audio/video media; a `.stop` rule still
    /// removes the complete WKWebView through `rendererResourcesSuspended`.
    @Published var webPlaybackSuspended = false

    @Published var nextCurrentWallpaper: WEWallpaper =
    WEWallpaper.empty {
        willSet {
            if ["web", "application"].contains(newValue.project.type) {
                if let trustedWallpapers = UserDefaults.standard.array(forKey: "TrustedWallpapers") as? [String],
                   trustedWallpapers.contains(newValue.wallpaperDirectory.path(percentEncoded: false)) {
                    self.currentWallpaper = newValue
                } else {
                    AppDelegate.shared.contentViewModel.warningUnsafeWallpaperModal(which: newValue)
                }
            } else {
                self.currentWallpaper = newValue
            }
        }
    }
    
    @Published var currentWallpaper: WEWallpaper
    {
        didSet {
            let leftSceneRoute = oldValue.project.type.lowercased() == "scene"
                && currentWallpaper.project.type.lowercased() != "scene"
            // A scene-to-scene handoff keeps the old live slot (including its
            // audio) until the new scene's first GPU frame commits. Leaving the
            // scene route still releases the complete scene graph immediately.
            Task { @MainActor [weak self] in
                guard let self else { return }
                if leftSceneRoute,
                   self.currentWallpaper.project.type.lowercased() != "scene" {
                    let propertiesViewModel = AppDelegate.shared.propertiesViewModel
                    propertiesViewModel.unload()
                    propertiesViewModel.onValuesChanged = nil
                    self.sceneViewModel.unload()
                }
            }
            UserDefaults.standard.set(try! JSONEncoder().encode(currentWallpaper), forKey: "CurrentWallpaper")
        }
    }
    
    var lastPlayRate: Float = 1.0
    @Published public var playRate: Float = 1.0 {
        didSet {
            self.lastPlayRate = oldValue
        }
    }
    
    var lastPlayVolume: Float = 1.0
    @Published public var playVolume: Float = 1.0 {
        didSet {
            self.lastPlayVolume = oldValue
            // scene-audio-playback: forward mute state to scene audio manager.
            // StatusBar mute sets playVolume=0 directly without going through
            // PowerControlDispatcher, so we observe here as well.
            // Must dispatch to MainActor since sceneViewModel is @MainActor isolated.
            let muted = (playVolume == 0)
            Task { @MainActor [weak self] in
                self?.sceneViewModel.setAudioMuted(muted)
            }
        }
    }
    
    /// Most recent launch-time fallback notice. When non-nil this
    /// surfaces a localized `.fileMissing` message on the next
    /// user-visible UI event; cleared by the importer once shown.
    /// (R6.3 / R10.3 — the persisted bytes stay untouched, but the
    /// user still needs a one-shot notice that their image is gone.)
    @Published var pendingFileMissingNotice: String?

    /// Scene wallpaper view model (lazy-initialized on first scene wallpaper load).
    @MainActor lazy var sceneViewModel = SceneWallpaperViewModel()

    @MainActor
    func suspendRendererResources() {
        guard !rendererResourcesSuspended else { return }
        rendererResourcesSuspended = true
        if currentWallpaper.project.type.lowercased() == "scene" {
            sceneViewModel.unload()
        }
    }

    @MainActor
    func restoreRendererResources() {
        guard rendererResourcesSuspended else { return }
        // WallpaperView's suspended branch is removed and the active route
        // appears again. SceneWallpaperView's onAppear performs the reload;
        // the other routes recreate their producer view models.
        rendererResourcesSuspended = false
    }

    init() {
        // Diagnostic-only, non-persistent launch override. This allows a
        // renderer investigation to load a known local wallpaper without
        // rewriting the user's `CurrentWallpaper` preference.
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "-wallpaperOverridePath"),
           index + 1 < args.count {
            let directory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
            let projectURL = directory.appending(path: "project.json")
            if let data = try? Data(contentsOf: projectURL),
               let project = try? JSONDecoder().decode(WEProject.self, from: data) {
                currentWallpaper = WEWallpaper(using: project, where: directory)
                return
            }
        }

        // Capture the persisted bytes up-front so we can restore them
        // verbatim if the launch-time fallback fires (R6.3 — failures
        // must NOT overwrite `UserDefaults["CurrentWallpaper"]`).
        let persistedJSON = UserDefaults.standard.data(forKey: "CurrentWallpaper")

        // Decode the persisted entry (if any). On decode failure or
        // absence, fall through to the bundled placeholder.
        let decoded: WEWallpaper? = persistedJSON.flatMap {
            try? JSONDecoder().decode(WEWallpaper.self, from: $0)
        }

        let placeholder = WEWallpaper.empty

        guard let wallpaper = decoded else {
            currentWallpaper = placeholder
            return
        }

        // R10.3 / R6.3 — for image-type wallpapers, verify the
        // resolved file still exists. The decision is delegated to
        // the pure `WallpaperLaunchRecovery.decide(...)` helper so
        // every branch is exercisable from the SPM property-test
        // harness without instantiating `WallpaperViewModel` itself.
        let decision = WallpaperLaunchRecovery.decide(
            type: wallpaper.project.type,
            resolvedPath: wallpaper.resolvedURL.path,
            fileExists: { FileManager.default.fileExists(atPath: $0) }
        )

        switch decision {
        case .useWallpaper:
            currentWallpaper = wallpaper

        case .fallbackToPlaceholder(let missingPath):
            // Assigning to `currentWallpaper` fires the `didSet`
            // observer, which writes the new (placeholder) bytes to
            // `UserDefaults["CurrentWallpaper"]`. To honour R6.3
            // (failures must not overwrite the persisted entry) we
            // restore the original bytes immediately afterwards.
            currentWallpaper = placeholder
            if let persistedJSON {
                UserDefaults.standard.set(persistedJSON, forKey: "CurrentWallpaper")
            }
            // Surface a one-shot localized notice via the existing
            // alertImportModal flow. The actual presentation happens
            // on the next user-visible UI event (R10.3) — see
            // `applicationDidFinishLaunching` for the consumer.
            self.pendingFileMissingNotice = missingPath
        }
    }

    /// Reloads the current wallpaper with fresh quality settings from GlobalSettings.
    /// Called when the user changes quality settings in the Settings window and clicks "OK".
    @MainActor
    func reloadCurrentWallpaper() {
        guard !rendererResourcesSuspended, currentWallpaper.project.type.lowercased() == "scene" else { return }
        let assetsPath = AppDelegate.shared.globalSettingsViewModel.settings.weAssetsPath
        let assetsURL = assetsPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        sceneViewModel.load(
            wallpaperURL: currentWallpaper.wallpaperDirectory,
            engineAssetsURL: assetsURL,
            forceReload: true
        )
    }
}
