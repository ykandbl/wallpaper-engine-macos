//
//  MainWindowController.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/8.
//

import Cocoa
import SwiftUI

private final class TransitionAwareMainWindow: NSWindow {
    var willMiniaturize: (() -> Void)?
    var willDeminiaturize: (() -> Void)?
    var willToggleFullScreen: (() -> Void)?
    var willChangeKeyStatus: (() -> Void)?

    override func becomeKey() {
        willChangeKeyStatus?()
        super.becomeKey()
    }

    override func resignKey() {
        willChangeKeyStatus?()
        super.resignKey()
    }

    override func miniaturize(_ sender: Any?) {
        if !isMiniaturized {
            willMiniaturize?()
        }
        super.miniaturize(sender)
    }

    override func deminiaturize(_ sender: Any?) {
        if isMiniaturized {
            willDeminiaturize?()
        }
        super.deminiaturize(sender)
    }

    override func toggleFullScreen(_ sender: Any?) {
        willToggleFullScreen?()
        super.toggleFullScreen(sender)
    }
}

class MainWindowController: NSWindowController, NSWindowDelegate {
    private var miniaturizeTransitionActive = false
    private var fullScreenTransitionActive = false
    private var focusTransitionActive = false
    private var focusTransitionGeneration: UInt64 = 0
    private var focusTransitionEndTask: Task<Void, Never>?

    override var window: NSWindow! {
        get {
            return super.window
        }
        set {
            super.window = newValue
        }
    }
    
    override init(window: NSWindow?) {
        let mainWindow = TransitionAwareMainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: mainWindow)
        mainWindow.willMiniaturize = { [weak self] in
            self?.beginMiniaturizeTransitionRendering()
        }
        mainWindow.willDeminiaturize = { [weak self] in
            self?.beginMiniaturizeTransitionRendering()
        }
        mainWindow.willToggleFullScreen = { [weak self] in
            self?.beginFullScreenTransitionRendering()
        }
        mainWindow.willChangeKeyStatus = { [weak self] in
            self?.beginFocusTransitionRendering()
        }
        self.window.delegate = self
        self.window.isReleasedWhenClosed = false
        self.window.title = "Wallpaper Engine for macOS \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as! String)"
        self.window.titlebarAppearsTransparent = true
        self.window.setFrameAutosaveName("MainWindow")
        self.window.isMovableByWindowBackground = true
        self.window.contentView = NSHostingView(rootView: ContentView(
                viewModel: AppDelegate.shared.contentViewModel,
                wallpaperViewModel: AppDelegate.shared.wallpaperViewModel
            ).environmentObject(AppDelegate.shared.globalSettingsViewModel)
        )
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func windowDidLoad() {
        super.windowDidLoad()
    }
    
    func windowWillClose(_ notification: Notification) {
        AppDelegate.shared.contentViewModel.isStaging = false
    }
    
    func windowDidResignKey(_ notification: Notification) {
//        if !AppDelegate.shared.contentViewModel.isDisplaySettingsReveal {
//            AppDelegate.shared.contentViewModel.isStaging = false
//        }
    }
    
    func windowDidResignMain(_ notification: Notification) {
//        AppDelegate.shared.contentViewModel.isStaging = false
    }
    
    func windowDidBecomeKey(_ notification: Notification) {
        DispatchQueue.main.async {
            withAnimation {
                AppDelegate.shared.contentViewModel.isStaging = true
            }
        }
    }

    func windowWillMiniaturize(_ notification: Notification) {
        beginMiniaturizeTransitionRendering()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        endMiniaturizeTransitionRendering()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        endMiniaturizeTransitionRendering()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        beginFullScreenTransitionRendering()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        endFullScreenTransitionRendering()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        endFullScreenTransitionRendering()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        beginFullScreenTransitionRendering()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        endFullScreenTransitionRendering()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        endFullScreenTransitionRendering()
    }

    private func beginMiniaturizeTransitionRendering() {
        guard !miniaturizeTransitionActive else { return }
        miniaturizeTransitionActive = true
        beginSystemWindowTransitionRendering()
    }

    private func endMiniaturizeTransitionRendering() {
        guard miniaturizeTransitionActive else { return }
        miniaturizeTransitionActive = false
        endSystemWindowTransitionRendering()
    }

    private func beginFullScreenTransitionRendering() {
        guard !fullScreenTransitionActive else { return }
        fullScreenTransitionActive = true
        beginSystemWindowTransitionRendering()
    }

    private func endFullScreenTransitionRendering() {
        guard fullScreenTransitionActive else { return }
        fullScreenTransitionActive = false
        endSystemWindowTransitionRendering()
    }

    /// SwiftUI/AppKit may do a short burst of main-actor layout when the main
    /// window gains or loses key status. Protect the desktop renderer across
    /// that burst and debounce rapid app-to-app focus changes into one bounded
    /// transition. This changes no steady-state rendering rate.
    private func beginFocusTransitionRendering() {
        focusTransitionGeneration &+= 1
        let generation = focusTransitionGeneration
        focusTransitionEndTask?.cancel()
        if !focusTransitionActive {
            focusTransitionActive = true
            beginSystemWindowTransitionRendering()
        }

        focusTransitionEndTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
            guard let self,
                  self.focusTransitionActive,
                  self.focusTransitionGeneration == generation else { return }
            self.focusTransitionEndTask = nil
            self.focusTransitionActive = false
            self.endSystemWindowTransitionRendering()
        }
    }

    private func beginSystemWindowTransitionRendering() {
        AppDelegate.shared.wallpaperViewModel.sceneViewModel
            .beginSystemWindowTransitionRendering()
    }

    private func endSystemWindowTransitionRendering() {
        AppDelegate.shared.wallpaperViewModel.sceneViewModel
            .endSystemWindowTransitionRendering()
    }
}
