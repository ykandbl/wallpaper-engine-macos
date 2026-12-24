//
//  AssetResolver.swift
//  Wallpaper Engine for macOS
//
//  Virtual file system for scene asset resolution. Looks up assets
//  in two locations with priority:
//    1. The wallpaper's own package/folder (via WEContentReader)
//    2. The Wallpaper Engine shared assets folder (via FileManager)
//
//  A miss-cache avoids repeated FileManager stat calls for assets
//  that have already been confirmed missing.
//
//  Validates: Requirements 4.1, 4.2, 4.3
//

import Foundation

public final class AssetResolver {

    /// Accept a copied assets directory or its parent. Renaming the directory
    /// on the Mac is fine as long as its contents retain the expected layout.
    public static func sharedRoot(in selection: URL) -> URL? {
        let fm = FileManager.default
        for folder in [selection, selection.appendingPathComponent("assets")] {
            let shaders = folder.appendingPathComponent("shaders")
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: shaders.path, isDirectory: &isDirectory),
               isDirectory.boolValue, fm.isReadableFile(atPath: shaders.path) {
                return folder.standardizedFileURL
            }
        }
        return nil
    }

    // MARK: - Public

    /// Resolves and reads an asset by path.
    ///
    /// Resolution order:
    /// 1. Wallpaper package/folder (via `WEContentReader`)
    /// 2. Engine assets folder (via `FileManager`)
    ///
    /// - Parameter path: Relative asset path (e.g. "materials/Splash.json",
    ///   "shaders/generic.vert").
    /// - Returns: Raw bytes of the asset.
    /// - Throws: `AssetResolverError.notFound` if not in either source.
    public func read(_ path: String) throws -> Data {
        if missCache.contains(path) {
            throw AssetResolverError.notFound(path)
        }

        // 1. Try wallpaper package first
        if wallpaperReader.contains(path) {
            return try wallpaperReader.read(path)
        }

        // 2. Try engine assets folder
        if let url = sharedFile(path) {
            do {
                return try Data(contentsOf: url)
            } catch {
                throw AssetResolverError.ioError(error.localizedDescription)
            }
        }

        // Not found anywhere — cache the miss
        missCache.insert(path)
        throw AssetResolverError.notFound(path)
    }

    /// Checks whether an asset exists without reading it.
    public func contains(_ path: String) -> Bool {
        if missCache.contains(path) { return false }
        if wallpaperReader.contains(path) { return true }
        return sharedFile(path) != nil
    }

    private func sharedFile(_ name: String) -> URL? {
        guard let root = engineAssetsURL else { return nil }
        return WEFolderReader.file(named: name, under: root)
    }

    /// Clears the miss cache (useful if the engine assets path changes).
    public func resetMissCache() {
        missCache.removeAll()
    }

    // MARK: - Init

    /// - Parameters:
    ///   - wallpaperReader: Content reader for the wallpaper's own assets.
    ///   - engineAssetsURL: URL to the Wallpaper Engine shared assets folder
    ///     (e.g. `~/Library/Application Support/.../assets/`). Nil if not configured.
    public init(wallpaperReader: WEContentReader, engineAssetsURL: URL?) {
        self.wallpaperReader = wallpaperReader
        self.engineAssetsURL = engineAssetsURL
    }

    // MARK: - Private

    private let wallpaperReader: WEContentReader
    private let engineAssetsURL: URL?
    private var missCache: Set<String> = []
}
