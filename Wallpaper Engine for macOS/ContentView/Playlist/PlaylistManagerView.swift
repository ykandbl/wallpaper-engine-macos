
import SwiftUI
import AppKit

struct PlaylistManagerView: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel
    @ObservedObject var scheduler: PlaylistScheduler

    // MARK: - Local UI state

    @State private var isPresentingNewPlaylistPopover = false
    @State private var newPlaylistName = ""
    @State private var isPresentingRenamePopover = false
    @State private var renameDraft = ""
    @State private var isPresentingDeleteConfirm = false
    @State private var isPresentingAddWallpaperSheet = false
    @State private var addWallpaperSelection: Set<URL> = []

    @State private var intervalPresetIndex: Int = 2  // default 5m
    @State private var customIntervalValue: Int = 5
    @State private var customIntervalUnit: IntervalUnit = .minutes
    @State private var isAdvancedExpanded = false
    @State private var isPresentingSettingsPopover = false

    // MARK: - Computed

    private var activeID: UUID? { libraryViewModel.library.activePlaylistID }
    private var activePlaylist: Playlist? { libraryViewModel.library.activePlaylist }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)

            Divider()

            HSplitView {
                PlaylistsSidebar(
                    libraryViewModel: libraryViewModel
                )
                .frame(minWidth: 180, idealWidth: 200, maxWidth: 280)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let active = activePlaylist {
                            PlaylistEntriesGrid(
                                libraryViewModel: libraryViewModel,
                                playlist: active,
                                onAddWallpapers: { isPresentingAddWallpaperSheet = true }
                            )
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "music.note.list")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.secondary)
                                Text("Select or create a playlist to begin.")
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.vertical, 80)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .alert("Delete Playlist", isPresented: $isPresentingDeleteConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                if let id = activeID {
                    libraryViewModel.removePlaylist(id: id)
                }
            }
        } message: {
            Text("This will permanently remove the selected playlist.")
        }
        .sheet(isPresented: $isPresentingAddWallpaperSheet) {
            WallpaperPickerSheet(
                selection: $addWallpaperSelection,
                onConfirm: { urls in
                    let entries = urls.map { url -> PlaylistEntry in
                        let basePath = WallpaperLibrary.directoryURL.path + "/"
                        let relative = url.path.hasPrefix(basePath)
                            ? String(url.path.dropFirst(basePath.count))
                            : url.lastPathComponent
                        return PlaylistEntry(wallpaperDirectoryPath: relative)
                    }
                    if let id = activeID {
                        libraryViewModel.addEntries(entries, toPlaylistID: id)
                    }
                    addWallpaperSelection.removeAll()
                    isPresentingAddWallpaperSheet = false
                },
                onCancel: {
                    addWallpaperSelection.removeAll()
                    isPresentingAddWallpaperSheet = false
                }
            )
        }
        .popover(isPresented: $isPresentingNewPlaylistPopover) {
            VStack(alignment: .leading, spacing: 8) {
                Text("New Playlist").font(.headline)
                TextField("Untitled Playlist", text: $newPlaylistName)
                    .frame(width: 240)
                HStack {
                    Spacer()
                    Button("Cancel") { isPresentingNewPlaylistPopover = false }
                    Button("Create") {
                        libraryViewModel.addPlaylist(name: newPlaylistName)
                        isPresentingNewPlaylistPopover = false
                    }
                    .keyboardShortcut(.return)
                }
            }
            .padding(12)
        }
        .popover(isPresented: $isPresentingRenamePopover) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Rename Playlist").font(.headline)
                TextField("Untitled Playlist", text: $renameDraft)
                    .frame(width: 240)
                HStack {
                    Spacer()
                    Button("Cancel") { isPresentingRenamePopover = false }
                    Button("Save") {
                        if let id = activeID {
                            libraryViewModel.renamePlaylist(id: id, to: renameDraft)
                        }
                        isPresentingRenamePopover = false
                    }
                    .keyboardShortcut(.return)
                }
            }
            .padding(12)
        }
    }

    // MARK: - Top Row

    @ViewBuilder
    private var topRow: some View {
        HStack(spacing: 8) {
            Picker(selection: playlistPickerBinding, label: EmptyView()) {
                Text("(No Playlist)").tag(nil as UUID?)
                ForEach(libraryViewModel.library.playlists) { p in
                    Text(p.name).tag(p.id as UUID?)
                }
            }
            .frame(maxWidth: 240)
            .labelsHidden()

            Button {
                newPlaylistName = ""
                isPresentingNewPlaylistPopover = true
            } label: {
                Label("+ New Playlist", systemImage: "plus")
            }

            Button {
                renameDraft = activePlaylist?.name ?? ""
                isPresentingRenamePopover = true
            } label: {
                Label("Rename Playlist", systemImage: "pencil")
            }
            .disabled(activeID == nil)

            Button(role: .destructive) {
                isPresentingDeleteConfirm = true
            } label: {
                Label("Delete Playlist", systemImage: "trash")
            }
            .disabled(activeID == nil)

            Spacer()

            statusIndicator

            Button {
                isPresentingSettingsPopover = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .disabled(activeID == nil)
            .popover(isPresented: $isPresentingSettingsPopover, arrowEdge: .top) {
                if let active = activePlaylist {
                    PlaylistSettingsPopover(
                        libraryViewModel: libraryViewModel,
                        playlist: active,
                        intervalPresetIndex: $intervalPresetIndex,
                        customIntervalValue: $customIntervalValue,
                        customIntervalUnit: $customIntervalUnit
                    )
                    .frame(width: 380)
                    .padding(14)
                }
            }

            Button {
                if scheduler.activeState == .idle {
                    scheduler.activate()
                } else {
                    scheduler.deactivate()
                }
            } label: {
                Label(
                    scheduler.activeState == .idle ? "Activate" : "Deactivate",
                    systemImage: scheduler.activeState == .idle ? "play.fill" : "stop.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(activePlaylist?.entries.isEmpty ?? true)
        }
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
            EmptyView()
        }
    }

    // MARK: - Bindings

    private var playlistPickerBinding: Binding<UUID?> {
        Binding(
            get: { libraryViewModel.library.activePlaylistID },
            set: { libraryViewModel.setActivePlaylistID($0) }
        )
    }
}

// MARK: - PlaylistsSidebar

private struct PlaylistsSidebar: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: selectionBinding) {
                Section {
                    ForEach(libraryViewModel.library.playlists) { p in
                        HStack(spacing: 6) {
                            Image(systemName: libraryViewModel.library.activePlaylistID == p.id
                                  ? "largecircle.fill.circle"
                                  : "circle")
                                .foregroundStyle(libraryViewModel.library.activePlaylistID == p.id
                                                 ? Color.accentColor : Color.secondary)
                            Text(p.name).lineLimit(1)
                            Spacer()
                            Text("\(p.entries.count)")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                        .tag(p.id)
                        .contentShape(Rectangle())
                    }
                } header: {
                    Text("Playlists")
                }
            }
            .listStyle(.sidebar)
        }
    }

    private var selectionBinding: Binding<UUID?> {
        Binding(
            get: { libraryViewModel.library.activePlaylistID },
            set: { libraryViewModel.setActivePlaylistID($0) }
        )
    }
}

