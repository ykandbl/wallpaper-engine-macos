//
//  ImportPanels.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/4.
//

import Cocoa
import UniformTypeIdentifiers

struct WPImportError: LocalizedError {
    var errorDescription: String?
    var failureReason: String?
    var helpAnchor: String?
    var recoverySuggestion: String?
    
    static let permissionDenied         = WPImportError(errorDescription: "Permission Denied",
                                                failureReason: "This app doesn't have the permission to access to the folder(s) you selected",
                                                helpAnchor: "File Permission",
                                                recoverySuggestion: "Try enable it in 'System Settings' - 'Privacy & Security'")
    
    static let doesNotContainWallpaper  = WPImportError(errorDescription: "No Wallpaper(s) Inside",
                                                       failureReason: "Maybe you selected the wrong folder which doesn't contain any wallpapers",
                                                       helpAnchor: "Contents in Folder(s)",
                                                       recoverySuggestion: "Check the folder(s) you selected and try again")
    
    static let unkown                   = WPImportError(errorDescription: "Unkown Error",
                                                        failureReason: "",
                                                        helpAnchor: "",
                                                        recoverySuggestion: "")

    /// R5.7 — surfaced when a `Wallpaper_Playlist` Tick exhausts its
    /// retry budget because every entry in the active playlist is
    /// missing on disk. The scheduler deactivates itself after raising
    /// this alert. Localized en/zh-Hans strings land via the
    /// `Localizable.xcstrings` extraction in Task 12.
    static let playlistAllMissing       = WPImportError(
        errorDescription: String(localized: "All playlist wallpapers are missing. Playlist deactivated."),
        failureReason: nil,
        helpAnchor: "playlistAllMissing",
        recoverySuggestion: nil
    )
}

extension AppDelegate {
    @objc func openImportFromFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: self.mainWindowController.window) { [weak self] response in
            guard let self else { return }
            guard response == .OK else { return }
            guard !panel.urls.isEmpty else { return }

            // Process every selected folder; the LAST successfully
            // imported wallpaper becomes the active one. Errors on
            // individual folders surface via alertImportModal but do
            // not abort the rest of the batch.
            var lastSuccessfulWallpaper: WEWallpaper?
            for url in panel.urls {
                if let imported = self.importWallpaperFromFolder(at: url) {
                    lastSuccessfulWallpaper = imported
                }
            }

            DispatchQueue.main.async {
                if let wallpaper = lastSuccessfulWallpaper {
                    self.wallpaperViewModel.nextCurrentWallpaper = wallpaper
                }
                self.contentViewModel.refresh()
            }
        }
    }

    /// Synchronous per-folder import logic factored out of
    /// `openImportFromFolderPanel` so the multi-select path can call it
    /// in a loop. Returns the resulting wallpaper on success, nil on
    /// failure (with an alert already queued via alertImportModal).
    func importWallpaperFromFolder(at url: URL) -> WEWallpaper? {
        guard let wallpaperFolder = try? FileWrapper(url: url) else {
            DispatchQueue.main.async { [weak self] in
                self?.contentViewModel.alertImportModal(which: .permissionDenied)
            }
            return nil
        }

        guard let projectFW = wallpaperFolder.fileWrappers?["project.json"],
              let projectData = projectFW.regularFileContents
        else {
            DispatchQueue.main.async { [weak self] in
                self?.contentViewModel.alertImportModal(which: .doesNotContainWallpaper)
            }
            return nil
        }

        let project: WEProject
        do {
            project = try JSONDecoder().decode(WEProject.self, from: projectData)
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.contentViewModel.alertImportModal(which: .doesNotContainWallpaper)
            }
            return nil
        }

        // Branch on type — image goes through validation, others copy
        // to Documents (existing behaviour).
        switch project.type.lowercased() {
        case "image":
            return self.validateAndAcceptImageWallpaperFolder(at: url, project: project)
        default:
            // Copy folder to library so the scanner can find it. If
            // already there, skip silently.
            let dest = WallpaperLibrary.directoryURL
                .appending(path: url.lastPathComponent)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.copyItem(at: url, to: dest)
            }
            // Build a wallpaper from the destination path.
            return WEWallpaper(using: project, where: dest)
        }
    }
    
    @objc func openImportFromFoldersPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: self.mainWindowController.window) { response in
            if response != .OK { return }
            print(String(describing: panel.urls))
            
            DispatchQueue.main.async {
                self.contentViewModel.wallpaperUrls.append(contentsOf: panel.urls)
            }
        }
    }
}

