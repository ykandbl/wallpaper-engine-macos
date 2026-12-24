//
//  ExplorerBottomBar.swift
//  Wallpaper Engine for macOS
//
//  Compact playlist control strip for the main window's bottom bar.
//  After the playlist-ui-revamp spec, the full management surface lives
//  in `PlaylistManagerWindow` (opened via the "Manage…" button or
//  ⇧⌘2). This view stays one row tall, never grows when settings are
//  edited, and surfaces just the most-used controls:
//
//    - Active-playlist Picker (quick switch)
//    - Status indicator: countdown / paused-by-power / paused-by-focus
//    - "Manage…" button → opens the manager window
//    - Activate / Deactivate icon button
//

import SwiftUI

struct ExplorerBottomBar: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel
    @ObservedObject var scheduler: PlaylistScheduler

    private var activeID: UUID? { libraryViewModel.library.activePlaylistID }
    private var activePlaylist: Playlist? { libraryViewModel.library.activePlaylist }

    var body: some View {
        HStack(spacing: 8) {
            Text("Playlist").font(.headline)

            Picker(selection: playlistPickerBinding, label: EmptyView()) {
                Text("(No Playlist)").tag(nil as UUID?)
                ForEach(libraryViewModel.library.playlists) { p in
                    Text(p.name).tag(p.id as UUID?)
                }
            }
            .frame(maxWidth: 200)
            .labelsHidden()

            statusIndicator

            Spacer()

            Button {
                AppDelegate.shared.openPlaylistManagerWindow()
            } label: {
                Label("Manage…", systemImage: "slider.horizontal.3")
            }

            Button {
                if scheduler.activeState == .idle {
                    scheduler.activate()
                } else {
                    scheduler.deactivate()
                }
            } label: {
                Image(systemName: scheduler.activeState == .idle ? "play.fill" : "stop.fill")
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderedProminent)
            .help(Text(scheduler.activeState == .idle ? "Activate" : "Deactivate"))
            .disabled(activePlaylist?.entries.isEmpty ?? true)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch scheduler.activeState {
        case .running:
            CountdownView(targetDate: scheduler.nextTickFireDate)
        case .pausedByPowerControl:
            Text("Paused (power saving)")
                .font(.caption).foregroundStyle(.orange)
        case .pausedByFocus:
            Text("Paused (focus)")
                .font(.caption).foregroundStyle(.orange)
        case .idle:
            if activePlaylist == nil {
                Text("No Active Playlist").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private var playlistPickerBinding: Binding<UUID?> {
        Binding(
            get: { libraryViewModel.library.activePlaylistID },
            set: { libraryViewModel.setActivePlaylistID($0) }
        )
    }
}
