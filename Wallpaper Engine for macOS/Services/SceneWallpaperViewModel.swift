//
//  SceneWallpaperViewModel.swift
//  Wallpaper Engine for macOS
//
//  ViewModel for scene wallpaper rendering. Manages the loading
//  lifecycle and provides the loaded scene to the view layer.
//
//  Validates: Requirements 8.1, 8.2
//

import Foundation
import CryptoKit
import Metal
import Combine
import AppKit

/// One-way ownership transfer from the background loader to MainActor. The
/// worker completes IO, Metal preparation, and scene-owned script activation
/// before returning; all subsequent mutation and rendering happen on MainActor.
private struct SceneLoadTransfer: @unchecked Sendable {
    let scene: WELoadedScene
}

/// One stable SwiftUI/Metal presentation slot. A pending slot is inserted
/// behind the currently-presented slot, renders a real drawable, and keeps the
/// same identity when it is promoted after its first successful GPU frame.
struct SceneRenderLayer: Identifiable {
    let id: UUID
    let token: WallpaperTransitionToken
    let renderer: SceneRenderer
    let scene: WELoadedScene
    var isPresented: Bool
}

/// Serializes scene IO/shader/Metal/script preparation away from MainActor.
/// Each scene owns its JavaScript VM, and ownership is transferred only after
/// activation finishes, so the render thread never accesses it concurrently.
private actor SceneLoadingWorker {
    func load(
        wallpaperURL: URL,
        engineAssetsURL: URL?,
        device: MTLDevice,
        qualityConfig: SceneQualityConfig,
        diagnostics: SceneDiagnostics,
        progress: @escaping @Sendable (SceneLoader.Progress) -> Void
    ) throws -> SceneLoadTransfer {
        try Task.checkCancellation()
        let loader = SceneLoader()
        let scene = try loader.load(
            wallpaperURL: wallpaperURL,
            engineAssetsURL: engineAssetsURL,
            device: device,
            qualityConfig: qualityConfig,
            diagnostics: diagnostics,
            isCancelled: { Task.isCancelled },
            progress: progress
        )
        try Task.checkCancellation()
        try scene.activatePendingTextScripts(isCancelled: {
            Task.isCancelled
        })
        try Task.checkCancellation()
        if scene.usesScriptModels {
            let identity = wallpaperURL.standardizedFileURL.path
            let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            let storage = WallpaperLibrary.directoryURL.deletingLastPathComponent()
                .appendingPathComponent("SceneState", isDirectory: true)
                .appendingPathComponent(key + ".json")
            scene.scriptEngine?.configureLocalStorage(at: storage)
        }
        return SceneLoadTransfer(scene: scene)
    }
}

@MainActor
public final class SceneWallpaperViewModel: ObservableObject {

    // MARK: - Published state

    struct DiagnosticSelection {
        let identity: String
        let journal: SceneDiagnostics
        let energySaving: Bool
    }
    @Published private(set) var diagnosticSelection: DiagnosticSelection?
    private var visibleDiagnostics: DiagnosticSelection?
    @Published public private(set) var loadedScene: WELoadedScene?
    @Published public private(set) var loadError: SceneRendererError?
    @Published public private(set) var loadProgress: Double = 0
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var transitionState = WallpaperTransitionState()
    @Published private(set) var renderLayers: [SceneRenderLayer] = []

    /// Playback speed for scene animations (1.0 = normal).
    @Published public var playbackSpeed: Double = 1.0 {
        didSet {
            selectedWallpaperRenderer?.playbackSpeed = Float(playbackSpeed)
            // Persist per-wallpaper
            if !currentWallpaperID.isEmpty {
                UserDefaults.standard.set(playbackSpeed, forKey: "scene_speed_\(currentWallpaperID)")
            }
        }
    }