// MARK: - PlaylistEntriesGrid

private struct PlaylistEntriesGrid: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel
    let playlist: Playlist
    let onAddWallpapers: () -> Void

    private static let columns: [GridItem] = [
        GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 8, alignment: .top)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Entries")
                    .font(.headline)
                Text("(\(playlist.entries.count))")
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onAddWallpapers()
                } label: {
                    Label("+ Add Wallpaper", systemImage: "plus")
                }
            }

            if playlist.entries.isEmpty {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "photo.stack")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text("Empty playlist. Click + Add Wallpaper to populate.")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    .padding(.vertical, 40)
                    Spacer()
                }
            } else {
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 8) {
                    ForEach(Array(playlist.entries.enumerated()), id: \.element.id) { (index, entry) in
                        PlaylistEntryTile(
                            entry: entry,
                            index: index,
                            total: playlist.entries.count,
                            isMissing: entryIsMissing(entry),
                            onRemove: {
                                libraryViewModel.removeEntry(entryID: entry.id, fromPlaylistID: playlist.id)
                            },
                            onMoveUp: {
                                guard index > 0 else { return }
                                libraryViewModel.moveEntry(
                                    in: playlist.id,
                                    fromOffsets: IndexSet(integer: index),
                                    toOffset: index - 1
                                )
                            },
                            onMoveDown: {
                                guard index < playlist.entries.count - 1 else { return }
                                libraryViewModel.moveEntry(
                                    in: playlist.id,
                                    fromOffsets: IndexSet(integer: index),
                                    toOffset: index + 2
                                )
                            }
                        )
                        .contextMenu {
                            Button("Remove from Playlist", role: .destructive) {
                                libraryViewModel.removeEntry(entryID: entry.id, fromPlaylistID: playlist.id)
                            }
                            if index > 0 {
                                Button("Move Up") {
                                    libraryViewModel.moveEntry(
                                        in: playlist.id,
                                        fromOffsets: IndexSet(integer: index),
                                        toOffset: index - 1
                                    )
                                }
                            }
                            if index < playlist.entries.count - 1 {
                                Button("Move Down") {
                                    libraryViewModel.moveEntry(
                                        in: playlist.id,
                                        fromOffsets: IndexSet(integer: index),
                                        toOffset: index + 2
                                    )
                                }
                            }
                            if playlist.entries.contains(where: { entryIsMissing($0) }) {
                                Divider()
                                Button("Remove All Missing", role: .destructive) {
                                    libraryViewModel.removeMissingEntries(
                                        in: playlist.id,
                                        where: entryIsMissing(_:)
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func entryIsMissing(_ entry: PlaylistEntry) -> Bool {
        let url = WallpaperLibrary.directoryURL.appending(path: entry.wallpaperDirectoryPath)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return !exists || !isDir.boolValue
    }
}

// MARK: - PlaylistEntryTile

private struct PlaylistEntryTile: View {
    let entry: PlaylistEntry
    let index: Int
    let total: Int
    let isMissing: Bool
    let onRemove: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottom) {
                if isMissing {
                    Rectangle()
                        .fill(Color.black.opacity(0.6))
                        .aspectRatio(1.0, contentMode: .fit)
                        .overlay(
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(.red)
                        )
                } else {
                    GeometryReader { geo in
                        GifImage(contentsOf: { (url: URL) -> URL? in
                            if let project = try? JSONDecoder()
                                .decode(WEProject.self, from: Data(contentsOf: url.appending(path: "project.json"))) {
                                return project.preview.isEmpty ? nil : url.appending(path: project.preview)
                            }
                            return nil
                        }(WallpaperLibrary.directoryURL.appending(path: entry.wallpaperDirectoryPath)),
                        animates: false)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipped()
                    }
                    .aspectRatio(1.0, contentMode: .fit)
                }

                Text(resolvedTitle())
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .padding(4)
                    .background(Color.black.opacity(0.4))
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
            }
            .cornerRadius(4)
            .overlay(alignment: .topTrailing) {
                Text("#\(index + 1)")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.5))
                    .foregroundStyle(.white)
                    .cornerRadius(4)
                    .padding(4)
            }

            HStack(spacing: 4) {
                Button(action: onMoveUp) {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help(Text("Move Up"))

                Button(action: onMoveDown) {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == total - 1)
                .help(Text("Move Down"))

                Spacer()

                Button(action: onRemove) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(Text("Remove from Playlist"))
            }
            .font(.caption)
            .padding(.horizontal, 4)
        }
    }

    private func resolvedTitle() -> String {
        let url = WallpaperLibrary.directoryURL.appending(path: entry.wallpaperDirectoryPath)
        let projectURL = url.appending(path: "project.json")
        if let data = try? Data(contentsOf: projectURL),
           let project = try? JSONDecoder().decode(WEProject.self, from: data),
           !project.title.isEmpty {
            return project.title
        }
        return entry.wallpaperDirectoryPath
    }
}

// MARK: - PlaylistSettingsPopover

/// Combined Settings + Advanced popover triggered by the gear button
/// in the top-right of the manager. Stacks the basic playlist knobs
/// (interval / cycle / focus) and the four R16 advanced toggles in a
/// vertical layout that fits a single popover panel.
private struct PlaylistSettingsPopover: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel
    let playlist: Playlist

    @Binding var intervalPresetIndex: Int
    @Binding var customIntervalValue: Int
    @Binding var customIntervalUnit: IntervalUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.headline)

            // Interval
            VStack(alignment: .leading, spacing: 4) {
                helpLabel(
                    "Interval",
                    description: "playlist.help.interval"
                )
                HStack(spacing: 6) {
                    Picker("", selection: $intervalPresetIndex) {
                        ForEach(0..<intervalPresets.count, id: \.self) { i in
                            Text(intervalPresets[i].label).tag(i)
                        }
                        Text("Custom").tag(intervalPresets.count)
                    }
                    .labelsHidden()
                    .onChange(of: intervalPresetIndex) { newValue in
                        if newValue < intervalPresets.count {
                            libraryViewModel.setActivePlaylistInterval(
                                intervalPresets[newValue].seconds
                            )
                        } else {
                            syncCustomInterval()
                        }
                    }

                    if intervalPresetIndex == intervalPresets.count {
                        TextField("", value: $customIntervalValue, format: .number)
                            .frame(width: 60)
                            .onChange(of: customIntervalValue) { _ in syncCustomInterval() }
                        Picker("", selection: $customIntervalUnit) {
                            ForEach(IntervalUnit.allCases) { u in
                                Text(u.label).tag(u)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: customIntervalUnit) { _ in syncCustomInterval() }
                    }
                }
            }

            // Cycle Mode
            VStack(alignment: .leading, spacing: 4) {
                helpLabel(
                    "Cycle Mode",
                    description: "playlist.help.cycleMode"
                )
                Picker("", selection: cycleModeBinding) {
                    Text("Sequential").tag(CycleMode.sequential)
                    Text("Shuffle").tag(CycleMode.shuffle)
                    Text("Shuffle (No Repeat)").tag(CycleMode.shuffleNoRepeat)
                }
                .labelsHidden()
            }

            // On Focus Lost
            VStack(alignment: .leading, spacing: 4) {
                helpLabel(
                    "On Focus Lost",
                    description: "playlist.help.focusLost"
                )
                Picker("", selection: focusOverrideBinding) {
                    Text("Use Global Setting").tag(PauseOnFocusLostOverride.useGlobal)
                    Text("Pause Rotation").tag(PauseOnFocusLostOverride.forcePause)
                    Text("Keep Rotating").tag(PauseOnFocusLostOverride.forceContinue)
                }
                .labelsHidden()
            }

            Divider().padding(.vertical, 2)

            Text("Advanced").font(.headline)

            // Pause priority
            VStack(alignment: .leading, spacing: 4) {
                helpLabel(
                    "When paused for multiple reasons",
                    description: "playlist.help.pausePriority"
                )
                Picker("", selection: pausePriorityBinding) {
                    Text("Power saving wins").tag(PausePriority.powerFirst)
                    Text("Focus state wins").tag(PausePriority.focusFirst)
                    Text("Show both reasons").tag(PausePriority.bothShown)
                }
                .labelsHidden()
            }

            HStack(spacing: 4) {
                Toggle("Resume rotation on launch", isOn: autoResumeBinding)
                helpIcon("playlist.help.autoResume")
                Spacer()
            }

            // Max retries per tick
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Stepper(value: maxRetriesBinding, in: -1...1000) {
                        if playlist.advanced.maxRetriesPerTick == AdvancedPreferences.maxRetriesPerTickAuto {
                            Text("If a wallpaper is missing, retry up to Auto more entries")
                                .font(.callout)
                        } else {
                            Text("If a wallpaper is missing, retry up to \(playlist.advanced.maxRetriesPerTick) more entries")
                                .font(.callout)
                        }
                    }
                    helpIcon("playlist.help.maxRetries")
                }
            }

            // Manual override behavior
            VStack(alignment: .leading, spacing: 4) {
                helpLabel(
                    "When wallpaper is changed manually",
                    description: "playlist.help.manualOverride"
                )
                Picker("", selection: manualOverrideBinding) {
                    Text("Keep current rhythm").tag(ManualOverrideBehavior.keepRhythm)
                    Text("Reset timer").tag(ManualOverrideBehavior.resetTimer)
                    Text("Deactivate playlist").tag(ManualOverrideBehavior.deactivate)
                }
                .labelsHidden()
            }
        }
    }

    /// Renders a caption-styled label with a trailing help-question
    /// icon. Clicking the icon presents a small popover whose body
    /// reads from the `Localizable.xcstrings` key passed in.
    @ViewBuilder
    private func helpLabel(_ title: LocalizedStringKey, description: String) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            helpIcon(description)
            Spacer()
        }
    }

    @ViewBuilder
    private func helpIcon(_ descriptionKey: String) -> some View {
        HelpPopover(descriptionKey: descriptionKey)
    }

    private var cycleModeBinding: Binding<CycleMode> {
        Binding(
            get: { playlist.cycleMode },
            set: { libraryViewModel.setActivePlaylistCycleMode($0) }
        )
    }
    private var focusOverrideBinding: Binding<PauseOnFocusLostOverride> {
        Binding(
            get: { playlist.pauseOnFocusLost },
            set: { libraryViewModel.setActivePlaylistPauseOnFocusLost($0) }
        )
    }
    private var pausePriorityBinding: Binding<PausePriority> {
        Binding(
            get: { playlist.advanced.pausePriority },
            set: { libraryViewModel.setActivePlaylistPausePriority($0) }
        )
    }
    private var autoResumeBinding: Binding<Bool> {
        Binding(
            get: { playlist.advanced.autoResumeOnLaunch },
            set: { libraryViewModel.setActivePlaylistAutoResumeOnLaunch($0) }
        )
    }
    private var maxRetriesBinding: Binding<Int> {
        Binding(
            get: { playlist.advanced.maxRetriesPerTick },
            set: { libraryViewModel.setActivePlaylistMaxRetriesPerTick($0) }
        )
    }
    private var manualOverrideBinding: Binding<ManualOverrideBehavior> {
        Binding(
            get: { playlist.advanced.manualOverrideBehavior },
            set: { libraryViewModel.setActivePlaylistManualOverrideBehavior($0) }
        )
    }

    private func syncCustomInterval() {
        let seconds = customIntervalUnit.toSeconds(customIntervalValue)
        libraryViewModel.setActivePlaylistInterval(seconds)
    }
}

