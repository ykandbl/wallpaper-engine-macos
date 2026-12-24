//
//  ExplorerTopBar.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/15.
//

import SwiftUI

struct ExplorerTopBar: SubviewOfContentView {
    @ObservedObject var viewModel: ContentViewModel
    
    @EnvironmentObject var globalSettingsViewModel: GlobalSettingsViewModel
    @SwiftUI.FocusState private var isSearchFocused: Bool
    
    init(contentViewModel viewModel: ContentViewModel) {
        self.viewModel = viewModel
    }
    
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search Installed Wallpapers", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                        isSearchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear Search")
                    .help("Clear Search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.accentColor.opacity(isSearchFocused ? 1 : 0))
                    .allowsHitTesting(false)
            }
            .frame(minWidth: 120, idealWidth: 200, maxWidth: 260)

            Toggle(isOn: $viewModel.isFilterReveal) {
                Label("Filter Results", systemImage: "checklist.checked")
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
            .help("Filter Results")

            Menu {
                Button("Wallpaper from Folder") {
                    AppDelegate.shared.openImportFromFolderPanel()
                }
                Button("Import Image File") {
                    AppDelegate.shared.openImportImageFilePanel()
                }
            } label: {
                Label("Import", systemImage: "plus")
            }

            if globalSettingsViewModel.settings.autoRefresh {
                Button {
                    viewModel.refresh()
                } label: {
                    Label("Refresh Library", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .help("Refresh Library")
            }
            Spacer(minLength: 0)
            Button { 
                if viewModel.sortingSequence == .decrease {
                    viewModel.sortingSequence = .increase
                } else {
                    viewModel.sortingSequence = .decrease
                }
            } label: {
                Image(systemName: viewModel.sortingSequence == .increase ?
                      "arrowtriangle.down.fill" : "arrowtriangle.up.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reverse Sort Order")
            .help("Reverse Sort Order")
            Picker("Sort By", selection: $viewModel.sortingBy) {
                ForEach(WEWallpaperSortingMethod.allCases) { method in
                    Text(LocalizedStringKey(method.rawValue)).tag(method)
                }
            }
            .labelsHidden()
            .frame(width: 128)
        }
        .onAppear { focusRequestedSearch() }
        .onChange(of: viewModel.isWallpaperSearchRequested) { _ in focusRequestedSearch() }
    }

    private func focusRequestedSearch() {
        guard viewModel.isWallpaperSearchRequested else { return }
        isSearchFocused = true
        viewModel.isWallpaperSearchRequested = false
    }
}
