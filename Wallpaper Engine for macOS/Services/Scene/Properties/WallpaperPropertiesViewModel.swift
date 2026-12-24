//
//  WallpaperPropertiesViewModel.swift
//  Wallpaper Engine for macOS
//
//  Bridges property parsing, persistence, and renderer integration.
//  Publishes property descriptors and current values for the SwiftUI panel.
//  Writes user-adjusted values into the SceneRenderer's overlay dictionary.
//
//  Validates: Requirements 2.1, 2.8, 3.1, 3.7, 4.2, 5.3
//

import Foundation
import Combine

/// Serializes property-file mutations away from the main actor. A continuous
/// slider gesture can emit dozens of values per second; synchronously reading,
/// encoding, and atomically replacing the complete JSON file for every value
/// stalls both the properties UI and the main-thread MTKView display link.
private actor WEPropertyPersistenceWriter {
    private let store = WEPropertyStore()
    private var latestRevisionByWallpaper: [String: UInt64] = [:]

    func save(
        wallpaperID: String,
        values: [String: WEPropertyValue],
        revision: UInt64
    ) {
        guard accept(revision: revision, wallpaperID: wallpaperID) else {
            return
        }
        store.save(wallpaperID: wallpaperID, values: values)
    }

    func remove(wallpaperID: String, revision: UInt64) {
        guard accept(revision: revision, wallpaperID: wallpaperID) else {
            return
        }
        store.remove(wallpaperID: wallpaperID)
    }

    private func accept(revision: UInt64, wallpaperID: String) -> Bool {
        let latest = latestRevisionByWallpaper[wallpaperID] ?? 0
        guard revision >= latest else { return false }
        latestRevisionByWallpaper[wallpaperID] = revision
        return true
    }
}

@MainActor
public final class WallpaperPropertiesViewModel: ObservableObject {

    // MARK: - Published State

    @Published public private(set) var properties: [WEPropertyDescriptor] = []
    @Published public var currentValues: [String: WEPropertyValue] = [:]
    @Published public private(set) var hasProperties: Bool = false

    @Published public private(set) var visibleProperties: [WEPropertyDescriptor] = []

    // MARK: - Dependencies

    private let store = WEPropertyStore()
    private let persistenceWriter = WEPropertyPersistenceWriter()
    private var wallpaperID: String = ""
    private var defaults: [String: WEPropertyValue] = [:]
    private var visibilityDependencyKeys: Set<String> = []
    private var persistenceTask: Task<Void, Never>?
    private var persistenceRevision: UInt64 = 0
    private var hasPendingPersistence = false

    /// Callback to push updated values to the renderer.
    /// Set by the view layer when connecting to SceneRenderer.
    public var onValuesChanged: (([String: WESceneSettingValue]) -> Void)?

    // MARK: - Public API

    /// Called when a wallpaper loads. Parses properties and restores persisted values.
    public func load(projectData: Data, wallpaperID: String) {
        flushPendingPersistence()
        self.wallpaperID = wallpaperID
        self.properties = WEPropertyParser.parse(projectData: projectData)
        self.hasProperties = !properties.isEmpty
        visibilityDependencyKeys =
            ChainedConditionEvaluator.conditionDependencyKeys(in: properties)

        // Build defaults map
        defaults = [:]
        for prop in properties {
            defaults[prop.id] = prop.defaultValue
        }

        // Restore only values still declared by this wallpaper, normalizing
        // them against the current descriptor. This prevents stale keys from
        // older project.json revisions reaching the renderer and migrates
        // legacy untyped slider/combo/bool values safely.
        let persisted = store.load(wallpaperID: wallpaperID)
        var restored: [String: WEPropertyValue] = [:]
        for prop in properties {
            if let value = persisted[prop.id],
               let normalized = WEPropertyStore.normalize(
                   value: value,
                   descriptor: prop
               ) {
                restored[prop.id] = normalized
            }
        }

        // Merge: persisted overrides defaults
        currentValues = defaults.merging(restored) { _, persisted in persisted }
        refreshVisibleProperties()

        // Push to renderer
        pushToRenderer()
    }

