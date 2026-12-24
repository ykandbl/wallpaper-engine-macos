//
//  Status.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/8.
//

import Cocoa

extension AppDelegate {
    @objc func mute() {
        switch self.wallpaperViewModel.currentWallpaper.project.type.lowercased() {
        case "video":
            self.wallpaperViewModel.playVolume = 0
        default:
            return
        }
    }
    
    @objc func unmute() {
        switch self.wallpaperViewModel.currentWallpaper.project.type.lowercased() {
        case "video":
            self.wallpaperViewModel.playVolume = self.wallpaperViewModel.lastPlayVolume == 0 ? 1 : self.wallpaperViewModel.lastPlayVolume
        default:
            return
        }
    }
    
    @objc func pause() {
        switch self.wallpaperViewModel.currentWallpaper.project.type.lowercased() {
        case "video":
            self.wallpaperViewModel.playRate = 0
        default:
            return
        }
    }
    
    @objc func resume() {
        switch self.wallpaperViewModel.currentWallpaper.project.type.lowercased() {
        case "video":
            self.wallpaperViewModel.playRate = self.wallpaperViewModel.lastPlayRate == 0 ? 1 : self.wallpaperViewModel.lastPlayRate
        default:
            return
        }
    }
    
    @objc func takeScreenshot() {
        try! Process.run(URL(filePath: "/usr/sbin/screencapture"), arguments: ["-Cmup", "~/Picturesscreenshot.png"])
    }
    
    @objc func browseWorkshop() {
        // Change tab selection to `Workshop`
        self.contentViewModel.topTabBarSelection = 2
        openMainWindow()
    }
    
    @objc func openSupportWebpage() {
        NSWorkspace.shared.open(URL(string: "https://github.com/haren724/wallpaper-player-mac/wiki")!)
    }
    
    func setStatusMenu() {
        // Removed — the old gear-icon status item is replaced by
        // MenuBarMonitor (performance-monitor-ui spec).
    }
}
