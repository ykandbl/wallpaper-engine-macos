//
//  WallpaperPreview.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/15.
//

import SwiftUI
import UniformTypeIdentifiers

struct WallpaperPreview: SubviewOfContentView {
    @ObservedObject var viewModel: ContentViewModel
    @ObservedObject var wallpaperViewModel: WallpaperViewModel
    private let propertiesViewModel = AppDelegate.shared.propertiesViewModel
    @State private var hasProperties = false
    
    @Environment(\.undoManager) var undoManager
    
    @State var isEditingId = ""
    @State var title = ""
    @State var newTag = ""
    
    @State var hoveredTag: String?
    @State var isTagsHovered = false
    @State private var wallpaperSize = "…"
    
    init(contentViewModel viewModel: ContentViewModel, wallpaperViewModel: WallpaperViewModel) {
        self.viewModel = viewModel
        self.wallpaperViewModel = wallpaperViewModel
    }
    
    var body: some View {
        VStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        GifImage(
                            contentsOf: wallpaperViewModel.currentWallpaper.previewURL
                        )
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .background(Color(nsColor: NSColor.controlBackgroundColor))
                            .frame(width: 280, height: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 16.0))
                            .border(Color.white, width: 4)
                        HStack {
                            if isEditingId == "title" {
                                TextField("Wallpaper Title", text: $title)
                                    .onSubmit {
                                        var wallpaper = wallpaperViewModel.currentWallpaper
                                        
                                        wallpaper.project.title = title
                                        
                                        guard let data = try? JSONEncoder().encode(wallpaper.project) else { return }
                                        
                                        try? data.write(to: wallpaper.wallpaperDirectory.appending(path: "project.json"), options: .atomic)
                                        
                                        wallpaperViewModel.currentWallpaper = wallpaper
                                        
                                        isEditingId = ""
                                    }
                            } else {
                                Text(wallpaperViewModel.currentWallpaper.project.title.isEmpty ? "Untitled" : wallpaperViewModel.currentWallpaper.project.title)
                                    .frame(minWidth: 50)
                                    .id("title")
                                    .lineLimit(1)
                                    .onTapGesture(count: 2) {
                                        title = wallpaperViewModel.currentWallpaper.project.title
                                        isEditingId = "title"
                                    }
                                Image(systemName: "square.and.pencil")
                            }
                            
                        }
                    }
                    WorkshopCreditView(wallpaper: wallpaperViewModel.currentWallpaper)
                    HStack {
                        Text(wallpaperViewModel.currentWallpaper.project.type)
                        Text(wallpaperSize)
                    }
                    .font(.footnote)
                    
                    ViewThatFits(in: .horizontal) {
                        tags.animation(.spring(), value: isTagsHovered)
                        ScrollView(.horizontal, showsIndicators: false) {
                            tags.animation(.spring(), value: isTagsHovered)
                        }
                    }
                    
                    .onHover { isTagsHovered = $0 }
                    
                    if isEditingId == "tags" {
                        HStack {
                            Button {
                                newTag = ""
                                isEditingId = ""
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            TextField("New Tag", text: $newTag)
                                .onSubmit {
                                    defer {
                                        newTag = ""
                                        isEditingId = ""
                                    }
                                    
                                    guard !newTag.isEmpty else { return }
                                    
                                    var wallpaper = wallpaperViewModel.currentWallpaper
                                    
                                    var tags = wallpaper.project.tags ?? []
                                    
                                    tags = Array(Set(tags)) // remove duplicate items
                                    
                                    tags.append(newTag)
                                    
                                    tags = Array(Set(tags)) // remove duplicate items
                                    
                                    wallpaper.project.tags = tags.sorted()
                                    
                                    guard let data = try? JSONEncoder().encode(wallpaper.project) else { return }
                                    
                                    try? data.write(to: wallpaper.wallpaperDirectory.appending(path: "project.json"), options: .atomic)
                                    
                                    wallpaperViewModel.currentWallpaper = wallpaper
                                }
                        }
                    }
                    VStack(spacing: 3) {
                        Button {
                            viewModel.confirmRemoval(of: wallpaperViewModel.currentWallpaper)
                        } label: {
                            Label("Unsubscribe", systemImage: "xmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        HStack(spacing: 3) {
                            Button { } label: {
                                Label("Comment", systemImage: "text.badge.star")
                                    .frame(maxWidth: .infinity)
                            }
                            .disabled(true)
                            Button {
                                // Open in Finder
                                NSWorkspace.shared.selectFile(
                                    wallpaperViewModel.currentWallpaper.wallpaperDirectory.path,
                                    inFileViewerRootedAtPath: wallpaperViewModel.currentWallpaper.wallpaperDirectory.deletingLastPathComponent().path
                                )
                            } label: {
                                Image(systemName: "folder")
                            }
                            Button { } label: {
                                Image(systemName: "exclamationmark.triangle.fill")
                            }
                            .disabled(true)
                        }
                    }
                    if wallpaperViewModel.currentWallpaper.project.type.lowercased() == "scene" {
                        SceneDiagnosticIndicator(wallpaper: wallpaperViewModel.currentWallpaper,
                                                 model: wallpaperViewModel.sceneViewModel)
                    }
                    // MARK: Properties
                    HStack(spacing: 3) {
                        Text("属性")
                        VStack {
                            Divider()
                                .frame(height: 1)
                                .overlay(Color.accentColor)
                        }
                    }
                    VStack(spacing: 16) {
                        // Dynamic wallpaper properties from project.json
                        if wallpaperViewModel.currentWallpaper.project.type.lowercased() == "scene",
                           hasProperties {
                            WallpaperPropertiesPanel(viewModel: propertiesViewModel)
                                .frame(height: 300)
                        } else {
                            Text("当前壁纸无可调参数")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }

                        switch wallpaperViewModel.currentWallpaper.project.type.lowercased() {
                        case "scene":
                            SceneSpeedSlider(sceneViewModel: wallpaperViewModel.sceneViewModel)
                            SceneVolumeSlider(sceneViewModel: wallpaperViewModel.sceneViewModel)
                            ParticleControlsView(sceneViewModel: wallpaperViewModel.sceneViewModel)
                            // Parallax toggle (only meaningful for scene wallpapers)
                            Toggle("禁用视差效果", isOn: $wallpaperViewModel.sceneViewModel.disableParallax)
                                .font(.caption)

                            // Render info section — shows currently active quality settings
                            Divider()
                            SceneRenderInfoView(sceneViewModel: wallpaperViewModel.sceneViewModel)
                        case "video":
                            HStack {
                                Label("Volume", systemImage: "speaker.wave.3.fill")
                                Spacer()
                                Slider(value: $wallpaperViewModel.playVolume, in: 0...1).frame(width: 100)
                                Text(String(format: "%.0f", wallpaperViewModel.playVolume * 100) + "%")
                                    .frame(width: 35)
                            }
                            HStack {
                                Label("Playback Rate", systemImage: "play.fill")
                                Spacer()
                                Slider(value: $wallpaperViewModel.playRate, in: 0...2, step: 0.1).frame(width: 100)
                                Text(String(format: "%.01fx", wallpaperViewModel.playRate))
                                    .frame(width: 35)
                            }
                        case "web":
                            EmptyView()
                        default:
                            EmptyView()
                        }
                    }
                    VStack(spacing: 3) {
                        HStack(spacing: 3) {
                            Text("Your Presets")
                            VStack {
                                Divider()
                                    .frame(height: 1)
                                    .overlay(Color.accentColor)
                            }
                        }
                        Group {
                            HStack(spacing: 3) {
                                Button { } label: {
                                    Label("Load", systemImage: "folder.fill")
                                        .frame(maxWidth: .infinity)
                                    
                                }
                                Button { } label: {
                                    Label("Save", systemImage: "square.and.arrow.down.fill")
                                        .frame(maxWidth: .infinity)
                                }
                            }
                            Button { } label: {
                                Label("Apply to all Wallpapers", systemImage: "list.bullet.rectangle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            Button { } label: {
                                Label("Share JSON", systemImage: "arrow.2.squarepath")
                                    .frame(maxWidth: .infinity)
                            }
                            Button { } label: {
                                Label("Reset", systemImage: "arrow.triangle.2.circlepath")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                        .disabled(true)
                    }
                }
                .blur(radius: wallpaperViewModel.currentWallpaper.project == .invalid ? 16.0 : 0)
                .overlay {
                    if wallpaperViewModel.currentWallpaper.project == .invalid {
                        Text("Please select a valid wallpaper")
                    }
                }
                .disabled(wallpaperViewModel.currentWallpaper.project == .invalid ? true : false)
                .animation(.default, value: wallpaperViewModel.currentWallpaper.project)
                .padding([.horizontal, .top])
            }

            HStack {
                Spacer()
                Button {
                    AppDelegate.shared.mainWindowController.close()
                } label: {
                    Text("OK").frame(width: 50)
                }
                .buttonStyle(.borderedProminent)
                Button { 
                    AppDelegate.shared.mainWindowController.close()
                } label: {
                    Text("Cancel").frame(width: 50)
                }
            }
            .padding()
        }
        .onReceive(propertiesViewModel.$hasProperties.removeDuplicates()) { hasProperties = $0 }
        .task(
            id: wallpaperViewModel.currentWallpaper.wallpaperDirectory
                .standardizedFileURL.path
        ) {
            let directory = wallpaperViewModel.currentWallpaper
                .wallpaperDirectory
            wallpaperSize = "…"
            let sizeBytes = await Task.detached(priority: .utility) {
                try? directory.directoryTotalAllocatedSize(
                    includingSubfolders: true
                )
            }.value
            guard !Task.isCancelled else { return }
            if let sizeBytes {
                wallpaperSize = ByteCountFormatter.string(
                    fromByteCount: Int64(sizeBytes),
                    countStyle: .file
                )
            } else {
                wallpaperSize = "??? MB"
            }
        }
    }

    /// Shows all tags about current wallpaper in horizontal
    var tags: some View {
        HStack {
            if let tags = wallpaperViewModel.currentWallpaper.project.tags {
                ForEach(tags, id: \.self) { tag in
                    Text(tag)
                        .padding(5)
                        .background {
                            RoundedRectangle(cornerRadius: 25.0)
                                .colorInvert()
                                .foregroundStyle(Color.primary)
                            RoundedRectangle(cornerRadius: 25.0)
                                .stroke(Color.secondary, lineWidth: 1.6)
                        }
                        .overlay(alignment: .topTrailing) {
                            if hoveredTag == tag {
                                Button {
                                    var wallpaper = wallpaperViewModel.currentWallpaper
                                    
                                    guard var tags = wallpaper.project.tags else { return } // else case seems impossible, however much safer
                                    
                                    tags = Array(Set(tags)) // remove duplicate items
                                    
                                    guard let index = tags.firstIndex(where: { $0 == tag }) else { return }
                                    
                                    tags.remove(at: index)
                                    
                                    wallpaper.project.tags = tags
                                    
                                    guard let data = try? JSONEncoder().encode(wallpaper.project) else { return }
                                    
                                    try? data.write(to: wallpaper.wallpaperDirectory.appending(path: "project.json"), options: .atomic)
                                    
                                    wallpaperViewModel.currentWallpaper = wallpaper
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.white, .red)
                                .symbolRenderingMode(.palette)
                                .offset(x: 5, y: -2.5)
                            }
                        }
                        .onHover { hovered in
                            if hovered {
                                hoveredTag = tag
                            } else {
                                hoveredTag = nil
                            }
                        }
                }
            } else {
                Text("No Tags")
                    .foregroundStyle(Color.secondary)
            }
            
            if isTagsHovered {
                Button {
                    isEditingId = "tags"
                } label: {
                    Image(systemName: "plus")
                        .font(.body)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.footnote)
        .lineLimit(1)
    }
}

/// Separate view so SwiftUI observes SceneWallpaperViewModel directly.
private struct SceneSpeedSlider: View {
    @ObservedObject var sceneViewModel: SceneWallpaperViewModel

    var body: some View {
        HStack {
            Label("播放速度", systemImage: "gauge.with.dots.needle.67percent")
            Spacer()
            Slider(value: $sceneViewModel.playbackSpeed, in: 0.1...3.0, step: 0.1)
                .frame(width: 100)
            Text(String(format: "%.1fx", sceneViewModel.playbackSpeed))
                .font(.footnote)
                .frame(width: 35)
        }
    }
}

/// Scene audio volume slider. Binds to SceneWallpaperViewModel.sceneVolume
/// which syncs to SceneAudioManager.masterVolume and persists per-wallpaper.
private struct SceneVolumeSlider: View {
    @ObservedObject var sceneViewModel: SceneWallpaperViewModel

    var body: some View {
        HStack {
            Label("音量", systemImage: "speaker.wave.2.fill")
            Spacer()
            Slider(value: $sceneViewModel.sceneVolume, in: 0.0...1.0, step: 0.01)
                .frame(width: 100)
            Text(String(format: "%.0f%%", sceneViewModel.sceneVolume * 100))
                .font(.footnote)
                .frame(width: 35)
        }
    }
}

/// Particle multiplier sliders. Only shown when the loaded scene has particles.
struct ParticleControlsView: View {
    @ObservedObject var sceneViewModel: SceneWallpaperViewModel

    var body: some View {
        if sceneViewModel.hasParticles {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 3) {
                    Text("粒子参数")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    VStack { Divider() }
                }

                multiplierSlider(
                    title: "数量",
                    icon: "circle.grid.3x3.fill",
                    value: $sceneViewModel.particleCountMultiplier,
                    range: 0.0...2.0,
                    step: 0.05
                )
                multiplierSlider(
                    title: "大小",
                    icon: "circle.dotted.circle",
                    value: $sceneViewModel.particleSizeMultiplier,
                    range: 0.1...4.0,
                    step: 0.05
                )
                multiplierSlider(
                    title: "生命",
                    icon: "hourglass",
                    value: $sceneViewModel.particleLifetimeMultiplier,
                    range: 0.1...4.0,
                    step: 0.05
                )
                multiplierSlider(
                    title: "速度",
                    icon: "wind",
                    value: $sceneViewModel.particleSpeedMultiplier,
                    range: 0.1...4.0,
                    step: 0.05
                )

                HStack {
                    Spacer()
                    Button("恢复粒子默认") {
                        sceneViewModel.resetParticleOverrides()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func multiplierSlider(
        title: String,
        icon: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        HStack {
            Label(title, systemImage: icon)
                .frame(width: 60, alignment: .leading)
            Spacer()
            Slider(value: value, in: range, step: step)
                .frame(width: 100)
            Text(String(format: "%.2fx", value.wrappedValue))
                .font(.footnote)
                .frame(width: 45, alignment: .trailing)
        }
    }
}

extension URL {
    /// check if the URL is a directory and if it is reachable
    func isDirectoryAndReachable() throws -> Bool {
        guard try resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            return false
        }
        return try checkResourceIsReachable()
    }

    /// returns total allocated size of a the directory including its subFolders or not
    func directoryTotalAllocatedSize(includingSubfolders: Bool = false) throws -> Int? {
        guard try isDirectoryAndReachable() else { return nil }
        if includingSubfolders {
            guard
                let urls = FileManager.default.enumerator(at: self, includingPropertiesForKeys: nil)?.allObjects as? [URL] else { return nil }
            return try urls.lazy.reduce(0) {
                    (try $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0) + $0
            }
        }
        return try FileManager.default.contentsOfDirectory(at: self, includingPropertiesForKeys: nil).lazy.reduce(0) {
                 (try $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
                    .totalFileAllocatedSize ?? 0) + $0
        }
    }
}

private struct WorkshopCreditView: View {
    let wallpaper: WEWallpaper
    @State private var credit: WorkshopAttribution?

    private var itemID: String? {
        WorkshopAttribution.itemID(declared: wallpaper.project.workshopid?.rawValue,
                                   link: wallpaper.project.workshopurl,
                                   folder: wallpaper.wallpaperDirectory.lastPathComponent)
    }

    var body: some View {
        VStack(spacing: 8) {
            if let name = credit?.author ?? wallpaper.project.displayAuthor {
                HStack(spacing: 8) {
                    if let avatar = credit?.avatar {
                        AsyncImage(url: avatar) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill().frame(width: 32, height: 32)
                                    .clipShape(Circle()).accessibilityHidden(true)
                            }
                        }
                    }
                    Text(verbatim: name).lineLimit(2).multilineTextAlignment(.center)
                }
            }
            if let stars = credit?.stars {
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        ForEach(1...5, id: \.self) { index in
                            Image(systemName: index <= stars ? "star.fill" : "star")
                                .foregroundStyle(index <= stars ? Color.orange : Color.secondary.opacity(0.5))
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Rating"))
                    .accessibilityValue(Text(verbatim: "\(stars) / 5"))
                    if let votes = credit?.votes {
                        Text(verbatim: "(\(votes.formatted()))").foregroundStyle(.secondary)
                    }
                }.font(.caption)
            }
        }
        .task(id: itemID) {
            credit = nil
            guard let itemID else { return }
            let result = await WorkshopAttributionStore.shared.lookup(itemID)
            guard !Task.isCancelled else { return }
            credit = result
        }
    }
}

private struct SceneDiagnosticIndicator: View {
    let wallpaper: WEWallpaper
    @ObservedObject var model: SceneWallpaperViewModel

    var body: some View {
        if let selection = model.diagnosticSelection,
           selection.identity == wallpaper.wallpaperDirectory.standardizedFileURL.path {
            SceneDiagnosticBadge(
                journal: selection.journal,
                workshopID: WorkshopAttribution.itemID(
                    declared: wallpaper.project.workshopid?.rawValue,
                    link: wallpaper.project.workshopurl,
                    folder: wallpaper.wallpaperDirectory.lastPathComponent
                ),
                energySaving: selection.energySaving
            )
            .id(ObjectIdentifier(selection.journal))
        }
    }
}

private extension SceneDiagnostics.Snapshot {
    var status: (symbol: String, color: Color, title: String) {
        if phase == .failed {
            return ("xmark.octagon.fill", .red, String(localized: "Scene failed to start"))
        }
        if hasErrors {
            return ("exclamationmark.circle.fill", .red, String(localized: "Rendering errors detected"))
        }
        switch phase {
        case .loading: return ("clock", .secondary, String(localized: "Loading scene…"))
        case .waitingForFrame: return ("clock", .secondary, String(localized: "Waiting for first frame…"))
        case .playing, .failed: break
        }
        if hasWarnings {
            return ("exclamationmark.triangle.fill", .orange, String(localized: "Possible visual differences"))
        }
        return ("checkmark.circle", .green, String(localized: "No rendering errors detected"))
    }
}

private struct SceneDiagnosticBadge: View {
    @ObservedObject var journal: SceneDiagnostics
    let workshopID: String?
    let energySaving: Bool
    @State private var expanded = false

    var body: some View {
        let state = journal.snapshot
        let status = state.status
        Button { expanded = true } label: {
            HStack(spacing: 9) {
                Image(systemName: status.symbol).foregroundStyle(status.color).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Rendering diagnostics").fontWeight(.medium)
                    Text(status.title).foregroundStyle(.secondary).font(.callout)
                    if state.hasAudioIssue {
                        Text("Audio capture unavailable").foregroundStyle(.orange).font(.callout)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $expanded) {
            SceneDiagnosticDetail(journal: journal, workshopID: workshopID, energySaving: energySaving)
        }
    }
}

private struct SceneDiagnosticDetail: View {
    @ObservedObject var journal: SceneDiagnostics
    let workshopID: String?
    let energySaving: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var feedback = ""

    private func report() -> String {
        journal.snapshot.report(workshopID: workshopID, energySaving: energySaving)
    }

    private func saveReport() {
        let text = report()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Scene-diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                feedback = String(localized: "Report saved")
            } catch {
                feedback = String(localized: "Could not save report")
            }
        }
    }

    var body: some View {
        let state = journal.snapshot
        let status = state.status
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Rendering diagnostics").font(.title2.bold())
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Close")).keyboardShortcut(.cancelAction)
            }
            Label { Text(status.title).font(.headline) } icon: {
                Image(systemName: status.symbol).foregroundStyle(status.color)
            }
            if let totals = state.totals {
                HStack(spacing: 18) {
                    Text("Loaded").foregroundStyle(.secondary)
                    Text("Layers: \(totals.layers)")
                    Text("Effect passes: \(totals.effects)")
                    Text("Particle systems: \(totals.particles)")
                }
                .font(.callout).monospacedDigit()
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if state.issues.isEmpty {
                        Text("No issues recorded for this scene yet.").foregroundStyle(.secondary)
                    }
                    ForEach(SceneDiagnostics.Kind.allCases, id: \.self) { kind in
                        let list = state.issues.filter { $0.code.kind == kind }
                        if !list.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(kind.heading).font(.headline)
                                ForEach(list) { issue in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(issue.code.message)
                                        Text(issue.context).font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                    if state.truncated {
                        Text("Some additional entries were omitted.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: state.issues.isEmpty ? 38 : 222)
            Text("Checks runtime errors and fallbacks, not visual accuracy against the Windows original.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text(feedback).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Copy report") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    feedback = board.setString(report(), forType: .string)
                        ? String(localized: "Report copied") : String(localized: "Could not copy report")
                }
                Button("Save report…", action: saveReport)
            }
        }
        .padding(22)
        .frame(width: 516)
    }
}

private extension SceneDiagnostics.Kind {
    var heading: String {
        switch self {
        case .error: return String(localized: "Confirmed failures")
        case .warning: return String(localized: "Possible visual differences")
        case .audio: return String(localized: "Audio capture")
        }
    }
}

private extension SceneDiagnostics.Code {
    var message: String {
        switch self {
        case .sceneLoad: return String(localized: "The scene could not be loaded.")
        case .firstFrameTimeout: return String(localized: "The first frame did not appear in time.")
        case .gpuCommand: return String(localized: "Metal failed to execute a rendering command.")
        case .imageLayer: return String(localized: "An image layer failed to load.")
        case .textLayer: return String(localized: "A text layer failed to load.")
        case .particle: return String(localized: "A particle system failed to load.")
        case .particleChild: return String(localized: "A child particle system was skipped after a loading error.")
        case .effect: return String(localized: "An effect failed to load.")
        case .effectPass: return String(localized: "An effect pass failed to load.")
        case .blendPass: return String(localized: "A layer blending pass could not be created.")
        case .scriptCreate: return String(localized: "A layer script could not be created.")
        case .scriptInit: return String(localized: "A script threw an exception during setup.")
        case .scriptTick: return String(localized: "A script threw an exception during a frame update.")
        case .scriptEvent: return String(localized: "A script failed while handling an event.")
        case .scriptRead: return String(localized: "A script result could not be read.")
        case .scriptProperties: return String(localized: "A script failed while applying wallpaper settings.")
        case .scriptHost: return String(localized: "The script runtime could not configure scene layers.")
        case .material: return String(localized: "A material shader failed. A fallback was requested.")
        case .shaderTools: return String(localized: "Shader tools are unavailable. Simplified materials may look different.")
        case .textureInput: return String(localized: "A texture input was unavailable. A default may be used.")
        case .puppetMesh: return String(localized: "A deformation mesh failed to load. A flat image is used instead.")
        case .puppetOpacity: return String(localized: "Some parts of the animation may not fade as intended.")
        case .puppetMotion: return String(localized: "Skeletal animation could not start. The mesh may stay still.")
        case .clipping: return String(localized: "The original deformation mask could not be applied.")
        case .particleOperator: return String(localized: "An unsupported particle operator was skipped. Some particles may look or move differently.")
        case .particleMode: return String(localized: "An unknown child particle mode was treated as static.")
        case .refraction: return String(localized: "A particle refraction operation failed.")
        case .audioCapture: return String(localized: "System audio capture failed. Check the app’s recording permission.")
        case .audioUnsupported: return String(localized: "System audio capture is not available on this macOS version.")
        }
    }
}
