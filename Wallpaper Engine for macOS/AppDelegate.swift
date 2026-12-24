//
//  AppDelegate.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/6/6.
//

import Cocoa
import SwiftUI
import AVKit
import Metal
import WebKit

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    
    var settingsWindow: NSWindow!
    
    var mainWindowController: MainWindowController!
    
    var wallpaperWindow: NSWindow!
    
    var contentViewModel = ContentViewModel()
    var wallpaperViewModel = WallpaperViewModel()
    var globalSettingsViewModel = GlobalSettingsViewModel()
    var powerControlDispatcher: PowerControlDispatcher!

    // Wallpaper_Playlist (Task 10) — instance properties for the
    // playlist view-model and scheduler. Constructed in
    // `applicationWillFinishLaunching` AFTER `powerControlDispatcher`
    // so the scheduler can read the current power signal at
    // construction. Task 11 will add the
    // `playlistScheduler.applyLaunchAutoResumeIfNeeded()` invocation.
    var playlistLibraryViewModel: PlaylistLibraryViewModel!
    var playlistScheduler: PlaylistScheduler!

    /// Lazy-built dedicated window hosting `PlaylistManagerView`. Kept
    /// as an instance property so close → reopen reuses the same NSWindow
    /// and the user's selection / scroll state are preserved across
    /// appearances. Wired in `openPlaylistManagerWindow()`.
    var playlistManagerWindow: NSWindow!

    /// Wallpaper properties panel ViewModel (shared across panel open/close).
    @MainActor lazy var propertiesViewModel = WallpaperPropertiesViewModel()
    /// Dedicated window for the wallpaper properties panel.
    var propertiesWindow: NSWindow?

    /// Performance monitor menu bar item (Requirement 2.1–2.4).
    var menuBarMonitor: MenuBarMonitor?
    /// Core performance data sampler (shared across menu bar, settings panel, floating window).
    var performanceMonitor: PerformanceMonitor?
    /// Optional floating overlay window for performance metrics (Requirement 5.1–5.6).
    var floatingMonitorWindow: FloatingMonitorWindow?
    
    var importOpenPanel: NSOpenPanel!
    
    var eventHandler: Any?
    
    static var shared = AppDelegate()
    
    func applicationWillFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "-chainIsolation"),
           idx + 1 < args.count,
           let id = Int(args[idx + 1]) {
            SceneRenderer.chainIsolationOverrideId = id
        }
        if let idx = args.firstIndex(of: "-chainForceM1"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.chainForceM1Ids = Set(ids)
            }
        }
        if let idx = args.firstIndex(of: "-chainForceRedFragment"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.chainForceRedFragmentIds = Set(ids)
            }
        }
        if let idx = args.firstIndex(of: "-chainForceRedFragmentNdc"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.chainForceRedFragmentNdcIds = Set(ids)
            }
        }
        // Phase 0 diag (Round 6): skip set inverse of isolation — image
        // objects whose id is in this set are skipped in the draw loop.
        if let idx = args.firstIndex(of: "-chainSkipIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.chainSkipIds = Set(ids)
            }
        }
        if let idx = args.firstIndex(of: "-particleSkipIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.particleSkipIds = Set(ids)
            }
        }
        if let idx = args.firstIndex(of: "-pingPongBDumpIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.pingPongBDumpIds = Set(ids)
            }
        }
        if let idx = args.firstIndex(of: "-materialPassDumpIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.materialPassDumpIds = Set(ids)
            }
        }
        // Mainstream scene compatibility diagnostics:
        // -gpuProbeObjectIds <comma-separated-ids> captures a one-shot 16×16
        // statistical readback after every M2 material/effect/composite pass
        // for the selected objects. Default empty set has no GPU readbacks.
        if let idx = args.firstIndex(of: "-gpuProbeObjectIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.gpuProbeObjectIds = Set(ids)
            }
        }
        // Delay the one-shot GPU pass probe until a selected frame so dynamic
        // inputs such as audio spectra have time to reach a stable value.
        if let idx = args.firstIndex(of: "-gpuProbeMinimumFrame"),
           idx + 1 < args.count,
           let minimumFrame = Int(args[idx + 1]),
           minimumFrame > 0 {
            SceneRenderer.gpuProbeMinimumFrame = minimumFrame
        }
        // Permit named-FBO multi-pass execution for selected object ids while
        // retaining the production-wide safety guard for every other object.
        if let idx = args.firstIndex(of: "-multiPassEffectObjectIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.multiPassEffectObjectIds = Set(ids)
            }
        }
        if let idx = args.firstIndex(of: "-pingPongBPostMaterialDumpIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.pingPongBPostMaterialDumpIds = Set(ids)
            }
        }
        if args.contains("-sharedFBOWriteTrace") {
            SceneRenderer.sharedFBOWriteTraceEnabled = true
        }

        // Phase 0 diag (effect-material-shader-hlsl-fix Step 1.1 — Tag 8):
        // -scenePropertyDumpEnabled (no-arg toggle) emits one
        // [ScenePropertyDecodeDiag] line per parsed WEPropertyDescriptor
        // at `WEPropertyParser.parse(projectData:)` exit, surfacing
        // project.json::general.properties decoded values. See the
        // docstring on `WEPropertyParser.scenePropertyDumpEnabled` for the
        // historical tag name and the (g1)/(g2) elimination in
        // task 3.2 Step 1.0 (design.md §3.3 / §3.4). Default false → 0
        // overhead; per-load natural dedup (parse runs once per wallpaper
        // load via WallpaperPropertiesViewModel.load).
        if args.contains("-scenePropertyDumpEnabled") {
            WEPropertyParser.scenePropertyDumpEnabled = true
        }

        if args.contains("-visibilityResolveDumpEnabled") {
            SceneRenderer.visibilityResolveDumpEnabled = true
        }

        if args.contains("-colorResolveDumpEnabled") {
            SceneRenderer.colorResolveDumpEnabled = true
        }

        if let idx = args.firstIndex(of: "-userBindingDumpIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.userBindingDumpIds = Set(ids)
            }
        }

        if let idx = args.firstIndex(of: "-uniformBufferDumpIds"),
           idx + 1 < args.count {
            let ids = args[idx + 1]
                .split(separator: ",")
                .compactMap { Int($0) }
            if !ids.isEmpty {
                SceneRenderer.uniformBufferDumpIds = Set(ids)
            }
        }

        if let idx = args.firstIndex(of: "-shaderTranspileSourceDumpKey"),
           idx + 1 < args.count {
            let key = args[idx + 1]
            if !key.isEmpty {
                ShaderTranspiler.shaderTranspileSourceDumpKey = key
            }
        }

        // Fresh installations never walk the user's Documents folder.
        if ProcessInfo.processInfo.arguments.contains("--import-legacy-documents") {
            WallpaperLibrary.migrateLegacyDocumentsIfNeeded()
        }

        // 创建设置视窗
        setSettingsWindow()
        
        // 创建桌面壁纸视窗
        setWallpaperWindow()
        
        // 创建化左上角菜单栏
        setMainMenu()
        
        // 创建主视窗
        self.mainWindowController = MainWindowController()
        
        // 将外部输入传递到壁纸窗口
        AppDelegate.shared.setEventHandler()
        
        // R10.4 / Task 11 — instantiate the Power Control dispatcher
        // once `globalSettingsViewModel` and `wallpaperViewModel` are
        // both fully constructed. The dispatcher subscribes to
        // NSWorkspace / ProcessInfo / Combine signals and immediately
        // projects the persisted (or default) `powerControl` settings
        // onto the active wallpaper. `imageCore` is intentionally left
        // unwired in this iteration — `PowerControlBindings.apply`
        // treats `setOcclusionVisible == nil` as a no-op which is the
        // correct R11.5 / R11.6 behaviour for non-image dispatch.
        self.powerControlDispatcher = PowerControlDispatcher(
            globalSettings: self.globalSettingsViewModel,
            wallpaperVM: self.wallpaperViewModel,
            wallpaperWindow: self.wallpaperWindow
        )

        // Wallpaper_Playlist (Task 10) — construct the playlist VM
        // and scheduler after PowerControlDispatcher so the scheduler
        // can read the current power signal at construction.
        // `applyLaunchAutoResumeIfNeeded()` is invoked by Task 11.
        self.playlistLibraryViewModel = PlaylistLibraryViewModel(
            defaults: .standard,
            logVerbose: { [weak self] msg in
                if self?.globalSettingsViewModel.settings.logLevel == .verbose {
                    print(msg)
                }
            }
        )
        self.playlistScheduler = PlaylistScheduler(
            wallpaperViewModel: self.wallpaperViewModel,
            playlistLibraryViewModel: self.playlistLibraryViewModel,
            powerControlDispatcher: self.powerControlDispatcher,
            globalSettingsViewModel: self.globalSettingsViewModel
        )

        // R11.2 / R16.2 — honour `Playlist.advanced.autoResumeOnLaunch`.
        // Default behaviour (autoResumeOnLaunch == false) keeps the
        // scheduler in `.idle`, matching the pre-R16 launch contract.
        // When the user has flipped the toggle on the active playlist,
        // the scheduler transitions directly to `.running` (or a
        // priority-resolved pause substate when a power/focus signal
        // is already active).
        self.playlistScheduler.applyLaunchAutoResumeIfNeeded()
    }
    
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let dockMenu = NSMenu()
        dockMenu.items = [
            .init(title: String(localized: "Show Wallpaper Engine for macOS"),
                  action: #selector(openMainWindow),
                  keyEquivalent: "o"),
            .separator(),
            .init(title: String(localized: "Settings"),
                  action: #selector(openSettingsWindow),
                  keyEquivalent: ",")
        ]
        return dockMenu
    }
    
