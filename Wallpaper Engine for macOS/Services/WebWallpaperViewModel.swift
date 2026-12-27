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
    private weak var displayedWebView: WKWebView?

    @objc private func refreshSnapshot() {
        guard let webView = displayedWebView,
              AppDelegate.shared.globalSettingsViewModel.settings.adjustMenuBarTint else { return }
        let wallpaper = currentWallpaper
        webView.takeSnapshot(with: nil) { [weak self, weak webView] image, _ in
            guard let self, let webView, self.displayedWebView === webView, let image else { return }
            AppDelegate.shared.applyDesktopSnapshot(image, for: wallpaper)
        }
    }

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
        
        displayedWebView = webView
        NotificationCenter.default.removeObserver(self, name: .refreshWebDesktopSnapshot, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshSnapshot),
                                               name: .refreshWebDesktopSnapshot, object: nil)
        refreshSnapshot()
    }
}

extension Notification.Name {
    static let refreshWebDesktopSnapshot = Notification.Name("RefreshWebDesktopSnapshot")
}