    /// Scene audio volume [0.0, 1.0]. Synced to SceneAudioManager.masterVolume.
    /// Persisted per-wallpaper via UserDefaults key "scene_volume_{wallpaperID}".
    @Published public var sceneVolume: Double = 1.0 {
        didSet {
            if transitionState.pending == nil {
                audioManager?.masterVolume = Float(sceneVolume)
            }
            guard !suppressPersistence, !currentWallpaperID.isEmpty else { return }
            UserDefaults.standard.set(sceneVolume, forKey: "scene_volume_\(currentWallpaperID)")
        }
    }

    /// Whether the loaded scene contains any particle systems.
    @Published public private(set) var hasParticles: Bool = false

    /// Scene audio manager for sound object playback (scene-audio-playback).
    public private(set) var audioManager: SceneAudioManager?

    /// Whether parallax is disabled by the user (per-wallpaper setting).
    @Published public var disableParallax: Bool = false {
        didSet {
            selectedWallpaperRenderer?.disableParallax = disableParallax
            guard !suppressPersistence, !currentWallpaperID.isEmpty else { return }
            UserDefaults.standard.set(disableParallax, forKey: "scene_noparallax_\(currentWallpaperID)")
        }
    }

    /// Particle count multiplier (0.0 ... 2.0).
    @Published public var particleCountMultiplier: Double = 1.0 {
        didSet { applyParticleOverrides(persist: true) }
    }
    /// Particle size multiplier (0.1 ... 4.0).
    @Published public var particleSizeMultiplier: Double = 1.0 {
        didSet { applyParticleOverrides(persist: true) }
    }
    /// Particle lifetime multiplier (0.1 ... 4.0).
    @Published public var particleLifetimeMultiplier: Double = 1.0 {
        didSet { applyParticleOverrides(persist: true) }
    }
    /// Particle speed multiplier (0.1 ... 4.0).
    @Published public var particleSpeedMultiplier: Double = 1.0 {
        didSet { applyParticleOverrides(persist: true) }
    }

    private func applyParticleOverrides(persist: Bool) {
        selectedWallpaperRenderer?.particleOverrides = WEParticleInstanceOverrides(
            count: Float(particleCountMultiplier),
            size: Float(particleSizeMultiplier),
            lifetime: Float(particleLifetimeMultiplier),
            speed: Float(particleSpeedMultiplier)
        )
        guard persist, !suppressPersistence, !currentWallpaperID.isEmpty else { return }
        let d = UserDefaults.standard
        d.set(particleCountMultiplier, forKey: "scene_pcount_\(currentWallpaperID)")
        d.set(particleSizeMultiplier, forKey: "scene_psize_\(currentWallpaperID)")
        d.set(particleLifetimeMultiplier, forKey: "scene_plife_\(currentWallpaperID)")
        d.set(particleSpeedMultiplier, forKey: "scene_pspeed_\(currentWallpaperID)")
    }

    /// Reset all particle overrides to 1.0 (defaults).
    public func resetParticleOverrides() {
        particleCountMultiplier = 1.0
        particleSizeMultiplier = 1.0
        particleLifetimeMultiplier = 1.0
        particleSpeedMultiplier = 1.0
    }

    /// Current wallpaper ID for per-wallpaper settings.
    public var currentWallpaperID: String = "" {
        didSet {
            // Restore persisted speed for this wallpaper
            let key = "scene_speed_\(currentWallpaperID)"
            if UserDefaults.standard.object(forKey: key) != nil {
                playbackSpeed = UserDefaults.standard.double(forKey: key)
            } else {
                playbackSpeed = 1.0
            }

            // Restore persisted particle overrides and volume for this wallpaper.
            // Use suppressPersist to avoid triggering didSet writes during restore.
            suppressPersistence = true
            defer { suppressPersistence = false }

            let d = UserDefaults.standard
            particleCountMultiplier = d.object(forKey: "scene_pcount_\(currentWallpaperID)") != nil
                ? d.double(forKey: "scene_pcount_\(currentWallpaperID)") : 1.0
            particleSizeMultiplier = d.object(forKey: "scene_psize_\(currentWallpaperID)") != nil
                ? d.double(forKey: "scene_psize_\(currentWallpaperID)") : 1.0
            particleLifetimeMultiplier = d.object(forKey: "scene_plife_\(currentWallpaperID)") != nil
                ? d.double(forKey: "scene_plife_\(currentWallpaperID)") : 1.0
            particleSpeedMultiplier = d.object(forKey: "scene_pspeed_\(currentWallpaperID)") != nil
                ? d.double(forKey: "scene_pspeed_\(currentWallpaperID)") : 1.0
            applyParticleOverrides(persist: false)

            // Restore persisted scene audio volume
            sceneVolume = d.object(forKey: "scene_volume_\(currentWallpaperID)") != nil
                ? d.double(forKey: "scene_volume_\(currentWallpaperID)") : 1.0

            // Restore persisted disableParallax
            disableParallax = d.bool(forKey: "scene_noparallax_\(currentWallpaperID)")
        }
    }

