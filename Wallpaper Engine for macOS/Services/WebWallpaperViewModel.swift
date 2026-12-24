//
//  WebWallpaperViewModel.swift
//  Wallpaper Engine for macOS
//
//  Created by Toby on 2023/8/28.
//

import WebKit
import SwiftUI
import os

class WebWallpaperViewModel: NSObject, ObservableObject, WKNavigationDelegate {
    private static let logger = Logger(
        subsystem: "org.openwallpaperengine.mac",
        category: "WebWallpaper"
    )

    var currentWallpaper: WEWallpaper
    private var mediaSuspended = false
    
    var fileUrl: URL {
        currentWallpaper.wallpaperDirectory.appending(path: currentWallpaper.project.file)
    }
    
    var readAccessURL: URL {
        currentWallpaper.wallpaperDirectory
    }
    
    init(wallpaper: WEWallpaper) {
        self.currentWallpaper = wallpaper
        super.init()
    }

    func setMediaSuspended(_ suspended: Bool, in webView: WKWebView) {
        guard suspended != mediaSuspended else { return }
        mediaSuspended = suspended
        webView.setAllMediaPlaybackSuspended(
            suspended,
            completionHandler: nil
        )
    }
    
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let javascriptStyle = "var css = '*{-webkit-touch-callout:none;-webkit-user-select:none}'; var head = document.head || document.getElementsByTagName('head')[0]; var style = document.createElement('style'); style.type = 'text/css'; style.appendChild(document.createTextNode(css)); head.appendChild(style);"
        webView.evaluateJavaScript(javascriptStyle, completionHandler: nil)
        
        if AppDelegate.shared.globalSettingsViewModel.settings.adjustMenuBarTint {
            webView.takeSnapshot(with: nil) { [weak self] nsImage, error in
                guard let self = self else { return }
                if let data = nsImage?.tiffRepresentation {
                    do {
                        let url = WallpaperLibrary.snapshotDirectory.appending(path: "staticWP_\(self.currentWallpaper.wallpaperDirectory.hashValue).tiff")
                        try data.write(to: url, options: .atomic)
                        try NSWorkspace.shared.setDesktopImageURL(url, for: .main!)
                    } catch {
                        Self.logger.error(
                            "Failed to update desktop snapshot: \(error.localizedDescription, privacy: .private)"
                        )
                    }
                }
            }
        }
    }
}
