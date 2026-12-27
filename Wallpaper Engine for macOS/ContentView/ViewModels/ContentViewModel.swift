//
//  ContentViewModel.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/15.
//

import AVKit
import SwiftUI
import UniformTypeIdentifiers

class ContentViewModel: ObservableObject, DropDelegate {
    @AppStorage("SortingBy") var sortingBy: WEWallpaperSortingMethod = .name
    @AppStorage("SortingSequence") var sortingSequence: WEWallpaperSortingSequence = .increase
    
    @AppStorage("FRShowOnly")                   public var showOnly                     =                   FRShowOnly.all
    @AppStorage("FRType")                       public var type                         =                       FRType.all
    @AppStorage("FRAgeRating")                  public var ageRating                    =                  FRAgeRating.all
    @AppStorage("FRWidescreenResolution")       public var widescreenResolution         =       FRWidescreenResolution.all
    @AppStorage("FRUltraWidescreenResolution")  public var ultraWidescreenResolution    =  FRUltraWidescreenResolution.all
    @AppStorage("FRDualscreenResolution")       public var dualscreenResolution         =       FRDualscreenResolution.all
    @AppStorage("FRTriplescreenResolution")     public var triplescreenResolution       =     FRTriplescreenResolution.all
    @AppStorage("FRPortraitScreenResolution")   public var potraitscreenResolution      =   FRPortraitScreenResolution.all
    @AppStorage("FRMiscResolution")             public var miscResolution               =             FRMiscResolution.all
    @AppStorage("FRSource")                     public var source                       =                     FRSource.all
    @AppStorage("FRTag")                        public var tag                          =                        FRTag.all
    
    @AppStorage("FilterReveal") var isFilterReveal = false
    @AppStorage("WallpaperURLs") var wallpaperUrls = [URL]()
    @AppStorage("SelectedIndex") var selectedIndex = 0
    
    @AppStorage("ExplorerIconSize") var explorerIconSize: Double = 200
    
    @Published var isDisplaySettingsReveal = false
    @Published var importAlertPresented = false
    @Published var isStaging = false
    
    @Published var topTabBarSelection: Int = 0
    @Published var topTabBarHoverSelection: Int = -1
    
    @Published var wallpapers = [WEWallpaper]()
    @Published private(set) var libraryLoadState: LibraryLoadState = .loading

    enum LibraryLoadState {
        case loading, loaded, failed
    }

    /// Rejects stale background scans when imports or manual refreshes overlap.
    private var refreshGeneration = 0
    
    @Published var isUnsafeWallpaperWarningPresented = false
    
    @Published var hoveredWallpaper: WEWallpaper?
    
    @Published var isUnsubscribeConfirming = false
    @Published var removalError: String?
    @Published private(set) var workshopDetailPath: String?

    func showsWorkshopDetails(for wallpaper: WEWallpaper) -> Bool {
        wallpaper.project != .invalid &&
            workshopDetailPath == wallpaper.wallpaperDirectory.standardizedFileURL.path
    }

    func toggleWorkshopDetails(for wallpaper: WEWallpaper) {
        guard wallpaper.project != .invalid else { return }
        workshopDetailPath = showsWorkshopDetails(for: wallpaper)
            ? nil : wallpaper.wallpaperDirectory.standardizedFileURL.path
    }

    @MainActor
    func applyWorkshopWallpaper(_ wallpaper: WEWallpaper, player: WallpaperViewModel) {
        let path = wallpaper.wallpaperDirectory.standardizedFileURL.path
        player.nextCurrentWallpaper = wallpaper
        if player.currentWallpaper.wallpaperDirectory.standardizedFileURL.path == path {
            workshopDetailPath = path
        }
        // Mark the tile as installed immediately, even on a large library.
        if !wallpapers.contains(where: { $0.wallpaperDirectory.standardizedFileURL.path == path }) {
            wallpapers.append(wallpaper)
        }
        refresh()
    }