// MARK: - HelpPopover

/// Small "?" icon button. Click toggles a popover presenting the
/// description text loaded from `Localizable.xcstrings` under
/// `descriptionKey`.
///
/// `internal` (not `private`) so the Settings pages and other places
/// can reuse the same widget.
struct HelpPopover: View {
    let descriptionKey: String

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            Text(LocalizedStringKey(descriptionKey))
                .font(.callout)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .frame(width: 320, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        }
    }
}

// MARK: - PlaylistSettingsRow (deprecated; kept for source compat)

private struct PlaylistSettingsRow: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel
    let playlist: Playlist

    @Binding var intervalPresetIndex: Int
    @Binding var customIntervalValue: Int
    @Binding var customIntervalUnit: IntervalUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Settings").font(.headline)

            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Text("Interval:")
                    Picker("", selection: $intervalPresetIndex) {
                        ForEach(0..<intervalPresets.count, id: \.self) { i in
                            Text(intervalPresets[i].label).tag(i)
                        }
                        Text("Custom").tag(intervalPresets.count)
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .onChange(of: intervalPresetIndex) { newValue in
                        if newValue < intervalPresets.count {
                            libraryViewModel.setActivePlaylistInterval(
                                intervalPresets[newValue].seconds
                            )
                        } else {
                            syncCustomInterval()
                        }
                    }

                    if intervalPresetIndex == intervalPresets.count {
                        TextField("", value: $customIntervalValue, format: .number)
                            .frame(width: 60)
                            .onChange(of: customIntervalValue) { _ in syncCustomInterval() }
                        Picker("", selection: $customIntervalUnit) {
                            ForEach(IntervalUnit.allCases) { u in
                                Text(u.label).tag(u)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        .onChange(of: customIntervalUnit) { _ in syncCustomInterval() }
                    }
                }

                Divider().frame(height: 20)

                HStack(spacing: 4) {
                    Text("Cycle Mode:")
                    Picker("", selection: cycleModeBinding) {
                        Text("Sequential").tag(CycleMode.sequential)
                        Text("Shuffle").tag(CycleMode.shuffle)
                        Text("Shuffle (No Repeat)").tag(CycleMode.shuffleNoRepeat)
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                Divider().frame(height: 20)

                HStack(spacing: 4) {
                    Text("On Focus Lost:")
                    Picker("", selection: focusOverrideBinding) {
                        Text("Use Global Setting").tag(PauseOnFocusLostOverride.useGlobal)
                        Text("Pause Rotation").tag(PauseOnFocusLostOverride.forcePause)
                        Text("Keep Rotating").tag(PauseOnFocusLostOverride.forceContinue)
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }

                Spacer()
            }
        }
    }

    private var cycleModeBinding: Binding<CycleMode> {
        Binding(
            get: { playlist.cycleMode },
            set: { libraryViewModel.setActivePlaylistCycleMode($0) }
        )
    }

    private var focusOverrideBinding: Binding<PauseOnFocusLostOverride> {
        Binding(
            get: { playlist.pauseOnFocusLost },
            set: { libraryViewModel.setActivePlaylistPauseOnFocusLost($0) }
        )
    }

    private func syncCustomInterval() {
        let seconds = customIntervalUnit.toSeconds(customIntervalValue)
        libraryViewModel.setActivePlaylistInterval(seconds)
    }
}

// MARK: - PlaylistAdvancedSection

private struct PlaylistAdvancedSection: View {
    @ObservedObject var libraryViewModel: PlaylistLibraryViewModel
    let playlist: Playlist

    @Binding var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("When paused for multiple reasons", selection: pausePriorityBinding) {
                    Text("Power saving wins").tag(PausePriority.powerFirst)
                    Text("Focus state wins").tag(PausePriority.focusFirst)
                    Text("Show both reasons").tag(PausePriority.bothShown)
                }
                Toggle("Resume rotation on launch", isOn: autoResumeBinding)
                Stepper(value: maxRetriesBinding, in: -1...1000) {
                    if playlist.advanced.maxRetriesPerTick == AdvancedPreferences.maxRetriesPerTickAuto {
                        Text("If a wallpaper is missing, try up to Auto more entries before giving up")
                    } else {
                        Text("If a wallpaper is missing, try up to \(playlist.advanced.maxRetriesPerTick) more entries before giving up")
                    }
                }
                Picker("When wallpaper is changed manually", selection: manualOverrideBinding) {
                    Text("Keep current rhythm").tag(ManualOverrideBehavior.keepRhythm)
                    Text("Reset timer").tag(ManualOverrideBehavior.resetTimer)
                    Text("Deactivate playlist").tag(ManualOverrideBehavior.deactivate)
                }
            }
            .padding(.top, 6)
        } label: {
            Text("Advanced").font(.headline)
        }
    }

    private var pausePriorityBinding: Binding<PausePriority> {
        Binding(
            get: { playlist.advanced.pausePriority },
            set: { libraryViewModel.setActivePlaylistPausePriority($0) }
        )
    }
    private var autoResumeBinding: Binding<Bool> {
        Binding(
            get: { playlist.advanced.autoResumeOnLaunch },
            set: { libraryViewModel.setActivePlaylistAutoResumeOnLaunch($0) }
        )
    }
    private var maxRetriesBinding: Binding<Int> {
        Binding(
            get: { playlist.advanced.maxRetriesPerTick },
            set: { libraryViewModel.setActivePlaylistMaxRetriesPerTick($0) }
        )
    }
    private var manualOverrideBinding: Binding<ManualOverrideBehavior> {
        Binding(
            get: { playlist.advanced.manualOverrideBehavior },
            set: { libraryViewModel.setActivePlaylistManualOverrideBehavior($0) }
        )
    }
}

