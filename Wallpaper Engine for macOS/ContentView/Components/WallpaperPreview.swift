//
//  WallpaperPreview.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/15.
//

import SwiftUI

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
                    HStack {
                        Image(systemName: "person.crop.circle")
                            .resizable()
                            .frame(width: 32, height: 32)
                        Text(
                            wallpaperViewModel.currentWallpaper.project.displayAuthor
                                ?? String(localized: "Unkown Author")
                        )
                    }
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: "star")
                            Image(systemName: "star")
                            Image(systemName: "star")
                            Image(systemName: "star")
                            Image(systemName: "star")
                        }
                        .font(.caption)
                        Button { } label: {
                            Image(systemName: "heart")
                        }
                        .disabled(true)
                    }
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
                            deleteCurrentWallpaper()
                        } label: {
                            Label("取消订阅", systemImage: "xmark")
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

    /// Deletes the current wallpaper from the library and refreshes the list.
    private func deleteCurrentWallpaper() {
        let url = wallpaperViewModel.currentWallpaper.wallpaperDirectory
        let fm = FileManager.default

        // Confirm deletion
        let alert = NSAlert()
        alert.messageText = "确认删除壁纸"
        alert.informativeText = "将永久删除「\(wallpaperViewModel.currentWallpaper.project.title)」及其所有文件。此操作不可撤销。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // Delete the wallpaper folder
        try? fm.removeItem(at: url)

        // Refresh the wallpaper list
        viewModel.refresh()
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