    func confirmRemoval(of wallpaper: WEWallpaper) {
        hoveredWallpaper = wallpaper
        isUnsubscribeConfirming = true
    }

    @MainActor
    func removeWallpaper(_ wallpaper: WEWallpaper, toTrash: Bool, player: WallpaperViewModel) async {
        let url = wallpaper.wallpaperDirectory.standardizedFileURL
        let root = WallpaperLibrary.directoryURL.standardizedFileURL
        hoveredWallpaper = nil
        do {
            guard url.isFileURL, url.deletingLastPathComponent().path == root.path,
                  !url.lastPathComponent.hasPrefix(".") else { throw CocoaError(.fileWriteNoPermission) }
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                do {
                    if toTrash {
                        try fm.trashItem(at: url, resultingItemURL: nil)
                    } else {
                        try fm.removeItem(at: url)
                    }
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    // Another window may already have removed this item.
                }
            }.value
            // Neither URL directory hints nor a previous in-flight scan may
            // leave an already deleted item selected or visible in the grid.
            wallpapers.removeAll { $0.wallpaperDirectory.standardizedFileURL.path == url.path }
            if player.currentWallpaper.wallpaperDirectory.standardizedFileURL.path == url.path {
                player.currentWallpaper = .empty
            }
            if workshopDetailPath == url.path { workshopDetailPath = nil }
            refresh()
        } catch {
            removalError = error.localizedDescription
        }
    }
    
    @Published var searchText = ""
    @Published var isWallpaperSearchRequested = false
    
    var importAlertError: WPImportError? = nil
    
    init() {
        refresh()
    }

    convenience init(isStaging: Bool, topTabBarSelection: Int = 0) {
        self.init()
        self.isStaging = isStaging
        self.topTabBarSelection = topTabBarSelection
    }
    
    private static func loadWallpapers(from directory: URL) throws -> [WEWallpaper] {
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )
        return contents.map { url in
            let allocatedSize = (
                try? url.directoryTotalAllocatedSize(includingSubfolders: true)
            ) ?? nil
            if let data = try? Data(contentsOf: url.appending(path: "project.json")), let project = try? JSONDecoder().decode(WEProject.self, from: data) {
                return WEWallpaper(
                    using: project,
                    where: url,
                    cachedWallpaperSize: allocatedSize
                )
            } else {
                return WEWallpaper(
                    using: .invalid,
                    where: url,
                    cachedWallpaperSize: allocatedSize
                )
            }
        }
    }
    
    var wallpaperSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchedWallpapers: [WEWallpaper] {
        let query = wallpaperSearchQuery
        guard !query.isEmpty else { return wallpapers }

        return wallpapers.filter { wallpaper in
            let project = wallpaper.project
            return project.title.localizedStandardContains(query)
                || project.type.localizedStandardContains(query)
                || project.description?.localizedStandardContains(query) == true
                || project.tags?.contains { $0.localizedStandardContains(query) } == true
                || project.workshopid?.rawValue.contains(query) == true
                || wallpaper.wallpaperDirectory.lastPathComponent.localizedStandardContains(query)
        }
    }
    
    private var filteredWallpapers: [WEWallpaper] {
        searchedWallpapers.filter { wallpaper in

            // Show Only
            var showOnly = FRShowOnly.none
            if let approved = wallpaper.project.approved, approved { showOnly.insert(.approved) }
            guard self.showOnly.contains(showOnly) else { return false }
            
            // Type
            var type = FRType.none
            switch wallpaper.project.type.lowercased() {
            case "video":
                type = .video
            case "scene":
                type = .scene
            case "web":
                type = .web
            case "application":
                type = .application
            default:
                break
            }
            guard self.type.contains(type) else { return false }
            
            // 
            
            // Age Rating
            var ageRating: FRAgeRating
            switch wallpaper.project.contentrating {
            case "Everyone":
                ageRating = .everyone
            case "Questionable":
                ageRating = .partialNudity
            case "Mature":
                ageRating = .mature
            default:
                ageRating = .none
            }
            guard self.ageRating.contains(ageRating) else { return false }
            
            // Tags
            var tags = FRTag.none
            var transformedTags: [FRTag] = []
            if let someTags = wallpaper.project.tags {
//                tags = someTags.map { tag in
//                    switch tag.lowercased() {
//                    case "abstract":
//                        return FRTag.abstract
//                    case "animal":
//                        return FRTag.animal
//                    case "anime":
//                        return FRTag.anime
//                    case "cartoon":
//                        return FRTag.cartoon
//                    case "cgi":
//                        return FRTag.cgi
//                    case "cyberpunk":
//                        return FRTag.cyberpunk
//                    case "fantasy":
//                        return FRTag.fantasy
//                    case "game":
//                        return FRTag.game
//                    case "girls":
//                        return FRTag.girls
//                    case "guys":
//                        return FRTag.guys
//                    case "landscape":
//                        return FRTag.landscape
//                    case "medieval":
//                        return FRTag.medieval
//                    case "memes":
//                        return FRTag.memes
//                    case "mmd":
//                        return FRTag.mmd
//                    case "music":
//                        return FRTag.music
//                    case "nature":
//                        return FRTag.nature
//                    case "pixelart":
//                        return FRTag.pixelArt
//                    case "relaxing":
//                        return FRTag.relaxing
//                    case "retro":
//                        return FRTag.retro
//                    case "sci-fi":
//                        return FRTag.sciFi
//                    case "sports":
//                        return FRTag.sports
//                    case "technology":
//                        return FRTag.technology
//                    case "television":
//                        return FRTag.television
//                    case "vehicle":
//                        return FRTag.vehicle
//                    default:
//                        return FRTag.unspecifiedGenre
//                    }
//                }
            } else {
                tags = .none
            }
            guard self.tag != .none else { return false }
            
            // Finish Filtering
            return true
        }
    }
    
    private var sortedWallpapers: [WEWallpaper] {
        filteredWallpapers.sorted {
            switch sortingBy {
            case .name:
                if $0.project.title <= $1.project.title,
                      sortingSequence == .increase
                 { return false }
                
                if $0.project.title >= $1.project.title,
                      sortingSequence == .decrease
                 { return false }
                
                return true
            case .rating:
                if $0.project.contentrating ?? "0" <= $1.project.contentrating ?? "0",
                      sortingSequence == .increase
                 { return false }
                
                if $0.project.contentrating ?? "0" >= $1.project.contentrating ?? "0",
                      sortingSequence == .decrease
                 { return false }
                
                return true
//            case .favorite:
//                return false
            case .fileSize:
                let leftSize = $0.wallpaperSize
                let rightSize = $1.wallpaperSize
                return sortingSequence == .increase
                    ? leftSize > rightSize
                    : leftSize < rightSize
            case .importDate:
                if $0.importDate == $1.importDate {
                    return $0.project.title.localizedStandardCompare(
                        $1.project.title
                    ) == .orderedAscending
                }
                return sortingSequence == .increase
                    ? $0.importDate > $1.importDate
                    : $0.importDate < $1.importDate
//            case .lastUpdated:
//                return false
            }
        }
    }
    
    var visibleWallpapers: [WEWallpaper] {
        sortedWallpapers
    }
    
    func toggleFilter() {
        isFilterReveal.toggle()
    }
    
    func alertImportModal(which error: WPImportError) {
        self.importAlertError = error
        self.importAlertPresented = true
    }
    
    func warningUnsafeWallpaperModal(which wallpaper: WEWallpaper) {
        self.isUnsafeWallpaperWarningPresented = true
    }
    
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let proposal = DropProposal(operation: .copy)
        return proposal
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let itemProvider = info.itemProviders(for: [UTType.fileURL]).first
        else {
            alertImportModal(which: .unkown)
            return false
        }
        itemProvider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
            guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil)
            else {
                self?.alertImportModal(which: .unkown)
                return
            }
            // Do something with the file url
            // remember to dispatch on main in case of a @State change
            guard let wallpaper = try? FileWrapper(url: url)
            else{
                self?.alertImportModal(which: .unkown)
                return
            }
            
            if wallpaper.isDirectory {
                guard wallpaper.fileWrappers?["project.json"] != nil
                else{
                    self?.alertImportModal(which: .doesNotContainWallpaper)
                    return
                }
                DispatchQueue.main.async {
                    try? FileManager.default.copyItem(
                        at: url,
                        to: WallpaperLibrary.directoryURL
                            .appending(path: url.lastPathComponent)
                    )
                }
            } else if wallpaper.isRegularFile { // hello.mp4
                guard let filename = wallpaper.filename, [".mp4", ".mov"].contains(filename.suffix(4).lowercased()) else { return }
                
                let wallpaperDirectoryWrapper = FileWrapper(directoryWithFileWrappers: [filename: wallpaper])
                
                let projectData = WEProject(file: filename,
                                            preview: "preview.jpg",
                                            title: String(filename.prefix(filename.count - 4)),
                                            type: "video")
                
                // Generate a thumbnail (preview) image for importing video wallpaper
                let asset = AVAsset(url: url)
                let imageGenerator = AVAssetImageGenerator(asset: asset)
                imageGenerator.appliesPreferredTrackTransform = true
                let time = CMTimeMake(value: 1, timescale: 1) // 第一帧的时间
                imageGenerator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { (_, cgImage, _, _, error) in
                    if let error = error {
                        print(error)
                    } else if let cgImage = cgImage {
                        if let data = NSBitmapImageRep(cgImage: cgImage).representation(using: NSBitmapImageRep.FileType.jpeg, properties: [:]) {
                            wallpaperDirectoryWrapper.addRegularFile(withContents: data, preferredFilename: "preview.jpg")
                            
                            wallpaperDirectoryWrapper.addRegularFile(withContents: try! JSONEncoder().encode(projectData), preferredFilename: "project.json")
                            
                            // Write to Work Directory
                            DispatchQueue.main.async {
                                do {
                                    try wallpaperDirectoryWrapper.write(
                                        to: WallpaperLibrary.directoryURL.appending(path: String(filename.prefix(filename.count - 4))),
                                        originalContentsURL: nil)
                                } catch {
                                    print(error)
                                    return
                                }
                            }
                        }
                    }
                }
            }
        }
        return true
    }
    
    public func refresh() {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let directory = WallpaperLibrary.directoryURL
        if wallpapers.isEmpty {
            libraryLoadState = .loading
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard self != nil else { return }
            let result = Result { try Self.loadWallpapers(from: directory) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshGeneration == generation else {
                    return
                }
                switch result {
                case .success(let wallpapers):
                    self.wallpapers = wallpapers
                    self.libraryLoadState = .loaded
                case .failure:
                    self.libraryLoadState = .failed
                }
            }
        }
    }
    
    /// Provide a filter reset to default function, usually being used to show all wallpapers without filtered
    public func reset() {
        self.showOnly                   = .all
        self.type                       = .all
        self.ageRating                  = .all
        self.widescreenResolution       = .all
        self.ultraWidescreenResolution  = .all
        self.dualscreenResolution       = .all
        self.triplescreenResolution     = .all
        self.potraitscreenResolution    = .all
        self.miscResolution             = .all
        self.source                     = .all
        self.tag                        = .all
    }
}

extension Array: RawRepresentable where Element: Codable {
    public init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let result = try? JSONDecoder().decode([Element].self, from: data)
        else {
            return nil
        }
        self = result
    }
    
    public var rawValue: String {
        guard let data = try? JSONEncoder().encode(self),
              let result = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return result
    }
}