    /// Suppresses didSet → persistence loop while restoring values.
    private var suppressPersistence: Bool = false

    // MARK: - Public

    /// The renderer currently visible on the desktop. During loading this
    /// continues to point at the old live scene; the pending renderer is kept
    /// private until its first GPU frame succeeds.
    public var renderer: SceneRenderer? {
        renderLayers.first(where: \.isPresented)?.renderer
    }

    /// Applies project property values to the wallpaper selected by the user.
    /// While a handoff is pending they are stored for, and routed only to, the
    /// pending renderer so the still-visible old wallpaper is not mutated.
    public func setUserPropertyOverrides(
        _ values: [String: WESceneSettingValue]
    ) {
        selectedUserPropertyOverrides = values
        selectedWallpaperRenderer?.userPropertyOverrides = values
        audioManager?.applyUserPropertyOverrides(values)
    }

    public func handleCursorDown(at screenPoint: CGPoint) {
        renderer?.handleCursorDown(at: screenPoint)
    }

    public func handleCursorMoved(at screenPoint: CGPoint) {
        renderer?.handleCursorMoved(at: screenPoint)
    }

    public func handleCursorUp(at screenPoint: CGPoint) {
        renderer?.handleCursorUp(at: screenPoint)
    }

    /// Runtime power policy must reach both slots. In particular, a pending
    /// scene created while the display is paused has to resume later or it can
    /// never produce the first frame required for promotion.
    public func setTargetFPS(_ fps: Int) {
        effectiveTargetFPS = fps
        for layer in renderLayers { layer.renderer.targetFPS = fps }
    }

    public func setResolutionScale(_ scale: Float) {
        effectiveResolutionScale = scale
        for layer in renderLayers { layer.renderer.resolutionScale = scale }
    }

    /// Applies the global audio-response recording volume to every live slot.
    /// Updating both the presented and pending renderer avoids a one-frame
    /// intensity jump during a wallpaper handoff.
    public func setAudioInputVolumePercent(_ percent: Int) {
        let clamped = WEAudioSpectrumCalibration.clampedInputVolumePercent(
            percent
        )
        for layer in renderLayers {
            layer.renderer.audioInputVolumePercent = clamped
        }
    }

    public func setPaused(_ paused: Bool) {
        effectivePaused = paused
        for layer in renderLayers { layer.renderer.isPaused = paused }
    }

    /// AppKit's native minimize/restore and fullscreen transitions can keep
    /// the application main run loop busy for seconds. During that narrow
    /// interval each live scene renderer temporarily drives its MTKView from
    /// a dedicated serial queue so the desktop animation remains continuous.
    public func beginSystemWindowTransitionRendering() {
        for layer in renderLayers {
            layer.renderer.beginSystemWindowTransitionRendering()
        }
    }

    public func endSystemWindowTransitionRendering() {
        for layer in renderLayers {
            layer.renderer.endSystemWindowTransitionRendering()
        }
    }

    /// Stores the effective mute policy even before a scene audio manager
    /// exists. A freshly-promoted wallpaper therefore cannot briefly start
    /// audible after the policy dispatcher already tried to mute `nil`.
    public func setAudioMuted(_ muted: Bool) {
        effectiveAudioMuted = muted
        audioManager?.isMuted = muted
    }