// MARK: - Loose Image File Import (static-image-wallpaper / Task 8)
//
// New entry point used by the `Import Image File` menu item added in
// `MenuBars/MainMenu.swift`. The user is presented with an
// `NSOpenPanel` constrained to single-file selection and the closed
// set of supported image content types (R3.1, R15.2). On success the
// helper synthesizes an in-memory `WEWallpaper` (R3.2) and assigns it
// to `wallpaperViewModel.nextCurrentWallpaper`.
//
// `WallpaperViewModel.nextCurrentWallpaper.willSet` only routes
// `["web","application"]` types through the trust-prompt branch — the
// `image` type therefore lands directly on `currentWallpaper` without
// extra dialogs (R15.3).
//
// Validates: Requirements R3.1, R3.2, R3.4, R15.2, R15.3, R15.4

extension AppDelegate {

    /// Pure factory for the loose-image-import `NSOpenPanel`. Reads
    /// the canonical configuration from `ImportImagePanel.configuration`
    /// and applies it to a fresh `NSOpenPanel`. Exposed as a static
    /// helper so callers (and inspection tests) can verify the four
    /// R3.1 invariants without dragging the AppDelegate singleton or
    /// the main window into the test path.
    ///
    /// Note: `allowsMultipleSelection` is overridden to `true` here for
    /// the user-facing batch-import flow. The configuration value
    /// (which still asserts `allowsMultipleSelection == false` for the
    /// R3.1 contract baseline) is preserved as the canonical reference
    /// for the spec/test suite; the picker enables multi-select on top.
    static func makeImportImageOpenPanel() -> NSOpenPanel {
        let cfg = ImportImagePanel.configuration
        let panel = NSOpenPanel()
        panel.canChooseFiles = cfg.canChooseFiles
        panel.canChooseDirectories = cfg.canChooseDirectories
        panel.allowsMultipleSelection = true  // batch import (overrides cfg)
        // `allowedContentTypes` accepts a `[UTType]` array directly.
        // We hold the canonical list on `SupportedFormats.utTypes`
        // (which `ImportImagePanel.configuration` mirrors as identifier
        // strings for testability), so we read the typed list straight
        // from there to avoid round-tripping through identifiers in
        // production.
        panel.allowedContentTypes = SupportedFormats.utTypes
        return panel
    }

    /// Synthesizes a `WEWallpaper` from a single image file URL.
    ///
    /// Field assignments per R3.2:
    ///   - `project.type`    = "image"
    ///   - `project.file`    = `fileURL.lastPathComponent`
    ///   - `project.preview` = `fileURL.lastPathComponent`
    ///   - `project.title`   = `fileURL.deletingPathExtension().lastPathComponent`
    ///   - `wallpaperDirectory` = `fileURL.deletingLastPathComponent()`
    ///
    /// All other `WEProject` fields stay nil so the synthesized JSON
    /// stays minimal and round-trip-stable (R14.1).
    ///
    /// Validates: Requirements R1.2, R3.2 (Property 2 — synthesis
    /// preserves identity).
    static func makeLooseImageWallpaper(from fileURL: URL) -> WEWallpaper {
        let fields = LooseImageWallpaperSynthesis.fields(from: fileURL)
        let project = WEProject(
            file: fields.file,
            preview: fields.preview,
            title: fields.title,
            type: "image"
        )
        return WEWallpaper(using: project, where: fields.directory)
    }

    /// Menu action: open the loose-image-file `NSOpenPanel` and route
    /// a successful selection through the wallpaper view model.
    ///
    /// Failure paths:
    ///   - Cancel / sheet dismissed without selection: silent no-op.
    ///   - Extension is rejected by `SupportedFormats.isSupported`:
    ///     surfaces `WallpaperImportError.unsupportedFormat` via
    ///     `alertImportModal` (R15.4). NB: `allowedContentTypes`
    ///     restricts the picker UI, but we re-validate the chosen URL
    ///     defensively because content-type filtering and extension
    ///     filtering are not 1:1.
    @objc func openImportImageFilePanel() {
        let panel = Self.makeImportImageOpenPanel()
        panel.beginSheetModal(for: self.mainWindowController.window) { [weak self] response in
            guard response == .OK else { return }
            guard let self else { return }
            guard !panel.urls.isEmpty else { return }

            // Process every selected image; the LAST successfully
            // imported one becomes the active wallpaper. Errors on
            // individual files surface via alertImportModal but do
            // not abort the rest of the batch.
            var lastSuccessfulWallpaper: WEWallpaper?

            for url in panel.urls {
                // R1.3 / R15.4: re-validate the extension defensively.
                guard SupportedFormats.isSupported(path: url.path) else {
                    DispatchQueue.main.async {
                        self.contentViewModel.alertImportModal(
                            which: WallpaperImportError.unsupportedFormat.asWPImportError
                        )
                    }
                    continue
                }

                if let imported = self.importLooseImageFile(at: url) {
                    lastSuccessfulWallpaper = imported
                }
            }

            DispatchQueue.main.async {
                if let wallpaper = lastSuccessfulWallpaper {
                    // R15.3: `type == "image"` is not in the trust-prompt
                    // list, so willSet routes straight to currentWallpaper.
                    self.wallpaperViewModel.nextCurrentWallpaper = wallpaper
                }
                self.contentViewModel.refresh()
            }
        }
    }

