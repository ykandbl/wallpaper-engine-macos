//
//  PlaylistLibraryViewModel.swift
//  Wallpaper Engine for macOS
//
//  @MainActor ObservableObject that owns the persisted `PlaylistLibrary`
//  and exposes the mutators consumed by `ExplorerBottomBar`,
//  `PlaylistDetailView`, and `PlaylistScheduler`. The single source of
//  truth for playlist data flowing through the SwiftUI hierarchy.
//
//  Persistence model (R2.x): JSON-encoded `PlaylistLibrary` written to
//  `UserDefaults` under the key `"PlaylistLibrary"`. On launch:
//    - Absent key → in-memory `.empty`, no write (R2.2).
//    - Decode success → run `reconciledForLaunch()` (R11.3); persist
//      only if reconciliation actually changed bytes.
//    - Decode failure → `logVerbose` + fall back to `.empty`, leaving
//      the corrupt bytes on disk untouched (R2.4) so a manual recovery
//      tool can still inspect them.
//
//  Mutator policy: every public mutator persists the resulting library
//  via `persist()` after applying its change. Mutators targeting the
//  active playlist no-op when there is no active id or when the active
//  id no longer resolves (defensive against races with the launch
//  reconciliation path).
//
//  Imports `Combine` (ObservableObject machinery) and `SwiftUI`
//  (`IndexSet` for the SwiftUI list-move signature consumed by
//  `PlaylistDetailView`). Therefore NOT linked into the SPM property
//  test harness — only compiled into the Xcode app target. Property and
//  example tests for this view model live in the future Xcode test
//  target wired up in task 13.
//
//  Validates: Requirements 1.6, 2.1, 2.2, 2.3, 2.4, 2.5, 4.2, 4.3, 4.4,
//  4.6, 4.7, 8.4, 11.3, 14.5, 14.6, 14.7, 16.1, 16.2, 16.3, 16.4
//

import Foundation
import Combine
import SwiftUI    // for IndexSet move signature

@MainActor
public final class PlaylistLibraryViewModel: ObservableObject {

    public static let userDefaultsKey = "PlaylistLibrary"

    @Published public private(set) var library: PlaylistLibrary
    private let defaults: UserDefaults
    private let logVerbose: (String) -> Void

    public init(
        defaults: UserDefaults = .standard,
        logVerbose: @escaping (String) -> Void = { _ in }
    ) {
        self.defaults = defaults
        self.logVerbose = logVerbose

        if let data = defaults.data(forKey: Self.userDefaultsKey) {
            do {
                let decoded = try JSONDecoder().decode(PlaylistLibrary.self, from: data)
                let reconciled = decoded.reconciledForLaunch()
                self.library = reconciled
                if reconciled != decoded {
                    self.persist()
                }
            } catch {
                logVerbose("PlaylistLibrary decode failed: \(error)")
                self.library = .empty
            }
        } else {
            self.library = .empty
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(library)
            defaults.set(data, forKey: Self.userDefaultsKey)
        } catch {
            logVerbose("PlaylistLibrary encode failed: \(error)")
        }
    }

    @discardableResult
    public func addPlaylist(name: String) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty
            ? String(localized: "Untitled Playlist")
            : trimmed
        var p = Playlist.makeDefault()
        p.name = resolvedName
        library.playlists.append(p)
        library.activePlaylistID = p.id
        persist()
        return p
    }

    public func removePlaylist(id: UUID) {
        library.playlists.removeAll(where: { $0.id == id })
        if library.activePlaylistID == id {
            library.activePlaylistID = nil
        }
        persist()
    }

    public func renamePlaylist(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty
            ? String(localized: "Untitled Playlist")
            : trimmed
        guard let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].name = resolved
        persist()
    }

    public func updatePlaylist(_ updated: Playlist) {
        guard let idx = library.playlists.firstIndex(where: { $0.id == updated.id }) else { return }
        var sanitized = updated
        sanitized.interval = Playlist.clampInterval(updated.interval)
        library.playlists[idx] = sanitized
        persist()
    }

    public func setActivePlaylistID(_ id: UUID?) {
        if let id, !library.playlists.contains(where: { $0.id == id }) {
            library.activePlaylistID = nil
        } else {
            library.activePlaylistID = id
        }
        persist()
    }

    public func setActivePlaylistInterval(_ raw: TimeInterval) {
        guard let id = library.activePlaylistID,
              let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].interval = Playlist.clampInterval(raw)
        persist()
    }

    public func setActivePlaylistCycleMode(_ mode: CycleMode) {
        guard let id = library.activePlaylistID,
              let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].cycleMode = mode
        persist()
    }

    public func setActivePlaylistPauseOnFocusLost(_ override: PauseOnFocusLostOverride) {
        guard let id = library.activePlaylistID,
              let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].pauseOnFocusLost = override
        persist()
    }

    // R16 advanced preferences
    public func setActivePlaylistPausePriority(_ priority: PausePriority) {
        mutateActiveAdvanced { $0.pausePriority = priority }
    }
    public func setActivePlaylistAutoResumeOnLaunch(_ enabled: Bool) {
        mutateActiveAdvanced { $0.autoResumeOnLaunch = enabled }
    }
    public func setActivePlaylistMaxRetriesPerTick(_ raw: Int) {
        mutateActiveAdvanced { $0.maxRetriesPerTick = AdvancedPreferences.clampMaxRetries(raw) }
    }
    public func setActivePlaylistManualOverrideBehavior(_ behavior: ManualOverrideBehavior) {
        mutateActiveAdvanced { $0.manualOverrideBehavior = behavior }
    }
    private func mutateActiveAdvanced(_ mutate: (inout AdvancedPreferences) -> Void) {
        guard let id = library.activePlaylistID,
              let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        var advanced = library.playlists[idx].advanced
        mutate(&advanced)
        library.playlists[idx].advanced = advanced
        persist()
    }

    // Entry editing
    public func addEntries(_ entries: [PlaylistEntry], toPlaylistID id: UUID) {
        guard let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].entries.append(contentsOf: entries)
        persist()
    }
    public func removeEntry(entryID: UUID, fromPlaylistID id: UUID) {
        guard let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].entries.removeAll(where: { $0.id == entryID })
        persist()
    }
    public func moveEntry(in id: UUID, fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].entries.move(fromOffsets: source, toOffset: destination)
        persist()
    }
    public func removeMissingEntries(
        in id: UUID,
        where isMissing: (PlaylistEntry) -> Bool
    ) {
        guard let idx = library.playlists.firstIndex(where: { $0.id == id }) else { return }
        library.playlists[idx].entries.removeAll(where: isMissing)
        persist()
    }
}