// MARK: - WallpaperPickerSheet (with thumbnails)

private struct WallpaperPickerSheet: View {
    @Binding var selection: Set<URL>
    let onConfirm: ([URL]) -> Void
    let onCancel: () -> Void

    @State private var availableWallpapers: [WEWallpaper] = []
    @State private var searchText: String = ""

    private static let columns: [GridItem] = [
        GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 8, alignment: .top)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Add Wallpapers").font(.headline)
                Spacer()
                TextField("Search…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }

            Text("Select one or more wallpapers from your library:")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollView {
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 8) {
                    ForEach(filtered, id: \.wallpaperDirectory) { wp in
                        WallpaperPickerTile(
                            wallpaper: wp,
                            isSelected: selection.contains(wp.wallpaperDirectory),
                            onToggle: {
                                if selection.contains(wp.wallpaperDirectory) {
                                    selection.remove(wp.wallpaperDirectory)
                                } else {
                                    selection.insert(wp.wallpaperDirectory)
                                }
                            }
                        )
                    }
                }
                .padding(.trailing, 8)
            }
            .frame(minWidth: 720, minHeight: 480)

            HStack {
                Text("\(selection.count) selected").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { onCancel() }
                Button("Add Selected") {
                    onConfirm(filtered
                        .map(\.wallpaperDirectory)
                        .filter { selection.contains($0) })
                }
                .keyboardShortcut(.return)
                .disabled(selection.isEmpty)
            }
        }
        .padding()
        .onAppear { availableWallpapers = scanLibrary() }
    }

    private var filtered: [WEWallpaper] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return availableWallpapers }
        return availableWallpapers.filter {
            $0.project.title.lowercased().contains(q) ||
            $0.wallpaperDirectory.lastPathComponent.lowercased().contains(q)
        }
    }

    private func scanLibrary() -> [WEWallpaper] {
        let fm = FileManager.default
        let dir = WallpaperLibrary.directoryURL
        guard let contents = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return [] }
        return contents
            .filter { url in
                let projectJSON = url.appending(path: "project.json")
                return fm.fileExists(atPath: projectJSON.path)
            }
            .compactMap { url -> WEWallpaper? in
                let projectURL = url.appending(path: "project.json")
                guard let data = try? Data(contentsOf: projectURL),
                      let project = try? JSONDecoder().decode(WEProject.self, from: data)
                else { return nil }
                return WEWallpaper(using: project, where: url)
            }
            .sorted(by: { $0.project.title.localizedCaseInsensitiveCompare($1.project.title) == .orderedAscending })
    }
}

