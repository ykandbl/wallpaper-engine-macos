//
//  VideoWallpaperViewModel.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/14.
//

import AVKit
import SwiftUI

class VideoWallpaperViewModel: ObservableObject {
    var currentWallpaper: WEWallpaper {
        willSet {
            self.player.replaceCurrentItem(with: AVPlayerItem(url: newValue.wallpaperDirectory.appending(path: newValue.project.file)))
        }
    }
    
    var playRate: Float = 0 {
        willSet {
            self.player.rate = newValue
        }
    }
    
    var playVolume: Float = 0 {
        willSet {
            self.player.volume = newValue
        }
    }
    
    var player = AVPlayer()
    
    init(wallpaper currentWallpaper: WEWallpaper) {
        self.currentWallpaper = currentWallpaper
        self.player = AVPlayer(url: currentWallpaper.wallpaperDirectory.appending(path: currentWallpaper.project.file))
        NotificationCenter.default.addObserver(self, selector: #selector(playerDidFinishPlaying(_:)), name: .AVPlayerItemDidPlayToEndTime, object: nil)
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
    
    @objc private func playerDidFinishPlaying(_ notification: Notification) {
        self.player.seek(to: CMTime.zero)
        self.player.rate = self.playRate
    }
}