// MARK: - delegate methods
    func applicationDidFinishLaunching(_ notification: Notification) {
        saveCurrentWallpaper()
        AppDelegate.shared.setPlacehoderWallpaper(with: wallpaperViewModel.currentWallpaper)
        
        // 显示桌面壁纸
        self.wallpaperWindow.orderFront(nil)
        
        if globalSettingsViewModel.isFirstLaunch {
            self.mainWindowController.window.center()
            self.mainWindowController.window.makeKeyAndOrderFront(nil)
        }

        // Performance monitoring: create PerformanceMonitor and MenuBarMonitor.
        // The SceneRenderer may not exist yet (lazy), so we pass nil initially.
        // PerformanceMonitor holds a weak ref and gracefully handles nil renderer.
        let sceneVM = wallpaperViewModel.sceneViewModel
        let device = sceneVM.renderer?.mtkView?.device ?? MTLCreateSystemDefaultDevice()!
        let stageProfiler = sceneVM.renderer?.stageProfiler ?? StageProfiler()
        let monitor = PerformanceMonitor(
            renderer: sceneVM.renderer,
            device: device,
            stageProfiler: stageProfiler
        )
        monitor.startSampling()
        self.performanceMonitor = monitor

        let menuBar = MenuBarMonitor(monitor: monitor)
        menuBar.setup()
        self.menuBarMonitor = menuBar
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !self.mainWindowController.window.isVisible && !settingsWindow.isVisible {
            self.mainWindowController.window?.makeKeyAndOrderFront(nil)
        }
        
        return true
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        // Tear down performance monitoring
        menuBarMonitor?.teardown()
        performanceMonitor?.stopSampling()

        if let screen = NSScreen.main,
           let wallpaper = UserDefaults.standard.url(forKey: "OSWallpaper"),
           let current = NSWorkspace.shared.desktopImageURL(for: screen),
           current.deletingLastPathComponent().standardizedFileURL == WallpaperLibrary.snapshotDirectory.standardizedFileURL {
            try? NSWorkspace.shared.setDesktopImageURL(wallpaper, for: screen)
        }
        
        let cacheDirectory = WallpaperLibrary.snapshotDirectory
        do {
            let filesURL = try FileManager.default.contentsOfDirectory(at: cacheDirectory,
                                                                       includingPropertiesForKeys: nil,
                                                                       options: .skipsHiddenFiles)
            for url in filesURL {
                if url.lastPathComponent.hasPrefix("staticWP_") && url.pathExtension == "tiff" {
                    try FileManager.default.removeItem(at: url)
                }
            }
        } catch {
            print(error)
        }
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

// MARK: - misc methods
    @objc func openSettingsWindow() {
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow.center()
        self.settingsWindow.makeKeyAndOrderFront(nil)
    }
    
    @objc func openMainWindow() {
        self.mainWindowController.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// `Window > Playlist Manager` (⇧⌘2) — opens the dedicated
    /// playlist management window. Lazy-builds the NSWindow on first
    /// invocation; subsequent calls simply re-key the existing window.
    /// `isReleasedWhenClosed = false` so closing only hides it, allowing
    /// the user to reopen with state intact.
    @objc func openPlaylistManagerWindow() {
        if playlistManagerWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = String(localized: "Playlist Manager")
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 720, height: 480)
            win.center()
            win.delegate = self
            win.contentView = NSHostingView(rootView:
                PlaylistManagerView(
                    libraryViewModel: self.playlistLibraryViewModel,
                    scheduler: self.playlistScheduler
                )
            )
            playlistManagerWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        playlistManagerWindow.makeKeyAndOrderFront(nil)
    }
    
    @MainActor @objc func toggleFilter() {
        self.contentViewModel.isFilterReveal.toggle()
    }
    
// MARK: Set Settings Window
    func setSettingsWindow() {
        self.settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        self.settingsWindow.title = "Settings"
        self.settingsWindow.isReleasedWhenClosed = false
        self.settingsWindow.toolbarStyle = .preference
        
        self.settingsWindow.delegate = self
        
        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.delegate = self
        
        toolbar.selectedItemIdentifier = SettingsToolbarIdentifiers.performance
        
        self.settingsWindow.toolbar = toolbar
        self.settingsWindow.contentView = NSHostingView(rootView: SettingsView().environmentObject(self.globalSettingsViewModel))
    }
    
// MARK: Set Wallpaper Window - Most efforts
    func setWallpaperWindow() {
        self.wallpaperWindow = NSWindow()
        
        self.wallpaperWindow.styleMask = [.borderless, .fullSizeContentView]
        self.wallpaperWindow.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)))
        self.wallpaperWindow.collectionBehavior = .stationary
        
        self.wallpaperWindow.setFrame(NSScreen.main!.frame, display: true)
        self.wallpaperWindow.isMovable = false
        self.wallpaperWindow.titlebarAppearsTransparent = true
        self.wallpaperWindow.titleVisibility = .hidden
        self.wallpaperWindow.canHide = false
        self.wallpaperWindow.canBecomeVisibleWithoutLogin = true
        self.wallpaperWindow.isReleasedWhenClosed = false
        
        self.wallpaperWindow.contentView = NSHostingView(rootView:
            WallpaperView(viewModel: self.wallpaperViewModel)
        )
    }
    
    func windowWillClose(_ notification: Notification) {
        globalSettingsViewModel.reset()
        // Settings sliders may preview renderer-only values before the user
        // commits them. Reapply the persisted value on every close so Cancel,
        // Escape, and the title-bar close button all roll the preview back.
        wallpaperViewModel.sceneViewModel.setAudioInputVolumePercent(
            globalSettingsViewModel.settings.resolvedAudioInputVolumePercent
        )
    }
    
    func setEventHandler() {
        self.eventHandler = NSEvent.addGlobalMonitorForEvents(matching: .any) { [weak self] event in
            guard let self,
                  let frontmostApplication = NSWorkspace.shared.frontmostApplication,
                  frontmostApplication.bundleIdentifier == "com.apple.finder" else {
                return
            }

            switch event.type {
            case .leftMouseDown:
                let point = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.wallpaperViewModel.sceneViewModel.handleCursorDown(
                        at: point
                    )
                }
            case .leftMouseUp:
                let point = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.wallpaperViewModel.sceneViewModel.handleCursorUp(
                        at: point
                    )
                }
            case .mouseMoved, .leftMouseDragged:
                let point = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.wallpaperViewModel.sceneViewModel.handleCursorMoved(
                        at: point
                    )
                }
            default:
                break
            }

            // contentView.subviews.first -> SwiftUIView.subviews.first -> WKWebView
            if let webview = self.wallpaperWindow.contentView?.subviews.first?.subviews.first,
               webview is WKWebView {
                switch event.type {
                case .scrollWheel:
                    webview.scrollWheel(with: event)
                case .mouseMoved:
                    webview.mouseMoved(with: event)
                case .mouseEntered:
                    webview.mouseEntered(with: event)
                case .mouseExited:
                    webview.mouseExited(with: event)

                case .leftMouseUp:
                    fallthrough
                case .rightMouseUp:
                    webview.mouseUp(with: event)
                    
                case .leftMouseDown:
                    webview.mouseDown(with: event)
    //            case .rightMouseDown:
    //                view?.mouseDown(with: event)
                    
                case .leftMouseDragged:
                    fallthrough
                case .rightMouseDragged:
                    webview.mouseDragged(with: event)
                    
                default:
                    break
                }
            }
        }
    }
    
    func saveCurrentWallpaper() {
        guard let screen = NSScreen.main,
              let wallpaper = NSWorkspace.shared.desktopImageURL(for: screen),
              !wallpaper.lastPathComponent.hasPrefix("staticWP_") else { return }
        UserDefaults.standard.set(wallpaper, forKey: "OSWallpaper")
    }
    
    func setPlacehoderWallpaper(with wallpaper: WEWallpaper) {
        switch wallpaper.project.type {
        case "video":
            let asset = AVAsset(url: wallpaper.wallpaperDirectory.appending(component: wallpaper.project.file))
            let imageGenerator = AVAssetImageGenerator(asset: asset)
            imageGenerator.appliesPreferredTrackTransform = true
            
            let time = CMTimeMake(value: 1, timescale: 1) // 第一帧的时间
            imageGenerator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, _, error in
                if let error = error {
                    print(error)
                } else if let cgImage = cgImage {
                    let nsImage = NSImage(cgImage: cgImage, size: .zero)
                    if let data = nsImage.tiffRepresentation {
                        do {
                            let url = WallpaperLibrary.snapshotDirectory.appending(path: "staticWP_\(wallpaper.wallpaperDirectory.hashValue).tiff")
                            try data.write(to: url, options: .atomic)
                            try NSWorkspace.shared.setDesktopImageURL(url, for: .main!)
                        } catch {
                            print(error)
                        }
                    }
                }
            }
        default:
            return
        }
    }
}

enum SettingsToolbarIdentifiers {
    static let performance = NSToolbarItem.Identifier(rawValue: "performance")
    static let general = NSToolbarItem.Identifier(rawValue: "general")
    static let plugins = NSToolbarItem.Identifier(rawValue: "plugins")
    static let about = NSToolbarItem.Identifier(rawValue: "about")
}
