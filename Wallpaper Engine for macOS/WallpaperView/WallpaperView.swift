//
//  WallpaperView.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/6/5.
//

import Cocoa
import SwiftUI

/// Routes the active wallpaper to the appropriate renderer based on
/// `project.type`. Non-scene renderers are re-identified by wallpaper path so
/// their resources are released on replacement. The scene host deliberately
/// keeps a stable identity: its view model owns a live active/pending Metal
/// handoff and retires the old renderer only after the new first GPU frame.
///
/// Validates: Requirements R4.1, R4.2, R4.3, R4.4, R11.4, R15.1
struct WallpaperView: View {
    @ObservedObject var viewModel: WallpaperViewModel

    var body: some View {
        ZStack {
            if viewModel.rendererResourcesSuspended {
                Color.black
            } else {
                switch viewModel.currentWallpaper.project.type.lowercased() {
                case "empty":
                    LinearGradient(colors: [Color(red: 0.08, green: 0.12, blue: 0.30),
                                            Color(red: 0.12, green: 0.36, blue: 0.52)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                case "video":
                    VideoWallpaperView(wallpaperViewModel: viewModel)
                case "scene":
                    SceneWallpaperView(viewModel: viewModel.sceneViewModel)
                        .onAppear {
                            loadSceneWallpaper(viewModel.currentWallpaper)
                        }
                        .onChange(of: Self.identityKey(for: viewModel.currentWallpaper)) { _ in
                            loadSceneWallpaper(viewModel.currentWallpaper)
                        }
                case "web":
                    WebWallpaperView(wallpaperViewModel: viewModel)
                case "image":
                    ImageWallpaperView(wallpaperViewModel: viewModel)
                default:
                    EmptyView()
                }
            }
        }
        .id(runtimeHostIdentityKey)
        .background(Color.black)
    }

    private var runtimeHostIdentityKey: String {
        if viewModel.rendererResourcesSuspended {
            return "power-control-suspended"
        }
        return Self.rendererHostIdentityKey(for: viewModel.currentWallpaper)
    }

    private func loadSceneWallpaper(_ wallpaper: WEWallpaper) {
        let wpID = wallpaper.wallpaperDirectory.lastPathComponent
        let assetsPath = AppDelegate.shared.globalSettingsViewModel.settings.weAssetsPath
        let assetsURL = assetsPath.flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0)
        }
        viewModel.sceneViewModel.load(
            wallpaperURL: wallpaper.wallpaperDirectory,
            engineAssetsURL: assetsURL
        )

        let projectURL = wallpaper.wallpaperDirectory.appendingPathComponent("project.json")
        guard let projectData = try? Data(contentsOf: projectURL) else { return }

        let propsVM = AppDelegate.shared.propertiesViewModel
        // Register before load(): it immediately pushes restored values. The
        // scene VM routes those values to the pending slot, never the old live
        // renderer that remains visible during preparation.
        propsVM.onValuesChanged = { [weak viewModel] values in
            viewModel?.sceneViewModel.setUserPropertyOverrides(values)
        }
        propsVM.load(projectData: projectData, wallpaperID: wpID)
    }

    /// Identity key used by `.id(...)` to force teardown when the
    /// active wallpaper's type or directory changes. Thin wrapper
    /// around `WallpaperRouting.identityKey` so the SwiftUI view and
    /// the SPM-hosted property tests share one source of truth.
    static func identityKey(for wallpaper: WEWallpaper) -> String {
        WallpaperRouting.identityKey(
            directoryPath: wallpaper.wallpaperDirectory.path,
            type: wallpaper.project.type
        )
    }

    /// Scene-to-scene switches must preserve the host and its existing
    /// MTKView. Other renderer types retain the historical teardown key.
    static func rendererHostIdentityKey(for wallpaper: WEWallpaper) -> String {
        routeKind(for: wallpaper) == .scene
            ? "scene-live-handoff-host"
            : identityKey(for: wallpaper)
    }

    /// Mirror of `WallpaperRouteKind` exposed under the SwiftUI
    /// view's namespace. Existing call sites that expect
    /// `WallpaperView.RouteKind` keep working.
    typealias RouteKind = WallpaperRouteKind

    /// Test seam mirroring the switch in `body`. Pure function of
    /// `wallpaper.project.type.lowercased()`.
    static func routeKind(for wallpaper: WEWallpaper) -> RouteKind {
        WallpaperRouting.routeKind(forType: wallpaper.project.type)
    }
}
