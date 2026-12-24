//
//  WallpaperExplorer.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/15.
//

import SwiftUI

struct WallpaperExplorer: SubviewOfContentView {
    @ObservedObject var viewModel: ContentViewModel
    @ObservedObject var wallpaperViewModel: WallpaperViewModel
    
    init(contentViewModel viewModel: ContentViewModel, wallpaperViewModel: WallpaperViewModel) {
        self.viewModel = viewModel
        self.wallpaperViewModel = wallpaperViewModel
    }
    
    var body: some View {
        let wallpapers = viewModel.visibleWallpapers
        VStack(alignment: .leading, spacing: 8) {
            if !viewModel.wallpapers.isEmpty {
                Text("Showing \(wallpapers.count) of \(viewModel.wallpapers.count) wallpapers")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if viewModel.libraryLoadState == .failed && !viewModel.wallpapers.isEmpty {
                HStack {
                    Label("Could Not Refresh Library", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Button("Retry") { viewModel.refresh() }
                }
                .font(.caption)
            }

            if wallpapers.isEmpty {
                emptyLibraryContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: viewModel.explorerIconSize,
                                                           maximum: viewModel.explorerIconSize * 2))],
                              alignment: .leading) {
                        ForEach(wallpapers, id: \.wallpaperDirectory) { wallpaper in
                            ExplorerItem(
                                wallpaper: wallpaper,
                                isCurrent: wallpaper.wallpaperDirectory == wallpaperViewModel.currentWallpaper.wallpaperDirectory
                            ) {
                                wallpaperViewModel.nextCurrentWallpaper = wallpaper
                            }
                            .contextMenu {
                                ExplorerItemMenu(contentViewModel: viewModel, wallpaperViewModel: wallpaperViewModel, current: wallpaper)
                                ExplorerGlobalMenu(contentViewModel: viewModel, wallpaperViewModel: wallpaperViewModel)
                            }
                        }
                    }
                    .padding(2)
                    .padding(.trailing)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyLibraryContent: some View {
        if viewModel.libraryLoadState == .loading {
            ProgressView("Loading Wallpapers…")
        } else if viewModel.libraryLoadState == .failed && viewModel.wallpapers.isEmpty {
            emptyState("Could Not Refresh Library", icon: "exclamationmark.circle") {
                Button("Retry") { viewModel.refresh() }
            }
        } else if viewModel.wallpapers.isEmpty {
            emptyState("No Installed Wallpapers", icon: "photo.on.rectangle.angled") {
                Button("Wallpaper from Folder") { AppDelegate.shared.openImportFromFolderPanel() }
                Button("Import Image File") { AppDelegate.shared.openImportImageFilePanel() }
            }
        } else {
            emptyState("No Matching Wallpapers", icon: "magnifyingglass") {
                if !viewModel.wallpaperSearchQuery.isEmpty {
                    Button("Clear Search") { viewModel.searchText = "" }
                }
                Button("Reset Filters") { viewModel.reset() }
            }
        }
    }

    private func emptyState<Actions: View>(
        _ title: LocalizedStringKey,
        icon: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            HStack { actions() }
                .buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
        .padding(16)
    }
}