private struct WallpaperPickerTile: View {
    let wallpaper: WEWallpaper
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                GeometryReader { geo in
                    GifImage(contentsOf: { (url: URL) -> URL? in
                        if let project = try? JSONDecoder()
                            .decode(WEProject.self, from: Data(contentsOf: url.appending(path: "project.json"))) {
                            return project.preview.isEmpty ? nil : url.appending(path: project.preview)
                        }
                        return nil
                    }(wallpaper.wallpaperDirectory), animates: false)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: geo.size.width, height: geo.size.width)
                    .clipped()
                }
                .aspectRatio(1.0, contentMode: .fit)

                Text(wallpaper.project.title)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .padding(4)
                    .background(Color.black.opacity(0.4))
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
            }
            .cornerRadius(4)
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(4)
                }
            }
        }
        .border(isSelected ? Color.accentColor : Color.clear, width: 3)
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
    }
}

// MARK: - CountdownView

struct CountdownView: View {
    let targetDate: Date?

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1.0)) { context in
            Text("Next switch in: \(formatRemaining(now: context.date))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func formatRemaining(now: Date) -> String {
        guard let target = targetDate else { return "--:--" }
        let remaining = max(0, target.timeIntervalSince(now))
        let totalSeconds = Int(remaining.rounded(.down))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

// MARK: - IntervalUnit + presets (shared by manager + bottom bar)

enum IntervalUnit: String, CaseIterable, Identifiable {
    case seconds, minutes, hours
    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .seconds: return LocalizedStringKey("seconds")
        case .minutes: return LocalizedStringKey("minutes")
        case .hours:   return LocalizedStringKey("hours")
        }
    }

    func toSeconds(_ value: Int) -> TimeInterval {
        switch self {
        case .seconds: return TimeInterval(value)
        case .minutes: return TimeInterval(value * 60)
        case .hours:   return TimeInterval(value * 3600)
        }
    }
}

let intervalPresets: [(label: LocalizedStringKey, seconds: TimeInterval)] = [
    (LocalizedStringKey("30s"), 30),
    (LocalizedStringKey("1m"), 60),
    (LocalizedStringKey("5m"), 300),
    (LocalizedStringKey("15m"), 900),
    (LocalizedStringKey("30m"), 1800),
    (LocalizedStringKey("1h"), 3600)
]
