//
//  ExplorerItemMenu.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/29.
//

import SwiftUI

struct ExplorerItemMenu: SubviewOfContentView {
    
    @ObservedObject var viewModel: ContentViewModel
    @ObservedObject var wallpaperViewModel: WallpaperViewModel
    
    var hoveredWallpaper: WEWallpaper
    
    init(contentViewModel viewModel: ContentViewModel, wallpaperViewModel: WallpaperViewModel, current hoveredWallpaper: WEWallpaper) {
        self.wallpaperViewModel = wallpaperViewModel
        self.viewModel = viewModel
        self.hoveredWallpaper = hoveredWallpaper
    }
    
    var body: some View {
        Group {
            Section {
                Button {
                    
                } label: {
                    Label("Add to Playlist", systemImage: "plus")
                }.disabled(true)
                Button {
                    viewModel.hoveredWallpaper = hoveredWallpaper
                    viewModel.isUnsubscribeConfirming = true
                } label: {
                    Label("Unsubscribe", systemImage: "xmark")
                }
                Button {
                    
                } label: {
                    Label("Add to Favorites", systemImage: "heart.fill")
                }.disabled(true)
            }
            
            Section {
                if let id = WorkshopItem.parseID(hoveredWallpaper.project.workshopid?.rawValue
                    ?? hoveredWallpaper.wallpaperDirectory.lastPathComponent),
                   let url = URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=" + id) {
                    Link(destination: url) { Label("Open in Workshop", systemImage: "cloud.fill") }
                }
                Menu("Related Wallpapers") {
                    Link(destination: URL(string: "https://github.com/haren724/wallpaper-player-mac")!) {
                        Label("Browse All By", systemImage: "person.fill")
                    }
                    Link(destination: URL(string: "https://github.com/haren724/wallpaper-player-mac")!) {
                        Label("Browse Presets", systemImage: "cloud.fill")
                    }
                }.disabled(true)
                Menu("Report & Block") {
                    Button(role: .destructive) {
                        
                    } label: {
                        Label("Report", systemImage: "exclamationmark.triangle.fill")
                    }
                    Button {
                        
                    } label: {
                        Label("Manage Blocklist", systemImage: "hand.raised.fill")
                    }
                }.disabled(true)
            }
            
            Section {
                Button {
                    
                } label: {
                    Label("Assign Hotkey", systemImage: "command.square")
                }.disabled(true)
                Button {
                    NSWorkspace.shared.selectFile(nil,
                                                  inFileViewerRootedAtPath: hoveredWallpaper.wallpaperDirectory.path(percentEncoded: false))
                } label: {
                    Label("Open in Finder", systemImage: "folder.badge.gearshape")
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }
}