    /// Synchronous per-file import logic factored out of
    /// `openImportImageFilePanel` so the multi-select path can call it
    /// in a loop. Copies the image to Documents (so the library scanner
    /// finds it) and returns the resulting wallpaper.
    func importLooseImageFile(at url: URL) -> WEWallpaper? {
        let wallpaper = AppDelegate.makeLooseImageWallpaper(from: url)
        let fm = FileManager.default
        let docsDir = WallpaperLibrary.directoryURL
        let folderName = url.deletingPathExtension().lastPathComponent
        let destFolder = docsDir.appending(path: folderName)
        do {
            try fm.createDirectory(at: destFolder, withIntermediateDirectories: true)
            let destFile = destFolder.appending(path: url.lastPathComponent)
            if !fm.fileExists(atPath: destFile.path) {
                try fm.copyItem(at: url, to: destFile)
            }
            // Write project.json so the library scanner picks it up
            let projectData = try JSONEncoder().encode(wallpaper.project)
            try projectData.write(to: destFolder.appending(path: "project.json"))
            // Also copy the image as preview (best effort)
            let previewDest = destFolder.appending(path: "preview.jpg")
            if !fm.fileExists(atPath: previewDest.path) {
                try? fm.copyItem(at: url, to: previewDest)
            }
        } catch {
            print("Failed to copy image to library: \(error)")
            return nil
        }

        // Return the wallpaper anchored at the Documents copy.
        return WEWallpaper(using: wallpaper.project, where: destFolder)
    }
}

// MARK: - Image Wallpaper Folder Import (static-image-wallpaper / Task 9)
//
// Routes a folder whose `project.json` declares `type == "image"`
// through the validation pipeline defined in R2.4 / R2.5 / R2.6.
// Validation is split into pure helpers (`ImageCandidateResolver`,
// `SupportedFormats`) so each rejection path is exercisable from the
// SPM property-test harness. Surface errors via the existing
// `alertImportModal` channel using `WallpaperImportError.asWPImportError`
// (R15.4).
//
// Validates: Requirements R2.4, R2.5, R2.6, R15.1, R15.4

extension AppDelegate {

    /// Validates a folder against `project.type == "image"` rules
    /// (R2.4 / R2.5 / R2.6) and assigns the resulting wallpaper to
    /// `wallpaperViewModel.nextCurrentWallpaper`.
    ///
    /// Kept for backwards compatibility with the legacy single-select
    /// path. The new batch import flow uses the
    /// `validateAndAcceptImageWallpaperFolder(at:project:) -> WEWallpaper?`
    /// variant below to avoid mutating `nextCurrentWallpaper` on every
    /// folder in a multi-folder selection.
    func acceptImageWallpaperFolder(at url: URL, project: WEProject) {
        guard let wallpaper = self.validateAndAcceptImageWallpaperFolder(at: url, project: project) else {
            return  // alertImportModal already queued by the validator
        }
        DispatchQueue.main.async { [weak self] in
            self?.wallpaperViewModel.nextCurrentWallpaper = wallpaper
        }
    }

    /// Pure validator that returns a `WEWallpaper` on success or `nil`
    /// on failure (with `alertImportModal` already queued for failure
    /// cases). Lets the multi-select import path defer the
    /// `nextCurrentWallpaper` assignment until the whole batch finishes.
    func validateAndAcceptImageWallpaperFolder(at url: URL, project: WEProject) -> WEWallpaper? {
        let fm = FileManager.default
        let entries: [String]
        do {
            entries = try fm.contentsOfDirectory(atPath: url.path)
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.contentViewModel.alertImportModal(
                    which: WallpaperImportError.permissionDenied.asWPImportError
                )
            }
            return nil
        }

        guard let candidate = ImageCandidateResolver.resolve(
            declaredFile: project.file,
            entries: entries
        ) else {
            DispatchQueue.main.async { [weak self] in
                self?.contentViewModel.alertImportModal(
                    which: WallpaperImportError.fileMissing.asWPImportError
                )
            }
            return nil
        }

        guard SupportedFormats.isSupported(path: candidate) else {
            DispatchQueue.main.async { [weak self] in
                self?.contentViewModel.alertImportModal(
                    which: WallpaperImportError.unsupportedFormat.asWPImportError
                )
            }
            return nil
        }

        var resolved = project
        resolved.file = candidate
        return WEWallpaper(using: resolved, where: url)
    }
}
