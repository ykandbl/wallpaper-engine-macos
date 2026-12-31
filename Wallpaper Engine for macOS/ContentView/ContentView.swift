//
//  ContentView.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/6/5.
//

import SwiftUI

protocol SubviewOfContentView: View {
    var viewModel: ContentViewModel { get set }
    
//    init(contentViewModel viewModel: ContentViewModel)
}

struct ContentView: View {
    @EnvironmentObject var globalSettingsViewModel: GlobalSettingsViewModel
    
    @ObservedObject var viewModel: ContentViewModel
    
    @ObservedObject var wallpaperViewModel: WallpaperViewModel
    
    @ObservedObject private var workshop = AppDelegate.shared.workshop
    @State var isDropTargeted = false
    @State var isParseFinished = false
    @State var isFilterReveal = true
    
    @State var isDockIconHidden = false
    
    @State var project: WEProject!
    @State var projectUrl: URL!
    @State var greet: String = "Hello, world!"
    
    var body: some View {
        ZStack {
            HSplitView {
                if viewModel.isStaging {
                    VStack(spacing: 5) {
                        TopTabBar(contentViewModel: viewModel)
                        switch viewModel.topTabBarSelection {
                        case 0:
                            ExplorerTopBar(contentViewModel: viewModel)
                                .environmentObject(globalSettingsViewModel)
                            HStack(spacing: 0) {
                                HStack(spacing: 0) {
                                    // MARK: Filter Results
                                    FilterResults(viewModel: viewModel)
                                }
                                .frame(width: viewModel.isFilterReveal ? 225 : 0)
                                .opacity(viewModel.isFilterReveal ? 1 : 0)
                                .animation(.spring(), value: viewModel.isFilterReveal)
                                
                                WallpaperExplorer(contentViewModel: viewModel, wallpaperViewModel: wallpaperViewModel)
                                .onDrop(of: [.fileURL], delegate: viewModel)
                                .contextMenu {
                                    ExplorerGlobalMenu(contentViewModel: viewModel, wallpaperViewModel: wallpaperViewModel)
                                }
                                .padding(.leading, viewModel.isFilterReveal ? 10 : 0)
                            }
                            .animation(.default, value: viewModel.isFilterReveal)
                        case 1:
                            WallpaperDiscover()
                        case 2:
                            WorkshopView(model: workshop, library: viewModel, player: wallpaperViewModel)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        default:
                            fatalError()
                        }
                        ExplorerBottomBar(
                            libraryViewModel: AppDelegate.shared.playlistLibraryViewModel,
                            scheduler: AppDelegate.shared.playlistScheduler
                        )
                    }
                    .padding()
                    if viewModel.topTabBarSelection != 2 ||
                        viewModel.showsWorkshopDetails(for: wallpaperViewModel.currentWallpaper) {
                        WallpaperPreview(contentViewModel: viewModel, wallpaperViewModel: wallpaperViewModel)
                            // The preview contains a fixed 280pt thumbnail and
                            // several controls that cannot meaningfully collapse
                            // below that width. Giving the HSplitView a lower
                            // bound prevents transient negative child frames
                            // during divider/window animations.
                            .frame(minWidth: 280, maxWidth: 320)
                            .id(wallpaperViewModel.currentWallpaper.wallpaperDirectory.standardizedFileURL.path)
                    }
                }
            }
            .opacity(viewModel.isStaging ? 1 : 0)
            .blur(radius: viewModel.isStaging ? 0 : 2.0)
            
            // indicate that this view is initializing
            if !viewModel.isStaging {
                HStack(spacing: 20) {
                    Text("Power Saving Mode, Sleeping...")
                        .font(.largeTitle)
                }
            }
        }
        .confirmationDialog("Unsubscribe Confirmation",
                            isPresented: $viewModel.isUnsubscribeConfirming,
                            presenting: viewModel.hoveredWallpaper) { wallpaper in
            Button("Move to Trash") {
                Task { await viewModel.removeWallpaper(wallpaper, toTrash: true, player: wallpaperViewModel) }
            }
            Button("Delete Immediately", role: .destructive) {
                Task { await viewModel.removeWallpaper(wallpaper, toTrash: false, player: wallpaperViewModel) }
            }
            Button("Cancel", role: .cancel) { viewModel.hoveredWallpaper = nil }
        } message: { wallpaper in
            Text(verbatim: wallpaper.project.title)
        }
        .alert("Could not remove wallpaper", isPresented: Binding(
            get: { viewModel.removalError != nil },
            set: { if !$0 { viewModel.removalError = nil } }
        )) {
            Button("OK") { viewModel.removalError = nil }
        } message: {
            Text(viewModel.removalError ?? "")
        }
        .alert(isPresented: $viewModel.importAlertPresented, error: viewModel.importAlertError) {
            
        }
        .sheet(isPresented: $globalSettingsViewModel.isFirstLaunch) {
            FirstLaunchView()
                .environmentObject(globalSettingsViewModel)
        }
        .sheet(isPresented: $viewModel.isDisplaySettingsReveal) {
            DisplaySettings(viewModel: viewModel)
                .padding()
                .frame(width: 520, height: 450)
        }
        .sheet(isPresented: $viewModel.isUnsafeWallpaperWarningPresented) {
            UnsafeWallpaper(wallpaper: wallpaperViewModel.nextCurrentWallpaper)
                .frame(width: 600, height: 300)
        }
        .frame(minWidth: 1000, minHeight: 640, idealHeight: 800)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(viewModel: .init(isStaging: true), wallpaperViewModel: .init())
            .environmentObject(GlobalSettingsViewModel())
    }
}