    /// Loads a scene wallpaper from the given URL with quality settings from GlobalSettings.
    public func load(
        wallpaperURL: URL,
        engineAssetsURL: URL?,
        forceReload: Bool = false
    ) {
        let gs = AppDelegate.shared.globalSettingsViewModel.settings
        let qualityConfig = SceneQualityConfig(
            renderQuality: gs.powerControl.renderQuality,
            sceneOptimizationMode: gs.powerControl.sceneOptimizationMode,
            particleQuality: gs.powerControl.particleQuality,
            textureResolution: gs.textureResolution,
            antiAliasing: gs.antiAliasing
        )
        load(
            wallpaperURL: wallpaperURL,
            engineAssetsURL: engineAssetsURL,
            qualityConfig: qualityConfig,
            forceReload: forceReload
        )
    }

    /// Loads a scene wallpaper from the given URL.
    func load(
        wallpaperURL: URL,
        engineAssetsURL: URL?,
        qualityConfig: SceneQualityConfig,
        forceReload: Bool = false
    ) {
        let identity = wallpaperURL.standardizedFileURL.path
        let preserveOverrides = forceReload && diagnosticSelection?.identity == identity
        loadTask?.cancel()

        // Selecting the scene that is already visible only cancels a newer
        // pending request. Settings-triggered reloads opt out via forceReload.
        if !forceReload, transitionState.visibleToken?.identity == identity {
            var cancelled = transitionState
            if let pendingToken = cancelled.pending?.token {
                _ = cancelled.didFail(pendingToken)
                transitionState = cancelled
                retireLayer(ownedBy: pendingToken)
            }
            diagnosticSelection = visibleDiagnostics
            currentWallpaperID = wallpaperURL.lastPathComponent
            loadError = nil
            loadProgress = 1
            isLoading = false
            return
        }

        var nextTransition = transitionState
        let begin = nextTransition.begin(identity: identity)
        let transitionToken = begin.token
        let journal = SceneDiagnostics()
        diagnosticSelection = DiagnosticSelection(
            identity: identity, journal: journal,
            energySaving: qualityConfig.sceneOptimizationMode == .energySaving
        )
        transitionState = nextTransition

        if let superseded = begin.supersededPending {
            retireLayer(ownedBy: superseded)
        }

        // The presented renderer and audio deliberately remain untouched while
        // the new scene performs IO and Metal preparation.
        loadError = nil
        loadProgress = 0
        isLoading = true
        if !preserveOverrides { selectedUserPropertyOverrides = [:] }
        currentWallpaperID = wallpaperURL.lastPathComponent

        let device = self.device
        let worker = loadingWorker
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let transfer = try await worker.load(
                    wallpaperURL: wallpaperURL,
                    engineAssetsURL: engineAssetsURL,
                    device: device,
                    qualityConfig: qualityConfig,
                    diagnostics: journal,
                    progress: { [weak self] p in
                        Task { @MainActor in
                            guard let self,
                                  self.transitionState.isCurrent(transitionToken) else {
                                return
                            }
                            self.loadProgress = Double(p.current)
                                / Double(max(p.total, 1))
                        }
                    }
                )
                try Task.checkCancellation()
                guard self.transitionState.isCurrent(transitionToken) else {
                    return
                }

                let scene = transfer.scene
                journal.prepared(layers: scene.objects.count,
                                 effects: scene.objects.reduce(0) { total, object in
                                     total + object.effects.reduce(0) { $0 + $1.passes.count }
                                 }, particles: scene.particleSystems.count)
                let pendingRenderer = try SceneRenderer(device: device)
                self.configure(
                    pendingRenderer,
                    qualityConfig: qualityConfig
                )

                var awaitingFrame = self.transitionState
                guard awaitingFrame.didLoad(transitionToken) else { return }
                self.transitionState = awaitingFrame

                let layerID = UUID()
                pendingRenderer.onFirstFramePresented = { [weak self] in
                    self?.commitPendingLayer(
                        id: layerID,
                        token: transitionToken
                    )
                }
                pendingRenderer.setScene(scene)
                self.renderLayers.append(
                    SceneRenderLayer(
                        id: layerID,
                        token: transitionToken,
                        renderer: pendingRenderer,
                        scene: scene,
                        isPresented: false
                    )
                )

                self.startFirstFrameWatchdog(
                    for: transitionToken,
                    layerID: layerID
                )

                self.isLoading = false
            } catch is CancellationError {
                // A newer generation owns the pending slot. The visible scene
                // was never touched, so a late cancellation has no UI effect.
            } catch {
                guard self.transitionState.isCurrent(transitionToken) else {
                    return
                }
                journal.failed(reason: .classify(error))
                self.loadError = (error as? SceneRendererError)
                    ?? SceneRendererError.metalError(error.localizedDescription)
                self.isLoading = false
                var failed = self.transitionState
                _ = failed.didFail(transitionToken)
                self.transitionState = failed
                self.retireLayer(ownedBy: transitionToken)
            }
        }
    }

    /// Unloads the current scene and releases GPU resources.
    public func unload() {
        loadTask?.cancel()
        var invalidated = transitionState
        _ = invalidated.invalidate()
        transitionState = invalidated

        let layersToRetire = renderLayers
        renderLayers = []
        for layer in layersToRetire {
            layer.renderer.onFirstFramePresented = nil
            layer.renderer.setScene(nil)
        }
        audioManager?.stopAll()
        audioManager = nil
        loadedScene = nil
        diagnosticSelection = nil
        visibleDiagnostics = nil
        loadError = nil
        loadProgress = 0
        isLoading = false
        hasParticles = false
        selectedUserPropertyOverrides = [:]
        pendingRetirementTokens.removeAll(keepingCapacity: false)
        awaitingPresentationAcknowledgement.removeAll(keepingCapacity: false)
    }

    // MARK: - Init

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        self.device = device ?? MTLCreateSystemDefaultDevice()!
    }

    // MARK: - Private

    private let device: MTLDevice
    private let loadingWorker = SceneLoadingWorker()
    private var loadTask: Task<Void, Never>?
    private var selectedUserPropertyOverrides: [String: WESceneSettingValue] = [:]
    private var effectiveTargetFPS: Int?
    private var effectiveResolutionScale: Float?
    private var effectivePaused: Bool?
    private var effectiveAudioMuted = false

    /// Tokens are retained until SwiftUI has raised the promoted CAMetalLayer
    /// and Core Animation has committed that ordering. Keying by the promoted
    /// layer also lets a rapid A -> B -> C transition transfer A's ownership
    /// through B without leaking either renderer.
    private var pendingRetirementTokens: [UUID: [WallpaperTransitionToken]] = [:]
    private var awaitingPresentationAcknowledgement: Set<UUID> = []

    /// Renderer owned by the wallpaper currently selected in the main window.
    /// While its resources are still loading there is intentionally no target;
    /// this prevents restored settings from mutating the old live wallpaper.
    private var selectedWallpaperRenderer: SceneRenderer? {
        if let pendingToken = transitionState.pending?.token {
            return renderLayers.first(where: { $0.token == pendingToken })?.renderer
        }
        guard loadError == nil else { return nil }
        return renderer
    }

    private func configure(
        _ pendingRenderer: SceneRenderer,
        qualityConfig: SceneQualityConfig
    ) {
        pendingRenderer.resolutionScale = effectiveResolutionScale
            ?? qualityConfig.renderQuality.resolutionScale
        pendingRenderer.sceneOptimizationMode = qualityConfig.sceneOptimizationMode
        // Scene content is already flattened before presentation. Sampling only
        // the final fullscreen quad cannot improve image quality.
        pendingRenderer.msaaSampleCount = 1

        pendingRenderer.targetFPS = effectiveTargetFPS
            ?? renderer?.targetFPS
            ?? PowerControlSettings.clampTargetFPS(
                AppDelegate.shared.globalSettingsViewModel.settings.powerControl.targetFPS
            )
        pendingRenderer.isPaused = effectivePaused ?? renderer?.isPaused ?? false
        pendingRenderer.playbackSpeed = Float(playbackSpeed)
        pendingRenderer.disableParallax = disableParallax
        pendingRenderer.audioInputVolumePercent = AppDelegate.shared
            .globalSettingsViewModel.settings.resolvedAudioInputVolumePercent
        pendingRenderer.particleOverrides = WEParticleInstanceOverrides(
            count: Float(particleCountMultiplier),
            size: Float(particleSizeMultiplier),
            lifetime: Float(particleLifetimeMultiplier),
            speed: Float(particleSpeedMultiplier)
        )
        pendingRenderer.userPropertyOverrides = selectedUserPropertyOverrides
        pendingRenderer.onScriptHostActions = { [weak self, weak pendingRenderer] actions in
            guard let self, let pendingRenderer,
                  let layer = self.renderLayers.first(where: { $0.renderer === pendingRenderer }) else { return }
            if layer.isPresented && !self.awaitingPresentationAcknowledgement.contains(layer.id) {
                self.handleScriptHostActions(actions)
                return
            }
            // A start-silent layer may request play during the first tick.
            // Never dispatch it to the previous wallpaper's audio manager.
            for action in actions {
                switch action {
                case .playSound(let name), .pauseSound(let name), .stopSound(let name):
                    guard layer.scene.soundDescriptors.contains(where: { $0.objectName == name }) else { continue }
                    pendingRenderer.pendingSounds[name] = action
                case .openUserShortcut(let name):
                    if layer.isPresented { self.openUserShortcut(named: name) }
                case .playAnimation, .pauseAnimation:
                    break
                }
            }
        }
    }

    private func handleScriptHostActions(_ actions: [SceneScriptHostAction]) {
        for action in actions {
            switch action {
            case .playSound(let name):
                audioManager?.playSound(named: name)
            case .pauseSound(let name):
                audioManager?.pauseSound(named: name)
            case .stopSound(let name):
                audioManager?.stopSound(named: name)
            case .openUserShortcut(let name):
                openUserShortcut(named: name)
            case .playAnimation, .pauseAnimation:
                break
            }
        }
    }

    private func openUserShortcut(named name: String) {
        guard case .object(let shortcut)? = selectedUserPropertyOverrides[name],
              shortcut["isbound"]?.resolvedBoolValue == true,
              let target = shortcut["file"]?.resolvedStringValue,
              !target.isEmpty else {
            return
        }
        let destination: URL
        if let url = URL(string: target), url.scheme != nil {
            destination = url
        } else {
            destination = URL(fileURLWithPath: target)
        }
        NSWorkspace.shared.open(destination)
    }

    /// Commits the pending renderer only after its first command buffer has
    /// completed successfully. The new layer keeps its stable identity; only
    /// z-order changes, so its already-presented CAMetalLayer is not rebuilt.
    private func commitPendingLayer(
        id layerID: UUID,
        token: WallpaperTransitionToken
    ) {
        guard let pendingIndex = renderLayers.firstIndex(where: {
            $0.id == layerID && $0.token == token && !$0.isPresented
        }) else { return }

        var completed = transitionState
        guard let commit = completed.didPresentFirstFrame(token) else {
            return
        }

        let scene = renderLayers[pendingIndex].scene
        let pendingRenderer = renderLayers[pendingIndex].renderer
        pendingRenderer.onFirstFramePresented = nil

        var promotedLayers = renderLayers
        for index in promotedLayers.indices {
            promotedLayers[index].isPresented = promotedLayers[index].id == layerID
        }
        transitionState = completed
        renderLayers = promotedLayers
        loadedScene = scene
        scene.diagnostics.presented()
        visibleDiagnostics = diagnosticSelection
        hasParticles = !scene.particleSystems.isEmpty
        loadError = nil
        loadProgress = 1
        isLoading = false

        AppDelegate.shared.performanceMonitor?.attach(renderer: pendingRenderer)

        var retirementChain: [WallpaperTransitionToken] = []
        if let retiredToken = commit.retiredVisible {
            retirementChain.append(retiredToken)
            if let retiredLayerID = renderLayers.first(where: {
                $0.token == retiredToken
            })?.id,
               let inherited = pendingRetirementTokens.removeValue(
                   forKey: retiredLayerID
               ) {
                retirementChain.append(contentsOf: inherited)
                awaitingPresentationAcknowledgement.remove(retiredLayerID)
            }
        }
        pendingRetirementTokens[layerID] = Self.uniqueTokens(retirementChain)
        awaitingPresentationAcknowledgement.insert(layerID)
    }

    /// Called by the stable `NSViewRepresentable` only after SwiftUI has
    /// applied the new z-order and Core Animation has flushed that layer-tree
    /// transaction. Until this acknowledgement, the old live wallpaper and
    /// its audio remain intact beneath the already-rendered replacement.
    public func acknowledgePresentation(of layerID: UUID) {
        guard awaitingPresentationAcknowledgement.remove(layerID) != nil,
              let layer = renderLayers.first(where: {
                  $0.id == layerID && $0.isPresented
              }),
              transitionState.visibleToken == layer.token else {
            return
        }

        let tokens = pendingRetirementTokens.removeValue(forKey: layerID) ?? []
        for token in tokens {
            retireLayer(ownedBy: token)
        }

        audioManager?.stopAll()
        audioManager = nil
        guard loadedScene === layer.scene else { return }
        loadAudio(for: layer.scene)
        let pending = layer.renderer.pendingSounds
        layer.renderer.pendingSounds.removeAll()
        handleScriptHostActions(Array(pending.values))
    }

    private func retireLayer(ownedBy token: WallpaperTransitionToken) {
        guard let index = renderLayers.firstIndex(where: { $0.token == token }) else {
            return
        }
        let retired = renderLayers.remove(at: index)
        awaitingPresentationAcknowledgement.remove(retired.id)
        pendingRetirementTokens.removeValue(forKey: retired.id)
        retired.renderer.onFirstFramePresented = nil
        retired.renderer.setScene(nil)
    }

    /// A pending renderer that cannot produce its first frame must not remain
    /// resident indefinitely beside the active wallpaper. The check is
    /// pause-aware: time spent under an intentional global pause does not
    /// consume the bounded active-rendering allowance.
    private func startFirstFrameWatchdog(
        for token: WallpaperTransitionToken,
        layerID: UUID
    ) {
        Task { @MainActor [weak self] in
            let pollNanoseconds: UInt64 = 250_000_000
            var activePollsRemaining = 40 // 10 seconds of attempted rendering

            while activePollsRemaining > 0 {
                try? await Task.sleep(nanoseconds: pollNanoseconds)
                guard let self,
                      self.transitionState.pending?.token == token,
                      let layer = self.renderLayers.first(where: {
                          $0.id == layerID
                      }) else {
                    return
                }
                if !layer.renderer.isPaused {
                    activePollsRemaining -= 1
                }
            }

            guard let self,
                  self.transitionState.pending?.token == token else { return }
            var failed = self.transitionState
            _ = failed.didFail(token)
            self.transitionState = failed
            self.diagnosticSelection?.journal.failed(timeout: true)
            self.loadError = .metalError(
                "The replacement wallpaper could not render its first frame."
            )
            self.isLoading = false
            self.retireLayer(ownedBy: token)
        }
    }

    private static func uniqueTokens(
        _ tokens: [WallpaperTransitionToken]
    ) -> [WallpaperTransitionToken] {
        var seen = Set<WallpaperTransitionToken>()
        return tokens.filter { seen.insert($0).inserted }
    }

    private func loadAudio(for scene: WELoadedScene) {
        guard !scene.soundDescriptors.isEmpty,
              let reader = scene.contentReader else { return }
        let manager = SceneAudioManager()
        manager.masterVolume = Float(sceneVolume)
        manager.isMuted = effectiveAudioMuted
        manager.applyUserPropertyOverrides(selectedUserPropertyOverrides)
        manager.loadSoundObjects(scene.soundDescriptors, contentReader: reader)
        audioManager = manager
    }
}