    /// Called when user adjusts a value.
    public func setValue(_ value: WEPropertyValue, forKey key: String) {
        guard let descriptor = properties.first(where: { $0.id == key }),
              let normalized = WEPropertyStore.normalize(
                  value: value,
                  descriptor: descriptor
              ) else {
            return
        }
        guard currentValues[key] != normalized else { return }
        currentValues[key] = normalized
        if visibilityDependencyKeys.contains(key) {
            refreshVisibleProperties()
        }
        schedulePersistence()
        pushToRenderer()
    }

    /// Reset all to defaults from project.json.
    public func resetToDefaults() {
        cancelPendingPersistence()
        let resetWallpaperID = wallpaperID
        persistenceRevision &+= 1
        let revision = persistenceRevision
        let writer = persistenceWriter
        if !resetWallpaperID.isEmpty {
            Task {
                await writer.remove(
                    wallpaperID: resetWallpaperID,
                    revision: revision
                )
            }
        }
        currentValues = defaults
        refreshVisibleProperties()
        pushToRenderer()
    }

    /// Unload (wallpaper changed or removed).
    public func unload() {
        flushPendingPersistence()
        properties = []
        currentValues = [:]
        visibleProperties = []
        hasProperties = false
        defaults = [:]
        visibilityDependencyKeys = []
        wallpaperID = ""
        onValuesChanged?([:])
    }

    // MARK: - Private

    /// Rebuild the filtered list only when its inputs have changed. This is
    /// deliberately outside the SwiftUI view's computed body so a scroll
    /// gesture cannot repeatedly traverse the condition dependency graph.
    private func refreshVisibleProperties() {
        let refreshed = ChainedConditionEvaluator.visibleProperties(
            in: properties,
            values: currentValues
        )
        if refreshed != visibleProperties {
            visibleProperties = refreshed
        }
    }

    /// Coalesce continuous control changes into one disk write after the
    /// gesture settles. Renderer updates remain immediate; only persistence is
    /// delayed, and switching wallpapers flushes the final snapshot.
    private func schedulePersistence() {
        guard !wallpaperID.isEmpty else { return }
        persistenceTask?.cancel()
        hasPendingPersistence = true
        persistenceRevision &+= 1

        let revision = persistenceRevision
        let persistedWallpaperID = wallpaperID
        let values = userModifiedValues()
        let writer = persistenceWriter
        persistenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await writer.save(
                wallpaperID: persistedWallpaperID,
                values: values,
                revision: revision
            )
            guard let self, self.persistenceRevision == revision else {
                return
            }
            self.hasPendingPersistence = false
            self.persistenceTask = nil
        }
    }

    private func flushPendingPersistence() {
        guard hasPendingPersistence, !wallpaperID.isEmpty else { return }
        persistenceTask?.cancel()
        persistenceTask = nil
        hasPendingPersistence = false
        persistenceRevision &+= 1

        let revision = persistenceRevision
        let persistedWallpaperID = wallpaperID
        let values = userModifiedValues()
        let writer = persistenceWriter
        Task {
            await writer.save(
                wallpaperID: persistedWallpaperID,
                values: values,
                revision: revision
            )
        }
    }

    private func cancelPendingPersistence() {
        persistenceTask?.cancel()
        persistenceTask = nil
        hasPendingPersistence = false
    }

    private func pushToRenderer() {
        let nonRenderableKeys = Set(
            properties.filter {
                $0.type == .group
                    || $0.type == .text
                    || ($0.type == .scenetexture && !$0.sceneTextureIsPicker)
            }.map { $0.id }
        )
        let renderableValues = currentValues.filter { !nonRenderableKeys.contains($0.key) }
        let sceneValues = renderableValues.toSceneSettingValues()
        onValuesChanged?(sceneValues)
    }

    /// Returns only values that differ from defaults (for minimal persistence).
    private func userModifiedValues() -> [String: WEPropertyValue] {
        var modified: [String: WEPropertyValue] = [:]
        for (key, value) in currentValues {
            if let def = defaults[key], def != value {
                modified[key] = value
            }
        }
        return modified
    }
}
