//
//  SceneRenderer.swift
//  Wallpaper Engine for macOS
//
//  Metal per-frame renderer for Wallpaper Engine scenes.
//  M2 implements multi-pass material rendering + effect ping-pong pipeline.
//
//  Rendering pipeline (per frame):
//    1. Update scene time
//    2. Advance ring buffer index
//    3. For each visible object (sorted by id):
//       a. Fill uniform buffers (ring buffer slot)
//       b. Execute material passes → ping-pong A
//       c. Execute effect passes (ping-pong A↔B)
//       d. Composite final → _rt_FullFrameBuffer
//    4. Blit _rt_FullFrameBuffer → drawable
//
//  Design goals:
//    - Zero per-frame allocations (ring buffer + pre-allocated FBOs)
//    - Triple buffering with DispatchSemaphore
//    - Graceful degradation on pipeline/FBO failures
//
//  Validates: Requirements 7.1, 7.2, 7.3, 7.4, 7.5, 10.1-10.6
//

import Foundation
import Metal
import MetalKit
import simd
import os.log
import CoreText

/// Lock-backed fixed-capacity sampler written by Metal's completion queue and
/// drained by the main-actor performance monitor. It reuses storage and adds
/// no command-buffer callbacks beyond the renderer's existing semaphore
/// completion handler.
private final class SceneGPUFrameTimingAccumulator: @unchecked Sendable {
    private static let capacity = 240
    private let lock = NSLock()
    private var samples = [Double](
        repeating: 0,
        count: SceneGPUFrameTimingAccumulator.capacity
    )
    private var writeIndex = 0
    private var sampleCount = 0

    func record(_ commandBuffer: MTLCommandBuffer) {
        guard commandBuffer.status == .completed else { return }
        let start = commandBuffer.gpuStartTime
        let end = commandBuffer.gpuEndTime
        guard start > 0, end >= start else { return }
        let milliseconds = (end - start) * 1_000

        lock.lock()
        samples[writeIndex] = milliseconds
        writeIndex = (writeIndex + 1) % Self.capacity
        sampleCount = min(sampleCount + 1, Self.capacity)
        lock.unlock()
    }

    func drain() -> (averageMS: Double, p95MS: Double, count: Int) {
        lock.lock()
        let count = sampleCount
        let values = Array(samples.prefix(count))
        writeIndex = 0
        sampleCount = 0
        lock.unlock()

        guard !values.isEmpty else { return (0, 0, 0) }
        let sorted = values.sorted()
        let p95Index = max(
            0,
            min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)
        )
        return (
            values.reduce(0, +) / Double(values.count),
            sorted[p95Index],
            values.count
        )
    }
}

/// Keeps the desktop Metal view moving while AppKit temporarily monopolizes
/// the main run loop for native window transitions (minimize/restore and
/// enter/exit fullscreen). MTKView's normal display link ultimately enqueues
/// `draw` on the main dispatch queue on macOS, so those transitions otherwise
/// create multi-second gaps even though the renderer was never paused.
///
/// The driver is deliberately short-lived. The main actor pauses MTKView's
/// internal loop before constructing it, and drains this serial queue before
/// restoring the normal loop. Calling `draw` through Objective-C keeps the
/// invocation on this queue; a direct Swift call is imported as UI-actor
/// isolated by newer SDKs. SceneRenderer serializes delegate entry as an extra
/// guard against an already-enqueued display-link callback at either handoff.
private final class SceneWindowTransitionRenderDriver: @unchecked Sendable {
    struct Summary {
        let frameCount: Int
        let durationMS: Double
        let maximumIntervalMS: Double
    }

    private let view: MTKView
    private let queue = DispatchQueue(
        label: "org.openwallpaperengine.mac.scene-window-transition",
        qos: .userInteractive
    )
    private var timer: DispatchSourceTimer?
    private var frameCount = 0
    private var startedAt = ProcessInfo.processInfo.systemUptime
    private var previousFrameAt: TimeInterval?
    private var maximumIntervalMS = 0.0

    init(view: MTKView, targetFPS: Int) {
        self.view = view

        let fps = max(1, min(targetFPS, 120))
        let intervalNanoseconds = max(1, 1_000_000_000 / fps)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now(),
            repeating: .nanoseconds(intervalNanoseconds),
            leeway: .milliseconds(1)
        )
        timer.setEventHandler { [weak self] in
            self?.renderFrame()
        }
        self.timer = timer
        timer.resume()
    }

    func stop() -> Summary {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil

        // A cancelled dispatch source may already be executing. Drain the
        // serial queue before the main actor restarts MTKView's own loop so
        // the two drivers never touch the drawable concurrently.
        queue.sync {}

        return Summary(
            frameCount: frameCount,
            durationMS: (
                ProcessInfo.processInfo.systemUptime - startedAt
            ) * 1_000,
            maximumIntervalMS: maximumIntervalMS
        )
    }

    private func renderFrame() {
        autoreleasepool {
            // NSObject.perform sends synchronously on the current queue.
            // MTKView's internal loop is paused for this driver's lifetime.
            _ = (view as NSObject).perform(NSSelectorFromString("draw"))
        }

        let now = ProcessInfo.processInfo.systemUptime
        if let previousFrameAt {
            maximumIntervalMS = max(
                maximumIntervalMS,
                (now - previousFrameAt) * 1_000
            )
        }
        previousFrameAt = now
        frameCount += 1
    }
}

@MainActor
public final class SceneRenderer: NSObject, MTKViewDelegate {

    // MARK: - Public

    /// Sets the loaded scene for rendering.
    public func setScene(_ scene: WELoadedScene?) {
        layerOutputs.removeAll()
        initializedScreenTargets.removeAllObjects()
        if scene == nil {
            stopSystemWindowTransitionRendering(resumeDefaultLoop: false)
        }
        for entry in activeVideoTexturePlayers {
            entry.player.setPaused(true)
        }
        userTextureCache.removeAll(keepingCapacity: false)
        failedUserTexturePaths.removeAll(keepingCapacity: false)

        // FBO names are only unique within a scene. Drop the previous scene's
        // render targets so a reload at a different quality cannot retain old
        // 4K textures, and wallpaper switches cannot accumulate unused FBOs.
        fboProvider.releaseAll()
        msaaTexture = nil
        currentFullFrameBufferSize = nil
        currentFullFrameRenderScale = nil
        currentPresentationMSAASampleCount = 1
        firstFrameCompletionPending = scene != nil

        // Destroy only the scripted text layers owned by the previous scene.
        // A live handoff can have an old and a staging renderer alive for one
        // frame; global destruction here would corrupt the staging scene.
        loadedScene?.destroyActivatedTextScripts()
        self.loadedScene = scene
        self.observedSceneStructuralGeneration = scene?.structuralGeneration ?? 0
        runtimeTextVertexBuffers.removeAll(keepingCapacity: false)
        runtimeTextModelMatrices.removeAll(keepingCapacity: false)
        runtimeTextQuadSizes.removeAll(keepingCapacity: false)
        rebuildActiveVideoTexturePlayers(from: scene)
        scene?.applyScriptUserProperties(userPropertyOverrides)
        scene?.refreshRuntimeObjectState(overrides: userPropertyOverrides)
        rebuildDirectMaterialScenePlan(reason: "setScene")
        // Reset Phase 0 once-per-id dedup set so the new scene re-emits
        // `[ObjVisibleDiag] (renderer)` for each visible object on first draw.
        didLogObjVisibleAtRender.removeAll(keepingCapacity: true)
        // Reset rendering-quality-settings diagnostic one-shot flag.
        didLogRenderQualityDiag = false
        didLogAntiAliasingDiag = false
        // Reset chain-render-fix Phase 0 (Step 4 / Probe B) dedup sets.
        didLogChainRender.removeAll(keepingCapacity: true)
        didLogChainIsolation.removeAll(keepingCapacity: true)
        didLogParticleSkip.removeAll(keepingCapacity: true)
        didLogForcedM1.removeAll(keepingCapacity: true)
        didLogRedFragment.removeAll(keepingCapacity: true)
        didLogRedFragmentNdc.removeAll(keepingCapacity: true)
        // Reset effect-final-composite-blend-fix Phase 0 dedup set + lazy
        // staging texture cache.
        didLogPingPongBDump.removeAll(keepingCapacity: true)
        pingPongBDumpStagingCache.removeAll(keepingCapacity: true)
        didProbeGPUStages.removeAll(keepingCapacity: true)
        // Reset REFRACT diag dedup + drop snapshot texture so the next
        // scene allocates fresh against its own fullFrameBuffer geometry.
        // _Validates: Requirements 3.5, 11.5, 11.15 (particle-refract-shader-support)._
        didLogRefractSnapshotInfo = false
        didLogRefractSnapshotAllocFailure = false
        refractSnapshotProvider.release()
        syntheticColorBlendSnapshotTexture = nil
        didLogSyntheticColorBlendSnapshotRegion.removeAll(keepingCapacity: true)
        uniformFullFrameClearTexture = nil
        didLogUniformFullFrameClearSubstitution.removeAll(keepingCapacity: true)
        // Reset effect-magenta-fallback-fix Phase 0 (Step 1.3 — Tag 2) dedup
        // set so each fresh setScene re-emits [MaterialPassDumpDiag] once per
        // matching obj.id.
        didLogMaterialPassDump.removeAll(keepingCapacity: true)
        // Reset effect-magenta-fallback-fix Phase 0 (Step 1.4 — Tag 3) dedup
        // set so each fresh setScene re-emits [PingPongBPostMaterialDiag]
        // once per matching obj.id.
        didLogPingPongBPostMat.removeAll(keepingCapacity: true)
        // Reset effect-material-shader-hlsl-fix Phase 0 add-on (task 3.4 —
        // Tag 6) dedup set so each fresh setScene re-emits
        // [UserPropertyBindingDiag] once per matching obj.id.
        didLogUserBinding.removeAll(keepingCapacity: true)
        // Reset effect-material-shader-hlsl-fix Phase 0 add-on (task 3.5 —
        // Tag 5) dedup set so each fresh setScene re-emits
        // [UniformBufferDumpDiag] once per matching obj.id.
        didLogUniformBufferDump.removeAll(keepingCapacity: true)
        didLogVisibilityResolve.removeAll(keepingCapacity: true)
        didLogVisibilityResolveEffect.removeAll(keepingCapacity: true)
        didLogColorResolve.removeAll(keepingCapacity: true)
        didLogEnergySavingROI.removeAll(keepingCapacity: true)
        sceneFrameWorkloadDiagnostics.reset()
        // Reset effect-magenta-fallback-fix Phase 0 (Step 1.5 — Tag 4)
        // per-frame state. The frame counter restarts at 0 so each fresh
        // setScene starts a clean numbering, and the per-frame emit cap
        // counter is zeroed. Both are also reset on every `draw(in:)` call;
        // doing it here keeps state consistent for unit tests and for any
        // first-frame bookkeeping that runs before `draw(in:)`.
        frameCounter = 0
        sharedFBOWriteFrameLogCount = 0
        // Reset mouse particle trail state so reactivation detection works
        // correctly on wallpaper switch.
        particleSystemWasVisible.removeAll(keepingCapacity: true)
        previousMouseNormalized = SIMD2<Float>(0.5, 0.5)
        activeCursorObjectIDs.removeAll(keepingCapacity: false)
        hoveredCursorObjectIDs.removeAll(keepingCapacity: false)
        pendingRigPointer = nil
        queuedModelInput.removeAll(keepingCapacity: true)
        didLogScriptTickDiag = false
        // Rebase the monotonic frame clock. The first frame of a new scene
        // establishes a timestamp instead of inheriting time from the previous
        // scene or from loading work.
        frameClock.reset()
        if scene != nil {
            sceneTime = WESceneTime(targetFPS: targetFPS)
            applyParticleOverrides()
            refreshTextBindings(scene: scene)
        }

        // Audio spectrum provider lifecycle. The provider only exists for a
        // scene that declares audio processing, so ordinary wallpapers keep
        // the zero-CPU path. Stop the previous provider before starting the
        // replacement to avoid overlapping system-audio capture on switches.
        // Validates: Requirements 1.1, 1.4, 1.5, 7.1, 7.2
        audioSpectrumProvider?.stop()
        audioSpectrumProvider = nil
        if let scene, scene.supportsAudioProcessing {
            let provider = WEAudioSpectrumProvider(
                inputVolumePercent: audioInputVolumePercent
            )
            provider.onAvailabilityChange = { [journal = scene.diagnostics] problem in
                if let problem { journal.record(problem) } else { journal.audioRecovered() }
            }
            audioSpectrumProvider = provider
            if isPaused {
                // `isPaused` can be configured before setScene(). Record that
                // desired state without opening a Core Audio tap; the normal
                // isPaused=false transition will call resume() later.
                provider.pause()
            } else {
                Task { await provider.start() }
            }
        }

        // scene-static-uniform-cache Step 1 — Requirement 1.1, 1.2,
        // 4.1, 4.4: rebuild the merged-constants cache against the
        // freshly-assigned scene. Empties the cache on `setScene(nil)`
        // (no-scene case) and rebuilds against the new objects when
        // a scene is provided. Same low-frequency timing as the dedup-
        // set resets above.
        rebuildMergedConstantsCache(reason: "setScene")
        rebuildEffectTargetAllocationMode(reason: "setScene")
        rebuildStaticEffectPrefixPlans(reason: "setScene")
    }

    /// Current target FPS. Set by PerformancePolicy integration.
    public var targetFPS: Int = 60 {
        didSet {
            mtkView?.preferredFramesPerSecond = targetFPS
            sceneTime.targetFPS = targetFPS
        }
    }

    /// FBO resolution scale factor from RenderQuality setting.
    /// Applied to FBO dimensions at creation time. Set before setScene().
    /// Validates: Requirements 2.1–2.5
    public var resolutionScale: Float = 1.0 {
        didSet {
            guard resolutionScale != oldValue else { return }
            // A quality/thermal cap change must reclaim the old targets now,
            // not merely change the dimensions requested on the next frame.
            fboProvider.invalidateAll()
            refractSnapshotProvider.release()
            syntheticColorBlendSnapshotTexture = nil
            didLogSyntheticColorBlendSnapshotRegion.removeAll(keepingCapacity: true)
            currentFullFrameBufferSize = nil
            didLogRenderQualityDiag = false
            invalidateStaticEffectPrefixCache(reason: "resolution scale changed")
            rebuildEffectTargetAllocationMode(reason: "resolution scale changed")
        }
    }

    /// Controls whether supported mask-driven effect passes may execute only
    /// over their active region. Pixel-exact mode preserves the historical
    /// full-target path byte-for-byte.
    public var sceneOptimizationMode: SceneOptimizationMode = .energySaving {
        didSet {
            guard sceneOptimizationMode != oldValue else { return }
            didLogEnergySavingROI.removeAll(keepingCapacity: true)
            // The optimization mode also controls full-frame target geometry.
            // Reclaim all size-dependent resources before the next frame.
            fboProvider.invalidateAll()
            refractSnapshotProvider.release()
            syntheticColorBlendSnapshotTexture = nil
            didLogSyntheticColorBlendSnapshotRegion.removeAll(keepingCapacity: true)
            currentFullFrameBufferSize = nil
            currentFullFrameRenderScale = nil
            didLogRenderQualityDiag = false
            // Cached effect pixels may have been produced by the other mode.
            // Force one complete cache rebuild on the next frame.
            invalidateStaticEffectPrefixCache(reason: "scene optimization mode changed")
        }
    }

    /// MSAA sample count from AntiAliasing setting.
    /// When > 1, creates multisample textures for the final composite.
    /// Set before setScene(). Validates: Requirements 5.1–5.9
    public var msaaSampleCount: Int = 1 {
        didSet {
            guard msaaSampleCount != oldValue else { return }
            msaaTexture = nil
            currentPresentationMSAASampleCount = 1
            didLogAntiAliasingDiag = false
        }
    }

    /// Sample count used by the most recent presentation encoder. This stays
    /// at x1 if texture, pipeline, or encoder creation falls back at runtime.
    public private(set) var currentPresentationMSAASampleCount: Int = 1

    /// Size of the texture currently used as the scene's full-frame target.
    /// Unlike `projection * resolutionScale`, this reports the allocated GPU
    /// resource and therefore exposes stale-cache regressions in the UI.
    public private(set) var currentFullFrameBufferSize: (width: Int, height: Int)?

    /// Uniform scale actually used by the most recently allocated full-frame
    /// target. In Energy Saving this can be below the render-quality ceiling
    /// while the final drawable remains at native display resolution.
    public private(set) var currentFullFrameRenderScale: Float?

    /// Fired on MainActor only after the first command buffer for a newly-set
    /// scene completes successfully. The loading cover waits for this signal.
    public var onFirstFramePresented: (() -> Void)?
    var pendingSounds: [String: SceneScriptHostAction] = [:]
    var onScriptHostActions: (([SceneScriptHostAction]) -> Void)?

    /// Whether rendering is paused (e.g. app in background, battery saver).
    public var isPaused: Bool = false {
        didSet {
            if isPaused {
                stopSystemWindowTransitionRendering(
                    resumeDefaultLoop: false
                )
            }
            mtkView?.isPaused = isPaused
                || systemWindowTransitionDepth > 0
            sceneTime.isPaused = isPaused
            // Exclude the paused interval from the next frame's delta.
            frameClock.reset()
            if isPaused {
                resumeRequestedAtUptime = nil
                audioSpectrumProvider?.pause()
            } else {
                if oldValue {
                    resumeRequestedAtUptime =
                        ProcessInfo.processInfo.systemUptime
                    logger.info(
                        "[SceneResumeDiag] phase=request targetFPS=\(self.targetFPS) viewAttached=\(self.mtkView != nil)"
                    )
                }
                if let provider = audioSpectrumProvider {
                    Task { await provider.resume() }
                }
            }
            for entry in activeVideoTexturePlayers {
                entry.player.setPaused(isPaused)
            }
        }
    }

    /// Audio spectrum provider for wallpapers that declare supportsaudioprocessing.
    /// Created in setScene() when the flag is true; stopped and nilled on unload.
    /// Validates: Requirements 1.1, 1.4, 1.5, 7.1, 7.2, 7.3, 7.4
    private var audioSpectrumProvider: WEAudioSpectrumProvider?

    /// User-adjusted values used to resolve explicit `{user, value}`
    /// references in pass constants. Set by WallpaperPropertiesViewModel.
    public var userPropertyOverrides: [String: WESceneSettingValue] = [:] {
        didSet {
            // scene-static-uniform-cache Step 1 — Requirement 3.3:
            // rebuild only on actual content change. Equality compare
            // is O(N) over a small dict (~user property count) at user-
            // interaction cadence, which is far below any frame budget.
            //
            // The didSet fires on every assignment, including no-op
            // re-assignments from WallpaperView's onValuesChanged
            // closure. The guard avoids those wasted rebuilds.
            guard userPropertyOverrides != oldValue else { return }
            loadedScene?.applyScriptUserProperties(userPropertyOverrides)
            loadedScene?.refreshRuntimeObjectState(
                overrides: userPropertyOverrides
            )
            applyParticleOverrides()
            refreshTextBindings(scene: loadedScene)
            rebuildMergedConstantsCache(reason: "override changed")
            rebuildDirectMaterialScenePlan(reason: "override changed")
        }
    }


    /// Per-object pre-resolved constant dictionaries.
    ///
    /// Holds pass constants after explicit user-property envelopes have been
    /// resolved for every material and effect pass of one WELoadedObject.
    /// Indexed by pass position in the source array — `materialPassConstants[i]`
    /// matches `obj.materialPasses[i]`, `effectPassConstants[e][p]` matches
    /// `obj.effects[e].passes[p]`.
    private struct ObjectMergedConstants {
        let objectId: Int
        /// Same length as `obj.materialPasses`; entry i = pre-resolved dict
        /// for material pass i.
        let materialPassConstants: [[String: WESceneSettingValue]]
        /// Same shape as `obj.effects` × `effects[e].passes`; entry [e][p]
        /// = pre-resolved dict for effect e pass p. Outer empty when object
        /// has no effects.
        let effectPassConstants: [[[String: WESceneSettingValue]]]
    }

    /// Pre-merged constant dictionaries for every (object, pass) in the
    /// current scene. Built at end of setScene; rebuilt by didSet of
    /// userPropertyOverrides. Read on hot path by renderM2Object instead
    /// of per-frame `.merging` calls.
    ///
    /// Empty before first setScene; cleared by setScene before rebuild.
    private var mergedConstantsCache: [Int: ObjectMergedConstants] = [:]

    // MARK: Static effect-prefix cache

    /// A deliberately narrow, lossless cache shape: material output plus a
    /// frame-invariant default ping-pong prefix. The prefix may be the complete
    /// effect chain, or it may be followed by exactly one dynamic suffix pass.
    /// Tracking prefix parity keeps the cached texture immutable without a
    /// copy or parity fix-up.
    private struct StaticEffectPrefixPlan {
        let prefixPassCount: Int
        let suffixEffectIndex: Int?
        let suffixPassIndex: Int?
        let cachedOutputIsPingA: Bool
        let savedEncoderCount: Int
    }

    private struct StaticEffectPrefixCacheKey: Equatable {
        let generation: UInt64
        let pingAIdentity: ObjectIdentifier
        let pingAWidth: Int
        let pingAHeight: Int
        let pingAPixelFormat: MTLPixelFormat
        let pingBIdentity: ObjectIdentifier
        let pingBWidth: Int
        let pingBHeight: Int
        let pingBPixelFormat: MTLPixelFormat
        let prefixPassCount: Int
        let suffixEffectIndex: Int?
        let suffixPassIndex: Int?
        let cachedOutputIsPingA: Bool
    }

    private var staticEffectPrefixPlans: [Int: StaticEffectPrefixPlan] = [:]
    private var staticEffectPrefixCache: [Int: StaticEffectPrefixCacheKey] = [:]
    private var staticEffectPrefixCacheGeneration: UInt64 = 0
    private var didLogStaticEffectPrefixHit: Set<Int> = []
    private var usesReusableEffectTargets = false

    /// Scene-load topology plan for lossless direct material writes. Keeping
    /// only planned ids makes the frame hot path a single set lookup.
    private var directMaterialObjectIDs: Set<Int> = []
    // Logical composite outputs are valid for one frame. Dedicated ping-pong
    // surfaces keep the producer alive until every later consumer is encoded.
    private var layerOutputs: [String: MTLTexture] = [:]
    private let initializedScreenTargets = NSHashTable<AnyObject>.weakObjects()

    private func rebuildDirectMaterialScenePlan(reason: String) {
        guard let scene = loadedScene else {
            directMaterialObjectIDs.removeAll(keepingCapacity: true)
            return
        }

        var eligibleObjectIDs: Set<Int> = []
        eligibleObjectIDs.reserveCapacity(scene.objects.count)
        for object in scene.objects {
            let visible = scene.runtimeVisibility(
                objectId: object.id,
                fallback: object.effectiveVisibility.resolve(
                    overrides: userPropertyOverrides
                )
            )
            guard visible,
                  WEDirectMaterialRenderPolicy.canRenderDirectlyToFullFrame(
                    isPassthroughLayer: object.isPassthroughLayer,
                    hasEffectLayer: object.hasEffectLayer,
                    materialPassCount: object.materialPasses.count,
                    objectBlendMode: object.blendMode,
                    materialBlendMode: object.materialPasses.first?.blendMode,
                    hasRuntimeRenderTargets: object.materialPasses.contains {
                        !$0.runtimeRenderTargetSlots.isEmpty
                    },
                    hasPuppetGeometry: !object.puppetIndexRanges.isEmpty
                        || !object.puppetClippingMasks.isEmpty
                  ) else {
                continue
            }
            eligibleObjectIDs.insert(object.id)
        }

        let enabled = WEDirectMaterialRenderPolicy.shouldEnableScene(
            eligibleObjectCount: eligibleObjectIDs.count
        )
        directMaterialObjectIDs = enabled ? eligibleObjectIDs : []
        logger.info(
            "[DirectMaterialScenePlan] reason=\"\(reason, privacy: .public)\" eligibleObjects=\(eligibleObjectIDs.count, privacy: .public) enabled=\(enabled, privacy: .public)"
        )
    }

    /// Rebuilds `mergedConstantsCache` from scratch using the current
    /// `loadedScene.objects` and `userPropertyOverrides`. Called from
    /// `setScene` (after the scene is assigned) and from
    /// `userPropertyOverrides.didSet`.
    ///
    /// Validates: Requirements 1.1, 1.2, 1.3, 3.1, 4.1, 8.1, 8.2.
    ///
    /// - Parameter reason: Diagnostic tag emitted with the
    ///   `[StaticUniformCacheDiag]` info log (Requirement 8.1, 8.2).
    private func rebuildMergedConstantsCache(reason: String) {
        // Merged constants feed both material and effect passes. Any rebuild
        // can change cached pixels even when the compiled topology is stable.
        invalidateStaticEffectPrefixCache(reason: "uniform configuration rebuilt: \(reason)")
        let startNs = DispatchTime.now().uptimeNanoseconds
        var newCache: [Int: ObjectMergedConstants] = [:]

        guard let scene = loadedScene else {
            // No scene loaded → drop any stale cache and skip the
            // build/log. Setting userPropertyOverrides before setScene
            // (e.g. from WallpaperPropertiesViewModel preload) is a
            // legitimate path; the rebuild on the eventual setScene
            // call will pick up the override values via the didSet
            // → setScene reset path.
            mergedConstantsCache.removeAll(keepingCapacity: true)
            return
        }

        newCache.reserveCapacity(scene.objects.count)

        var totalMatPasses = 0
        var totalEffectPasses = 0

        for obj in scene.objects {
            let matMerged: [[String: WESceneSettingValue]] = obj.materialPasses.map { pass in
                pass.constantValues
                    .resolvingUserProperties(userPropertyOverrides)
            }
            totalMatPasses += matMerged.count

            let effectMerged: [[[String: WESceneSettingValue]]] = obj.effects.map { effect in
                effect.passes.map { pass in
                    pass.constantValues
                        .resolvingUserProperties(userPropertyOverrides)
                }
            }
            totalEffectPasses += effectMerged.reduce(0) { $0 + $1.count }

            newCache[obj.id] = ObjectMergedConstants(
                objectId: obj.id,
                materialPassConstants: matMerged,
                effectPassConstants: effectMerged
            )
        }

        self.mergedConstantsCache = newCache

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        logger.info(
            "[StaticUniformCacheDiag] rebuilt reason=\"\(reason, privacy: .public)\" objects=\(scene.objects.count) matPasses=\(totalMatPasses) effectPasses=\(totalEffectPasses) entries=\(newCache.count) elapsedMs=\(elapsedMs, privacy: .public)"
        )
    }

    private func invalidateStaticEffectPrefixCache(reason: String) {
        staticEffectPrefixCacheGeneration &+= 1
        staticEffectPrefixCache.removeAll(keepingCapacity: true)
    }

    /// Dedicated effect targets preserve the static-prefix optimization, but
    /// their scene-lifetime cost grows linearly with layered full-canvas
    /// objects. Switch the entire scene to descriptor-keyed reuse before the
    /// provider reaches its hard budget and starts dropping later layers.
    private func rebuildEffectTargetAllocationMode(reason: String) {
        guard let scene = loadedScene else {
            usesReusableEffectTargets = false
            return
        }

        let scale = max(Double(resolutionScale), 0)
        func textureBytes(width: Float, height: Float, divisor: Int = 1) -> Int64 {
            let safeDivisor = Double(max(divisor, 1))
            let scaledWidth = max(1, Int(Double(width) / safeDivisor * scale))
            let scaledHeight = max(1, Int(Double(height) / safeDivisor * scale))
            return Int64(scaledWidth) * Int64(scaledHeight) * 4
        }

        var dedicatedBytes: Int64 = 0
        for object in scene.objects where !object.effects.isEmpty {
            dedicatedBytes += 2 * textureBytes(
                width: object.objectSize.x,
                height: object.objectSize.y
            )
            for effect in object.effects {
                for fbo in effect.fbos {
                    if let size = fbo.fittedSize(width: Int(object.objectSize.x), height: Int(object.objectSize.y)) {
                        dedicatedBytes += Int64(size.width) * Int64(size.height) * 4
                        continue
                    }
                    dedicatedBytes += textureBytes(
                        width: object.objectSize.x,
                        height: object.objectSize.y,
                        divisor: fbo.scale
                    )
                }
            }
        }

        let fullFrameReserve = textureBytes(
            width: Float(scene.projection.width),
            height: Float(scene.projection.height)
        )
        let estimatedBytes = dedicatedBytes + fullFrameReserve
        let budgetBytes = Int64(fboProvider.memoryBudgetBytes)
        let dedicatedLimit = budgetBytes * 3 / 4
        let shouldReuse = estimatedBytes > dedicatedLimit
        if usesReusableEffectTargets != shouldReuse {
            usesReusableEffectTargets = shouldReuse
            invalidateStaticEffectPrefixCache(reason: "effect target allocation mode changed")
        }
        let allocationMode = shouldReuse ? "reusable" : "dedicated"
        logger.info(
            "[EffectFBOAllocationDiag] reason=\"\(reason, privacy: .public)\" mode=\(allocationMode, privacy: .public) estimatedBytes=\(estimatedBytes, privacy: .public) dedicatedLimit=\(dedicatedLimit, privacy: .public) budgetBytes=\(budgetBytes, privacy: .public)"
        )
    }

    /// Builds plans from compiled Metal reflection, never from shader names,
    /// wallpaper ids, object names, or source-level uniform declarations.
    /// Unknown/custom uniforms are constant under the current binder; only
    /// context values that actually change frame-to-frame disqualify a pass.
    private func rebuildStaticEffectPrefixPlans(reason: String) {
        staticEffectPrefixPlans.removeAll(keepingCapacity: true)
        didLogStaticEffectPrefixHit.removeAll(keepingCapacity: true)
        guard let scene = loadedScene,
              Self.effectsEnabledGlobally,
              !usesReusableEffectTargets else { return }

        for obj in scene.objects {
            guard obj.propertyScripts.isEmpty,
                  obj.propertyAnimations.isEmpty,
                  !scene.hasAuxiliaryScripts(objectId: obj.id),
                  obj.puppetAnimator == nil,
                  !obj.materialPasses.isEmpty,
                  obj.materialPasses.allSatisfy({
                      $0.runtimeRenderTargetSlots.isEmpty
                          && $0.videoTexturesBySlot.isEmpty
                          && isFrameInvariant(bindings: $0.bindings)
                  }) else { continue }

            // A runtime visibility toggle changes the flattened chain without
            // changing reflection, so conservatively reject the whole object.
            guard obj.effects.allSatisfy({ $0.visibleUserPropertyName == nil }) else { continue }

            var flattened: [(effectIndex: Int, passIndex: Int, pass: WELoadedEffectPass)] = []
            var hasUnsupportedTopology = false
            for (effectIndex, effect) in obj.effects.enumerated() where effect.visible && !effect.passes.isEmpty {
                if !effect.fbos.isEmpty
                    || effect.passes.contains(where: {
                        $0.target?.isEmpty == false || !$0.bind.isEmpty
                    }) {
                    hasUnsupportedTopology = true
                    break
                }
                for (passIndex, pass) in effect.passes.enumerated() {
                    flattened.append((effectIndex, passIndex, pass))
                }
            }
            guard !hasUnsupportedTopology, flattened.count >= 2 else { continue }

            let firstDynamicIndex = flattened.firstIndex(where: {
                !$0.pass.runtimeRenderTargetSlots.isEmpty
                    || !$0.pass.userTexturePropertiesBySlot.isEmpty
                    || !isFrameInvariant(bindings: $0.pass.bindings)
            })

            // Cache either the complete invariant chain, or a true invariant
            // prefix followed by exactly one dynamic pass. In the latter case
            // the suffix writes the opposite ping-pong texture, preserving the
            // cached prefix for the next frame. Prefix parity tells us which
            // texture is immutable on a hit.
            let prefixPassCount: Int
            let suffixEffectIndex: Int?
            let suffixPassIndex: Int?
            if let firstDynamicIndex {
                guard firstDynamicIndex == flattened.count - 1,
                      firstDynamicIndex > 0 else { continue }
                let suffix = flattened[firstDynamicIndex]
                prefixPassCount = firstDynamicIndex
                suffixEffectIndex = suffix.effectIndex
                suffixPassIndex = suffix.passIndex
            } else {
                prefixPassCount = flattened.count
                suffixEffectIndex = nil
                suffixPassIndex = nil
            }

            staticEffectPrefixPlans[obj.id] = StaticEffectPrefixPlan(
                prefixPassCount: prefixPassCount,
                suffixEffectIndex: suffixEffectIndex,
                suffixPassIndex: suffixPassIndex,
                cachedOutputIsPingA: prefixPassCount.isMultiple(of: 2),
                savedEncoderCount: obj.materialPasses.count + prefixPassCount
            )
        }

        logger.info(
            "[StaticEffectPrefixCacheDiag] planned reason=\"\(reason, privacy: .public)\" qualifiedObjects=\(self.staticEffectPrefixPlans.count)"
        )
    }

    private func isFrameInvariant(bindings: WEUniformBindings) -> Bool {
        !bindings.liveUniformNames.contains(where: { name in
            switch name {
            case "g_Time", "g_Daytime", "g_PointerPosition":
                return true
            default:
                // Audio uniforms are constant zero while no provider exists.
                // If audio support is re-enabled, plan rebuilding at setScene
                // sees the provider and refuses to cache audio-driven passes.
                return audioSpectrumProvider != nil && name.hasPrefix("g_AudioSpectrum")
            }
        })
    }

    private func staticEffectPrefixCacheKey(
        plan: StaticEffectPrefixPlan,
        pingA: MTLTexture,
        pingB: MTLTexture
    ) -> StaticEffectPrefixCacheKey {
        StaticEffectPrefixCacheKey(
            generation: staticEffectPrefixCacheGeneration,
            pingAIdentity: ObjectIdentifier(pingA),
            pingAWidth: pingA.width,
            pingAHeight: pingA.height,
            pingAPixelFormat: pingA.pixelFormat,
            pingBIdentity: ObjectIdentifier(pingB),
            pingBWidth: pingB.width,
            pingBHeight: pingB.height,
            pingBPixelFormat: pingB.pixelFormat,
            prefixPassCount: plan.prefixPassCount,
            suffixEffectIndex: plan.suffixEffectIndex,
            suffixPassIndex: plan.suffixPassIndex,
            cachedOutputIsPingA: plan.cachedOutputIsPingA
        )
    }

    public static var visibilityResolveDumpEnabled: Bool = false

    public static var colorResolveDumpEnabled: Bool = false

    /// Playback speed multiplier for scene animations (1.0 = normal, 2.0 = double speed).
    public var playbackSpeed: Float = 1.0 {
        didSet {
            for entry in activeVideoTexturePlayers {
                entry.player.setPlaybackRate(playbackSpeed)
            }
        }
    }

    /// User-adjustable particle multipliers (count, size, lifetime, speed).
    /// Setting this propagates to all loaded particle systems immediately.
    public var particleOverrides: WEParticleInstanceOverrides = .identity {
        didSet {
            applyParticleOverrides()
        }
    }

    /// Global audio-response input volume, expressed with Wallpaper Engine's
    /// recording-volume percentage semantics (default 50%, unity at 100%).
    /// Updates are forwarded to the provider through its low-frequency
    /// calibration lock; the Core Audio tap stays alive.
    public var audioInputVolumePercent: Int {
        get { storedAudioInputVolumePercent }
        set {
            let clamped = WEAudioSpectrumCalibration
                .clampedInputVolumePercent(newValue)
            storedAudioInputVolumePercent = clamped
            audioSpectrumProvider?.setInputVolumePercent(clamped)
        }
    }
    private var storedAudioInputVolumePercent =
        WEAudioSpectrumCalibration.defaultInputVolumePercent

    /// Mouse tracker for parallax and pointer position.
    private var mouseTracker = WEMouseTracker()

    /// Previous frame's normalized mouse position for movement detection.
    /// Used to suppress emission on mouse-linked particle systems when stationary.
    private var previousMouseNormalized: SIMD2<Float> = SIMD2<Float>(0.5, 0.5)
    // Rig controllers can poll input in update() without registering a hit
    // handler. Coalesce movement so a fast mouse cannot flood the script VM.
    private var pendingRigPointer: (position: SIMD3<Float>, down: Bool?)?
    private var queuedModelInput: [(position: SIMD3<Float>, down: Bool?)] = []

    // Model controllers poll the button once per frame. Coalesce motion,
    // but keep both edges of clicks shorter than one frame.
    private func storePointer(_ position: SIMD3<Float>, down: Bool?) {
        guard scene?.usesScriptModels == true else {
            pendingRigPointer = (position, down ?? pendingRigPointer?.down)
            return
        }
        if let last = queuedModelInput.last, last.down == nil {
            queuedModelInput.removeLast()
        }
        if queuedModelInput.count >= 16 { queuedModelInput.removeFirst() }
        queuedModelInput.append((position, down))
    }
    private var activeCursorObjectIDs: [Int] = []
    private var hoveredCursorObjectIDs: Set<Int> = []

    /// Epsilon for mouse movement detection (in normalized [0,1] space).
    /// 0.0001 ≈ 0.1px on a 1080p display — effectively "pixel-level stationary".
    private let mouseMovementEpsilon: Float = 0.0001

    /// Per-particle-system visibility state from previous frame.
    /// Used to detect false→true transitions for clean start (reset on reactivation).
    private var particleSystemWasVisible: [Int: Bool] = [:]

    /// User setting: disable parallax displacement (per-wallpaper, persisted).
    /// When true, parallax is skipped but ControlPoints still update.
    public var disableParallax: Bool = false {
        didSet {
            if disableParallax != oldValue {
                loadedScene?.parallaxDisplacement =
                    WEParallaxTransformPolicy.neutralPointer
            }
        }
    }

    private func applyParticleOverrides() {
        guard let scene = loadedScene else { return }
        for ps in scene.particleSystems {
            ps.simulator.overrides = ps.resolvedInstanceOverrides(
                userProperties: userPropertyOverrides
            ).combined(with: particleOverrides)
        }
    }

    private func rebuildActiveVideoTexturePlayers(from scene: WELoadedScene?) {
        var entries: [ActiveVideoTextureEntry] = []
        var entryIndexByPlayer: [ObjectIdentifier: Int] = [:]

        func append(
            from pass: WELoadedMaterialPass,
            owner: WELoadedObject
        ) {
            for player in pass.videoTexturesBySlot.values {
                let identifier = ObjectIdentifier(player)
                if let index = entryIndexByPlayer[identifier] {
                    if !entries[index].owners.contains(where: {
                        $0.id == owner.id
                    }) {
                        entries[index].owners.append(owner)
                    }
                } else {
                    entryIndexByPlayer[identifier] = entries.count
                    entries.append(ActiveVideoTextureEntry(
                        player: player,
                        owners: [owner]
                    ))
                }
            }
        }

        if let scene {
            for object in scene.objects {
                object.materialPasses.forEach {
                    append(from: $0, owner: object)
                }
                object.puppetClippedMaterialPasses.forEach {
                    append(from: $0, owner: object)
                }
                object.puppetClippingMasks.forEach {
                    append(from: $0.materialPass, owner: object)
                }
            }
        }

        activeVideoTexturePlayers = entries
        for entry in entries {
            entry.player.setPlaybackRate(playbackSpeed)
            entry.player.setPaused(isPaused)
        }
    }

    private func shouldUpdateVideoTexture(
        _ entry: ActiveVideoTextureEntry,
        scene: WELoadedScene
    ) -> Bool {
        guard Self.visibleVideoTextureUpdateGatingEnabled else { return true }
        return SceneVideoTextureUpdatePolicy.shouldUpdate(
            ownerVisibilities: entry.owners.lazy.map { owner in
                scene.runtimeVisibility(
                    objectId: owner.id,
                    fallback: owner.effectiveVisibility.resolve(
                        overrides: self.userPropertyOverrides
                    )
                )
            }
        )
    }

    private func userTexture(
        for pass: WELoadedEffectPass,
        bindingName: String,
        logicalSlot: Int? = nil
    ) -> MTLTexture? {
        guard let slot = logicalSlot ?? Self.textureSlotFromName(bindingName),
              let propertyName = pass.userTexturePropertiesBySlot[slot] else {
            return nil
        }
        return userTexture(forProperty: propertyName)
    }

    private func userTexture(forProperty propertyName: String?) -> MTLTexture? {
        guard let propertyName,
              case .string(let path)? = userPropertyOverrides[propertyName],
              !path.isEmpty else {
            return nil
        }
        if let cached = userTextureCache[path] {
            return cached
        }
        guard !failedUserTexturePaths.contains(path) else { return nil }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            failedUserTexturePaths.insert(path)
            logger.warning("[UserTextureDiag] property=\(propertyName, privacy: .private) path=\(path, privacy: .private) result=unreadable")
            return nil
        }
        do {
            let texture = try MTKTextureLoader(device: device).newTexture(
                URL: url,
                options: [
                    .SRGB: false,
                    .generateMipmaps: true,
                ]
            )
            userTextureCache[path] = texture
            logger.info("[UserTextureDiag] property=\(propertyName, privacy: .private) path=\(path, privacy: .private) size=\(texture.width)x\(texture.height) result=loaded")
            return texture
        } catch {
            failedUserTexturePaths.insert(path)
            logger.warning("[UserTextureDiag] property=\(propertyName, privacy: .private) path=\(path, privacy: .private) result=failed error=\(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// The MTKView this renderer drives (set externally by the view layer).
    public weak var mtkView: MTKView? {
        didSet {
            if oldValue !== mtkView {
                stopSystemWindowTransitionRendering(
                    resumeDefaultLoop: false
                )
            }
            mtkView?.delegate = self
            mtkView?.device = device
            mtkView?.colorPixelFormat = .bgra8Unorm
            mtkView?.preferredFramesPerSecond = targetFPS
            mtkView?.isPaused = isPaused
        }
    }

    /// Starts a temporary background frame pump for a native AppKit window
    /// transition. Calls may be nested because a restore can immediately flow
    /// into fullscreen; the normal MTKView loop is restored after the final
    /// matching end call.
    public func beginSystemWindowTransitionRendering() {
        systemWindowTransitionHandoffGeneration &+= 1
        systemWindowTransitionDepth += 1
        guard systemWindowTransitionDepth == 1,
              !isPaused,
              let mtkView else { return }

        // Pause before creating the replacement driver. This call occurs on
        // the main actor, before AppKit enters its synchronous animation.
        mtkView.isPaused = true
        // A second transition can begin during the short handoff grace period
        // of the first. Keep the existing pump alive instead of replacing it.
        if systemWindowTransitionDriver == nil {
            systemWindowTransitionDriver = SceneWindowTransitionRenderDriver(
                view: mtkView,
                targetFPS: targetFPS
            )
        }
        logger.info(
            "[SceneWindowTransitionDiag] phase=begin targetFPS=\(self.targetFPS)"
        )
    }

    public func endSystemWindowTransitionRendering() {
        guard systemWindowTransitionDepth > 0 else { return }
        systemWindowTransitionDepth -= 1
        guard systemWindowTransitionDepth == 0 else { return }
        stopSystemWindowTransitionRendering(resumeDefaultLoop: true)
    }

    private func stopSystemWindowTransitionRendering(
        resumeDefaultLoop: Bool
    ) {
        systemWindowTransitionHandoffGeneration &+= 1
        let handoffGeneration = systemWindowTransitionHandoffGeneration
        systemWindowTransitionDepth = 0
        guard let driver = systemWindowTransitionDriver else {
            if resumeDefaultLoop {
                mtkView?.isPaused = isPaused
            }
            return
        }

        if resumeDefaultLoop, !isPaused, let mtkView {
            scheduleSystemWindowTransitionHandoff(
                driver: driver,
                view: mtkView,
                generation: handoffGeneration
            )
            return
        }

        systemWindowTransitionDriver = nil
        let summary = driver.stop()
        if resumeDefaultLoop {
            mtkView?.isPaused = isPaused
        }
        logSystemWindowTransitionEnd(summary, resumed: resumeDefaultLoop)
    }

    /// AppKit can keep the main actor occupied briefly after its window delegate
    /// reports completion. Keep the independent pump alive through that tail;
    /// if the actor is delayed further, the pump simply keeps rendering until
    /// the handoff task can run. This adds no steady-state rendering work.
    private func scheduleSystemWindowTransitionHandoff(
        driver: SceneWindowTransitionRenderDriver,
        view: MTKView,
        generation: UInt64
    ) {
        Task { @MainActor [weak self, weak view] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled,
                  let self,
                  let view,
                  self.systemWindowTransitionHandoffGeneration == generation,
                  !self.isPaused,
                  self.systemWindowTransitionDepth == 0,
                  self.systemWindowTransitionDriver === driver,
                  self.mtkView === view else { return }

            self.systemWindowTransitionDriver = nil
            let summary = driver.stop()
            // The view remains paused while the temporary queue drains. Draw
            // the boundary frame synchronously, then release the display link.
            view.draw()
            view.isPaused = false
            self.logSystemWindowTransitionEnd(summary, resumed: true)
        }
    }

    private func logSystemWindowTransitionEnd(
        _ summary: SceneWindowTransitionRenderDriver.Summary,
        resumed: Bool
    ) {
        logger.info(
            "[SceneWindowTransitionDiag] phase=end frames=\(summary.frameCount) durationMS=\(String(format: "%.3f", summary.durationMS), privacy: .public) maxIntervalMS=\(String(format: "%.3f", summary.maximumIntervalMS), privacy: .public) resumed=\(resumed)"
        )
    }

    public func handleCursorDown(at screenPoint: CGPoint) {
        guard let scene,
              let worldPosition = cursorWorldPosition(
                screenPoint: screenPoint,
                scene: scene
              ) else {
            return
        }
        if scene.tracksScriptPointer {
            storePointer(worldPosition, down: true)
        }
        let hits = cursorHitObjects(
            worldPosition: worldPosition,
            scene: scene,
            eventNames: ["cursorDown", "cursorUp", "cursorClick", "cursorMove"]
        )
        activeCursorObjectIDs = hits.map(\.id)
        dispatchCursorEvent(
            name: "cursorDown",
            objectIDs: activeCursorObjectIDs,
            worldPosition: worldPosition,
            scene: scene
        )
    }

    public func handleCursorMoved(at screenPoint: CGPoint) {
        guard let scene,
              let worldPosition = cursorWorldPosition(
                screenPoint: screenPoint,
                scene: scene
              ) else {
            return
        }
        if scene.tracksScriptPointer {
            storePointer(worldPosition, down: nil)
        }
        if !activeCursorObjectIDs.isEmpty {
            dispatchCursorEvent(
                name: "cursorMove",
                objectIDs: activeCursorObjectIDs,
                worldPosition: worldPosition,
                scene: scene
            )
        }

        let hovered = Set(cursorHitObjects(
            worldPosition: worldPosition,
            scene: scene,
            eventNames: ["cursorEnter", "cursorLeave"]
        ).map(\.id))
        dispatchCursorEvent(
            name: "cursorEnter",
            objectIDs: Array(hovered.subtracting(hoveredCursorObjectIDs)),
            worldPosition: worldPosition,
            scene: scene
        )
        dispatchCursorEvent(
            name: "cursorLeave",
            objectIDs: Array(hoveredCursorObjectIDs.subtracting(hovered)),
            worldPosition: worldPosition,
            scene: scene
        )
        hoveredCursorObjectIDs = hovered
    }

    public func handleCursorUp(at screenPoint: CGPoint) {
        guard let scene,
              let worldPosition = cursorWorldPosition(
                screenPoint: screenPoint,
                scene: scene
              ) else {
            if scene?.tracksScriptPointer == true {
                // End drags even when the mouse is released on another display.
                storePointer(SIMD3(-1, -1, 0), down: false)
            }
            activeCursorObjectIDs.removeAll(keepingCapacity: false)
            return
        }
        if scene.tracksScriptPointer {
            storePointer(worldPosition, down: false)
        }
        let releasedOver = Set(cursorHitObjects(
            worldPosition: worldPosition,
            scene: scene,
            eventNames: ["cursorClick", "cursorUp"]
        ).map(\.id))
        dispatchCursorEvent(
            name: "cursorUp",
            objectIDs: activeCursorObjectIDs,
            worldPosition: worldPosition,
            scene: scene
        )
        dispatchCursorEvent(
            name: "cursorClick",
            objectIDs: activeCursorObjectIDs.filter(releasedOver.contains),
            worldPosition: worldPosition,
            scene: scene
        )
        activeCursorObjectIDs.removeAll(keepingCapacity: false)
    }

    private var scene: WELoadedScene? { loadedScene }

    private func cursorWorldPosition(
        screenPoint: CGPoint,
        scene: WELoadedScene
    ) -> SIMD3<Float>? {
        var bounds = mouseTracker.displayBounds
        if bounds.width <= 0 || bounds.height <= 0 {
            bounds = mtkView?.window?.screen?.frame ?? NSScreen.main?.frame ?? .zero
        }
        guard bounds.width > 0, bounds.height > 0,
              bounds.contains(screenPoint) else {
            return nil
        }
        let displayX = Float((screenPoint.x - bounds.minX) / bounds.width)
        let displayY = Float((screenPoint.y - bounds.minY) / bounds.height)
        let normalizedX = mouseTracker.uvStart.x
            + displayX * (mouseTracker.uvEnd.x - mouseTracker.uvStart.x)
        let normalizedY = mouseTracker.uvStart.y
            + displayY * (mouseTracker.uvEnd.y - mouseTracker.uvStart.y)
        let zoom = max(scene.runtimeCameraZoom, 0.001)
        // A perspective stage has a centered origin, unlike the image canvas.
        if scene.perspective != nil {
            return SIMD3<Float>((normalizedX - 0.5) * Float(scene.projection.width) / zoom,
                                (normalizedY - 0.5) * Float(scene.projection.height) / zoom, 0)
        }
        let center = scene.runtimeCameraCenter ?? SIMD2<Float>(
            Float(scene.projection.width) / 2,
            Float(scene.projection.height) / 2
        )
        return SIMD3<Float>(
            center.x + (normalizedX - 0.5) * Float(scene.projection.width) / zoom,
            center.y + (normalizedY - 0.5) * Float(scene.projection.height) / zoom,
            0
        )
    }

    private func cursorHitObjects(
        worldPosition: SIMD3<Float>,
        scene: WELoadedScene,
        eventNames: Set<String>
    ) -> [WELoadedObject] {
        var hits: [WELoadedObject] = []
        for object in scene.objects.reversed() {
            guard eventNames.contains(where: {
                scene.hasCursorEvent(objectId: object.id, name: $0)
            }) else { continue }
            let visible = scene.runtimeVisibility(
                objectId: object.id,
                fallback: object.effectiveVisibility.resolve(
                    overrides: userPropertyOverrides
                )
            )
            guard visible, object.objectSize.x > 0, object.objectSize.y > 0 else {
                continue
            }

            let modelMatrix = parallaxModelMatrix(
                for: object,
                base: scriptedModelMatrix(for: object, in: scene),
                scene: scene
            )
            let local = modelMatrix.inverse * SIMD4<Float>(
                worldPosition.x,
                worldPosition.y,
                worldPosition.z,
                1
            )
            guard local.w.isFinite, abs(local.w) > Float.ulpOfOne else { continue }
            let x = local.x / local.w
            let y = local.y / local.w
            if abs(x) <= object.objectSize.x * 0.5,
               abs(y) <= object.objectSize.y * 0.5 {
                hits.append(object)
                if object.disableEventPropagation { break }
            }
        }
        return hits
    }

    private func dispatchCursorEvent(
        name: String,
        objectIDs: [Int],
        worldPosition: SIMD3<Float>,
        scene: WELoadedScene
    ) {
        guard !objectIDs.isEmpty else { return }
        var actions: [SceneScriptHostAction] = []
        for objectID in objectIDs {
            actions.append(contentsOf: scene.dispatchCursorEvent(
                objectId: objectID,
                name: name,
                worldPosition: worldPosition
            ))
        }
        if !actions.isEmpty {
            handleScriptHostActions(actions)
        }
    }

    private func handleScriptHostActions(_ actions: [SceneScriptHostAction]) {
        guard !actions.isEmpty else { return }
        for action in actions {
            switch action {
            case .playAnimation(let layer, let animation, let property):
                _ = loadedScene?.playPropertyAnimation(
                    layerName: layer,
                    animationName: animation,
                    property: property
                )
            case .pauseAnimation(let layer, let animation, let property):
                _ = loadedScene?.pausePropertyAnimation(
                    layerName: layer,
                    animationName: animation,
                    property: property
                )
            case .playSound, .pauseSound, .stopSound, .openUserShortcut:
                break
            }
        }
        onScriptHostActions?(actions)
    }

    // MARK: - Init

    public init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else {
            throw SceneRendererError.metalError("Failed to create command queue")
        }
        self.commandQueue = queue
        let sharedPipelines = try Self.sharedPipelines(for: device)
        self.blitPipeline = sharedPipelines.blit
        self.additiveBlitPipeline = sharedPipelines.additiveBlit
        self.pingPongCopyPipeline = sharedPipelines.pingPongCopy
        self.presentPipeline = sharedPipelines.present
        self.objectQuadCompositePipeline = sharedPipelines.objectQuadComposite
        self.objectQuadCompositeStraightAlphaPipeline = sharedPipelines.objectQuadCompositeStraightAlpha
        self.objectQuadCompositeStraightAlphaAdditivePipeline = sharedPipelines.objectQuadCompositeStraightAlphaAdditive
        self.objectQuadCompositeOverwritePipeline = sharedPipelines.objectQuadCompositeOverwrite
        self.fboProvider = WEFBOProvider(device: device)
        self.refractSnapshotProvider = WERefractSnapshotProvider(device: device)
        self.samplerPool = WESamplerPool(device: device)

        // Triple-buffered ring buffer (4 MB should cover most scenes)
        let ringSize = Self.ringBufferSize
        guard let ring = device.makeBuffer(length: ringSize * 3, options: .storageModeShared) else {
            throw SceneRendererError.metalError("Failed to create ring buffer")
        }
        self.ringBuffer = ring
        self.inflightSemaphore = DispatchSemaphore(value: 3)

        // Fullscreen quad for effect passes (NDC -1..1, UV 0..1).
        // Mirrors kde-wallpaper-plugin-ref SceneImageEffectLayer::ResolveEffect —
        // effect passes use default_effect_mesh (fullscreen) not the object's mesh.
        // Format: float3 pos + float2 uv + float4 uvVec4 = 36 bytes per vertex
        let effectQuadVerts: [Float] = [
            // pos.xyz,       uv,    uvVec4
            -1, -1, 0,   0, 1,   0, 1, 0, 0,  // bottom-left
             1, -1, 0,   1, 1,   1, 1, 0, 0,  // bottom-right
             1,  1, 0,   1, 0,   1, 0, 0, 0,  // top-right
            -1,  1, 0,   0, 0,   0, 0, 0, 0,  // top-left
        ]
        let effectQuadIndices: [UInt16] = [0, 1, 2, 0, 2, 3]
        self.effectQuadVertexBuffer = device.makeBuffer(
            bytes: effectQuadVerts, length: effectQuadVerts.count * MemoryLayout<Float>.size,
            options: .storageModeShared)!
        self.effectQuadIndexBuffer = device.makeBuffer(
            bytes: effectQuadIndices, length: effectQuadIndices.count * MemoryLayout<UInt16>.size,
            options: .storageModeShared)!

        super.init()
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        fboProvider.invalidateAll()
        refractSnapshotProvider.release()
        syntheticColorBlendSnapshotTexture = nil
        msaaTexture = nil  // Force MSAA texture recreation at new size
        currentFullFrameBufferSize = nil
        currentFullFrameRenderScale = nil
        didLogRenderQualityDiag = false
        invalidateStaticEffectPrefixCache(reason: "drawable size changed")
    }

    public func draw(in view: MTKView) {
        guard drawExecutionLock.try() else { return }
        defer { drawExecutionLock.unlock() }

        guard let scene = loadedScene,
              let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let cmd = commandQueue.makeCommandBuffer()
        else { return }

        if let requestedAt = resumeRequestedAtUptime {
            let delayMS = (
                ProcessInfo.processInfo.systemUptime - requestedAt
            ) * 1_000
            resumeRequestedAtUptime = nil
            logger.info(
                "[SceneResumeDiag] phase=firstDrawable delayMS=\(String(format: "%.3f", delayMS), privacy: .public)"
            )
        }

        let frameTimestamp = ProcessInfo.processInfo.systemUptime
        currentFrameWorkload = SceneFrameWorkloadObservation(
            timestamp: frameTimestamp,
            videoTexturePlayers: activeVideoTexturePlayers.count,
            videoTextureUpdates: 0,
            scriptedTextLayers: scene.scriptedTextStates.count,
            staticPrefixEligibleObjects: staticEffectPrefixPlans.count,
            hasAudioProvider: audioSpectrumProvider != nil,
            hasPointerDrivenWork: scene.parallaxSettings.enabled
                || scene.particleSystems.contains(where: {
                    $0.simulator.controlPoints.contains(where: { $0.linkMouse })
                }),
            hasScriptDrivenWork: scene.scriptEngine != nil
                || !scene.scriptedPropertyKeys.isEmpty
                || !scene.auxiliaryScriptKeys.isEmpty
                || !scene.scriptedTextStates.isEmpty,
            hasAnimationDrivenWork: !scene.propertyAnimationKeys.isEmpty,
            hasVideoDrivenWork: !activeVideoTexturePlayers.isEmpty
        )

        inflightSemaphore.wait()
        let semaphore = inflightSemaphore
        let gpuFrameTiming = gpuFrameTimingAccumulator
        cmd.addCompletedHandler { [journal = scene.diagnostics] completed in
            gpuFrameTiming.record(completed)
            semaphore.signal()
            if completed.status == .error { journal.record(.gpuCommand) }
        }

        frameCounter &+= 1
        sharedFBOWriteFrameLogCount = 0
        cmd.label = "Scene frame \(frameCounter)"

        // 1. Update time from a monotonic wall clock. preferredFramesPerSecond
        // is only a scheduling target: using 1/targetFPS here makes every
        // animation run slow whenever the GPU cannot sustain that target.
        let rawFrameDelta = frameClock.sample(
            at: frameTimestamp
        )
        let dt = sceneTime.advance(
            deltaTime: rawFrameDelta,
            speed: playbackSpeed
        )
        let scriptFPS = WESceneTime.framesPerSecond(
            deltaTime: dt,
            fallbackTargetFPS: targetFPS
        )

        let frameAudioSpectrum = audioSpectrumProvider?.currentSpectrum()
        if let frameAudioSpectrum {
            scene.scriptEngine?.setAudioSpectrum(frameAudioSpectrum)
        }
        if !queuedModelInput.isEmpty { pendingRigPointer = queuedModelInput.removeFirst() }
        if let pointer = pendingRigPointer {
            pendingRigPointer = nil
            scene.scriptEngine?.setCursorState(worldPosition: pointer.position, leftDown: pointer.down)
        }
        if scene.hasScriptedBones {
            scene.scriptEngine?.prepareScriptBones(deltaTime: Double(dt), overrides: userPropertyOverrides)
        }
        scene.tickPropertyAnimations(deltaTime: Double(dt))
        let scriptActions = scene.tickPropertyScripts(
            time: Double(sceneTime.time),
            deltaTime: Double(dt),
            fps: scriptFPS
        )
        if !scriptActions.isEmpty {
            handleScriptHostActions(scriptActions)
        }
        if let engine = scene.scriptEngine {
            if scene.usesScriptModels { engine.saveLocalStorageIfNeeded() }
            for (id, effect, pass, key, value) in engine.drainPassWrites() {
                scene.writePassConstant(objectID: id, effect: effect, pass: pass, key: key, value: value)
            }
            for (id, index, key, value) in engine.drainEffectWrites() {
                guard scene.objects.contains(where: { $0.id == id && $0.effects.indices.contains(index) }) else { continue }
                if let key {
                    scene.scriptEffectWrites[id, default: [:]][index, default: [:]][key] = .double(value)
                } else {
                    scene.scriptEffectVisibility[id, default: [:]][index] = value != 0
                }
            }
        }
        if scene.structuralGeneration != observedSceneStructuralGeneration {
            observedSceneStructuralGeneration = scene.structuralGeneration
            rebuildActiveVideoTexturePlayers(from: scene)
            rebuildMergedConstantsCache(reason: "dynamic layer mutation")
            rebuildDirectMaterialScenePlan(reason: "dynamic layer mutation")
            rebuildEffectTargetAllocationMode(reason: "dynamic layer mutation")
            rebuildStaticEffectPrefixPlans(reason: "dynamic layer mutation")
        }
        // Rebuilding the scene hierarchy allocates transform scratch storage
        // and resolver dictionaries. It is only needed when a transform or
        // visibility source can change at runtime; text/color/effect scripts
        // consume their values directly in the render path.
        if scene.requiresRuntimeObjectRefreshEachFrame {
            scene.refreshRuntimeObjectState(overrides: userPropertyOverrides)
        }

        // A hidden owner contributes no pixels, but AVPlayer still advances so
        // visibility changes preserve the authored timeline. Avoiding only the
        // hidden frame copy and 4K NV12 conversion is therefore lossless.
        for entry in activeVideoTexturePlayers where shouldUpdateVideoTexture(
            entry,
            scene: scene
        ) {
            if entry.player.updateTexture(commandBuffer: cmd) {
                currentFrameWorkload.videoTextureUpdates += 1
            }
        }
        refreshScriptedTextGeometry(scene: scene)

        // 1.5 Tick scripted text layers every rendered frame.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:render()
        // (per-frame tick → compare text → rebuildTextureFrom).
        stageProfiler.beginStage(.textRasterize)
        tickScriptedTextLayers(
            scene: scene,
            deltaTime: Double(dt),
            fps: scriptFPS
        )
        stageProfiler.endStage(.textRasterize)

        // 2. Advance ring buffer
        ringBufferIndex = (ringBufferIndex + 1) % 3
        ringBufferOffset = ringBufferIndex * Self.ringBufferSize
        currentFrameOffset = 0

        let drawableWidth = drawable.texture.width
        let drawableHeight = drawable.texture.height

        // Pixel Exact retains the authored target. Energy Saving removes only
        // invisible supersampling, using one integer aspect-ratio multiplier so
        // width and height can never be stretched independently.
        let fullFrameDimensions = SceneRenderTargetSizing.fullFrameDimensions(
            projectionWidth: scene.projection.width,
            projectionHeight: scene.projection.height,
            drawableWidth: drawableWidth,
            drawableHeight: drawableHeight,
            resolutionScale: resolutionScale,
            optimizationMode: sceneOptimizationMode
        )
        let fboWidth = fullFrameDimensions.width
        let fboHeight = fullFrameDimensions.height

        // 3. Get or create the full frame buffer at projection size
        guard let fullFrameBuffer = fboProvider.getOrCreate(
            name: "_rt_FullFrameBuffer",
            width: fboWidth, height: fboHeight
        ) else {
            // FBO allocation failed — skip frame
            cmd.commit()
            return
        }
        currentFullFrameBufferSize = (fullFrameBuffer.width, fullFrameBuffer.height)
        currentFullFrameRenderScale = Float(fullFrameBuffer.width)
            / Float(max(scene.projection.width, 1))

        // [QualityDiag] — render quality diagnostic (Requirement 2.6, 6.2).
        // Emits once per scene (guarded by didLogFirstFrame which resets on setScene).
        if !didLogRenderQualityDiag {
            let qualityLogger = Logger(subsystem: "com.openWE.qualitySettings", category: "renderQuality")
            qualityLogger.info("[QualityDiag] renderQuality resolutionScale=\(self.resolutionScale) optimizationMode=\(self.sceneOptimizationMode.rawValue, privacy: .public) drawableSize=\(drawableWidth)x\(drawableHeight) requestedFBOSize=\(fboWidth)x\(fboHeight) actualFBOSize=\(fullFrameBuffer.width)x\(fullFrameBuffer.height) projectionSize=\(scene.projection.width)x\(scene.projection.height)")
            didLogRenderQualityDiag = true
        }

        // Defer the clear into the first render pass that actually writes the
        // full-frame target. A standalone clear+store followed immediately by
        // a load costs a full 4K render-target round trip every frame.
        fullFrameClearColor = MTLClearColor(
            red: Double(scene.clearColor.x),
            green: Double(scene.clearColor.y),
            blue: Double(scene.clearColor.z),
            alpha: 1.0
        )
        fullFrameClearPending = true

        // 4. Build render context
        // Compute UV scale/offset for aspect-fill cropping (needed by both mouse tracker and blit step).
        let drawableAspect = Float(drawableWidth) / Float(max(drawableHeight, 1))
        let projAspect = Float(fboWidth) / Float(max(fboHeight, 1))
        var uvScale = SIMD2<Float>(1.0, 1.0)
        var uvOffset = SIMD2<Float>(0.0, 0.0)
        if drawableAspect > projAspect {
            uvScale.y = projAspect / drawableAspect
            uvOffset.y = (1.0 - uvScale.y) * 0.5
        } else if drawableAspect < projAspect {
            uvScale.x = drawableAspect / projAspect
            uvOffset.x = (1.0 - uvScale.x) * 0.5
        }

        // 4a. Sample mouse and update the smoothed parallax pointer.
        if let screen = view.window?.screen {
            mouseTracker.displayBounds = screen.frame
        }
        // Pass UV crop range to mouse tracker (aspect-fill cropping from blit step).
        mouseTracker.uvStart = uvOffset
        mouseTracker.uvEnd = SIMD2<Float>(uvOffset.x + uvScale.x, uvOffset.y + uvScale.y)

        let (mouseNormalized, mouseParallax) = mouseTracker.sample()

        // 4b. KDE accumulates pointer motion from the neutral scene center.
        if let scene = loadedScene {
            if scene.parallaxSettings.enabled && !disableParallax {
                let factor = WEParallaxTransformPolicy.smoothingFactor(
                    delay: scene.parallaxSettings.delay,
                    deltaTime: dt
                )
                let pointer = scene.parallaxDisplacement
                scene.parallaxDisplacement = pointer
                    + (mouseParallax - pointer) * factor
            } else {
                scene.parallaxDisplacement =
                    WEParallaxTransformPolicy.neutralPointer
            }
        }

        var context = WERenderContext(
            time: sceneTime.time,
            daytime: WESceneTime.currentDaytime(),
            viewProjectionMatrix: scene.runtimeViewProjectionMatrix(),
            pointerPosition: mouseNormalized,
            color4: SIMD4<Float>(1, 1, 1, 1)
        )

        // Per-frame audio spectrum binding (zero cost when provider is nil).
        // Validates: Requirements 5.1, 5.3, 5.4, 6.5
        context.audioSpectrum = frameAudioSpectrum

        // === DIAGNOSTIC LOGGING (object-position-misalignment-fix Step A, observability only) ===
        // One-shot first-frame log of the viewProjectionMatrix entries used to compose MVP.
        // Logs three key entries: [0][0] (X-axis scale), [3][0] (X translation),
        // [3][3] (homogeneous w). Identity → confirms VP is currently a no-op
        // (vertex buffer is NDC-direct-write; H2 partial). Guarded by a one-shot
        // flag so the log emits at most once per renderer instance — never per frame.
        if !didLogFirstFrame {
            let vp = context.viewProjectionMatrix
            logger.info("[ObjPosDiag] firstFrame VP matrix entries: [0][0]=\(vp.columns.0.x, privacy: .public) [3][0]=\(vp.columns.3.x, privacy: .public) [3][3]=\(vp.columns.3.w, privacy: .public) sceneProj=(\(scene.projection.width, privacy: .public),\(scene.projection.height, privacy: .public)) drawableSize=(\(drawableWidth, privacy: .public),\(drawableHeight, privacy: .public))")
            didLogFirstFrame = true
        }
        // === END DIAGNOSTIC LOGGING ===

        // REFRACT particle snapshot setup (particle-refract-shader-support).
        // _Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 6.1, 6.2, 6.3,
        //             7.2, 11.4, 11.5, 11.8._
        //
        // Scan once per frame: does any currently visible particle system
        // require a snapshot? Scenes without REFRACT keep the original
        // zero-allocation / zero-blit common path.
        let anyRefractParticle = scene.particleSystems.contains { particle in
            guard particle.refractEnabled else { return false }
            guard Self.visibleRefractSnapshotGatingEnabled else { return true }
            return WERefractSnapshotPolicy.requiresSnapshot(
                refractEnabled: true,
                resolvedVisible: particle.effectiveVisibility.resolve(
                    overrides: userPropertyOverrides
                )
            )
        }
        let refractSnapshot: MTLTexture? = anyRefractParticle
            ? refractSnapshotProvider.getOrCreate(matching: fullFrameBuffer)
            : nil
        if anyRefractParticle && refractSnapshot == nil && !didLogRefractSnapshotAllocFailure {
            loadedScene?.diagnostics.record(.refraction)
            logger.warning("[ParticleRefractDiag] refract snapshot texture allocation failed; REFRACT particles will be skipped this scene")
            didLogRefractSnapshotAllocFailure = true
        }
        if anyRefractParticle && refractSnapshot != nil && !didLogRefractSnapshotInfo {
            let refractCount = scene.particleSystems.lazy.filter { $0.refractEnabled }.count
            let nonRefractCount = scene.particleSystems.count - refractCount
            let pf = String(describing: refractSnapshot!.pixelFormat)
            logger.info("[ParticleRefractDiag] snapshot=\(refractSnapshot!.width)x\(refractSnapshot!.height) format=\(pf, privacy: .public) refractParticleCount=\(refractCount) nonRefractParticleCount=\(nonRefractCount)")
            didLogRefractSnapshotInfo = true
        }
        var didBlitRefractSnapshot = false

        layerOutputs.removeAll(keepingCapacity: true)
        if !scene.compositeSources.isEmpty {
            for layer in scene.objects where scene.compositeSources.contains(layer.id)
                && layer.effectiveVisibility.isPermanentlyHidden && layer.hasEffectLayer
                && layer.usesMaterialPasses && !layer.isPassthroughLayer
                && layer.effects.first?.supportsRetainedComposite == true {
                let key = "_rt_imageLayerComposite_\(layer.id)_a"
                renderM2Object(layer, context: context, cmd: cmd,
                               drawableWidth: fboWidth, drawableHeight: fboHeight,
                               fullFrameBuffer: fullFrameBuffer, uniformPendingClearSource: nil,
                               capturePlane: { self.layerOutputs[key] = $0 })
                if layerOutputs[key] == nil { scene.diagnostics.record(.effect, object: layer.id) }
            }
        }
        if let world = scene.perspective {
            // Draw world-space image filters in their own local texture first.
            // They enter the depth pass exactly once, beneath screen-space filters.
            var planes: [Int: MTLTexture] = [:]
            for layer in scene.objects where world.worldImages.contains(layer.id)
                && layer.usesMaterialPasses && layer.hasEffectLayer && !layer.isPassthroughLayer
                && scene.runtimeVisibility(objectId: layer.id, fallback: layer.effectiveVisibility.resolve(overrides: userPropertyOverrides)) {
                renderM2Object(layer, context: context, cmd: cmd,
                               drawableWidth: fboWidth, drawableHeight: fboHeight,
                               fullFrameBuffer: fullFrameBuffer, uniformPendingClearSource: nil,
                               capturePlane: { planes[layer.id] = $0 })
            }
            if world.draw(scene, cmd, fullFrameBuffer, fullFrameClearColor,
                          overrides: userPropertyOverrides, filteredPlanes: planes) {
                fullFrameClearPending = false
            } else {
                scene.diagnostics.record(.gpuCommand)
            }
        }
        composedImageIndices.removeAll(keepingCapacity: true)
        // 5. Render each visible object using unified render order
        for item in scene.renderOrder {
            switch item {
            case .image(let idx):
                if composedImageIndices.contains(idx) { continue }
                if scene.perspective?.worldImages.contains(scene.objects[idx].id) == true { continue }
                let obj = scene.objects[idx]
                if let isoId = SceneRenderer.chainIsolationOverrideId, obj.id != isoId {
                    continue
                }
                // Phase 0 diag (Round 6): skip set inverse of isolation.
                if SceneRenderer.chainSkipIds.contains(obj.id) {
                    continue
                }
                if SceneRenderer.chainIsolationOverrideId != nil,
                   !didLogChainIsolation.contains(obj.id) {
                    let isoId = SceneRenderer.chainIsolationOverrideId ?? -1
                    let blendStr = String(describing: obj.blendMode)
                    let effectsCount = obj.effects.count
                    let modelMat = obj.modelMatrix
                    logger.info("[ChainIsolationDiag] isolatedId=\(isoId, privacy: .public) renderingId=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" worldOrigin=(\(modelMat.columns.3.x, privacy: .public),\(modelMat.columns.3.y, privacy: .public),\(modelMat.columns.3.z, privacy: .public)) objectSize=(\(obj.objectSize.x, privacy: .public),\(obj.objectSize.y, privacy: .public)) effectsCount=\(effectsCount, privacy: .public) blendMode=\(blendStr, privacy: .public)")
                    didLogChainIsolation.insert(obj.id)
                }
                if !didLogChainRender.contains(obj.id) {
                    let m = obj.modelMatrix
                    let upper3x3 = simd_float3x3(columns: (
                        SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                        SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                        SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
                    ))
                    let det = simd_determinant(upper3x3)
                    let blendStr = String(describing: obj.blendMode)
                    let effectsEnabled = !obj.effects.isEmpty
                    let usingPerObjectFBO = obj.hasEffectLayer
                    logger.info("[ChainRenderDiag] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" worldOrigin=(\(m.columns.3.x, privacy: .public),\(m.columns.3.y, privacy: .public),\(m.columns.3.z, privacy: .public)) modelMatrixDet=\(det, privacy: .public) objectSize=(\(obj.objectSize.x, privacy: .public),\(obj.objectSize.y, privacy: .public)) effectsEnabled=\(effectsEnabled, privacy: .public) usingPerObjectFBO=\(usingPerObjectFBO, privacy: .public) blendMode=\(blendStr, privacy: .public)")
                    didLogChainRender.insert(obj.id)
                }
                if !didLogObjVisibleAtRender.contains(obj.id) {
                    logger.info("[ObjVisibleDiag] (renderer) id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" visible=\(obj.visible, privacy: .public)")
                    didLogObjVisibleAtRender.insert(obj.id)
                }
                // === scene-user-property-visible-binding-fix Phase 1 commit 2 ===
                // Per-frame visibility gate replacement. Mirrors
                // Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
                //   UserSettingParser.cpp:111-118 resolution semantics:
                //     resolved = userPropertyOverrides[name] ?? staticFallback
                //
                // For non-user-bound objects (visibleUserPropertyName == nil)
                // the `else` arm reads `obj.visible` byte-identical to the
                // pre-commit-2 gate — Property 2 preservation is by branch
                // gate, not by code-path equivalence.
                //
                // Per-frame dict subscript is acceptable (predecessor spec
                // already merges `userPropertyOverrides` into each pass's
                // constants at uniform binding time at `renderM2Object`
                // line 772/956). Adding one more lookup at the gate is
                // O(N_userBound) where N_userBound is typically 0–5 per
                // scene. See design.md §"Phase 0 Sub-tasks" Step 0.2.
                let resolvedVisible = scene.runtimeVisibility(
                    objectId: obj.id,
                    fallback: obj.effectiveVisibility.resolve(
                        overrides: userPropertyOverrides
                    )
                )
                if Self.visibilityResolveDumpEnabled,
                   !didLogVisibilityResolve.contains(obj.id) {
                    logger.info("[VisibilityResolveDiag] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" fallback=\(obj.visible, privacy: .public) inheritedRuleCount=\(obj.effectiveVisibility.rules.count, privacy: .public) resolved=\(resolvedVisible, privacy: .public)")
                    didLogVisibilityResolve.insert(obj.id)
                }
                guard resolvedVisible else { continue }
                // === END scene-user-property-visible-binding-fix Phase 1 commit 2 ===

                obj.advancePuppetAnimation(
                    deltaTime: dt,
                    overrides: userPropertyOverrides,
                    frameIndex: ringBufferIndex
                )

                // Tier-3 fallback cannot execute the effect chain that gives
                // a composition layer its visible content. Drawing only its
                // passthrough base would duplicate the framebuffer, so fail
                // transparent instead of corrupting the complete scene.
                if !obj.usesMaterialPasses,
                   !WEPassthroughLayerRenderPolicy.allowsM1Rendering(
                       isPassthroughLayer: obj.isPassthroughLayer
                   ) {
                    continue
                }

                let modelMat = parallaxModelMatrix(
                    for: obj,
                    base: scriptedModelMatrix(for: obj, in: scene),
                    scene: scene
                )
                context.setModelMatrix(modelMat)

                // A pass that samples the live full-frame target must observe
                // the scene clear color even when it is the first visible
                // object. Most objects do not read it, so their final composite
                // can absorb the clear without an extra render pass.
                var uniformPendingClearSource: MTLTexture?
                if fullFrameClearPending && objectReadsFullFrame(obj) {
                    if Self.pendingFullFrameClearSubstitutionEnabled,
                       canSubstituteUniformPendingClear(for: obj) {
                        uniformPendingClearSource = makeUniformFullFrameClearTexture(
                            cmd: cmd,
                            matching: fullFrameBuffer
                        )
                    }
                    if uniformPendingClearSource == nil {
                        ensureFullFrameInitialized(cmd: cmd, target: fullFrameBuffer)
                    } else if didLogUniformFullFrameClearSubstitution
                        .insert(obj.id).inserted {
                        logger.info(
                            "[UniformFullFrameClearDiag] objId=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" substituted=true"
                        )
                    }
                }

                if SceneRenderer.chainForceRedFragmentNdcIds.contains(obj.id) {
                    if redFragmentNdcPipeline == nil {
                        redFragmentNdcPipeline = try? Self.makeRedFragmentNdcPipeline(device: device)
                    }
                    if let pipeline = redFragmentNdcPipeline {
                        renderRedFragmentNdcObject(obj, pipeline: pipeline, cmd: cmd, fullFrameBuffer: fullFrameBuffer)
                        if !didLogRedFragmentNdc.contains(obj.id) {
                            logger.info("[ChainBinSearchDiag] round=3 mode=redFragmentNdc id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" pipelineReady=true")
                            didLogRedFragmentNdc.insert(obj.id)
                        }
                        continue
                    }
                }
                if SceneRenderer.chainForceRedFragmentIds.contains(obj.id) {
                    if redFragmentPipeline == nil {
                        redFragmentPipeline = try? Self.makeRedFragmentPipeline(device: device)
                    }
                    if let pipeline = redFragmentPipeline {
                        renderRedFragmentObject(obj, pipeline: pipeline, cmd: cmd, fullFrameBuffer: fullFrameBuffer)
                        if !didLogRedFragment.contains(obj.id) {
                            // Round 2.5 — dump the obj.vertexBuffer first 4 quads
                            // worth of bytes (4 vertices × 16 bytes = 64 bytes
                            // for a quad). Each vertex = float2 position +
                            // float2 texCoord. Position is NDC-direct per
                            // SceneLoader makeQuadBuffers.
                            let vb = obj.vertexBuffer
                            let vbLen = vb.length
                            var verts = "<short>"
                            if vbLen >= 64 {
                                let ptr = vb.contents().bindMemory(to: Float.self, capacity: 16)
                                let buf = UnsafeBufferPointer(start: ptr, count: 16)
                                verts = "v0=(\(buf[0]),\(buf[1])) uv0=(\(buf[2]),\(buf[3])) v1=(\(buf[4]),\(buf[5])) uv1=(\(buf[6]),\(buf[7])) v2=(\(buf[8]),\(buf[9])) uv2=(\(buf[10]),\(buf[11])) v3=(\(buf[12]),\(buf[13])) uv3=(\(buf[14]),\(buf[15]))"
                            }
                            let fbW = fullFrameBuffer.width
                            let fbH = fullFrameBuffer.height
                            logger.info("[ChainBinSearchDiag] round=2 mode=redFragment id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" pipelineReady=true vbLen=\(vbLen, privacy: .public) fbSize=(\(fbW, privacy: .public),\(fbH, privacy: .public)) verts=[\(verts, privacy: .public)]")
                            didLogRedFragment.insert(obj.id)
                        }
                        continue
                    }
                }
                if obj.usesMaterialPasses && !SceneRenderer.chainForceM1Ids.contains(obj.id) {
                    renderM2Object(obj, context: context, cmd: cmd,
                                   drawableWidth: fboWidth, drawableHeight: fboHeight,
                                   fullFrameBuffer: fullFrameBuffer,
                                   uniformPendingClearSource: uniformPendingClearSource,
                                   groupDelta: dt)
                } else if WEPassthroughLayerRenderPolicy.allowsM1Rendering(
                    isPassthroughLayer: obj.isPassthroughLayer
                ) {
                    if obj.usesMaterialPasses && SceneRenderer.chainForceM1Ids.contains(obj.id),
                       !didLogForcedM1.contains(obj.id) {
                        logger.info("[ChainBinSearchDiag] round=1 mode=forceM1 id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" originallyM2=true forcedToM1=true")
                        didLogForcedM1.insert(obj.id)
                    }
                    renderM1Object(obj, cmd: cmd, fullFrameBuffer: fullFrameBuffer)
                }

            case .particle(let idx):
                let ps = scene.particleSystems[idx]
                if SceneRenderer.particleSkipIds.contains(ps.objectId) {
                    if !didLogParticleSkip.contains(ps.objectId) {
                        logger.info("[ParticleSkipDiag] id=\(ps.objectId, privacy: .public) name=\"\(ps.name ?? "", privacy: .private)\" skipped=true")
                        didLogParticleSkip.insert(ps.objectId)
                    }
                    continue
                }

                // Per-frame visibility gate for particle systems.
                // Mirrors the .image case resolvedVisible logic above.
                // Particle systems with visibleUserPropertyName are toggled at runtime
                // via user property overrides (e.g. mouseparticleeffect).
                let psResolvedVisible = ps.effectiveVisibility.resolve(
                    overrides: userPropertyOverrides
                )
                guard psResolvedVisible else {
                    // Track visibility state for clean-start detection
                    particleSystemWasVisible[ps.objectId] = false
                    continue
                }

                // Mouse-linked emission suppression: suppress emission when mouse is stationary.
                // No ref equivalent — custom behavior for mouse particle trail (design.md).
                if ps.simulator.controlPoints.contains(where: { $0.linkMouse }) {
                    // Update mouse-linked control point positions each frame.
                    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:261-279.
                    ps.simulator.updateControlPoints(
                        mousePositionNormalized: mouseNormalized,
                        screenWidth: Float(fboWidth),
                        screenHeight: Float(fboHeight)
                    )
                }

                // Clean start on reactivation: detect false→true visibility transition.
                // When a particle system becomes visible after being hidden (e.g.
                // mouseparticleeffect toggled on), reset simulator to zero particles.
                let wasVisible = particleSystemWasVisible[ps.objectId] ?? false
                if !wasVisible {
                    ps.simulator.reset()
                }
                particleSystemWasVisible[ps.objectId] = true

                stageProfiler.beginStage(.particleSim)

                if anyRefractParticle && !didBlitRefractSnapshot, let snap = refractSnapshot {
                    ensureFullFrameInitialized(cmd: cmd, target: fullFrameBuffer)
                    if let blit = cmd.makeBlitCommandEncoder() {
                        blit.copy(
                            from: fullFrameBuffer,
                            sourceSlice: 0,
                            sourceLevel: 0,
                            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                            sourceSize: MTLSize(
                                width: fullFrameBuffer.width,
                                height: fullFrameBuffer.height,
                                depth: 1
                            ),
                            to: snap,
                            destinationSlice: 0,
                            destinationLevel: 0,
                            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                        )
                        blit.endEncoding()
                        didBlitRefractSnapshot = true
                    }
                }

                renderParticleSystem(
                    ps, dt: dt, context: context, cmd: cmd,
                    fullFrameBuffer: fullFrameBuffer,
                    projectionWidth: scene.projection.width,
                    projectionHeight: scene.projection.height,
                    cameraCenter: scene.runtimeCameraCenter,
                    cameraZoom: scene.runtimeCameraZoom,
                    refractSnapshot: refractSnapshot
                )
                currentFrameWorkload.particleSystems += 1
                stageProfiler.endStage(.particleSim)
            }
        }

        // Update previous mouse position for next frame's movement detection.
        previousMouseNormalized = mouseNormalized

        // Empty scenes still present the configured clear color.
        ensureFullFrameInitialized(cmd: cmd, target: fullFrameBuffer)

        if let world = scene.perspective,
           !world.compositeGlow(cmd: cmd, target: fullFrameBuffer, pool: fboProvider, overrides: userPropertyOverrides) {
            scene.diagnostics.record(.effect)
        }

        // 6. Present the completed single-sample scene texture with aspect-fill
        // (cover) scaling. Applying MSAA here cannot anti-alias scene content:
        // all geometry, effects, and particles have already been flattened into
        // fullFrameBuffer, and the presentation quad covers the whole drawable.
        // A GPU equivalence test proves the old MSAA+blend+resolve path and this
        // opaque single-sample path produce identical BGRA8 bytes.
        var blitParams = SIMD4<Float>(uvScale.x, uvScale.y, uvOffset.x, uvOffset.y)
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let presentEncoder = cmd.makeRenderCommandEncoder(
            descriptor: descriptor
        ) else {
            // The command buffer may contain valid offscreen work, but without
            // the final presentation pass this drawable is not a usable first
            // frame. Commit the work without presenting and retry next frame.
            stageProfiler.endFrame()
            cmd.commit()
            return
        }
        presentEncoder.label = "Scene present"
        presentEncoder.setRenderPipelineState(presentPipeline)
        presentEncoder.setVertexBytes(
            &blitParams,
            length: MemoryLayout<SIMD4<Float>>.size,
            index: 0
        )
        presentEncoder.setFragmentTexture(fullFrameBuffer, index: 0)
        presentEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        presentEncoder.endEncoding()
        if currentPresentationMSAASampleCount != 1 {
            currentPresentationMSAASampleCount = 1
        }

        // [QualityDiag] — anti-aliasing diagnostic (Requirement 5.7, 6.2)
        if !didLogAntiAliasingDiag {
            let qualityLogger = Logger(subsystem: "com.openWE.qualitySettings", category: "antiAliasing")
            let effectiveSampleCount = currentPresentationMSAASampleCount
            let fallback = effectiveSampleCount != msaaSampleCount
            qualityLogger.info("[QualityDiag] antiAliasing effectiveSampleCount=\(effectiveSampleCount) requested=\(self.msaaSampleCount) fallback=\(fallback)")
            didLogAntiAliasingDiag = true
        }

        // Performance monitoring: end frame and increment counter.
        stageProfiler.endFrame()
        renderedFrameCount &+= 1

        cmd.present(drawable)
        if firstFrameCompletionPending, let callback = onFirstFramePresented {
            firstFrameCompletionPending = false
            let presentedSceneID = ObjectIdentifier(scene)
            cmd.addCompletedHandler { [weak self] completed in
                let succeeded = completed.status == .completed
                Task { @MainActor [weak self] in
                    guard let self,
                          let loadedScene = self.loadedScene,
                          ObjectIdentifier(loadedScene) == presentedSceneID else {
                        return
                    }
                    if succeeded {
                        callback()
                    } else {
                        // Retry the notification on the next successfully
                        // completed frame rather than exposing an empty view.
                        self.firstFrameCompletionPending = true
                    }
                }
            }
        }
        cmd.commit()
        emitSceneFrameWorkloadSummaryIfNeeded()
    }

    private func emitSceneFrameWorkloadSummaryIfNeeded() {
        let summary = sceneFrameWorkloadDiagnostics.record(
            currentFrameWorkload
        )
        if let intervalMS = sceneFrameWorkloadDiagnostics.lastFrameIntervalMS,
           intervalMS > 50.000_001 {
            let frontmostBundleID = NSWorkspace.shared.frontmostApplication?
                .bundleIdentifier ?? "(nil)"
            logger.info(
                "[SceneFrameGapDiag] intervalMS=\(String(format: "%.3f", intervalMS), privacy: .public) frontmost=\(frontmostBundleID, privacy: .public)"
            )
        }
        guard let summary else { return }
        let flags = summary.frameReasonFlags
            .map(\.rawValue)
            .sorted()
            .joined(separator: ",")
        logger.info(
            "[SceneFrameWorkloadDiag] frames=\(summary.frames, privacy: .public) submissionsPerSecond=\(String(format: "%.2f", summary.commandBufferSubmissionsPerSecond), privacy: .public) frameIntervals=\(summary.frameIntervalCount, privacy: .public) avgFrameIntervalMS=\(String(format: "%.3f", summary.avgFrameIntervalMS), privacy: .public) frameIntervalP95MS=\(String(format: "%.3f", summary.frameIntervalP95MS), privacy: .public) frameIntervalP99MS=\(String(format: "%.3f", summary.frameIntervalP99MS), privacy: .public) maxFrameIntervalMS=\(String(format: "%.3f", summary.maxFrameIntervalMS), privacy: .public) intervalsOver50MS=\(summary.frameIntervalsOver50MS, privacy: .public) intervalsOver100MS=\(summary.frameIntervalsOver100MS, privacy: .public) reasons=\"\(flags, privacy: .public)\" avgMaterialPasses=\(String(format: "%.2f", summary.avgMaterialPasses), privacy: .public) avgDirectMaterialPasses=\(String(format: "%.2f", summary.avgDirectMaterialPasses), privacy: .public) avgEffectPasses=\(String(format: "%.2f", summary.avgEffectPasses), privacy: .public) avgCompositePasses=\(String(format: "%.2f", summary.avgCompositePasses), privacy: .public) avgParticles=\(String(format: "%.2f", summary.avgParticleSystems), privacy: .public) avgScriptedText=\(String(format: "%.2f", summary.avgScriptedTextLayers), privacy: .public) avgVideoPlayers=\(String(format: "%.2f", summary.avgVideoTexturePlayers), privacy: .public) videoUpdateRatio=\(String(format: "%.3f", summary.videoUpdateRatio), privacy: .public) staticPrefixEligible=\(summary.staticPrefixEligibleObjects, privacy: .public) staticPrefixHitRatio=\(String(format: "%.3f", summary.staticPrefixHitRatio), privacy: .public) avgStaticPrefixSavedEncoders=\(String(format: "%.2f", summary.avgStaticPrefixSavedEncoders), privacy: .public) avgSyntheticSnapshots=\(String(format: "%.2f", summary.avgSyntheticColorBlendSnapshots), privacy: .public) avgSyntheticSnapshotMP=\(String(format: "%.2f", summary.avgSyntheticColorBlendSnapshotPixels / 1_000_000), privacy: .public)"
        )
    }


    // MARK: - M2 Rendering (Material Passes + Effects)

    // Child images of a transparent composition are inputs to its effects,
    // not additional foreground layers. Consume them only after acquiring a
    // valid local target; otherwise preserve the ordinary scene draw path.
    private var composedImageIndices = Set<Int>()

    private func drawCompositionChildren(
        _ indices: [Int], of parent: WELoadedObject, scene: WELoadedScene,
        context: WERenderContext, delta: Float, cmd: MTLCommandBuffer,
        target: MTLTexture, sceneTarget: MTLTexture
    ) -> Bool {
        ensureFullFrameInitialized(cmd: cmd, target: sceneTarget)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let clear = cmd.makeRenderCommandEncoder(descriptor: pass) else { return false }
        clear.endEncoding()
        var local = context
        local.viewProjectionMatrix = WERenderContext.makePerObjectViewProjection(
            objectWidth: parent.objectSize.x, objectHeight: parent.objectSize.y
        ) * context.modelMatrix.inverse
        for idx in indices {
            composedImageIndices.insert(idx)
            let child = scene.objects[idx]
            guard scene.runtimeVisibility(
                objectId: child.id, fallback: child.effectiveVisibility.resolve(overrides: userPropertyOverrides)
            ) else { continue }
            child.advancePuppetAnimation(deltaTime: delta, overrides: userPropertyOverrides, frameIndex: ringBufferIndex)
            local.setModelMatrix(parallaxModelMatrix(
                for: child, base: scriptedModelMatrix(for: child, in: scene), scene: scene
            ))
            renderM2Object(child, context: local, cmd: cmd,
                           drawableWidth: target.width, drawableHeight: target.height,
                           fullFrameBuffer: target, uniformPendingClearSource: nil)
        }
        return true
    }

    private func renderM2Object(
        _ obj: WELoadedObject,
        context: WERenderContext,
        cmd: MTLCommandBuffer,
        drawableWidth: Int,
        drawableHeight: Int,
        fullFrameBuffer: MTLTexture,
        uniformPendingClearSource: MTLTexture?,
        groupDelta: Float? = nil,
        capturePlane: ((MTLTexture) -> Void)? = nil
    ) {
        // === EFFECT-PATH FBO RESOLUTION ===
        //
        // For effect-bearing objects, mirrors kde scene-graph effect chain
        // (kde-wallpaper-plugin-ref):
        //   - WPSceneParser.cpp:744-749 — ping-pong A/B sized to wpimgobj.size
        //   - WPSceneParser.cpp:720-724 — material pass uses a per-object camera
        //     (ortho ±w/2 ±h/2, eye at origin) so local vertices fill NDC fully
        //   - WPSceneParser.cpp:739      — image node trans cleared to identity
        //     for material pass (CopyTrans(SceneNode()))
        //   - SceneImageEffectLayer.cpp:18-67 — intermediate effect nodes use
        //     default_mesh ([-1,1]² NDC) + 'effect' camera (2x2 ortho); last
        //     effect node uses m_final_mesh (object-size local) + scene root
        //     camera; final node trans CopyTrans of the original image node
        //   - WPSceneParser.cpp:735-737  — m_final_node.CopyTrans(spImgNode)
        //     happens BEFORE the spImgNode->CopyTrans(SceneNode()) clear, so
        //     the final node carries the original origin/scale/angles
        //
        // For non-effect objects (or the effects-disabled fallback), keep the
        // legacy shared-FBO + fullscreen-blit composite path.
        //
        // === scene-user-property-visible-binding-fix Phase 1 commit 2 ===
        // Effect-level visibility resolution (HONEST FLAG paired with the
        // image-object gate above + commit 1's WESceneEffect decoder
        // additions). Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/
        //   Data/Parsers/UserSettingParser.cpp:111-118 — same `runtime ??
        //   fallback` resolution applied to each effect's user-bound
        //   visible. Affects 3219908811 chain 5 effects (469/477/481/492/
        //   512) + 3233141951 time-display effects per phase0-audit.md.
        //
        // For non-user-bound effects (visibleUserPropertyName == nil) the
        // resolution falls back to `eff.visible` byte-identical to the
        // pre-commit-2 filter — Property 2 preservation is by branch gate.
        // scene-static-uniform-cache Step 2 — keep the original
        // `obj.effects` index alongside each visible effect so the
        // hot-path bind site below can index into
        // `mergedConstantsCache[obj.id]?.effectPassConstants[origIdx]`
        // (the cache is built against `obj.effects` order, not the
        // filtered visibleEffects order).
        let visibleEffects: [(origIdx: Int, effect: WELoadedEffect)] = obj.effects.enumerated().compactMap { (idx, eff) in
            let resolvedEffectVisible = loadedScene?.scriptedEffectVisible(
                objectId: obj.id,
                effectIndex: idx
            ) ?? eff.visibilityRule.resolve(overrides: userPropertyOverrides)
            if let propName = eff.visibleUserPropertyName {
                if Self.visibilityResolveDumpEnabled,
                   !didLogVisibilityResolveEffect.contains(eff.effectId) {
                    logger.info("[VisibilityResolveDiag] (effect) effectId=\(eff.effectId, privacy: .public) ownerObjectId=\(obj.id, privacy: .public) propName=\"\(propName, privacy: .private)\" fallback=\(eff.visible, privacy: .public) conditional=\(eff.visibleUserPropertyCondition != nil, privacy: .public) resolved=\(resolvedEffectVisible, privacy: .public)")
                    didLogVisibilityResolveEffect.insert(eff.effectId)
                }
            }
            if let requested = loadedScene?.scriptEffectVisibility[obj.id]?[idx] {
                // A user-bound switch remains the master gate for a hover effect.
                guard requested && (eff.visibleUserPropertyName == nil || resolvedEffectVisible) else { return nil }
            } else if !resolvedEffectVisible { return nil }
            guard !eff.passes.isEmpty else { return nil }
            return (origIdx: idx, effect: eff)
        }
        // === END scene-user-property-visible-binding-fix Phase 1 commit 2 ===
        let effectsEnabled = !visibleEffects.isEmpty && Self.effectsEnabledGlobally
        if capturePlane != nil && (!effectsEnabled || !obj.hasEffectLayer || obj.scriptMeshStride != 0) { return }

        // A composition layer is a passthrough render target whose base
        // material copies the framebuffer. It is not independently visible
        // content. Rendering that base when all attached effects are hidden
        // feeds the framebuffer back through the object's transform and
        // produces duplicated/zoomed scene fragments. This is the generic
        // passthrough rule used by linux-wallpaperengine CImage.cpp: a
        // passthrough image with no visible effects is not drawn.
        guard WEPassthroughLayerRenderPolicy.shouldRenderEffectChain(
            isPassthroughLayer: obj.isPassthroughLayer,
            hasVisibleEffects: effectsEnabled
        ) else { return }

        let mesh = obj.scriptMeshStride == 0 ? nil : loadedScene?.scriptEngine.flatMap {
            obj.uploadModel($0, frame: ringBufferIndex)
        }
        guard obj.scriptMeshStride == 0 || mesh != nil else { return }
        let renderMaterialDirectlyToFullFrame = capturePlane == nil && (mesh != nil || directMaterialObjectIDs.contains(obj.id))

        let children = groupDelta == nil ? nil : loadedScene?.compositionChildren[obj.id]
        // A child effect can be the same size as the group. Reserve a
        // dedicated pair for the parent so the child cannot overwrite it.
        // A retained sheet can encode data at fixed texel coordinates for
        // the next layer's vertex shader; only scale the displayed image.
        let retainsSheet = capturePlane != nil && loadedScene?.compositeSources.contains(obj.id) == true
        let targetScale: Float = retainsSheet ? 1 : resolutionScale
        let reuseTargets = capturePlane == nil && usesReusableEffectTargets && children == nil
        // Resolve ping-pong textures.
        let pingA: MTLTexture
        let pingB: MTLTexture
        let usingPerObjectFBO: Bool
        let usingDedicatedEffectFBO: Bool
        var renderedFinalSyntheticColorBlend = false
        if renderMaterialDirectlyToFullFrame {
            pingA = fullFrameBuffer
            pingB = fullFrameBuffer
            usingPerObjectFBO = false
            usingDedicatedEffectFBO = false
        } else if obj.hasEffectLayer {
            // Per-object ping-pong sized to object.size * resolutionScale.
            let scaledObjW = max(1, Int(obj.objectSize.x * targetScale))
            let scaledObjH = max(1, Int(obj.objectSize.y * targetScale))
            let pong = reuseTargets
                ? fboProvider.obtainReusablePingPong(
                    width: scaledObjW,
                    height: scaledObjH
                )
                : fboProvider.obtainObjectPingPong(
                    objectId: obj.id,
                    width: scaledObjW,
                    height: scaledObjH
                )
            if let pong = pong {
                pingA = pong.a
                pingB = pong.b
                usingPerObjectFBO = true
                usingDedicatedEffectFBO = !reuseTargets && children == nil
            } else {
                // Captured planes stay live until the depth pass. Never give them a shared target.
                if capturePlane != nil {
                    loadedScene?.diagnostics.record(.effect, object: obj.id)
                    return
                }
                // Per-object allocation hit the FBO budget — fall back to shared.
                guard let sharedA = fboProvider.getOrCreate(
                    name: "_rt_imageLayerComposite_shared_a",
                    width: drawableWidth, height: drawableHeight
                ),
                let sharedB = fboProvider.getOrCreate(
                    name: "_rt_imageLayerComposite_shared_b",
                    width: drawableWidth, height: drawableHeight
                ) else {
                    if WEPassthroughLayerRenderPolicy.allowsM1Rendering(
                        isPassthroughLayer: obj.isPassthroughLayer
                    ) {
                        renderM1Object(obj, cmd: cmd, fullFrameBuffer: fullFrameBuffer)
                    }
                    return
                }
                pingA = sharedA
                pingB = sharedB
                usingPerObjectFBO = false
                usingDedicatedEffectFBO = false
            }
        } else {
            // No effects: use shared full-screen FBO; composited via fullscreen blit.
            guard let sharedA = fboProvider.getOrCreate(
                name: "_rt_imageLayerComposite_shared_a",
                width: drawableWidth, height: drawableHeight
            ),
            let sharedB = fboProvider.getOrCreate(
                name: "_rt_imageLayerComposite_shared_b",
                width: drawableWidth, height: drawableHeight
            ) else {
                if WEPassthroughLayerRenderPolicy.allowsM1Rendering(
                    isPassthroughLayer: obj.isPassthroughLayer
                ) {
                    renderM1Object(obj, cmd: cmd, fullFrameBuffer: fullFrameBuffer)
                }
                return
            }
            pingA = sharedA
            pingB = sharedB
            usingPerObjectFBO = false
            usingDedicatedEffectFBO = false
        }

        // Region rendering assumes the ordinary A/B ping-pong topology. A
        // named target or bind can make `previous` refer to a third texture,
        // so conservatively disable the optimization for that entire chain.
        let energySavingROIEnabled = sceneOptimizationMode == .energySaving
            && usingPerObjectFBO
            && visibleEffects.allSatisfy { effectEntry in
                effectEntry.effect.fbos.isEmpty
                    && effectEntry.effect.passes.allSatisfy { effectPass in
                        effectPass.target?.isEmpty != false && effectPass.bind.isEmpty
                    }
            }

        // A scissor never replaces the full clear. Reused ping-pong targets must
        // remain transparent outside the draw even after a larger previous layer.
        var materialSupport: WETexturePixelBounds?
        var compositeScissor: MTLScissorRect?
        let staticPrefixPlan = effectsEnabled && usingDedicatedEffectFBO
            && loadedScene?.scriptPassWrites[obj.id] == nil
            ? staticEffectPrefixPlans[obj.id]
            : nil
        let staticPrefixKey: StaticEffectPrefixCacheKey? = staticPrefixPlan.map {
            staticEffectPrefixCacheKey(plan: $0, pingA: pingA, pingB: pingB)
        }
        let reuseStaticPrefix: Bool = {
            guard let key = staticPrefixKey else { return false }
            return staticEffectPrefixCache[obj.id] == key
        }()
        var encodedStaticMaterialPasses = 0
        var encodedStaticEffectPasses = 0

        if reuseStaticPrefix,
           let plan = staticPrefixPlan,
           didLogStaticEffectPrefixHit.insert(obj.id).inserted {
            logger.info(
                "[StaticEffectPrefixCacheDiag] hit objId=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" prefixPasses=\(plan.prefixPassCount) savedEncodersPerFrame=\(plan.savedEncoderCount) size=\(pingA.width)x\(pingA.height) format=\(String(describing: pingA.pixelFormat), privacy: .public)"
            )
        }
        if reuseStaticPrefix, let plan = staticPrefixPlan {
            currentFrameWorkload.staticPrefixHits += 1
            currentFrameWorkload.staticPrefixSavedEncoders += plan.savedEncoderCount
        }

        // Build per-object material context only when using per-object FBO.
        // Mirrors kde WPSceneParser.cpp:720-724 + :739 — material pass uses
        // ortho(-w/2, w/2, -h/2, h/2) at eye=(0,0,0), with identity model.
        //
        // scene-3219908811-multi-object-rendering-fix Phase 1 Commit 2 —
        // Per-object g_Color4 plumbing.
        // Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:612-617:
        //     baseConstSvs["g_Color4"] = std::array<float, 4> {
        //         wpimgobj.color[0], wpimgobj.color[1],
        //         wpimgobj.color[2], wpimgobj.alpha
        //     };
        // The frame-level `context.color4` initializer at SceneRenderer.swift
        // around line 298 stays `(1, 1, 1, 1)` (the safe default for code
        // paths that construct a materialContext without per-object override
        // — particle systems, M1 fallback paths). Per-object override happens
        // here for both per-object-FBO and legacy path so the standard-
        // uniform branch in `WEUniformBinder.standardUniformBytes` (line
        // 264-268) reads the scene.json declared color × alpha for `g_Color4`.
        //
        // Preservation by construction (Property 2 — design.md §"Correctness
        // Properties" Property 2): for objects without scene.json color/alpha
        // declarations, `obj.color` defaults to `(1, 1, 1)` and `obj.alpha`
        // to `1.0` (kde defaults at WPImageObject.h:69 + :71), so the per-
        // object override collapses to `(1, 1, 1, 1)` — byte-identical to
        // the frame-level default for those objects.
        // === scene-color-user-binding-fix Phase 1 — Commit 2 ===
        //
        // Runtime user-property resolution for `color: {user, value}` shapes.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
        //   UserSettingParser.cpp:111-118 — `runtime ?? fallback` resolution
        //   semantics flat-mapped to per-frame lookup. `obj.color` is the
        //   static fallback decoded at WESceneObject.init(from:);
        //   `obj.colorUserPropertyName` is non-nil only when scene.json
        //   declared the user-bound shape (3) `{user: P, value: "r g b"}`.
        // See design.md §"Fix Implementation" Commit 2.
        //
        // Structurally PARALLEL to predecessor scene-user-property-visible-
        // binding-fix Phase 1 commit 2 visibility-gate change at line 380 +
        // effect-level filter at line 524.
        //
        // The architectural seat is HERE (the perObjectColor4 construction
        // site, which seeds materialContext.color4 → standard-uniform
        // g_Color4 path in WEUniformBinder.standardUniformBytes line 264-
        // 268), NOT at the pass-constant user-property resolution site
        // downstream — that path cannot reach g_Color4 because the
        // standard-uniform branch returns BEFORE the constant-values
        // branch in WEUniformBinder.bindSingle (predecessor multi-object-
        // rendering-fix done.md §3.3).
        let resolvedColorRGB: SIMD3<Float>
        if let scripted = scriptedVector3(
            loadedScene?.scriptedPropertyValue(
                objectId: obj.id,
                property: .color
            )
        ) {
            resolvedColorRGB = scripted
        } else if let propName = obj.colorUserPropertyName {
            let runtime = resolveUserPropertyColor(name: propName)
            resolvedColorRGB = runtime ?? obj.color
            if Self.colorResolveDumpEnabled,
               !didLogColorResolve.contains(obj.id) {
                let runtimeStr: String = runtime.map { "(\($0.x),\($0.y),\($0.z))" } ?? "nil"
                logger.info("[ColorResolveDiag] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" propName=\"\(propName, privacy: .private)\" fallbackRGB=(\(obj.color.x, privacy: .public),\(obj.color.y, privacy: .public),\(obj.color.z, privacy: .public)) runtimeRGB=\(runtimeStr, privacy: .public) resolvedRGB=(\(resolvedColorRGB.x, privacy: .public),\(resolvedColorRGB.y, privacy: .public),\(resolvedColorRGB.z, privacy: .public))")
                didLogColorResolve.insert(obj.id)
            }
        } else {
            resolvedColorRGB = obj.color
        }
        let resolvedAlpha: Float
        if let scripted = loadedScene?.scriptedPropertyValue(
            objectId: obj.id,
            property: .alpha
        )?.resolvedDoubleValue, scripted.isFinite {
            resolvedAlpha = Float(scripted)
        } else if let propertyName = obj.alphaUserPropertyName {
            resolvedAlpha = resolveUserPropertyFloat(name: propertyName)
                ?? obj.alpha
        } else {
            resolvedAlpha = obj.alpha
        }
        let perObjectColor4 = SIMD4<Float>(
            resolvedColorRGB.x,
            resolvedColorRGB.y,
            resolvedColorRGB.z,
            resolvedAlpha
        )
        // === END scene-color-user-binding-fix Phase 1 — Commit 2 ===
        let materialContext: WERenderContext = {
            if usingPerObjectFBO {
                var ctx = context
                if !WEPassthroughLayerRenderPolicy.usesSceneSpaceMaterialProjection(
                    isPassthroughLayer: obj.isPassthroughLayer
                ) {
                    ctx.viewProjectionMatrix = WERenderContext.makePerObjectViewProjection(
                        objectWidth: obj.objectSize.x,
                        objectHeight: obj.objectSize.y
                    )
                    ctx.setModelMatrix(matrix_identity_float4x4)
                }
                ctx.color4 = perObjectColor4
                return ctx
            } else {
                var ctx = context // legacy path: scene root VP + obj origin model
                ctx.color4 = perObjectColor4
                return ctx
            }
        }()

        // === DIAGNOSTIC LOGGING (effect-shader-amplitude-fix Step A, observability only) ===
        // One-shot per-renderer-instance log of the actual ping-pong FBO size that
        // each effect-bearing object renders into. H1 prediction: width/height
        // equals drawable size (~3024×1964) instead of object.size, which is the
        // 7.5× amplitude amplifier we want to diagnose.
        // Mirrors expectation from catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:744-749
        // where ping-pong renderTargets are sized to wpimgobj.size[0/1].
        if !didLogEffectFBO && !obj.effects.isEmpty {
            let shaderNames = obj.effects.flatMap { eff in
                eff.passes.map { _ in "effect-pass" } // shader name not on effect pass struct; placeholder
            }
            logger.info("[EffectFBODiag] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) objectSize=(\(obj.objectSize.x, privacy: .public),\(obj.objectSize.y, privacy: .public)) pingA=(\(pingA.width, privacy: .public)x\(pingA.height, privacy: .public)) pingB=(\(pingB.width, privacy: .public)x\(pingB.height, privacy: .public)) usingPerObjectFBO=\(usingPerObjectFBO, privacy: .public) effectsCount=\(obj.effects.count, privacy: .public) totalEffectPasses=\(shaderNames.count, privacy: .private)")
            didLogEffectFBO = true
        }
        // === END DIAGNOSTIC LOGGING ===

        if Self.userBindingDumpIds.contains(obj.id),
           !didLogUserBinding.contains(obj.id) {
            didLogUserBinding.insert(obj.id)
            let metadata = obj.materialPasses.first?.metadata
            if userPropertyOverrides.isEmpty {
                logger.info("[UserPropertyBindingDiag] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" propName=\"(empty)\" propValue=\"(empty)\" boundUniform=\"(empty)\"")
            } else {
                // Sort keys for stable log ordering across runs.
                for propName in userPropertyOverrides.keys.sorted() {
                    let propValue = userPropertyOverrides[propName]!
                    let boundUniform = Self.lookupBoundUniform(propName: propName, metadata: metadata)
                    logger.info("[UserPropertyBindingDiag] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" propName=\"\(propName, privacy: .private)\" propValue=\"\(String(describing: propValue), privacy: .public)\" boundUniform=\"\(boundUniform, privacy: .public)\"")
                }
            }
        }

        var hasGroupSource = false
        if usingPerObjectFBO, let children, let groupDelta, let scene = loadedScene,
           abs(context.modelMatrix.determinant) > 1e-8 {
            hasGroupSource = drawCompositionChildren(
                children, of: obj, scene: scene, context: context, delta: groupDelta,
                cmd: cmd, target: pingA, sceneTarget: fullFrameBuffer
            )
        }
        // --- Material Passes → output to ping-pong A ---
        stageProfiler.beginStage(.materialPass)
        let puppetClippingTextures = renderPuppetClippingMasks(
            for: obj,
            context: materialContext,
            commandBuffer: cmd,
            width: pingA.width,
            height: pingA.height,
            fullFrameBuffer: fullFrameBuffer
        )
        for (passIdx, matPass) in obj.materialPasses.enumerated() {
            if reuseStaticPrefix || hasGroupSource { break }
            let encoder: MTLRenderCommandEncoder
            if renderMaterialDirectlyToFullFrame {
                guard let directEncoder = makeFullFrameRenderCommandEncoder(
                    cmd: cmd,
                    target: fullFrameBuffer,
                    label: "obj=\(obj.id) material=\(passIdx) direct=full-frame"
                ) else { continue }
                encoder = directEncoder
            } else {
                let passDesc = MTLRenderPassDescriptor()
                passDesc.colorAttachments[0].texture = pingA
                passDesc.colorAttachments[0].loadAction = passIdx == 0 ? .clear : .load
                passDesc.colorAttachments[0].clearColor = MTLClearColor(
                    red: 0,
                    green: 0,
                    blue: 0,
                    alpha: 0
                )
                passDesc.colorAttachments[0].storeAction = .store
                guard let offscreenEncoder = cmd.makeRenderCommandEncoder(
                    descriptor: passDesc
                ) else { continue }
                offscreenEncoder.label = "obj=\(obj.id) material=\(passIdx)"
                encoder = offscreenEncoder
                if WESparseLayerPolicy.isEnabled(for: sceneOptimizationMode), effectsEnabled,
                   let b = matPass.sparseSupport, obj.materialPasses.count == 1,
                   !obj.isPassthroughLayer, staticPrefixPlan == nil,
                   obj.puppetAnimator == nil, obj.puppetClippingMasks.isEmpty,
                   obj.materialIndexCount == 6, obj.vertexBuffer === obj.effectCompositeVertexBuffer,
                   obj.indexBuffer === obj.effectCompositeIndexBuffer,
                   obj.propertyScripts.isEmpty, obj.propertyAnimations.isEmpty,
                   loadedScene?.hasAuxiliaryScripts(objectId: obj.id) == false,
                   let tex = matPass.textures.first ?? nil, tex.mipmapLevelCount == 1,
                   tex.width == b.textureWidth, tex.height == b.textureHeight,
                   obj.objectSize == SIMD2<Float>(Float(tex.width), Float(tex.height)),
                   pingA.width == tex.width, pingA.height == tex.height,
                   perObjectColor4.x.isFinite, perObjectColor4.y.isFinite,
                   perObjectColor4.z.isFinite, perObjectColor4.w.isFinite {
                    materialSupport = b
                    encoder.setScissorRect(Self.sparseScissor(b))
                }
            }
            currentFrameWorkload.materialPasses += 1
            if renderMaterialDirectlyToFullFrame {
                currentFrameWorkload.directMaterialPasses += 1
            }

            encoder.setRenderPipelineState(matPass.pipelineState)
            encoder.setCullMode(matPass.cullMode)

            // Bind vertex buffer at index 30 (avoids conflict with uniform buffers)
            // A transform-free screen copy takes clip coordinates directly.
            // A scene-sized quad here would stretch one central texel over the
            // entire image, even though the subsequent filter renders correctly.
            let screenCopy = obj.fullscreen && obj.isPassthroughLayer
                && (loadedScene?.usesScriptModels == true || obj.effects.contains { $0.supportsLocalBlur }
                    || (obj.effects.count == 1 && obj.effects[0].fbos.isEmpty
                        && obj.effects[0].passes.count == 1 && obj.effects[0].passes[0].target?.isEmpty != false
                        && obj.effects[0].passes[0].bind.isEmpty))
                && matPass.shader == "passthrough"
                && matPass.bindings.vertex.isEmpty && matPass.bindings.vertexUBO == nil
                && matPass.runtimeRenderTargetSlots.values.contains("_rt_FullFrameBuffer")
            let vertices = screenCopy ? effectQuadVertexBuffer : (mesh?.buffer ?? obj.skinInput ?? obj.vertexBuffer)
            encoder.setVertexBuffer(vertices, offset: 0, index: 30)
            var palette: [String: [UInt8]] = [:]
            if let timeline = matPass.spriteTimeline {
                let frame = timeline.key(at: sceneTime.time)
                palette["g_Texture0Rotation"] = withUnsafeBytes(of: frame.axes) { Array($0) }
                palette["g_Texture0Translation"] = withUnsafeBytes(of: frame.origin) { Array($0) }
            }
            if obj.skinInput != nil, let animator = obj.puppetAnimator {
                // Reflected mat4x3 arrays use four padded 16-byte columns.
                palette["g_Bones"] = animator.skinMatrices.withUnsafeBytes { Array($0) }
                if !animator.skinAlpha.isEmpty {
                    palette["g_BonesAlpha"] = animator.skinAlpha.withUnsafeBytes { Array($0) }
                }
            }

            // Bind uniforms via WEUniformBinder
            // Compute texture resolutions
            var matTexRes: [Int: SIMD4<Float>] = [:]
            for (slot, tex) in matPass.textures.enumerated() {
                if let tex = matPass.videoTexturesBySlot[slot]?.currentTexture ?? tex {
                    matTexRes[slot] = WETextureResolution.resolution(width: tex.width, height: tex.height)
                }
            }

            if Self.uniformBufferDumpIds.contains(obj.id),
               !didLogUniformBufferDump.contains(obj.id) {
                // scene-static-uniform-cache Step 2 — read pre-resolved
                // dict from cache to keep diagnostic dump byte-identical
                // to production bind path. `??` reference fallback is
                // hardening for the (unreachable in practice) case where
                // setScene hasn't run yet or the cache was cleared.
                let mergedConstants = mergedConstantsCache[obj.id]?.materialPassConstants[passIdx]
                    ?? matPass.constantValues
                        .resolvingUserProperties(userPropertyOverrides)
                let shaderName = matPass.shader ?? ""
                for fragBinding in matPass.bindings.fragment {
                    let bytes = WEUniformBinder.resolveBindingBytes(
                        binding: fragBinding,
                        context: materialContext,
                        constantValues: mergedConstants,
                        metadata: matPass.metadata,
                        textureResolutions: matTexRes
                    )
                    let floatCount = min(16, bytes.count / 4)
                    let floatStr: String = bytes.withUnsafeBufferPointer { raw -> String in
                        guard let base = raw.baseAddress, floatCount > 0 else { return "" }
                        let floats = base.withMemoryRebound(to: Float32.self, capacity: floatCount) { fptr in
                            (0..<floatCount).map { fptr[$0] }
                        }
                        return floats.map { String(format: "%.6f", $0) }.joined(separator: ",")
                    }
                    logger.info("[UniformBufferDumpDiag] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" shader=\"\(shaderName, privacy: .private)\" passIdx=\(passIdx, privacy: .public) binding=\"\(fragBinding.name, privacy: .private)\" bindingIndex=\(fragBinding.index, privacy: .public) size=\(fragBinding.size, privacy: .public) bytes=\"\(floatStr, privacy: .public)\"")
                }
                // Mark logged AFTER the inner for-loop so all fragment
                // bindings for this id emit on the same first material
                // pass; subsequent passes for the same id are deduped.
                didLogUniformBufferDump.insert(obj.id)
            }

            // scene-static-uniform-cache Step 2 — Requirement 2.1: read
            // pre-resolved dict from cache instead of per-frame resolution.
            // The cache is built at setScene + on userPropertyOverrides
            // change; the `??` reference fallback is hardening for the
            // (unreachable in practice) case where setScene hasn't run
            // yet or the cache was cleared.
            var mergedMaterialConstants = mergedConstantsCache[obj.id]?.materialPassConstants[passIdx]
                ?? matPass.constantValues
                    .resolvingUserProperties(userPropertyOverrides)
            if let scriptedMaterialConstants = loadedScene?.scriptedMaterialConstants(
                objectId: obj.id,
                passIndex: passIdx
            ), !scriptedMaterialConstants.isEmpty {
                for (name, value) in scriptedMaterialConstants {
                    mergedMaterialConstants[name] = value
                }
            }
            WEUniformBinder.bind(
                encoder: encoder,
                bindings: matPass.bindings,
                context: materialContext,
                constantValues: mergedMaterialConstants,
                metadata: matPass.metadata,
                textureSlotResolutions: matTexRes,
                standardOverrides: palette
            )

            // Metal may reorder or remove g_TextureN arguments. Source textures,
            // videos and resolution uniforms stay indexed by the authored N.
            let sampler = samplerPool.sampler(address: .repeat, filter: .linear)
            for binding in matPass.bindings.fragmentTextures {
                let slot = Self.plannedTextureSlot(binding) ?? binding.index
                guard matPass.textures.indices.contains(slot),
                      let texture = matPass.videoTexturesBySlot[slot]?.currentTexture
                          ?? matPass.textures[slot] else { continue }
                encoder.setFragmentTexture(texture, index: binding.index)
                if binding.index < 16 {
                    encoder.setFragmentSamplerState(sampler, index: binding.index)
                }
            }

            // Bind runtime render targets declared by material samplers
            // (e.g. composelayer's g_Texture0 = _rt_FullFrameBuffer).
            for (slot, rtName) in matPass.runtimeRenderTargetSlots {
                switch rtName {
                case "_rt_FullFrameBuffer":
                    encoder.setFragmentTexture(
                        uniformPendingClearSource ?? fullFrameBuffer,
                        index: Int(slot)
                    )
                default:
                    guard let texture = layerOutputs[rtName] else { continue }
                    encoder.setFragmentTexture(texture, index: Int(slot))
                    // The same logical sampler can have different reflected
                    // Metal indices in the vertex and fragment stages.
                    if let binding = matPass.bindings.fragmentTextures.first(where: { $0.index == Int(slot) }),
                       let vertex = matPass.bindings.vertexTextures.first(where: { $0.name == binding.name }) {
                        encoder.setVertexTexture(texture, index: vertex.index)
                        encoder.setVertexSamplerState(sampler, index: vertex.index)
                    }
                }
            }

            for slot in matPass.runtimeRenderTargetSlots.keys where slot < 16 {
                encoder.setFragmentSamplerState(sampler, index: Int(slot))
            }

            if staticPrefixPlan != nil {
                encodedStaticMaterialPasses += 1
            }

            if let puppetClippingTextures,
               puppetClippingTextures.count == obj.puppetClippingMasks.count,
               passIdx < obj.puppetClippedMaterialPasses.count,
               !obj.puppetIndexRanges.isEmpty {
                var usingClippedPass = false
                for (rangeIndex, range) in obj.puppetIndexRanges.enumerated() {
                    if let maskIndex = obj.puppetClippingMaskIndexBySourceRange[rangeIndex],
                       maskIndex < puppetClippingTextures.count {
                        bindPuppetMaterialPass(
                            encoder: encoder,
                            object: obj,
                            pass: obj.puppetClippedMaterialPasses[passIdx],
                            context: materialContext,
                            constantValues: mergedMaterialConstants,
                            fullFrameBuffer: fullFrameBuffer,
                            clippingTexture: puppetClippingTextures[maskIndex]
                        )
                        usingClippedPass = true
                    } else if usingClippedPass {
                        bindPuppetMaterialPass(
                            encoder: encoder,
                            object: obj,
                            pass: matPass,
                            context: materialContext,
                            constantValues: mergedMaterialConstants,
                            fullFrameBuffer: fullFrameBuffer
                        )
                        usingClippedPass = false
                    }
                    encoder.drawIndexedPrimitives(
                        type: .triangle,
                        indexCount: range.indexCount,
                        indexType: .uint16,
                        indexBuffer: obj.indexBuffer,
                        indexBufferOffset: range.indexStart * MemoryLayout<UInt16>.size
                    )
                }
            } else if screenCopy {
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16,
                                              indexBuffer: effectQuadIndexBuffer, indexBufferOffset: 0)
            } else if let mesh {
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.count)
            } else {
                encoder.drawIndexedPrimitives(
                    type: .triangle, indexCount: obj.materialIndexCount, indexType: .uint16,
                    indexBuffer: obj.indexBuffer, indexBufferOffset: 0
                )
            }
            encoder.endEncoding()
            probeGPUTexture(
                source: pingA,
                obj: obj,
                stage: "material[\(passIdx)]",
                cmd: cmd
            )
        }

        // --- Effect Passes (multi-pass FBO topology) ---
        stageProfiler.endStage(.materialPass)
        if renderMaterialDirectlyToFullFrame { return }
        //
        // Mirrors:
        //   catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:771-794
        //     (per-effect fboMap with named FBOs at scaled resolution)
        //   catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:817-867
        //     (per-pass target / bind resolution against fboMap)
        //   catsout/wallpaper-scene-renderer/src/Scene/SceneImageEffectLayer.cpp:18-72
        //     (ResolveEffect ping-pong A↔B swap + 'previous' alias)
        //
        // The 'previous' alias points to the most recent pass output. At each
        // effect's entry it equals the current readBuffer (= material pass
        // output for the first effect, or the last effect's final output for
        // subsequent effects). Single-pass effects (shake / waterwaves) leave
        // pass.target nil and pass.bind empty → fall through to the legacy
        // ping-pong A→B → swap path, regression-safe.
        var readBuffer: MTLTexture
        var writeBuffer: MTLTexture
        if reuseStaticPrefix,
           let plan = staticPrefixPlan,
           !plan.cachedOutputIsPingA {
            readBuffer = pingB
            writeBuffer = pingA
        } else {
            readBuffer = pingA
            writeBuffer = pingB
        }
        // The write buffer may contain an older ping-pong result. This region
        // tracks where it can differ from the current read buffer. Before a
        // cropped pass, copying only that region makes both textures identical;
        // the scissored draw can then safely replace just its active pixels.
        var pendingPingPongDifference = MTLRegionMake2D(
            0, 0, readBuffer.width, readBuffer.height
        )

        if Self.materialPassDumpIds.contains(obj.id),
           !didLogMaterialPassDump.contains(obj.id) {
            didLogMaterialPassDump.insert(obj.id)
            dumpFBOCenterPixel(source: pingA, obj: obj, tag: "MaterialPassDumpDiag", cmd: cmd)
        }

        if Self.pingPongBPostMaterialDumpIds.contains(obj.id),
           !didLogPingPongBPostMat.contains(obj.id) {
            didLogPingPongBPostMat.insert(obj.id)
            dumpFBOCenterPixel(source: pingB, obj: obj, tag: "PingPongBPostMaterialDiag", cmd: cmd)
        }

        if effectsEnabled {
        stageProfiler.beginStage(.effectChain)
        var flattenedEffectPassIndex = 0
        for (effectOrigIdx, effect) in visibleEffects {
            // Skip effects that declare multi-pass FBO topology if the
            // workaround flag is set. See `Self.skipMultiPassEffects` doc.
            let hasTopology = !effect.fbos.isEmpty
                || effect.passes.contains(where: { $0.target?.isEmpty == false || !$0.bind.isEmpty })
            let retainedComposite = retainsSheet && effect.supportsRetainedComposite
            let screenCache = retainedComposite || (obj.fullscreen && obj.isPassthroughLayer
                && effect.supportsScreenCache && loadedScene?.usesScriptModels == true)
            if Self.skipMultiPassEffects
                && !screenCache
                && hasTopology
                && !effect.supportsSignedFeedback
                && !effect.supportsLocalBlur
                && !Self.multiPassEffectObjectIds.contains(obj.id) {
                continue
            }

            // Per-effect fboMap (re-built per effect; named FBO contents
            // do not need to survive across effects).
            var fboMap: [String: MTLTexture] = [:]
            fboMap["previous"] = readBuffer
            let usesSimulation = effect.fbos.contains { $0.isSignedRG }
            for fbo in effect.fbos {
                let fixed = fbo.fittedSize(width: Int(obj.objectSize.x), height: Int(obj.objectSize.y))
                let w = fixed?.width ?? max(1, Int(Float(Int(obj.objectSize.x) / max(1, fbo.scale)) * targetScale))
                let h = fixed?.height ?? max(1, Int(Float(Int(obj.objectSize.y) / max(1, fbo.scale)) * targetScale))
                let format = SceneLoader.effectTargetFormat(fbo, retained: effect.supportsRetainedComposite)
                let persistent = screenCache || fbo.unique || fbo.isSignedRG
                let texture = usesReusableEffectTargets && !persistent
                    ? fboProvider.obtainReusableNamedFbo(name: fbo.name, width: w, height: h, pixelFormat: format)
                    : fboProvider.obtainNamedFbo(
                        objectId: obj.id, name: persistent ? "\(effect.effectId):\(fbo.name)" : fbo.name,
                        width: w, height: h, pixelFormat: format
                    )
                guard let texture else { continue }
                // A feedback mask can be sampled before the first write;
                // after creation or resize it must start transparent.
                if screenCache && !initializedScreenTargets.contains(texture) {
                    let clear = MTLRenderPassDescriptor()
                    clear.colorAttachments[0].texture = texture
                    clear.colorAttachments[0].loadAction = .clear
                    clear.colorAttachments[0].storeAction = .store
                    guard let encoder = cmd.makeRenderCommandEncoder(descriptor: clear) else { continue }
                    encoder.endEncoding()
                    initializedScreenTargets.add(texture)
                }
                fboMap[fbo.name] = texture
            }
            // Don't run an RG pipeline against a BGRA fallback if allocation failed.
            if (usesSimulation || screenCache || effect.supportsLocalBlur) && effect.fbos.contains(where: { fboMap[$0.name] == nil }) {
                flattenedEffectPassIndex += effect.passes.count
                continue
            }

            if hasTopology, !didLogEffectTopology.contains(EffectTopologyLogKey(objectId: obj.id, effectId: effect.effectId)) {
                let fboMapDesc = fboMap.keys.sorted().joined(separator: ",")
                logger.info("[EffectFBOTopologyDiag] obj=\(obj.id, privacy: .public) effectId=\(effect.effectId, privacy: .public) fboMapKeys=[\(fboMapDesc, privacy: .public)] passCount=\(effect.passes.count, privacy: .public) readBuffer=\(ObjectIdentifier(readBuffer).hashValue, privacy: .public) writeBuffer=\(ObjectIdentifier(writeBuffer).hashValue, privacy: .public)")
                didLogEffectTopology.insert(EffectTopologyLogKey(objectId: obj.id, effectId: effect.effectId))
            }
            var passLogIdx = 0

            for (effectPassIdx, effectPass) in effect.passes.enumerated() {
                let currentFlattenedPassIndex = flattenedEffectPassIndex
                flattenedEffectPassIndex += 1
                if reuseStaticPrefix,
                   let plan = staticPrefixPlan,
                   currentFlattenedPassIndex < plan.prefixPassCount {
                    continue
                }

                // Wallpaper Engine appends colorBlendMode as a synthetic
                // effectpassthrough pass (effectId == -1). Unlike ordinary
                // intermediate effects, the reference renderer executes the
                // final node with the object's real mesh + scene transform and
                // writes it directly to the full-frame target. Keeping this
                // pass on the fullscreen effect quad makes v_ScreenPos local
                // to the object FBO, so the entire background is sampled into
                // the object texture and then scaled back onto the scene.
                //
                // Restrict the direct path to the loader's final synthetic
                // marker and the per-object FBO topology. Shared-FBO fallback
                // stores screen-space pixels, so sampling it with object-local
                // UVs would be incorrect and must retain the legacy path.
                let isFinalSyntheticColorBlendPass = capturePlane == nil && usingPerObjectFBO
                    && effect.effectId == -1
                    && visibleEffects.last?.origIdx == effectOrigIdx
                    && effect.passes.indices.last == effectPassIdx
                    && effectPass.target?.isEmpty != false
                    && effectPass.runtimeRenderTargetSlots.values.contains("_rt_FullFrameBuffer")
                let syntheticColorBlendSnapshotRegion = isFinalSyntheticColorBlendPass
                    && sceneOptimizationMode == .energySaving
                    ? WESyntheticColorBlendSnapshotRegionPolicy.region(
                        objectSize: obj.objectSize,
                        modelViewProjection: context.modelViewProjectionMatrix,
                        targetWidth: fullFrameBuffer.width,
                        targetHeight: fullFrameBuffer.height,
                        isOrdinaryQuad: obj.puppetAnimator == nil
                            && obj.puppetIndexRanges.isEmpty
                            && obj.materialIndexCount == 6
                            && obj.vertexBuffer === obj.effectCompositeVertexBuffer
                            && obj.indexBuffer === obj.effectCompositeIndexBuffer
                    )
                    : nil
                let syntheticColorBlendSnapshot = isFinalSyntheticColorBlendPass
                    ? snapshotFullFrameForSyntheticColorBlend(
                        cmd: cmd,
                        fullFrameBuffer: fullFrameBuffer,
                        copyRegion: syntheticColorBlendSnapshotRegion,
                        objectId: obj.id
                    )
                    : nil
                let rendersDirectlyToFullFrame = syntheticColorBlendSnapshot != nil

                // 1. Resolve render target.
                //   pass.target nil/empty → default ping-pong B (writeBuffer)
                //   pass.target = a named FBO → write to that FBO
                let outputTex: MTLTexture
                let writingToWriteBuffer: Bool
                if rendersDirectlyToFullFrame {
                    outputTex = fullFrameBuffer
                    writingToWriteBuffer = false
                } else if let target = effectPass.target,
                   !target.isEmpty,
                   let namedTex = fboMap[target] {
                    outputTex = namedTex
                    writingToWriteBuffer = false
                } else {
                    outputTex = writeBuffer
                    writingToWriteBuffer = true
                }

                var energySavingScissor: MTLScissorRect?
                var energySavingCopyRegion: MTLRegion?
                if energySavingROIEnabled,
                   writingToWriteBuffer,
                   let roi = effectPass.energySavingROI,
                   readBuffer !== writeBuffer,
                   readBuffer.width == writeBuffer.width,
                   readBuffer.height == writeBuffer.height,
                   readBuffer.pixelFormat == writeBuffer.pixelFormat,
                   let scissor = Self.energySavingScissor(for: roi, target: outputTex) {
                    energySavingScissor = scissor
                    energySavingCopyRegion = pendingPingPongDifference
                }

                let encoder: MTLRenderCommandEncoder
                if rendersDirectlyToFullFrame {
                    guard let directEncoder = makeFullFrameRenderCommandEncoder(
                        cmd: cmd,
                        target: fullFrameBuffer,
                        label: "obj=\(obj.id) effect=synthetic-color-blend final-screen"
                    ) else { continue }
                    encoder = directEncoder
                } else {
                    let passDesc = MTLRenderPassDescriptor()
                    passDesc.colorAttachments[0].texture = outputTex
                    if screenCache && !writingToWriteBuffer {
                        // The vertex stage can suppress a cached draw or
                        // update only the area covered by the brush.
                        passDesc.colorAttachments[0].loadAction = .load
                    } else if let copyRegion = energySavingCopyRegion {
                        let coversTarget = copyRegion.origin.x == 0
                            && copyRegion.origin.y == 0
                            && copyRegion.size.width == outputTex.width
                            && copyRegion.size.height == outputTex.height
                        passDesc.colorAttachments[0].loadAction = coversTarget ? .dontCare : .load
                    } else {
                        passDesc.colorAttachments[0].loadAction = .clear
                    }
                    passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                    passDesc.colorAttachments[0].storeAction = .store

                    guard let effectEncoder = cmd.makeRenderCommandEncoder(descriptor: passDesc) else {
                        continue
                    }
                    effectEncoder.label = "obj=\(obj.id) effect=\(effect.effectId) pass=\(effectPassIdx)"
                    encoder = effectEncoder
                }
                currentFrameWorkload.effectPasses += 1

                // Preserve the write buffer's pixels outside the local effect
                // without opening a separate blit encoder. The first draw
                // synchronizes only the region that can differ; the effect
                // draw then replaces its certified mask-local scissor. Both
                // operations stay ordered inside one render encoder, avoiding
                // per-effect CPU/driver overhead while retaining the same A/B
                // ping-pong contents.
                if let copyRegion = energySavingCopyRegion {
                    encoder.pushDebugGroup("Energy-saving ping-pong synchronization")
                    encoder.setRenderPipelineState(pingPongCopyPipeline)
                    var identityParams = SIMD4<Float>(1, 1, 0, 0)
                    encoder.setVertexBytes(
                        &identityParams,
                        length: MemoryLayout<SIMD4<Float>>.size,
                        index: 0
                    )
                    encoder.setFragmentTexture(readBuffer, index: 0)
                    encoder.setScissorRect(MTLScissorRect(
                        x: copyRegion.origin.x,
                        y: copyRegion.origin.y,
                        width: copyRegion.size.width,
                        height: copyRegion.size.height
                    ))
                    encoder.drawPrimitives(
                        type: .triangle,
                        vertexStart: 0,
                        vertexCount: 6
                    )
                    encoder.popDebugGroup()
                }

                encoder.setRenderPipelineState(effectPass.pipelineState)
                if let scissor = energySavingScissor {
                    encoder.setScissorRect(scissor)
                    let logKey = EnergySavingROILogKey(
                        objectId: obj.id,
                        effectId: effect.effectId,
                        passIndex: effectPassIdx
                    )
                    if didLogEnergySavingROI.insert(logKey).inserted {
                        logger.info(
                            "[EnergySavingROIDiag] objId=\(obj.id, privacy: .public) effectId=\(effect.effectId, privacy: .public) pass=\(effectPassIdx) textureSlot=\(effectPass.energySavingROI?.textureSlot ?? -1) target=\(outputTex.width)x\(outputTex.height) scissor=(\(scissor.x),\(scissor.y),\(scissor.width),\(scissor.height))"
                        )
                    }
                }
                if rendersDirectlyToFullFrame {
                    // Reference final node: m_final_mesh + m_final_node
                    // transform, not the default fullscreen effect mesh.
                    encoder.setVertexBuffer(obj.vertexBuffer, offset: 0, index: 30)
                } else {
                    // Intermediate effect nodes use the fullscreen default mesh.
                    encoder.setVertexBuffer(effectQuadVertexBuffer, offset: 0, index: 30)
                }

                // Effect pass MVP override: effectQuadVertexBuffer is already in NDC [-1, 1]²
                // (Metal Y-down convention). Applying the kde-style ortho VP from the global
                // context would re-project these NDC verts through the camera ortho and send
                // them off-screen. Use an identity MVP for effect passes.
                // Cross-ref: catsout/wallpaper-scene-renderer/src/Scene/Scene.h:46-48
                // (effect camera is a separate (2x2 ortho) entity from the global camera).
                var effectContext = context
                if !rendersDirectlyToFullFrame {
                    effectContext.pointerPosition = context.pointerPositionInObjectTexture(
                        objectSize: obj.objectSize
                    )
                    effectContext.viewProjectionMatrix = matrix_identity_float4x4
                    effectContext.setModelMatrix(matrix_identity_float4x4)
                }

                // 2. Build the FBO texture lookup for this pass.
                //   - 'g_Texture0' default-binds to readBuffer (single-input path)
                //   - any (name, index) in pass.bind overrides the logical slot
                // The bindings.fragmentTextures list (from shader reflection) drives
                // which slots actually need binding. The prepared path uses the
                // load-time logical slot; the same-binary control retains the old
                // name map. Neither assumes Metal's argument index matches g_TextureN.
                var nameToFboTexture: [String: MTLTexture] = [:]
                var fboTextureBySlot: [Int: MTLTexture] = [:]
                if WEPreparedEffectTextureBindingPlan.isEnabled {
                    fboTextureBySlot[0] = readBuffer
                } else {
                    nameToFboTexture["g_Texture0"] = readBuffer
                }
                for bindItem in effectPass.bind {
                    if let tex = fboMap[bindItem.name] {
                        if WEPreparedEffectTextureBindingPlan.isEnabled {
                            fboTextureBySlot[bindItem.index] = tex
                        } else {
                            nameToFboTexture["g_Texture\(bindItem.index)"] = tex
                        }
                    }
                }

                // Bind uniforms — compute texture resolutions for the FBO-bound
                // slots first, then merge in mask / aux textures from the pass
                // (which use texturesByName, not fbo bindings).
                var texRes: [Int: SIMD4<Float>] = [:]
                if WEPreparedEffectTextureBindingPlan.isEnabled {
                    for (slot, tex) in fboTextureBySlot {
                        texRes[slot] = WETextureResolution.resolution(width: tex.width, height: tex.height)
                    }
                } else {
                    for (name, tex) in nameToFboTexture {
                        if let slot = Self.textureSlotFromName(name) {
                            texRes[slot] = WETextureResolution.resolution(width: tex.width, height: tex.height)
                        }
                    }
                }
                if WEPreparedEffectTextureBindingPlan.isEnabled {
                    for prepared in effectPass.preparedFragmentTextureBindings {
                        guard let slot = prepared.lookup.logicalSlot,
                              fboTextureBySlot[slot] == nil else {
                            continue
                        }
                        if let tex = userTexture(
                            forProperty: prepared.lookup.userPropertyName
                        ) ?? prepared.staticTexture {
                            texRes[slot] = WETextureResolution.resolution(
                                width: tex.width,
                                height: tex.height
                            )
                        }
                    }
                } else {
                    for texBinding in effectPass.bindings.fragmentTextures {
                        if nameToFboTexture[texBinding.name] != nil { continue }
                        if let tex = userTexture(
                            for: effectPass,
                            bindingName: texBinding.name,
                            logicalSlot: Self.plannedTextureSlot(texBinding)
                        ) ?? effectPass.texturesByName[texBinding.name],
                           let slot = Self.plannedTextureSlot(texBinding) {
                            texRes[slot] = WETextureResolution.resolution(
                                width: tex.width,
                                height: tex.height
                            )
                        }
                    }
                }

                // scene-static-uniform-cache Step 2 — Requirement 2.2:
                // read pre-resolved dict from cache instead of per-frame
                // resolution. effectOrigIdx tracks the position in
                // obj.effects (not visibleEffects), since cache is built
                // against the unfiltered effect list. `??` reference
                // fallback hardens against an unbuilt cache state.
                var mergedEffectConstants = mergedConstantsCache[obj.id]?
                    .effectPassConstants[effectOrigIdx][effectPassIdx]
                    ?? effectPass.constantValues
                        .resolvingUserProperties(userPropertyOverrides)
                let scriptedConstants = loadedScene?.scriptedEffectConstants(
                    objectId: obj.id,
                    effectIndex: effectOrigIdx,
                    passIndex: effectPassIdx
                ) ?? [:]
                if !scriptedConstants.isEmpty {
                    mergedEffectConstants.merge(scriptedConstants) { _, script in
                        script
                    }
                }
                // Only propagate support across one certified, bounded pass.
                // Read the resolved constants on this frame, not preset values.
                if let input = materialSupport, visibleEffects.count == 1, effect.passes.count == 1,
                   effectPass.hasBoundedShakeCertificate, scriptedConstants.isEmpty,
                   energySavingScissor == nil, energySavingCopyRegion == nil, writingToWriteBuffer,
                   readBuffer === pingA, outputTex === pingB, pingA !== pingB,
                   outputTex.width == input.textureWidth, outputTex.height == input.textureHeight,
                   let output = WESparseLayerPolicy.shakeSupport(input, constants: mergedEffectConstants) {
                    encoder.setScissorRect(Self.sparseScissor(output))
                    if obj.blendMode == .translucent, fullFrameBuffer.width == output.textureWidth,
                       fullFrameBuffer.height == output.textureHeight,
                       let box = WESparseLayerPolicy.compositeSupport(output, mvp: context.modelViewProjectionMatrix) {
                        compositeScissor = Self.sparseScissor(box)
                    }
                }
                // Lens filters express offsets in source-image pixels, even
                // when writing a smaller scratch target. A zero texel size
                // makes their aspect correction divide by zero.
                var effectOverrides: [String: [UInt8]] = [:]
                if effect.supportsLocalBlur {
                    let texel = SIMD2<Float>(1 / Float(readBuffer.width), 1 / Float(readBuffer.height))
                    effectOverrides["g_TexelSize"] = withUnsafeBytes(of: texel) { Array($0) }
                }
                WEUniformBinder.bind(
                    encoder: encoder,
                    bindings: effectPass.bindings,
                    context: effectContext,
                    constantValues: mergedEffectConstants,
                    metadata: effectPass.metadata,
                    textureSlotResolutions: texRes,
                    standardOverrides: effectOverrides
                )

                // 3. Bind fragment textures + samplers — by NAME (Metal argument
                //    table index comes from shader reflection in texBinding.index).
                let clampSampler = samplerPool.sampler(address: .clampToEdge, filter: .linear)
                let repeatSampler = samplerPool.sampler(address: .repeat, filter: .linear)
                if WEPreparedEffectTextureBindingPlan.isEnabled {
                    for prepared in effectPass.preparedFragmentTextureBindings {
                        let metalIndex = prepared.binding.index
                        if let slot = prepared.lookup.logicalSlot,
                           let fboTex = fboTextureBySlot[slot] {
                            encoder.setFragmentTexture(fboTex, index: metalIndex)
                            encoder.setFragmentSamplerState(clampSampler, index: metalIndex)
                        } else if let tex = userTexture(
                            forProperty: prepared.lookup.userPropertyName
                        ) ?? prepared.staticTexture {
                            encoder.setFragmentTexture(tex, index: metalIndex)
                            encoder.setFragmentSamplerState(
                                prepared.lookup.clampsUVs
                                    ? clampSampler
                                    : repeatSampler,
                                index: metalIndex
                            )
                        }
                    }
                    for prepared in effectPass.preparedVertexTextureBindings {
                        let metalIndex = prepared.binding.index
                        if let slot = prepared.lookup.logicalSlot,
                           let fboTex = fboTextureBySlot[slot] {
                            encoder.setVertexTexture(fboTex, index: metalIndex)
                        } else if let tex = userTexture(
                            forProperty: prepared.lookup.userPropertyName
                        ) ?? prepared.staticTexture {
                            encoder.setVertexTexture(tex, index: metalIndex)
                        }
                    }
                } else {
                    for texBinding in effectPass.bindings.fragmentTextures {
                        let metalIndex = texBinding.index
                        if let fboTex = nameToFboTexture[texBinding.name] {
                            // fbo-driven: g_Texture0 (default) or any bind override.
                            encoder.setFragmentTexture(fboTex, index: metalIndex)
                            encoder.setFragmentSamplerState(clampSampler, index: metalIndex)
                        } else if let tex = userTexture(
                            for: effectPass,
                            bindingName: texBinding.name,
                            logicalSlot: Self.plannedTextureSlot(texBinding)
                        ) ?? effectPass.texturesByName[texBinding.name] {
                            // Aux textures carry their address mode in the TEX
                            // header. Sprite/halo masks are clampUVs=true, while
                            // phase/noise maps commonly repeat. Treating every aux
                            // texture as repeat tiles an xray halo across the whole
                            // object and makes any mouse movement look like a
                            // full-screen shake.
                            encoder.setFragmentTexture(tex, index: metalIndex)
                            let sampler = effectPass.clampUVsByName[texBinding.name] == true
                                ? clampSampler
                                : repeatSampler
                            encoder.setFragmentSamplerState(sampler, index: metalIndex)
                        }
                    }
                    for texBinding in effectPass.bindings.vertexTextures {
                        let metalIndex = texBinding.index
                        if let fboTex = nameToFboTexture[texBinding.name] {
                            encoder.setVertexTexture(fboTex, index: metalIndex)
                        } else if let tex = userTexture(
                            for: effectPass,
                            bindingName: texBinding.name,
                            logicalSlot: Self.plannedTextureSlot(texBinding)
                        ) ?? effectPass.texturesByName[texBinding.name] {
                            encoder.setVertexTexture(tex, index: metalIndex)
                        }
                    }
                }

                // scene-3219908811-color-blend-mode-effectpassthrough Commit 1:
                // Bind runtime render targets (e.g. _rt_FullFrameBuffer) to fragment
                // texture slots declared via _rt_* sampler annotations in shader source.
                // Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:850
                // SceneImageEffectLayer resolution of _rt_*-annotated sampler defaults
                // to the live render-graph texture.
                for (slot, rtName) in effectPass.runtimeRenderTargetSlots {
                    switch rtName {
                    case "_rt_FullFrameBuffer":
                        // A direct final pass cannot sample the texture it is
                        // simultaneously rendering into. Its pre-pass snapshot
                        // is ordered immediately before this encoder on the
                        // same command buffer and represents the exact scene
                        // content behind this object.
                        encoder.setFragmentTexture(
                            syntheticColorBlendSnapshot ?? fullFrameBuffer,
                            index: Int(slot)
                        )
                        encoder.setFragmentSamplerState(clampSampler, index: Int(slot))
                    default:
                        if let texture = layerOutputs[rtName] {
                            encoder.setFragmentTexture(texture, index: Int(slot))
                            encoder.setFragmentSamplerState(clampSampler, index: Int(slot))
                            continue
                        }
                        logger.info("[RuntimeRTSlotDiag] unknown render-target name=\"\(rtName, privacy: .private)\" slot=\(slot) effectId=\(effect.effectId) objId=\(obj.id)")
                    }
                }

                if rendersDirectlyToFullFrame {
                    encoder.drawIndexedPrimitives(
                        type: .triangle,
                        indexCount: obj.materialIndexCount,
                        indexType: .uint16,
                        indexBuffer: obj.indexBuffer,
                        indexBufferOffset: 0
                    )
                } else {
                    encoder.drawIndexedPrimitives(
                        type: .triangle, indexCount: 6, indexType: .uint16,
                        indexBuffer: effectQuadIndexBuffer, indexBufferOffset: 0
                    )
                }
                encoder.endEncoding()
                probeGPUTexture(
                    source: outputTex,
                    obj: obj,
                    stage: "effect[\(effectOrigIdx):\(effect.effectId)]/pass[\(effectPassIdx)]",
                    cmd: cmd
                )

                if rendersDirectlyToFullFrame {
                    renderedFinalSyntheticColorBlend = true
                    continue
                }

                if Self.sharedFBOWriteTraceEnabled,
                   sharedFBOWriteFrameLogCount < 64,
                   outputTex.label == "_rt_imageLayerComposite_shared_b" {
                    sharedFBOWriteFrameLogCount += 1
                    let fboLabel = outputTex.label ?? ""
                    logger.info("[SharedFBOWriteDiag] frame=\(self.frameCounter, privacy: .public) writeId=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" fboName=\"\(fboLabel, privacy: .public)\" stage=\"effectPass\"")
                }

                // 4. Update fboMap['previous'] to the just-written output, and
                //    only swap ping-pong A↔B if we wrote to writeBuffer (default
                //    path). When we wrote to a named FBO, ping-pong A/B remain
                //    untouched — readBuffer continues to hold the value at the
                //    chain's last default-write point, available to subsequent
                //    passes via bind={name: 'previous'}.
                // Feedback passes update simulation state, not the source image.
                // The final composite reads both the image and the signed field.
                // Named blur intermediates are scratch. "previous" is the input
                // image, not the last downsampled texture or circle-of-confusion map.
                if (!usesSimulation && !screenCache && !effect.supportsLocalBlur) || writingToWriteBuffer {
                    fboMap["previous"] = outputTex
                }
                if writingToWriteBuffer {
                    if let scissor = energySavingScissor {
                        pendingPingPongDifference = MTLRegionMake2D(
                            scissor.x, scissor.y, scissor.width, scissor.height
                        )
                    } else {
                        pendingPingPongDifference = MTLRegionMake2D(
                            0, 0, outputTex.width, outputTex.height
                        )
                    }
                    swap(&readBuffer, &writeBuffer)
                }

                if !reuseStaticPrefix,
                   let plan = staticPrefixPlan,
                   currentFlattenedPassIndex < plan.prefixPassCount {
                    encodedStaticEffectPasses += 1
                    if currentFlattenedPassIndex == plan.prefixPassCount - 1,
                       encodedStaticMaterialPasses == obj.materialPasses.count,
                       encodedStaticEffectPasses == plan.prefixPassCount,
                       let key = staticPrefixKey {
                        staticEffectPrefixCache[obj.id] = key
                    }
                }

                // Per-pass diagnostic.
                if hasTopology, passLogIdx < 16 {
                    let bindDesc = effectPass.bind.map { "\($0.name)→\($0.index)" }.joined(separator: ",")
                    logger.info("[EffectFBOTopologyDiag]   pass[\(passLogIdx, privacy: .public)] target=\(effectPass.target ?? "(nil)", privacy: .public) bind=[\(bindDesc, privacy: .public)] outputTex=\(ObjectIdentifier(outputTex).hashValue, privacy: .public) writingToWriteBuf=\(writingToWriteBuffer, privacy: .public) post-readBuf=\(ObjectIdentifier(readBuffer).hashValue, privacy: .public)")
                    passLogIdx += 1
                }
            }

            // After this effect, readBuffer now holds whatever was last
            // written to the default ping-pong B (then swapped). If the
            // effect's final pass wrote to a named FBO, fboMap["previous"]
            // is correct but readBuffer points to the previous default-write.
            // For the next effect / composite, readBuffer should reflect the
            // chain's most recent visible content.
            if let last = fboMap["previous"], last !== readBuffer {
                readBuffer = last
            }
        }
        stageProfiler.endStage(.effectChain)
        }

        // --- Composite to full frame buffer ---
        // A final synthetic color-blend pass already ran with the object's
        // actual mesh and scene MVP directly into fullFrameBuffer. Running the
        // generic FBO composite afterward would draw the pre-blend ping-pong
        // content a second time and reintroduce the old geometry mismatch.
        if let capturePlane {
            capturePlane(readBuffer)
            return
        }
        guard !renderedFinalSyntheticColorBlend else { return }
        stageProfiler.beginStage(.composite)
        // Two paths:
        //   (A) usingPerObjectFBO: effect chain output is in `readBuffer`
        //       (per-object ping-pong sized to object.size). Composite via
        //       object-quad blit using obj.vertexBuffer + scene root VP +
        //       obj.modelMatrix + obj.blendMode (translucent), so the rect
        //       lands at the object's scene-space position and blends with
        //       the background. Mirrors kde SceneImageEffectLayer.cpp:60-67
        //       (m_final_node + m_final_mesh + m_final_blend) implemented
        //       at composite step rather than as a renamed last effect pass.
        //   (B) fallback: shared FBO + fullscreen-blit composite (legacy).
        if usingPerObjectFBO {
            compositeObjectQuadToFullFrame(
                source: readBuffer, target: fullFrameBuffer,
                obj: obj, context: context, cmd: cmd, scissor: compositeScissor
            )
        } else {
            compositeToFullFrame(source: readBuffer, target: fullFrameBuffer,
                                obj: obj, cmd: cmd)
        }
        currentFrameWorkload.compositePasses += 1
        stageProfiler.endStage(.composite)
    }

    private func renderPuppetClippingMasks(
        for object: WELoadedObject,
        context: WERenderContext,
        commandBuffer: MTLCommandBuffer,
        width: Int,
        height: Int,
        fullFrameBuffer: MTLTexture
    ) -> [MTLTexture]? {
        guard !object.puppetClippingMasks.isEmpty,
              !object.puppetIndexRanges.isEmpty,
              object.puppetClippedMaterialPasses.count == object.materialPasses.count else {
            return nil
        }

        var maskTextures: [MTLTexture] = []
        maskTextures.reserveCapacity(object.puppetClippingMasks.count)
        for (maskIndex, mask) in object.puppetClippingMasks.enumerated() {
            guard mask.flags == 0,
                  let maskTexture = fboProvider.getOrCreate(
                    name: "_rt_puppetClip_\(object.id)_\(maskIndex)",
                    width: width,
                    height: height
                  ) else {
                return nil
            }

            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = maskTexture
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = MTLClearColor(
                red: 0, green: 0, blue: 0, alpha: 0
            )
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(
                descriptor: descriptor
            ) else {
                return nil
            }
            encoder.label = "obj=\(object.id) puppet-mask=\(maskIndex)"

            let constants = mask.materialPass.constantValues
                .resolvingUserProperties(userPropertyOverrides)
            bindPuppetMaterialPass(
                encoder: encoder,
                object: object,
                pass: mask.materialPass,
                context: context,
                constantValues: constants,
                fullFrameBuffer: fullFrameBuffer,
                clampStaticTextures: true
            )

            var encodedTarget = false
            for rangeIndex in mask.targetRangeIndices {
                guard rangeIndex >= 0,
                      rangeIndex < object.puppetIndexRanges.count else {
                    continue
                }
                let range = object.puppetIndexRanges[rangeIndex]
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: range.indexCount,
                    indexType: .uint16,
                    indexBuffer: object.indexBuffer,
                    indexBufferOffset: range.indexStart * MemoryLayout<UInt16>.size
                )
                encodedTarget = true
            }
            encoder.endEncoding()
            guard encodedTarget else { return nil }
            maskTextures.append(maskTexture)
        }
        return maskTextures
    }

    private func bindPuppetMaterialPass(
        encoder: MTLRenderCommandEncoder,
        object: WELoadedObject,
        pass: WELoadedMaterialPass,
        context: WERenderContext,
        constantValues: [String: WESceneSettingValue],
        fullFrameBuffer: MTLTexture,
        clippingTexture: MTLTexture? = nil,
        clampStaticTextures: Bool = false
    ) {
        encoder.setRenderPipelineState(pass.pipelineState)
        encoder.setCullMode(pass.cullMode)
        encoder.setVertexBuffer(object.vertexBuffer, offset: 0, index: 30)

        var textureResolutions: [Int: SIMD4<Float>] = [:]
        for (slot, texture) in pass.textures.enumerated() {
            guard let texture = pass.videoTexturesBySlot[slot]?.currentTexture ?? texture else { continue }
            textureResolutions[slot] = WETextureResolution.resolution(
                width: texture.width,
                height: texture.height
            )
        }
        if let clippingTexture {
            textureResolutions[8] = WETextureResolution.resolution(
                width: clippingTexture.width,
                height: clippingTexture.height
            )
        }
        WEUniformBinder.bind(
            encoder: encoder,
            bindings: pass.bindings,
            context: context,
            constantValues: constantValues,
            metadata: pass.metadata,
            textureSlotResolutions: textureResolutions
        )

        let repeatSampler = samplerPool.sampler(address: .repeat, filter: .linear)
        let clampSampler = samplerPool.sampler(address: .clampToEdge, filter: .linear)
        let staticSampler = clampStaticTextures ? clampSampler : repeatSampler

        for binding in pass.bindings.fragmentTextures {
            let texture: MTLTexture?
            if binding.name == "g_Texture8", let clippingTexture {
                texture = clippingTexture
            } else if let slot = Self.plannedTextureSlot(binding),
                      let videoTexture = pass.videoTexturesBySlot[slot]?.currentTexture {
                texture = videoTexture
            } else if let named = pass.texturesByName[binding.name] {
                texture = named
            } else if let slot = Self.plannedTextureSlot(binding),
                      slot >= 0,
                      slot < pass.textures.count {
                texture = pass.textures[slot]
            } else {
                texture = nil
            }
            if let texture {
                encoder.setFragmentTexture(texture, index: binding.index)
                encoder.setFragmentSamplerState(
                    binding.name == "g_Texture8" ? clampSampler : staticSampler,
                    index: binding.index
                )
            }
        }
        for binding in pass.bindings.vertexTextures {
            let texture: MTLTexture?
            if let slot = Self.plannedTextureSlot(binding),
               let videoTexture = pass.videoTexturesBySlot[slot]?.currentTexture {
                texture = videoTexture
            } else if let named = pass.texturesByName[binding.name] {
                texture = named
            } else if let slot = Self.plannedTextureSlot(binding),
                      slot >= 0,
                      slot < pass.textures.count {
                texture = pass.textures[slot]
            } else {
                texture = nil
            }
            if let texture {
                encoder.setVertexTexture(texture, index: binding.index)
                encoder.setVertexSamplerState(staticSampler, index: binding.index)
            }
        }

        for (slot, renderTargetName) in pass.runtimeRenderTargetSlots {
            guard renderTargetName == "_rt_FullFrameBuffer" else { continue }
            encoder.setFragmentTexture(fullFrameBuffer, index: Int(slot))
            encoder.setFragmentSamplerState(clampSampler, index: Int(slot))
        }
    }

    /// Maps decoded mask pixels into the current render target. Minima round
    /// down and maxima round up so the result never excludes a covered texel.
    /// Near-full regions stay on the simpler full-target path because their
    /// copy overhead would not provide a useful energy win.
    private static func energySavingScissor(
        for roi: WELoadedEffectPassROI,
        target: MTLTexture
    ) -> MTLScissorRect? {
        let bounds = roi.bounds
        guard bounds.textureWidth > 0,
              bounds.textureHeight > 0,
              bounds.minX >= 0,
              bounds.minY >= 0,
              bounds.maxX <= bounds.textureWidth,
              bounds.maxY <= bounds.textureHeight,
              bounds.minX < bounds.maxX,
              bounds.minY < bounds.maxY,
              target.width > 0,
              target.height > 0 else {
            return nil
        }

        let x0 = max(0, min(target.width,
            Int(floor(Double(bounds.minX) * Double(target.width) / Double(bounds.textureWidth)))))
        let y0 = max(0, min(target.height,
            Int(floor(Double(bounds.minY) * Double(target.height) / Double(bounds.textureHeight)))))
        let x1 = max(0, min(target.width,
            Int(ceil(Double(bounds.maxX) * Double(target.width) / Double(bounds.textureWidth)))))
        let y1 = max(0, min(target.height,
            Int(ceil(Double(bounds.maxY) * Double(target.height) / Double(bounds.textureHeight)))))
        guard x1 > x0, y1 > y0 else { return nil }

        let width = x1 - x0
        let height = y1 - y0
        let regionArea = width * height
        let targetArea = target.width * target.height
        guard regionArea * 10 < targetArea * 9 else { return nil }
        return MTLScissorRect(x: x0, y: y0, width: width, height: height)
    }

    // MARK: - Scripted Text Tick

    private func refreshScriptedTextGeometry(scene: WELoadedScene) {
        guard !scene.textObjectIDs.isEmpty else { return }
        let viewProjection = scene.runtimeViewProjectionMatrix()
        for object in scene.objects where scene.textObjectIDs.contains(object.id) {
            let modelMatrix = scene.runtimeModelMatrix(
                objectId: object.id,
                fallback: object.modelMatrix
            )
            let modelViewProjection = viewProjection * modelMatrix
            if let previous = runtimeTextModelMatrices[object.id],
               Self.matricesEqual(previous, modelViewProjection),
               runtimeTextVertexBuffers[object.id] != nil {
                continue
            }
            let quadSize = runtimeTextQuadSizes[object.id] ?? object.objectSize
            guard let vertexBuffer = makeTextVertexBuffer(
                quadSize: quadSize,
                modelViewProjection: modelViewProjection
            ) else { continue }
            runtimeTextVertexBuffers[object.id] = vertexBuffer
            runtimeTextModelMatrices[object.id] = modelViewProjection
        }
    }

    private func makeTextVertexBuffer(
        quadSize: SIMD2<Float>,
        modelViewProjection: simd_float4x4
    ) -> MTLBuffer? {
        let halfWidth = quadSize.x * 0.5
        let halfHeight = quadSize.y * 0.5
        let corners: [(Float, Float)] = [
            (-halfWidth, -halfHeight), (halfWidth, -halfHeight),
            (halfWidth, halfHeight), (-halfWidth, halfHeight),
        ]
        let uvs: [(Float, Float)] = [(0, 1), (1, 1), (1, 0), (0, 0)]
        var vertices: [Float] = []
        vertices.reserveCapacity(16)
        for index in 0..<4 {
            let clip = modelViewProjection * SIMD4<Float>(
                corners[index].0,
                corners[index].1,
                0,
                1
            )
            guard clip.w.isFinite, abs(clip.w) > Float.ulpOfOne else {
                return nil
            }
            let x = clip.x / clip.w
            let y = clip.y / clip.w
            vertices.append(contentsOf: [x, y, uvs[index].0, uvs[index].1])
        }
        return device.makeBuffer(
            bytes: vertices,
            length: vertices.count * MemoryLayout<Float>.size,
            options: .storageModeShared
        )
    }

    private static func matricesEqual(
        _ lhs: simd_float4x4,
        _ rhs: simd_float4x4
    ) -> Bool {
        lhs.columns.0 == rhs.columns.0
            && lhs.columns.1 == rhs.columns.1
            && lhs.columns.2 == rhs.columns.2
            && lhs.columns.3 == rhs.columns.3
    }

    /// Ticks all scripted text layers once per rendered frame.
    /// When text changes, re-rasterizes and rebuilds the texture + quad buffers.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:render()
    /// (per-frame tick → compare text → rebuildTextureFrom).
    ///
    /// Validates: Requirements 5.1–5.5, 6.1–6.3
    private func tickScriptedTextLayers(
        scene: WELoadedScene,
        deltaTime: Double,
        fps: Double
    ) {
        guard !scene.scriptedTextStates.isEmpty else { return }

        let elapsed = Double(sceneTime.time)
        for state in scene.scriptedTextStates {
            if let handle = state.handle,
               scene.scriptEngine?.hasUninitializedLayer(handle) == true {
                scene.scriptEngine?.initializeLayerIfNeeded(
                    handle: handle,
                    time: elapsed,
                    deltaTime: deltaTime,
                    fps: fps
                )
            }
        }
        let handleCount = scene.scriptedTextStates.reduce(into: 0) {
            if $1.handle != nil { $0 += 1 }
        }
        let batchedTexts = scene.scriptEngine?.tickRuntimeTextBatch(
            time: elapsed,
            deltaTime: deltaTime,
            fps: fps
        ).flatMap { $0.count == handleCount ? $0 : nil }
        var batchIndex = 0

        for i in scene.scriptedTextStates.indices {
            let state = scene.scriptedTextStates[i]
            guard let handle = state.handle else { continue }

            let newText: String
            if let batchedTexts {
                newText = batchedTexts[batchIndex]
            } else {
                newText = scene.scriptEngine?.tickLayerText(
                    handle: handle,
                    time: elapsed,
                    deltaTime: deltaTime,
                    fps: fps
                ) ?? ""
            }
            batchIndex += 1
            let nextMaxWidth = scene.scriptedTextMaxWidth(
                objectId: state.objectId
            ) ?? state.currentMaxWidth

            // One-shot diagnostic for clock debugging
            if !didLogScriptTickDiag {
                logger.info("[ScriptTickDiag] handle=\(handle) elapsed=\(elapsed) newText=\"\(newText, privacy: .private)\" lastRendered=\"\(state.lastRenderedText, privacy: .private)\"")
                didLogScriptTickDiag = true
            }

            // Req 5.5: compare by value equality to avoid unnecessary re-rasterization.
            if newText != state.lastRenderedText
                || nextMaxWidth != state.currentMaxWidth {
                rebuildScriptedTextTexture(
                    scene: scene,
                    at: i,
                    newText: newText,
                    maxWidth: nextMaxWidth
                )
            }
        }
    }

    /// Re-rasterizes text and rebuilds the texture + quad buffers for a
    /// scripted text state at the given index.
    ///
    /// Mirrors the rasterization + quad construction logic in
    /// SceneLoader+Text.swift:loadTextObject (same NDC formula, same
    /// TextRasterizer.Config usage).
    private func refreshTextBindings(scene: WELoadedScene?) {
        guard let scene else { return }
        for index in scene.scriptedTextStates.indices {
            let state = scene.scriptedTextStates[index]
            var nextText = state.lastRenderedText
            if let textSetting = state.textUserSetting,
               let resolved = textSetting
                .resolvingUserProperties(userPropertyOverrides)
                .resolvedStringValue {
                nextText = resolved
            }

            var nextPointSize = state.currentPointSize
            if let pointSizeSetting = state.pointSizeUserSetting,
               let resolved = pointSizeSetting
                .resolvingUserProperties(userPropertyOverrides)
                .resolvedDoubleValue,
               resolved.isFinite,
               resolved > 0 {
                nextPointSize = Float(resolved)
            }

            var nextColor = state.currentColor
            if let propertyName = state.colorUserPropertyName {
                nextColor = userPropertyOverrides[propertyName]?.resolvedVector3Value
                    ?? state.rasterConfig.color
            }

            let nextMaxWidth = scene.scriptedTextMaxWidth(
                objectId: state.objectId
            ) ?? state.currentMaxWidth

            guard nextText != state.lastRenderedText
                    || nextPointSize != state.currentPointSize
                    || nextColor != state.currentColor
                    || nextMaxWidth != state.currentMaxWidth else {
                continue
            }
            rebuildScriptedTextTexture(
                scene: scene,
                at: index,
                newText: nextText,
                authorPointSize: nextPointSize,
                color: nextColor,
                maxWidth: nextMaxWidth
            )
        }
    }

    private func rebuildScriptedTextTexture(
        scene: WELoadedScene,
        at index: Int,
        newText: String,
        authorPointSize: Float? = nil,
        color: SIMD3<Float>? = nil,
        maxWidth: Float? = nil
    ) {
        let state = scene.scriptedTextStates[index]
        let nextPointSize = authorPointSize ?? state.currentPointSize
        let rasterPointSize = WETextRasterLayoutPolicy.rasterPointSize(
            authorPointSize: nextPointSize,
            rasterScale: state.rasterScale
        )
        let resizedFont = CTFontCreateCopyWithAttributes(
            state.rasterConfig.font,
            CGFloat(rasterPointSize),
            nil,
            nil
        )
        let nextColor = color ?? state.currentColor
        let nextMaxWidth = maxWidth ?? state.currentMaxWidth
        var nextBoundingSize = state.rasterConfig.boundingSize
        if let nextMaxWidth, nextMaxWidth.isFinite, nextMaxWidth > 0 {
            nextBoundingSize.x = nextMaxWidth * state.rasterScale
        }

        // Build a new config with the updated text.
        let newConfig = TextRasterizer.Config(
            text: newText.isEmpty
                ? WEInitialTextRasterPolicy.transparentPlaceholder
                : newText,
            font: resizedFont,
            color: nextColor,
            alpha: state.rasterConfig.alpha,
            pointSize: rasterPointSize,
            horizontalAlign: state.rasterConfig.horizontalAlign,
            verticalAlign: state.rasterConfig.verticalAlign,
            boundingSize: nextBoundingSize,
            padding: state.rasterConfig.padding
        )

        // Req 5.4: if re-rasterization fails, retain previous texture.
        guard let (cgImage, actualSize) = TextRasterizer.rasterize(config: newConfig) else {
            return
        }

        // Create new Metal texture.
        let texWidth = cgImage.width
        let texHeight = cgImage.height
        let texDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: texWidth,
            height: texHeight,
            mipmapped: false
        )
        texDescriptor.usage = .shaderRead
        texDescriptor.storageMode = .shared

        guard let newTexture = device.makeTexture(descriptor: texDescriptor) else { return }

        guard let dataProvider = cgImage.dataProvider,
              let pixelData = dataProvider.data else { return }
        guard let coverage = WETextCoverageTexturePolicy.r8Coverage(
            fromRGBA: pixelData as Data,
            width: texWidth,
            height: texHeight,
            bytesPerRow: cgImage.bytesPerRow
        ) else { return }
        coverage.withUnsafeBytes { bytes in
            newTexture.replace(
                region: MTLRegionMake2D(0, 0, texWidth, texHeight),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: texWidth
            )
        }

        // Rebuild the quad through the current scene camera so camera paths and
        // user-bound zoom affect M1 text exactly like M2 scene objects.
        let textLayout = WETextRasterLayoutPolicy.layout(
            authoredRasterBounds: state.rasterConfig.boundingSize,
            measuredSize: actualSize,
            rasterScale: state.rasterScale
        )
        let quadSize = textLayout.sceneQuadSize
        let modelMatrix = scene.runtimeModelMatrix(
            objectId: state.objectId,
            fallback: WESceneTransform.modelMatrix(
                origin: state.renderedOrigin,
                scale: state.renderedScale,
                angles: state.renderedAngles
            )
        )
        let modelViewProjection = scene.runtimeViewProjectionMatrix() * modelMatrix
        guard let vertexBuffer = makeTextVertexBuffer(
            quadSize: quadSize,
            modelViewProjection: modelViewProjection
        ) else { return }

        // Update state fields.
        scene.scriptedTextStates[index].currentTexture = newTexture
        scene.scriptedTextStates[index].currentVertexBuffer = vertexBuffer
        scene.scriptedTextStates[index].lastRenderedText = newText
        scene.scriptedTextStates[index].currentPointSize = nextPointSize
        scene.scriptedTextStates[index].currentColor = nextColor
        scene.scriptedTextStates[index].currentMaxWidth = nextMaxWidth
        runtimeTextVertexBuffers[state.objectId] = vertexBuffer
        runtimeTextModelMatrices[state.objectId] = modelViewProjection
        runtimeTextQuadSizes[state.objectId] = quadSize

        // Diagnostic log (text change).
        let oldTrunc = String(state.lastRenderedText.prefix(30))
        let newTrunc = String(newText.prefix(30))
        logger.info("[ScriptTextDiag] textChanged handle=\(state.handle ?? kInvalidLayerHandle) old=\"\(oldTrunc, privacy: .public)\" new=\"\(newTrunc, privacy: .public)\" pointSize=\(nextPointSize, privacy: .public) texSize=(\(texWidth),\(texHeight)) quadSize=(\(quadSize.x),\(quadSize.y))")
    }

    // MARK: - Full-frame target lifecycle

    /// Captures the current scene target before the final synthetic
    /// colorBlendMode pass writes back into it. Wallpaper Engine's render graph
    /// inserts the same self-write copy when `_rt_FullFrameBuffer` is both the
    /// pass input and output. The texture is allocated lazily and reused in
    /// command-buffer order; each synthetic object refreshes it immediately
    /// before its own final pass so intervening scene draws remain visible.
    private func snapshotFullFrameForSyntheticColorBlend(
        cmd: MTLCommandBuffer,
        fullFrameBuffer: MTLTexture,
        copyRegion: WESyntheticColorBlendSnapshotRegion?,
        objectId: Int
    ) -> MTLTexture? {
        ensureFullFrameInitialized(cmd: cmd, target: fullFrameBuffer)
        guard !fullFrameClearPending else { return nil }

        let snapshot: MTLTexture
        if let existing = syntheticColorBlendSnapshotTexture,
           existing.width == fullFrameBuffer.width,
           existing.height == fullFrameBuffer.height,
           existing.pixelFormat == fullFrameBuffer.pixelFormat {
            snapshot = existing
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: fullFrameBuffer.pixelFormat,
                width: fullFrameBuffer.width,
                height: fullFrameBuffer.height,
                mipmapped: false
            )
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .private
            guard let allocated = device.makeTexture(descriptor: descriptor) else {
                return nil
            }
            allocated.label = "SyntheticColorBlendFullFrameSnapshot"
            syntheticColorBlendSnapshotTexture = allocated
            snapshot = allocated
        }

        let copyOrigin = MTLOrigin(
            x: copyRegion?.x ?? 0,
            y: copyRegion?.y ?? 0,
            z: 0
        )
        let copySize = MTLSize(
            width: copyRegion?.width ?? fullFrameBuffer.width,
            height: copyRegion?.height ?? fullFrameBuffer.height,
            depth: 1
        )
        guard let blit = cmd.makeBlitCommandEncoder() else { return nil }
        blit.label = copyRegion == nil
            ? "Snapshot full-frame for synthetic color blend"
            : "Snapshot color-blend screen region"
        blit.copy(
            from: fullFrameBuffer,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: copyOrigin,
            sourceSize: copySize,
            to: snapshot,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: copyOrigin
        )
        blit.endEncoding()
        currentFrameWorkload.syntheticColorBlendSnapshots += 1
        currentFrameWorkload.syntheticColorBlendSnapshotPixels += Int64(
            copySize.width * copySize.height
        )
        if let copyRegion,
           didLogSyntheticColorBlendSnapshotRegion.insert(objectId).inserted {
            logger.info(
                "[SyntheticColorBlendSnapshotROIDiag] objId=\(objectId, privacy: .public) target=\(fullFrameBuffer.width)x\(fullFrameBuffer.height) region=(\(copyRegion.x),\(copyRegion.y),\(copyRegion.width),\(copyRegion.height)) copiedPixels=\(copyRegion.pixelCount, privacy: .public)"
            )
        }
        return snapshot
    }

    /// Creates a writer for the scene's full-frame target and folds the frame
    /// clear into the first successful writer. Later writers load normally.
    /// Kept internal so SceneRenderer+Particles can share the same invariant.
    func makeFullFrameRenderCommandEncoder(
        cmd: MTLCommandBuffer,
        target: MTLTexture,
        label: String
    ) -> MTLRenderCommandEncoder? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        let absorbsClear = fullFrameClearPending
        if absorbsClear {
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = fullFrameClearColor
        } else {
            descriptor.colorAttachments[0].loadAction = .load
        }
        descriptor.colorAttachments[0].storeAction = .store

        guard let encoder = cmd.makeRenderCommandEncoder(descriptor: descriptor) else {
            return nil
        }
        if absorbsClear {
            fullFrameClearPending = false
        }
        encoder.label = label
        return encoder
    }

    /// Builds a one-pixel texture with the exact render-target clear
    /// conversion used by the pending full-frame target. Sampling it is
    /// mathematically identical for a certified uniform-color sampler, while
    /// avoiding a full-size clear+store before the first real scene write.
    private func makeUniformFullFrameClearTexture(
        cmd: MTLCommandBuffer,
        matching target: MTLTexture
    ) -> MTLTexture? {
        if let texture = uniformFullFrameClearTexture,
           texture.pixelFormat == target.pixelFormat {
            return texture
        }

        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: target.pixelFormat,
            width: 1,
            height: 1,
            mipmapped: false
        )
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        textureDescriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
            return nil
        }
        texture.label = "Uniform pending full-frame clear"

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = texture
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].clearColor = fullFrameClearColor
        passDescriptor.colorAttachments[0].storeAction = .store
        guard let encoder = cmd.makeRenderCommandEncoder(
            descriptor: passDescriptor
        ) else {
            return nil
        }
        encoder.label = "Cache uniform pending full-frame clear"
        encoder.endEncoding()
        uniformFullFrameClearTexture = texture
        return texture
    }

    /// Materializes a pending clear before a read/copy, or for an empty scene.
    func ensureFullFrameInitialized(cmd: MTLCommandBuffer, target: MTLTexture) {
        guard fullFrameClearPending else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = fullFrameClearColor
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = cmd.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        fullFrameClearPending = false
        encoder.label = "Scene initialize full-frame"
        encoder.endEncoding()
    }

    /// True when an object's material/effect graph samples the live frame
    /// before its own final composite. Such a graph needs the clear to be
    /// materialized up front; all other objects can absorb it in the composite.
    private func objectReadsFullFrame(_ obj: WELoadedObject) -> Bool {
        let targetName = "_rt_FullFrameBuffer"
        if obj.materialPasses.contains(where: {
            $0.runtimeRenderTargetSlots.values.contains(targetName)
        }) {
            return true
        }
        return obj.effects.contains { effect in
            effect.passes.contains {
                $0.runtimeRenderTargetSlots.values.contains(targetName)
            }
        }
    }

    private func canSubstituteUniformPendingClear(
        for obj: WELoadedObject
    ) -> Bool {
        guard let materialPass = obj.materialPasses.first else { return false }
        let materialTargetNames = materialPass.runtimeRenderTargetSlots.values
            .sorted()
        let effectTargetNames = obj.effects.flatMap { effect in
            effect.passes.flatMap { $0.runtimeRenderTargetSlots.values }
        }.sorted()
        return WEPendingFullFrameClearPolicy.canSubstituteUniformClear(
            isPassthroughLayer: obj.isPassthroughLayer,
            materialPassCount: obj.materialPasses.count,
            materialHasUniformSamplerCertificate: materialPass
                .hasUniformFullFrameSamplerCertificate,
            materialRuntimeTargetNames: materialTargetNames,
            effectRuntimeTargetNames: effectTargetNames
        )
    }

    // MARK: - M1 Fallback Rendering

    private func scriptedModelMatrix(
        for object: WELoadedObject,
        in scene: WELoadedScene
    ) -> simd_float4x4 {
        scene.runtimeModelMatrix(
            objectId: object.id,
            fallback: object.modelMatrix
        )
    }

    private func parallaxModelMatrix(
        for object: WELoadedObject,
        base modelMatrix: simd_float4x4,
        scene: WELoadedScene
    ) -> simd_float4x4 {
        guard scene.parallaxSettings.enabled,
              !disableParallax,
              !object.fullscreen else {
            return modelMatrix
        }

        let depth = scene.runtimeParallaxDepth(
            objectId: object.id,
            fallback: object.parallaxDepth
        )
        let cameraPosition = scene.runtimeCameraCenter ?? SIMD2<Float>(
            Float(scene.projection.width) / 2,
            Float(scene.projection.height) / 2
        )
        // Per-cutout position terms would expand the distance between
        // connected parts even with a stationary pointer. Keep depth and
        // pointer response, but translate the assembled rig as one layer.
        let anchor = scene.cutoutParallaxOrigin(for: object.id)
        let translation = WEParallaxTransformPolicy.worldTranslation(
            objectPosition: SIMD2<Float>(
                anchor?.x ?? modelMatrix.columns.3.x,
                anchor?.y ?? modelMatrix.columns.3.y
            ),
            cameraPosition: cameraPosition,
            pointerPosition: scene.parallaxDisplacement,
            projectionSize: SIMD2<Float>(
                Float(scene.projection.width),
                Float(scene.projection.height)
            ),
            depth: depth,
            amount: scene.parallaxSettings.amount,
            mouseInfluence: scene.parallaxSettings.mouseInfluence
        )
        let worldTranslation = WESceneTransform.modelMatrix(
            origin: SIMD3<Float>(translation.x, translation.y, 0),
            scale: .one,
            angles: .zero
        )
        return worldTranslation * modelMatrix
    }

    private func scriptedVector3(
        _ value: WESceneSettingValue?
    ) -> SIMD3<Float>? {
        value?.resolvedVector3Value
    }

    private func renderM1Object(
        _ obj: WELoadedObject,
        cmd: MTLCommandBuffer,
        fullFrameBuffer: MTLTexture
    ) {
        guard let pipeline = obj.fallbackPipelineState else { return }

        // Check if this object has a ScriptedTextState — if so, use its
        // dynamically-updated texture and buffers instead of the static ones.
        let scriptState = loadedScene?.scriptedTextStates.first { $0.objectId == obj.id }

        guard let encoder = makeFullFrameRenderCommandEncoder(
            cmd: cmd,
            target: fullFrameBuffer,
            label: "obj=\(obj.id) fallback=M1"
        ) else { return }

        encoder.setRenderPipelineState(pipeline)

        let resolvedAlpha: Float
        if let scripted = loadedScene?.scriptedPropertyValue(
            objectId: obj.id,
            property: .alpha
        )?.resolvedDoubleValue, scripted.isFinite {
            resolvedAlpha = Float(scripted)
        } else if let propertyName = obj.alphaUserPropertyName {
            resolvedAlpha = resolveUserPropertyFloat(name: propertyName)
                ?? obj.alpha
        } else {
            resolvedAlpha = obj.alpha
        }

        let resolvedColor: SIMD3<Float>
        if let scripted = scriptedVector3(
            loadedScene?.scriptedPropertyValue(
                objectId: obj.id,
                property: .color
            )
        ) {
            resolvedColor = scripted
        } else if let propertyName = obj.colorUserPropertyName {
            resolvedColor = resolveUserPropertyColor(name: propertyName)
                ?? obj.color
        } else {
            resolvedColor = obj.color
        }
        var fragmentParameters = SIMD4<Float>(
            resolvedAlpha,
            resolvedColor.x,
            resolvedColor.y,
            resolvedColor.z
        )
        encoder.setFragmentBytes(
            &fragmentParameters,
            length: MemoryLayout<SIMD4<Float>>.size,
            index: 0
        )

        let runtimeTextVertexBuffer = runtimeTextVertexBuffers[obj.id]
        if let state = scriptState {
            // Use scripted text state's dynamically-updated buffers/texture.
            encoder.setVertexBuffer(
                runtimeTextVertexBuffer ?? state.currentVertexBuffer,
                offset: 0,
                index: 0
            )
            encoder.setFragmentTexture(state.currentTexture, index: 0)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: 6, indexType: .uint16,
                indexBuffer: state.currentIndexBuffer, indexBufferOffset: 0
            )
        } else {
            // Standard M1 fallback path (static objects).
            encoder.setVertexBuffer(
                runtimeTextVertexBuffer ?? obj.vertexBuffer,
                offset: 0,
                index: 0
            )
            for (i, tex) in obj.textures.enumerated() {
                encoder.setFragmentTexture(tex, index: i)
            }
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: 6, indexType: .uint16,
                indexBuffer: obj.indexBuffer, indexBufferOffset: 0
            )
        }
        encoder.endEncoding()
    }

    // MARK: - Round 2 Red Fragment Override (Phase 0 diagnostic only)

    /// Built-in fully self-contained pipeline that ignores all object textures
    /// and uniforms and outputs a solid red color. Used by Round 2 binary
    /// search to test whether chain children's vertex/encoder setup is sound:
    ///   - red appears on screen → fragment fired and write to fullFrameBuffer
    ///     succeeded → root cause is in blit-to-drawable or further downstream
    ///   - red does not appear → fragment did not fire / vertex stage failed /
    ///     pipeline state rejected → root cause is in vertex/encoder/state
    private static let redFragmentShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float2 position [[attribute(0)]];
        float2 texCoord [[attribute(1)]];
    };

    struct VertexOut {
        float4 position [[position]];
    };

    vertex VertexOut red_vertex(VertexIn in [[stage_in]]) {
        VertexOut out;
        out.position = float4(in.position, 0.0, 1.0);
        return out;
    }

    fragment float4 red_fragment(VertexOut in [[stage_in]]) {
        return float4(1.0, 0.0, 0.0, 1.0);
    }
    """

    fileprivate static func makeRedFragmentPipeline(device: MTLDevice) throws -> MTLRenderPipelineState {
        let library = try device.makeLibrary(source: redFragmentShaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "red_vertex")
        desc.fragmentFunction = library.makeFunction(name: "red_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        // No blending — overwrite to make red opaque so we can tell whether
        // the fragment fired regardless of any background pixels underneath.
        desc.colorAttachments[0].isBlendingEnabled = false

        let vertexDesc = MTLVertexDescriptor()
        vertexDesc.attributes[0].format = .float2
        vertexDesc.attributes[0].offset = 0
        vertexDesc.attributes[0].bufferIndex = 0
        vertexDesc.attributes[1].format = .float2
        vertexDesc.attributes[1].offset = 8
        vertexDesc.attributes[1].bufferIndex = 0
        vertexDesc.layouts[0].stride = 16
        vertexDesc.layouts[0].stepFunction = .perVertex
        desc.vertexDescriptor = vertexDesc

        return try device.makeRenderPipelineState(descriptor: desc)
    }

    private func renderRedFragmentObject(
        _ obj: WELoadedObject,
        pipeline: MTLRenderPipelineState,
        cmd: MTLCommandBuffer,
        fullFrameBuffer: MTLTexture
    ) {
        guard let encoder = makeFullFrameRenderCommandEncoder(
            cmd: cmd,
            target: fullFrameBuffer,
            label: "obj=\(obj.id) diagnostic=red"
        ) else { return }

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(obj.vertexBuffer, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: 6, indexType: .uint16,
            indexBuffer: obj.indexBuffer, indexBufferOffset: 0
        )
        encoder.endEncoding()
    }

    // MARK: - Round 3 NDC-scaled Red Fragment Override (Phase 0 diagnostic only)

    /// Round 3 pipeline that consumes M2-format vertex buffer (stride 36;
    /// pos.xyz at offset 0..12, tex.uv at offset 12..20, texVec4 at
    /// offset 20..36) and scales the local-space pixel position by 1/3000
    /// to land within NDC clip volume [-1, +1]. Designed to disambiguate
    /// projection-geometry failure (red appears around screen center) vs
    /// downstream pipeline-state failure (red still missing).
    private static let redFragmentNdcShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct M2VertexIn {
        float3 position [[attribute(0)]];
        float2 texCoord [[attribute(1)]];
        float4 texVec4  [[attribute(2)]];
    };

    struct VertexOut {
        float4 position [[position]];
    };

    vertex VertexOut red_ndc_vertex(M2VertexIn in [[stage_in]]) {
        VertexOut out;
        // Pixel-space corners are roughly [-2100, +2100] for the chain
        // 4200x2500 quads. Scale by 1/3000 → [-0.7, +0.7] in NDC.
        out.position = float4(in.position.xy / 3000.0, 0.0, 1.0);
        return out;
    }

    fragment float4 red_ndc_fragment(VertexOut in [[stage_in]]) {
        return float4(1.0, 0.0, 0.0, 1.0);
    }
    """

    fileprivate static func makeRedFragmentNdcPipeline(device: MTLDevice) throws -> MTLRenderPipelineState {
        let library = try device.makeLibrary(source: redFragmentNdcShaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "red_ndc_vertex")
        desc.fragmentFunction = library.makeFunction(name: "red_ndc_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = false

        // Match SceneLoader.makeQuadBuffers M2 format:
        //   pos.x, pos.y, pos.z   (12 bytes, attr 0)
        //   tex.u, tex.v          ( 8 bytes, attr 1)
        //   texVec4.x..w          (16 bytes, attr 2)
        //   total stride = 36 bytes
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float2
        vd.attributes[1].offset = 12
        vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float4
        vd.attributes[2].offset = 20
        vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = 36
        vd.layouts[0].stepFunction = .perVertex
        desc.vertexDescriptor = vd

        return try device.makeRenderPipelineState(descriptor: desc)
    }

    private func renderRedFragmentNdcObject(
        _ obj: WELoadedObject,
        pipeline: MTLRenderPipelineState,
        cmd: MTLCommandBuffer,
        fullFrameBuffer: MTLTexture
    ) {
        guard let encoder = makeFullFrameRenderCommandEncoder(
            cmd: cmd,
            target: fullFrameBuffer,
            label: "obj=\(obj.id) diagnostic=red-ndc"
        ) else { return }

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(obj.vertexBuffer, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: 6, indexType: .uint16,
            indexBuffer: obj.indexBuffer, indexBufferOffset: 0
        )
        encoder.endEncoding()
    }

    // MARK: - Composite

    private func compositeToFullFrame(
        source: MTLTexture,
        target: MTLTexture,
        obj: WELoadedObject,
        cmd: MTLCommandBuffer
    ) {
        if Self.pingPongBDumpIds.contains(obj.id),
           !didLogPingPongBDump.contains(obj.id) {
            didLogPingPongBDump.insert(obj.id)
            dumpFBOCenterPixel(source: source, obj: obj, tag: "PingPongBDumpDiag", cmd: cmd)
        }

        guard let encoder = makeFullFrameRenderCommandEncoder(
            cmd: cmd,
            target: target,
            label: "obj=\(obj.id) composite=fullscreen"
        ) else { return }

        // Composite using fullscreen blit but with scissor rect limited to the
        // object's screen region. This prevents effect shader UV warp artifacts
        // from bleeding into other areas of the FullFrameBuffer.
        // Mirrors KDE ref: final composite uses FinalMesh (object's quad) which
        // naturally limits the drawn region. We approximate this with scissor.
        let targetW = Float(target.width)
        let targetH = Float(target.height)

        // Convert object NDC bounds to pixel coordinates for scissor
        // Object vertex buffer uses NDC: cx±sx, cy±sy (computed in makeQuadBuffers)
        let objSize = obj.objectSize
        let halfW = objSize.x / 2.0
        let halfH = objSize.y / 2.0
        // We need the object's origin to compute screen position
        // Use the vertex buffer's implicit NDC bounds via objectSize and layerWidth
        // Actually, we can compute from the model matrix or just skip scissor for fullscreen objects
        if !obj.fullscreen && objSize.x > 0 && objSize.y > 0 {
            // For non-fullscreen objects, use object size relative to target as scissor
            // This is an approximation — proper fix needs per-object FBO
            // Skip scissor for now to avoid incorrect clipping
        }

        var identityParams = SIMD4<Float>(1, 1, 0, 0)
        let additive = WESharedCompositePolicy.isAdditive(
            hasEffectLayer: obj.hasEffectLayer, passCount: obj.materialPasses.count,
            objectBlend: obj.blendMode, materialBlend: obj.materialPasses.first?.blendMode
        )
        encoder.setRenderPipelineState(additive ? additiveBlitPipeline : blitPipeline)
        encoder.setVertexBytes(&identityParams, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        probeGPUTexture(
            source: target,
            obj: obj,
            stage: "composite/fullscreen",
            cmd: cmd
        )
    }

    /// Per-object FBO composite: draw the effect chain output into the full
    /// frame buffer using the object's own vertex buffer (local pixel coords)
    /// + scene root VP * obj.modelMatrix (origin translate).
    /// Mirrors catsout/wallpaper-scene-renderer/src/Scene/SceneImageEffectLayer.cpp:60-67
    /// (last effect node uses m_final_mesh + scene root camera + m_final_blend).
    /// We implement that as a separate composite step rather than as a renamed
    /// last effect pass to keep effect-pass shader pipelines untouched.
    private func compositeObjectQuadToFullFrame(
        source: MTLTexture,
        target: MTLTexture,
        obj: WELoadedObject,
        context: WERenderContext,
        cmd: MTLCommandBuffer,
        scissor: MTLScissorRect?
    ) {
        if Self.pingPongBDumpIds.contains(obj.id),
           !didLogPingPongBDump.contains(obj.id) {
            didLogPingPongBDump.insert(obj.id)
            dumpFBOCenterPixel(source: source, obj: obj, tag: "PingPongBDumpDiag", cmd: cmd)
        }

        guard let encoder = makeFullFrameRenderCommandEncoder(
            cmd: cmd,
            target: target,
            label: "obj=\(obj.id) composite=object-quad"
        ) else { return }

        // WPSceneParser forces an effect-bearing image's base material to an
        // opaque ONE/ZERO write, then SceneImageEffectLayer restores the
        // original material blend on the final scene-space node. Keeping the
        // offscreen layer straight-alpha is essential for shaders such as
        // audio bars, which legitimately emit RGB while alpha is zero.
        let compositeMode = WEPassthroughLayerRenderPolicy.effectLayerCompositeMode(
            blendMode: obj.blendMode,
            offscreenBlend: obj.materialPasses.first?.blendMode
        )
        let compositePipeline: MTLRenderPipelineState
        switch compositeMode {
        case .premultipliedOver:
            compositePipeline = objectQuadCompositePipeline
        case .straightAlphaOver:
            compositePipeline = objectQuadCompositeStraightAlphaPipeline
                ?? objectQuadCompositePipeline
        case .straightAlphaAdditive:
            compositePipeline = objectQuadCompositeStraightAlphaAdditivePipeline
                ?? objectQuadCompositeStraightAlphaPipeline
                ?? objectQuadCompositePipeline
        case .overwrite:
            compositePipeline = objectQuadCompositeOverwritePipeline
                ?? objectQuadCompositeStraightAlphaPipeline
                ?? objectQuadCompositePipeline
        }
        if let scissor { encoder.setScissorRect(scissor) }
        encoder.setRenderPipelineState(compositePipeline)
        encoder.setVertexBuffer(obj.effectCompositeVertexBuffer, offset: 0, index: 0)

        // The outer context already carries script and parallax transforms.
        var mvp = context.modelViewProjectionMatrix
        encoder.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.size, index: 1)

        encoder.setFragmentTexture(source, index: 0)

        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: 6, indexType: .uint16,
            indexBuffer: obj.effectCompositeIndexBuffer, indexBufferOffset: 0
        )
        encoder.endEncoding()
        probeGPUTexture(
            source: target,
            obj: obj,
            stage: "composite/object-quad",
            cmd: cmd
        )
    }

    private static func sparseScissor(_ b: WETexturePixelBounds) -> MTLScissorRect {
        MTLScissorRect(x: b.minX, y: b.minY, width: b.width, height: b.height)
    }

    private func dumpFBOCenterPixel(
        source: MTLTexture,
        obj: WELoadedObject,
        tag: String = "PingPongBDumpDiag",
        cmd: MTLCommandBuffer
    ) {
        let w = source.width
        let h = source.height
        guard w >= 4, h >= 4 else { return }

        // Lazy-create .shared staging texture matching source size.
        let cacheKey = "\(w)x\(h)"
        let staging: MTLTexture
        if let cached = pingPongBDumpStagingCache[cacheKey] {
            staging = cached
        } else {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: source.pixelFormat,
                width: w, height: h, mipmapped: false
            )
            desc.storageMode = .shared
            desc.usage = [.shaderRead]
            guard let tex = device.makeTexture(descriptor: desc) else {
                logger.warning("[\(tag, privacy: .public)] id=\(obj.id) failed to create staging texture w=\(w) h=\(h)")
                return
            }
            pingPongBDumpStagingCache[cacheKey] = tex
            staging = tex
        }

        // Append blit to PRODUCTION cmd (was: NEW queue). Metal hazard
        // tracking ensures this blit executes after prior render-pass writes
        // that wrote `source` within the same cmd buffer. Source is
        // unchanged (only read by the blit; destination is `staging`) →
        // production rendering output byte-identical to pre-fix (Property P5).
        guard let blitEnc = cmd.makeBlitCommandEncoder() else {
            logger.warning("[\(tag, privacy: .public)] id=\(obj.id) failed to allocate blit encoder")
            return
        }
        blitEnc.copy(from: source, sourceSlice: 0, sourceLevel: 0,
                     sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                     sourceSize: MTLSize(width: w, height: h, depth: 1),
                     to: staging, destinationSlice: 0, destinationLevel: 0,
                     destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blitEnc.endEncoding()

        // Capture metadata into closure-local POD copies (no `self`, no
        // `obj`, no other reference-typed retains). `staging` is captured
        // (already retained by the cache; no additional pressure).
        let capturedLogger = logger
        let capturedTag = tag
        let capturedObjId = obj.id
        let capturedObjName = obj.name ?? ""
        let capturedBlendStr = String(describing: obj.blendMode)
        let capturedW = w
        let capturedH = h

        cmd.addCompletedHandler { _ in
            // Read center 4×4 region. Closure runs on Metal completion
            // thread AFTER the cmd buffer's GPU work has finished (Apple
            // Metal API guarantee), so `getBytes` observes actual rendered
            // pixels.
            let cx = max(0, capturedW / 2 - 2)
            let cy = max(0, capturedH / 2 - 2)
            let region = MTLRegionMake2D(cx, cy, 4, 4)
            var bytes = [UInt8](repeating: 0, count: 4 * 4 * 4)
            staging.getBytes(&bytes, bytesPerRow: 4 * 4, from: region, mipmapLevel: 0)
            // bgra8 byte order [B, G, R, A]; center pixel at sub-(2,2) → offset 2*16 + 2*4 = 40
            let b = Float(bytes[40]) / 255.0
            let g = Float(bytes[41]) / 255.0
            let r = Float(bytes[42]) / 255.0
            let a = Float(bytes[43]) / 255.0
            // Log line format BYTE-IDENTICAL to pre-fix (Property P2).
            capturedLogger.info("[\(capturedTag, privacy: .public)] id=\(capturedObjId, privacy: .public) name=\"\(capturedObjName, privacy: .private)\" ppongBSize=(\(capturedW),\(capturedH)) center.rgba=(\(r),\(g),\(b),\(a)) blend=\(capturedBlendStr, privacy: .public)")
        }
    }

    /// One-shot, object-scoped GPU evidence sampler for mainstream-scene
    /// compatibility work. Each material/effect/composite stage copies a
    /// centered 16×16 region into its own shared buffer on the production
    /// command buffer, then reports RGBA statistics after GPU completion.
    ///
    /// A distinct buffer per stage is intentional: the legacy dump helper
    /// caches one staging texture per size, which is safe for a single dump
    /// but lets later same-frame blits overwrite earlier multi-pass evidence.
    /// Default `gpuProbeObjectIds = []` makes every call return immediately.
    private func probeGPUTexture(
        source: MTLTexture,
        obj: WELoadedObject,
        stage: String,
        cmd: MTLCommandBuffer
    ) {
        guard Self.gpuProbeObjectIds.contains(obj.id),
              frameCounter >= Self.gpuProbeMinimumFrame else { return }

        let key = "\(obj.id)|\(stage)"
        guard didProbeGPUStages.insert(key).inserted else { return }

        let isBGRA: Bool
        switch source.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb:
            isBGRA = true
        case .rgba8Unorm, .rgba8Unorm_srgb:
            isBGRA = false
        default:
            logger.warning("[GPUPassProbe] id=\(obj.id, privacy: .public) stage=\(stage, privacy: .public) unsupportedPixelFormat=\(String(describing: source.pixelFormat), privacy: .private)")
            return
        }

        let sampleWidth = min(16, source.width)
        let sampleHeight = min(16, source.height)
        guard sampleWidth > 0, sampleHeight > 0 else { return }

        // Metal texture-to-buffer copies require a suitably aligned row pitch.
        let packedBytesPerRow = sampleWidth * 4
        let alignedBytesPerRow = (packedBytesPerRow + 255) & ~255
        let bufferLength = alignedBytesPerRow * sampleHeight
        guard let readback = device.makeBuffer(length: bufferLength, options: .storageModeShared) else {
            logger.warning("[GPUPassProbe] id=\(obj.id, privacy: .public) stage=\(stage, privacy: .public) failedToAllocateReadback")
            return
        }
        readback.label = "GPU probe obj=\(obj.id) \(stage)"

        guard let blit = cmd.makeBlitCommandEncoder() else {
            logger.warning("[GPUPassProbe] id=\(obj.id, privacy: .public) stage=\(stage, privacy: .public) failedToAllocateBlit")
            return
        }
        blit.label = "GPU probe obj=\(obj.id) \(stage)"
        let origin = MTLOrigin(
            x: max(0, (source.width - sampleWidth) / 2),
            y: max(0, (source.height - sampleHeight) / 2),
            z: 0
        )
        blit.copy(
            from: source,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: origin,
            sourceSize: MTLSize(width: sampleWidth, height: sampleHeight, depth: 1),
            to: readback,
            destinationOffset: 0,
            destinationBytesPerRow: alignedBytesPerRow,
            destinationBytesPerImage: bufferLength
        )
        blit.endEncoding()

        let capturedLogger = logger
        let capturedFrame = frameCounter
        let capturedObjectId = obj.id
        let capturedObjectName = obj.name ?? ""
        let capturedStage = stage
        let capturedTextureLabel = source.label ?? ""
        let capturedFormat = String(describing: source.pixelFormat)

        cmd.addCompletedHandler { _ in
            let bytes = readback.contents().assumingMemoryBound(to: UInt8.self)
            var channelMin = [UInt8](repeating: 255, count: 4)
            var channelMax = [UInt8](repeating: 0, count: 4)
            var channelSum = [UInt64](repeating: 0, count: 4)
            var alphaCovered = 0
            var hash: UInt64 = 14_695_981_039_346_656_037

            for y in 0..<sampleHeight {
                let row = y * alignedBytesPerRow
                for x in 0..<sampleWidth {
                    let offset = row + x * 4
                    let c0 = bytes[offset]
                    let c1 = bytes[offset + 1]
                    let c2 = bytes[offset + 2]
                    let a = bytes[offset + 3]
                    let rgba: [UInt8] = isBGRA ? [c2, c1, c0, a] : [c0, c1, c2, a]
                    for channel in 0..<4 {
                        let value = rgba[channel]
                        channelMin[channel] = min(channelMin[channel], value)
                        channelMax[channel] = max(channelMax[channel], value)
                        channelSum[channel] += UInt64(value)
                        hash = (hash ^ UInt64(value)) &* 1_099_511_628_211
                    }
                    if a > 0 { alphaCovered += 1 }
                }
            }

            let pixelCount = max(1, sampleWidth * sampleHeight)
            let normalized: (UInt8) -> String = { String(format: "%.4f", Float($0) / 255.0) }
            let minString = channelMin.map(normalized).joined(separator: ",")
            let maxString = channelMax.map(normalized).joined(separator: ",")
            let meanString = channelSum.map {
                String(format: "%.4f", Float($0) / Float(pixelCount) / 255.0)
            }.joined(separator: ",")
            let alphaCoverage = String(format: "%.4f", Float(alphaCovered) / Float(pixelCount))
            let hashString = String(format: "%016llx", hash)

            capturedLogger.info("[GPUPassProbe] frame=\(capturedFrame, privacy: .public) id=\(capturedObjectId, privacy: .public) name=\(capturedObjectName, privacy: .private) stage=\(capturedStage, privacy: .public) texture=\(capturedTextureLabel, privacy: .private) format=\(capturedFormat, privacy: .public) sample=\(sampleWidth, privacy: .public)x\(sampleHeight, privacy: .public) minRGBA=\(minString, privacy: .public) maxRGBA=\(maxString, privacy: .public) meanRGBA=\(meanString, privacy: .public) alphaCoverage=\(alphaCoverage, privacy: .public) hash=\(hashString, privacy: .public)")
        }
    }

    // MARK: - Ring Buffer Management

    func allocateRingSlot(size: Int) -> Int {
        // Align to 256 bytes (Metal buffer offset alignment requirement)
        let aligned = (size + 255) & ~255
        let offset = ringBufferOffset + currentFrameOffset
        currentFrameOffset += aligned
        return offset
    }

    // MARK: - Private State

    /// These pipelines contain no wallpaper-specific state. Recompiling their
    /// Metal source synchronously for every staging renderer can stall the main
    /// actor at the end of a switch, so one immutable bundle is shared per
    /// Metal device.
    private struct SharedPipelines {
        let blit: MTLRenderPipelineState
        let additiveBlit: MTLRenderPipelineState
        let pingPongCopy: MTLRenderPipelineState
        let present: MTLRenderPipelineState
        let objectQuadComposite: MTLRenderPipelineState
        let objectQuadCompositeStraightAlpha: MTLRenderPipelineState?
        let objectQuadCompositeStraightAlphaAdditive: MTLRenderPipelineState?
        let objectQuadCompositeOverwrite: MTLRenderPipelineState?
    }

    private static var sharedPipelinesByDevice: [ObjectIdentifier: SharedPipelines] = [:]

    private static func sharedPipelines(
        for device: MTLDevice
    ) throws -> SharedPipelines {
        let key = ObjectIdentifier(device as AnyObject)
        if let cached = sharedPipelinesByDevice[key] {
            return cached
        }
        let blits = try makeBlitPipelines(device: device)
        let pipelines = SharedPipelines(
            blit: blits.over, additiveBlit: blits.additive,
            pingPongCopy: try makePingPongCopyPipeline(device: device),
            present: try makePresentPipeline(device: device),
            objectQuadComposite: try makeObjectQuadCompositePipeline(
                device: device,
                mode: .premultipliedOver
            ),
            objectQuadCompositeStraightAlpha: try? makeObjectQuadCompositePipeline(
                device: device,
                mode: .straightAlphaOver
            ),
            objectQuadCompositeStraightAlphaAdditive: try? makeObjectQuadCompositePipeline(
                device: device,
                mode: .straightAlphaAdditive
            ),
            objectQuadCompositeOverwrite: try? makeObjectQuadCompositePipeline(
                device: device,
                mode: .overwrite
            )
        )
        sharedPipelinesByDevice[key] = pipelines
        return pipelines
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let blitPipeline: MTLRenderPipelineState
    private let additiveBlitPipeline: MTLRenderPipelineState
    /// Opaque copy used inside a cropped effect's render encoder to keep the
    /// two ping-pong textures synchronized without a separate blit encoder.
    private let pingPongCopyPipeline: MTLRenderPipelineState
    /// Opaque, single-sample final presentation pipeline. This is intentionally
    /// separate from blitPipeline, whose premultiplied blending is still needed
    /// by the internal shared-FBO composite path.
    private let presentPipeline: MTLRenderPipelineState
    /// Composite pipeline used by the per-object FBO path. Takes an object's
    /// own vertex buffer (36-byte stride, local pixel coords) + an MVP uniform
    /// (scene root VP * obj.modelMatrix) and samples a source texture with
    /// translucent blend. Mirrors kde SceneImageEffectLayer.cpp:60-67 final
    /// node behavior implemented as a composite step.
    private let objectQuadCompositePipeline: MTLRenderPipelineState
    /// Straight alpha variant for colorBlendMode != 0 objects (effectpassthrough).
    /// Effect chain output is straight alpha for these objects.
    private let objectQuadCompositeStraightAlphaPipeline: MTLRenderPipelineState?
    private let objectQuadCompositeStraightAlphaAdditivePipeline: MTLRenderPipelineState?
    private let objectQuadCompositeOverwritePipeline: MTLRenderPipelineState?
    private let fboProvider: WEFBOProvider
    /// Owns the pre-particle fullFrameBuffer snapshot used by REFRACT
    /// particles. Allocated lazily on first need; zero overhead for
    /// scenes with no REFRACT particles. Released on scene teardown
    /// via `setScene(nil)`-style transitions (Property 11).
    /// _Validates: Requirements 3.1, 3.5, 3.6, 11.5 (particle-refract-shader-support)._
    private let refractSnapshotProvider: WERefractSnapshotProvider
    let samplerPool: WESamplerPool
    let ringBuffer: MTLBuffer
    private let inflightSemaphore: DispatchSemaphore
    /// Serializes delegate entry only. During an AppKit window transition the
    /// temporary background driver replaces MTKView's main-queue display-link
    /// callback; `try()` also makes a stale callback harmless at handoff.
    private let drawExecutionLock = NSLock()
    private var systemWindowTransitionDepth = 0
    private var systemWindowTransitionDriver:
        SceneWindowTransitionRenderDriver?
    private var systemWindowTransitionHandoffGeneration: UInt64 = 0
    /// Fullscreen quad for effect passes (36-byte stride, same vertex format as material passes).
    private let effectQuadVertexBuffer: MTLBuffer
    private let effectQuadIndexBuffer: MTLBuffer

    /// Deferred clear state for the current full-frame render target.
    private var fullFrameClearPending = false
    private var fullFrameClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    /// Scene-lifetime constant-color source for an audited first passthrough
    /// read. It is rendered once with the exact pending clear operation.
    private var uniformFullFrameClearTexture: MTLTexture?
    private var didLogUniformFullFrameClearSubstitution: Set<Int> = []
    /// Lazy self-write snapshot used only by final synthetic colorBlendMode
    /// passes. Kept separate from the particle REFRACT snapshot because render
    /// order may interleave images and particles within one frame.
    private var syntheticColorBlendSnapshotTexture: MTLTexture?
    private var didLogSyntheticColorBlendSnapshotRegion: Set<Int> = []

    /// Logger for diagnostic / observability output. Use logger.info / logger.debug ONLY.
    /// Never use print() — print on hot path is forbidden by workspace rules.
    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "SceneRenderer")

    /// Per-stage profiler for performance monitoring UI.
    /// Instruments material pass, effect chain, particle sim, text rasterize,
    /// and composite stages. Read by PerformanceMonitor on its timer tick.
    let stageProfiler = StageProfiler()

    private let gpuFrameTimingAccumulator = SceneGPUFrameTimingAccumulator()

    func drainGPUFrameTiming() -> (
        averageMS: Double,
        p95MS: Double,
        count: Int
    ) {
        gpuFrameTimingAccumulator.drain()
    }

    /// Monotonically increasing rendered-frame counter exposed for FPS
    /// calculation by PerformanceMonitor. Incremented once per successful
    /// draw(in:) completion (after cmd.commit). Since StageProfiler.endFrame()
    /// already tracks frameCount within its 1-second window, this property
    /// serves as a redundant source for FPS when StageProfiler is disabled.
    public private(set) var renderedFrameCount: Int = 0

    /// One-shot flag for first-frame MVP diagnostic log
    /// (object-position-misalignment-fix Step A, observability only).
    /// Set true after the first successful draw so the log emits exactly once per renderer instance.
    private var didLogFirstFrame: Bool = false

    /// Set whenever a non-nil scene is assigned and cleared only after one
    /// successfully completed presented command buffer.
    private var firstFrameCompletionPending: Bool = false

    /// REFRACT diag dedup flags (particle-refract-shader-support).
    /// Reset in setScene so each scene-load gets one summary log.
    /// _Validates: Requirements 10.2, 10.4, 11.15._
    private var didLogRefractSnapshotInfo: Bool = false
    private var didLogRefractSnapshotAllocFailure: Bool = false

    /// One-shot flag for render quality diagnostic log (rendering-quality-settings).
    /// Reset on setScene so each scene load re-emits the diagnostic.
    private var didLogRenderQualityDiag: Bool = false

    /// One-shot flag for anti-aliasing diagnostic log (rendering-quality-settings).
    /// Reset on setScene so each scene load re-emits the diagnostic.
    private var didLogAntiAliasingDiag: Bool = false

    /// Cached MSAA multisample texture (recreated on drawable size change).
    private var msaaTexture: MTLTexture?
    /// Cached MSAA blit pipeline (created lazily when msaaSampleCount > 1).
    private var msaaBlitPipeline: MTLRenderPipelineState?
    /// Sample count baked into msaaBlitPipeline.
    private var msaaBlitPipelineSampleCount: Int = 0

    /// One-shot flag for effect-pass FBO diagnostic log
    /// (effect-shader-amplitude-fix Step A, observability only).
    /// Set true after the first effect-bearing object's renderM2Object call so
    /// the log emits at most once per renderer instance — never per frame.
    private var didLogEffectFBO: Bool = false

    /// Composite key (objectId, effectId) for one-shot per-effect topology
    /// diagnostic logging. See the `[EffectFBOTopologyDiag]` block in
    /// `renderM2Object`.
    private struct EffectTopologyLogKey: Hashable {
        let objectId: Int
        let effectId: Int
    }
    private var didLogEffectTopology: Set<EffectTopologyLogKey> = []

    private struct EnergySavingROILogKey: Hashable {
        let objectId: Int
        let effectId: Int
        let passIndex: Int
    }
    private var didLogEnergySavingROI: Set<EnergySavingROILogKey> = []

    private var didLogForcedM1: Set<Int> = []

    private var didLogRedFragment: Set<Int> = []

    private var didLogRedFragmentNdc: Set<Int> = []

    private var didLogObjVisibleAtRender: Set<Int> = []

    private var didLogPingPongBDump: Set<Int> = []

    /// Once-per-(object, stage) gate for `[GPUPassProbe]` readbacks.
    /// Cleared whenever a new scene is assigned.
    private var didProbeGPUStages: Set<String> = []

    private var didLogMaterialPassDump: Set<Int> = []

    private var didLogPingPongBPostMat: Set<Int> = []

    private var didLogUserBinding: Set<Int> = []

    private var didLogUniformBufferDump: Set<Int> = []

    /// scene-user-property-visible-binding-fix Phase 1 commit 2:
    /// Once-per-id dedup set for `[VisibilityResolveDiag]` (image-object
    /// gate) — fires once per (id, setScene) at the per-frame visibility
    /// gate when `obj.visibleUserPropertyName != nil` AND
    /// `visibilityResolveDumpEnabled` is on. Cleared in setScene. Off the
    /// hot path by per-id dedup + gate flag.
    private var didLogVisibilityResolve: Set<Int> = []

    /// scene-user-property-visible-binding-fix Phase 1 commit 2 HONEST FLAG
    /// paired with image-object gate:
    /// Once-per-id dedup set for `[VisibilityResolveDiag]` (effect-level
    /// gate) — fires once per (effectId, setScene) at the effect-chain
    /// dispatch site when `effect.visibleUserPropertyName != nil` AND
    /// `visibilityResolveDumpEnabled` is on. Cleared in setScene.
    /// Distinct from `didLogVisibilityResolve` because effect ids share
    /// the int namespace with object ids and a collision would suppress
    /// one of the lines.
    private var didLogVisibilityResolveEffect: Set<Int> = []

    private var didLogColorResolve: Set<Int> = []


    private var frameCounter: Int = 0

    private var sharedFBOWriteFrameLogCount: Int = 0

    /// Phase 0 diag: lazy staging texture cache for ping-pong B GPU readback.
    /// Keyed by (width, height) of ping-pong B; .shared storageMode so
    /// getBytes works after blit. Cleared in setScene.
    private var pingPongBDumpStagingCache: [String: MTLTexture] = [:]

    public static var chainIsolationOverrideId: Int? = nil

    public static var chainForceM1Ids: Set<Int> = []

    public static var chainForceRedFragmentIds: Set<Int> = []

    /// Lazy constructed red fragment override pipeline (Round 2 diagnostic).
    /// Built on first use after `setScene` has populated metalDevice; nil
    /// when chainForceRedFragmentIds is empty (production path unaffected).
    private var redFragmentPipeline: MTLRenderPipelineState?

    public static var chainForceRedFragmentNdcIds: Set<Int> = []

    /// Lazy constructed Round 3 pipeline (NDC-scaled vertex + red fragment).
    private var redFragmentNdcPipeline: MTLRenderPipelineState?

    public static var chainSkipIds: Set<Int> = []

    public static var particleSkipIds: Set<Int> = []

    /// Phase 0 diag (scene-3219908811-effect-final-composite-blend-fix Phase 0):
    /// When non-empty, for each id in this set, the renderer dumps the center
    /// 4×4 RGBA pixels of the per-object ping-pong B (source texture passed
    /// to compositeObjectQuadToFullFrame) on first encounter, before the
    /// final composite write happens. Output via [PingPongBDumpDiag] tag.
    /// Set via launch arg `-pingPongBDumpIds <comma-separated-ids>`.
    /// Mirrors project convention decisive diagnostic via direct pixel dump.
    /// Mirrors catsout/wallpaper-scene-renderer/src/Scene/SceneImageEffectLayer.cpp:60-70
    /// (final composite step's source = ping-pong B = m_final_node->output).
    /// Default empty Set → production rendering byte-identical to baseline.
    /// Long-term retained as effect chain ping-pong B alpha diagnostic tool
    /// (mirror chainXxx flag pattern).
    ///
    /// IMPLEMENTATION NOTE: ping-pong B textures are storageMode = .private
    /// (per WEFBOProvider:83), so getBytes will fail directly. The dump
    /// path uses a staging copy fallback: lazy-create a .shared MTLTexture
    /// matching ping-pong B size, blit-copy to it, wait for completion, then
    /// readback. Performance-acceptable because dedup limits to one dump
    /// per id per setScene.
    public static var pingPongBDumpIds: Set<Int> = []

    public static var materialPassDumpIds: Set<Int> = []

    /// Object ids whose M2 material/effect/composite outputs are sampled once
    /// per scene by `[GPUPassProbe]`. Set via
    /// `-gpuProbeObjectIds <comma-separated-ids>`. Empty in production.
    public static var gpuProbeObjectIds: Set<Int> = []

    /// Earliest scene frame eligible for the one-shot GPU pass probe. Set via
    /// `-gpuProbeMinimumFrame <frame>`; defaults to the first rendered frame.
    public static var gpuProbeMinimumFrame: Int = 0

    /// Diagnostic compatibility allow-list for named-FBO multi-pass effects.
    /// The global safety guard remains on; only listed object ids execute the
    /// topology path. Set via `-multiPassEffectObjectIds <ids>`.
    public static var multiPassEffectObjectIds: Set<Int> = []

    public static var pingPongBPostMaterialDumpIds: Set<Int> = []

    public static var userBindingDumpIds: Set<Int> = []

    public static var uniformBufferDumpIds: Set<Int> = []

    public static var sharedFBOWriteTraceEnabled: Bool = false

    private var didLogChainRender: Set<Int> = []

    private var didLogChainIsolation: Set<Int> = []

    private var didLogParticleSkip: Set<Int> = []

    private var loadedScene: WELoadedScene?
    private var observedSceneStructuralGeneration: UInt64 = 0
    private var runtimeTextVertexBuffers: [Int: MTLBuffer] = [:]
    private var runtimeTextModelMatrices: [Int: simd_float4x4] = [:]
    private var runtimeTextQuadSizes: [Int: SIMD2<Float>] = [:]
    private struct ActiveVideoTextureEntry {
        let player: WEVideoTexturePlayer
        var owners: [WELoadedObject]
    }

    private static let visibleVideoTextureUpdateGatingEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableVisibleVideoTextureUpdateGating"
        )
    private var activeVideoTexturePlayers: [ActiveVideoTextureEntry] = []
    private var sceneFrameWorkloadDiagnostics = SceneFrameWorkloadDiagnostics()
    private var currentFrameWorkload = SceneFrameWorkloadObservation()
    private var userTextureCache: [String: MTLTexture] = [:]
    private var failedUserTexturePaths: Set<String> = []
    private var sceneTime = WESceneTime()
    private var frameClock = WEFrameClock()
    /// Set only for a paused → running edge and cleared by the first draw that
    /// acquires a drawable. This diagnoses resume scheduling without per-frame
    /// logging or counting the intentionally paused interval as a frame gap.
    private var resumeRequestedAtUptime: TimeInterval?

    /// One-shot diagnostic for script tick debugging (reset on setScene).
    private var didLogScriptTickDiag: Bool = false
    var ringBufferIndex: Int = 0
    private var ringBufferOffset: Int = 0
    private var currentFrameOffset: Int = 0

    private static let ringBufferSize = 4 * 1024 * 1024  // 4 MB per frame slot

    /// Global toggle for effect rendering. Re-enabled now that texture binding uses reflection.
    private static let effectsEnabledGlobally: Bool = true

    /// Same-binary A/B control. Production defaults to the certified path;
    /// launching with this argument restores full-size clear materialization.
    private static let pendingFullFrameClearSubstitutionEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disablePendingFullFrameClearSubstitution"
        )

    /// Same-binary A/B control. The compatibility path snapshots whenever a
    /// Scene contains REFRACT, including when every REFRACT consumer is hidden.
    private static let visibleRefractSnapshotGatingEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableVisibleRefractSnapshotGating"
        )

    /// Skip effects that declare multi-pass FBO topology (`fbos` / `target` /
    /// `bind` fields in effect.json — typical for shine / godrays / bloom etc).
    /// This is currently a known limitation: the renderer correctly parses the
    /// topology and routes data through named FBOs (Steps A-D of
    /// effect-multi-pass-fbo-topology-fix), but combine passes still output
    /// transparent — root cause likely in shader compilation or uniform plumbing
    /// rather than the topology system itself. See the spec's Closing Summary
    /// for details and follow-up plans.
    ///
    /// Only validated feedback, local blur and scripted screen caches opt in.
    private static let skipMultiPassEffects: Bool = true

    /// Parses a name like "g_Texture2" → 2.
    private static func textureSlotFromName(_ name: String) -> Int? {
        guard name.hasPrefix("g_Texture") else { return nil }
        let suffix = name.dropFirst("g_Texture".count)
        return Int(suffix)
    }

    private static func plannedTextureSlot(
        _ binding: WETextureBinding
    ) -> Int? {
        if WEImmutableUniformBindingPlan.isEnabled {
            return binding.logicalTextureSlot
        }
        return textureSlotFromName(binding.name)
    }

    private static func lookupBoundUniform(
        propName: String,
        metadata: WEShaderMetadataParser.WEShaderMetadata?
    ) -> String {
        guard let metadata = metadata else {
            return "(no-metadata)"
        }
        // (1) direct uniform-name match.
        if metadata.uniforms.contains(where: { $0.name == propName }) {
            return propName
        }
        // (2) material-name match.
        if let descriptor = metadata.uniforms.first(where: { $0.materialName == propName }) {
            return descriptor.name
        }
        return "(unbound)"
    }

    // MARK: - User-bound `visible` runtime resolver
    //
    // scene-user-property-visible-binding-fix Phase 1 commit 2.
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    //   UserSettingParser.cpp:111-118 — when properties.find(source) ==
    //   properties.end(), parser falls through to the static `value`.
    //   We invert the return: nil signals "store empty, fall back to
    //   static" so the caller writes
    //     resolved = resolveUserPropertyBool(name: P) ?? obj.visible
    //   (the `??` performs the linux-ref fallthrough semantics).
    //
    // `WallpaperPropertiesViewModel.toSceneSettingValue()` serializes
    // `WEPropertyValue.bool` as `WESceneSettingValue.double(b ? 1.0 : 0.0)`
    // (`WEPropertyValueConversion.swift:23`) — accept both `.bool`
    // (defensive — future code may preserve typing) and `.double != 0`
    // (the path today's UI takes). `.int != 0` covers any path that
    // synthesizes integer-typed bool overrides.

    /// Resolves a user-bound bool property at the per-frame visibility gate.
    ///
    /// Returns the runtime value from `userPropertyOverrides` if present,
    /// else `nil` so the caller falls back to the static value. Read at
    /// per-frame cadence; cost is one Dictionary subscript per user-bound
    /// object on the rendered list (typically 0–5 per scene).
    ///
    /// Mirrors linux-wallpaperengine-ref UserSettingParser.cpp:111-118.
    private func resolveUserPropertyBool(name: String) -> Bool? {
        guard let raw = userPropertyOverrides[name] else { return nil }
        switch raw {
        case .bool(let b): return b
        case .double(let d): return d != 0
        case .int(let i): return i != 0
        default: return nil
        }
    }

    /// Resolves numeric user properties used by scalar runtime fields such as
    /// object alpha. Bool/int/string-number inputs are accepted because old
    /// property stores and hand-authored scene packages use all four shapes.
    private func resolveUserPropertyFloat(name: String) -> Float? {
        guard let raw = userPropertyOverrides[name],
              let value = raw.resolvedDoubleValue,
              value.isFinite else {
            return nil
        }
        return Float(value)
    }

    // MARK: - User-bound `color` runtime resolver
    //
    // scene-color-user-binding-fix Phase 1 commit 2.
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    //   UserSettingParser.cpp:111-118 — `runtime ?? fallback` resolution
    //   semantics flat-mapped to per-frame lookup. Structurally PARALLEL
    //   to the existing resolveUserPropertyBool(name:) helper from
    //   predecessor scene-user-property-visible-binding-fix Phase 1
    //   commit 2; does NOT modify or replace it.
    //
    // `WallpaperPropertiesViewModel.toSceneSettingValue()` serializes
    // `WEPropertyValue.color(r, g, b)` as `WESceneSettingValue.string("r g b")`
    // (`WEPropertyValueConversion.swift:21`). Helper handles ONLY the
    // `.string` case; if future code preserves `.color` typing or some
    // other shape, helper returns nil and caller falls back to static
    // `obj.color` (graceful degradation).

    /// Resolves a user-bound color property at the per-frame perObjectColor4
    /// construction site.
    ///
    /// Returns the runtime value parsed via `WEVectorParser.parseVec3` if
    /// present, else `nil` so the caller falls back to the static value.
    /// Read at per-frame cadence; cost is one Dictionary subscript per
    /// user-bound color object on the rendered list (typically 0–17 per
    /// scene per predecessor `phase0-audit.md`).
    ///
    /// Mirrors linux-wallpaperengine-ref UserSettingParser.cpp:111-118.
    private func resolveUserPropertyColor(name: String) -> SIMD3<Float>? {
        guard let raw = userPropertyOverrides[name] else { return nil }
        guard case .string(let s) = raw else { return nil }
        return try? WEVectorParser.parseVec3(s)
    }

    // MARK: - Blit Pipeline

    private static let blitShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    // params: xy = uvScale, zw = uvOffset (for aspect-fill cropping)
    vertex VertexOut blit_vertex(uint vid [[vertex_id]],
                                 constant float4& params [[buffer(0)]]) {
        float2 positions[6] = {
            float2(-1, -1), float2(1, -1), float2(1, 1),
            float2(-1, -1), float2(1, 1), float2(-1, 1)
        };
        float2 texCoords[6] = {
            float2(0, 1), float2(1, 1), float2(1, 0),
            float2(0, 1), float2(1, 0), float2(0, 0)
        };
        VertexOut out;
        out.position = float4(positions[vid], 0, 1);
        // Apply aspect-fill crop: scale UVs around the center
        float2 uv = texCoords[vid];
        out.texCoord = uv * params.xy + params.zw;
        return out;
    }

    fragment float4 blit_fragment(VertexOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        return tex.sample(s, in.texCoord);
    }

    fragment float4 present_fragment(VertexOut in [[stage_in]],
                                     texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        float4 color = tex.sample(s, in.texCoord);
        return float4(color.rgb, 1.0);
    }
    """

    private static func makeBlitPipelines(device: MTLDevice) throws
        -> (over: MTLRenderPipelineState, additive: MTLRenderPipelineState) {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: blitShaderSource, options: nil)
        } catch {
            throw SceneRendererError.metalError("Blit shader compile failed: \(error.localizedDescription)")
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "blit_vertex")
        desc.fragmentFunction = library.makeFunction(name: "blit_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        // Enable blending for compositing
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        do {
            let over = try device.makeRenderPipelineState(descriptor: desc)
            // Source RGB was multiplied by alpha when rendering the material
            // over clear. Add that result once, preserving the scene underneath.
            desc.colorAttachments[0].destinationRGBBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .one
            return (over, try device.makeRenderPipelineState(descriptor: desc))
        } catch {
            throw SceneRendererError.metalError("Blit pipeline state failed: \(error.localizedDescription)")
        }
    }

    private static func makePingPongCopyPipeline(
        device: MTLDevice
    ) throws -> MTLRenderPipelineState {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: blitShaderSource, options: nil)
        } catch {
            throw SceneRendererError.metalError(
                "Ping-pong copy shader compile failed: \(error.localizedDescription)"
            )
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "blit_vertex")
        desc.fragmentFunction = library.makeFunction(name: "blit_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = false

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw SceneRendererError.metalError(
                "Ping-pong copy pipeline state failed: \(error.localizedDescription)"
            )
        }
    }

    private static func makePresentPipeline(device: MTLDevice) throws -> MTLRenderPipelineState {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: blitShaderSource, options: nil)
        } catch {
            throw SceneRendererError.metalError("Present shader compile failed: \(error.localizedDescription)")
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "blit_vertex")
        desc.fragmentFunction = library.makeFunction(name: "present_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = false

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw SceneRendererError.metalError("Present pipeline state failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Object-Quad Composite Pipeline (per-object FBO path)

    private static let objectQuadCompositeShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float3 position  [[attribute(0)]];
        float2 texCoord  [[attribute(1)]];
        float4 texCoord4 [[attribute(2)]];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    struct CompositeUniforms {
        float4x4 mvp;
    };

    // Object-quad composite: vertex is in object-local pixel coords
    // [-size/2, +size/2]; mvp is scene root VP * obj.modelMatrix
    // (origin translate). Mirrors kde-wallpaper-plugin-ref
    // SceneImageEffectLayer.cpp:60-67 (m_final_node + m_final_mesh +
    // m_final_blend) but as a composite step rather than a renamed last
    // effect pass — keeps effect-pass pipelines untouched.
    vertex VertexOut object_composite_vertex(
        VertexIn in [[stage_in]],
        constant CompositeUniforms& u [[buffer(1)]]
    ) {
        VertexOut out;
        out.position = u.mvp * float4(in.position, 1.0);
        out.texCoord = in.texCoord;
        return out;
    }

    fragment float4 object_composite_fragment(
        VertexOut in [[stage_in]],
        texture2d<float> tex [[texture(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        return tex.sample(s, in.texCoord);
    }
    """

    private static func makeObjectQuadCompositePipeline(
        device: MTLDevice,
        mode: WEEffectLayerCompositeMode
    ) throws -> MTLRenderPipelineState {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: objectQuadCompositeShaderSource, options: nil)
        } catch {
            throw SceneRendererError.metalError("Object-quad composite shader compile failed: \(error.localizedDescription)")
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "object_composite_vertex")
        desc.fragmentFunction = library.makeFunction(name: "object_composite_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        // 36-byte vertex layout matching makeQuadBuffers M2 format.
        let vd = MTLVertexDescriptor()
        // pos.xyz at offset 0
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        // texCoord.xy at offset 12
        vd.attributes[1].format = .float2
        vd.attributes[1].offset = 12
        vd.attributes[1].bufferIndex = 0
        // texCoord4.xyzw at offset 20
        vd.attributes[2].format = .float4
        vd.attributes[2].offset = 20
        vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = 36
        vd.layouts[0].stepFunction = .perVertex
        desc.vertexDescriptor = vd

        // Premultiplied translucent blend.
        //
        // The per-object ping-pong stores PREMULTIPLIED-alpha content because:
        //   1. material pass writes to ping-pong (cleared to (0,0,0,0)) using
        //      WE translucent blend (sourceRGB=SRC_ALPHA, dstRGB=ONE_MINUS_SRC_ALPHA).
        //      Result: ping-pong RGB = src.rgb * src.alpha (premultiplied).
        //   2. effect chain intermediate passes use Normal blend (ONE/ZERO
        //      overwrite), so they preserve whatever alpha semantics the
        //      previous pass produced. Premul stays premul through the chain.
        //
        // Therefore composite must use the PREMULTIPLIED over operator:
        //     result.rgb = src.rgb * 1 + dst.rgb * (1 - src.alpha)
        //                = (src.rgb_straight * src.alpha) + bg.rgb * (1 - src.alpha)
        // i.e. sourceRGB = ONE, destinationRGB = ONE_MINUS_SRC_ALPHA.
        //
        // Previous incorrect setting (sourceRGB = SRC_ALPHA) produced a
        // double-multiply on the source: (src.rgb*src.alpha) * src.alpha,
        // which dimmed semi-transparent edge pixels (alpha=0.5 became
        // 0.25-mixed instead of 0.5-mixed) — visible as a gray/dark seam
        // at every quad edge wherever the source texture had an
        // anti-aliased alpha transition.
        //
        // Identified via effect-quad-edge-seam-fix Step A.5: with
        // effectsEnabledGlobally = false (no effect chain), the
        // compositeToFullFrame fallback path uses blitPipeline whose
        // blend is (.one, .oneMinusSourceAlpha) = premultiplied — and
        // for hair (id=67) the seam disappeared. With effects on, the
        // per-object FBO path used (.sourceAlpha, .oneMinusSourceAlpha)
        // = double-mul. Aligning composite with premul fixes this.
        //
        // Mirrors catsout/wallpaper-scene-renderer/src/Scene/SceneImageEffectLayer.cpp:65-70
        // semantics: m_final_blend uses imgBlendMode (translucent), but
        // ping-pong content semantics there are STRAIGHT (kde overrides
        // material to Normal in WPSceneParser.cpp:697-699). We preserve
        // our premultiplied ping-pong semantics and adjust composite
        // accordingly — equivalent under "over" operator.
        switch mode {
        case .premultipliedOver:
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .straightAlphaOver:
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .straightAlphaAdditive:
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationRGBBlendFactor = .one
            desc.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationAlphaBlendFactor = .one
        case .overwrite:
            desc.colorAttachments[0].isBlendingEnabled = false
        }

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw SceneRendererError.metalError("Object-quad composite pipeline state failed: \(error.localizedDescription)")
        }
    }

    // MARK: - MSAA Support (rendering-quality-settings Task 6)

    /// Resolves the effective MSAA sample count by checking device support.
    /// Falls back to the highest supported count below the requested value.
    /// Validates: Requirements 5.9
    private func resolvedMSAASampleCount() -> Int {
        var count = msaaSampleCount
        while count > 1 {
            if device.supportsTextureSampleCount(count) {
                return count
            }
            count /= 2
        }
        return 1
    }

    /// Creates an MSAA render pass descriptor for the final blit to drawable.
    /// Returns nil if MSAA texture creation fails.
    /// Validates: Requirements 5.5, 5.6
    private func makeMSAARenderPassDescriptor(drawable: any CAMetalDrawable, view: MTKView) -> MTLRenderPassDescriptor? {
        let effectiveCount = resolvedMSAASampleCount()
        guard effectiveCount > 1 else { return nil }

        let drawableW = Int(view.drawableSize.width)
        let drawableH = Int(view.drawableSize.height)

        // Recreate MSAA texture if size or sample count changed
        if msaaTexture == nil
            || msaaTexture!.width != drawableW
            || msaaTexture!.height != drawableH
            || msaaTexture!.sampleCount != effectiveCount {
            let desc = MTLTextureDescriptor()
            desc.textureType = .type2DMultisample
            desc.pixelFormat = .bgra8Unorm
            desc.width = drawableW
            desc.height = drawableH
            desc.sampleCount = effectiveCount
            desc.usage = [.renderTarget]
            // This attachment is cleared, rendered, and immediately resolved;
            // it is never sampled or blitted. Apple TBDR GPUs can therefore
            // keep it on-chip instead of allocating a large persistent backing.
            desc.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
            msaaTexture = device.makeTexture(descriptor: desc)

        }

        guard let msaaTex = msaaTexture else { return nil }

        // Render-pipeline sample count must exactly match the attachment.
        // Rebuild when the user switches e.g. x8 → x4; reusing the x8
        // pipeline with a x4 texture makes the render pass invalid.
        if msaaBlitPipeline == nil
            || msaaBlitPipelineSampleCount != effectiveCount {
            guard let pipeline = try? Self.makeMSAABlitPipeline(
                device: device,
                sampleCount: effectiveCount
            ) else {
                msaaBlitPipeline = nil
                msaaBlitPipelineSampleCount = 0
                return nil
            }
            msaaBlitPipeline = pipeline
            msaaBlitPipelineSampleCount = effectiveCount
        }

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = msaaTex
        passDesc.colorAttachments[0].resolveTexture = drawable.texture
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        passDesc.colorAttachments[0].storeAction = .multisampleResolve
        return passDesc
    }

    /// Creates a blit pipeline configured for MSAA rendering.
    private static func makeMSAABlitPipeline(device: MTLDevice, sampleCount: Int) throws -> MTLRenderPipelineState {
        let library = try device.makeLibrary(source: blitShaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "blit_vertex")
        desc.fragmentFunction = library.makeFunction(name: "blit_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.sampleCount = sampleCount

        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        return try device.makeRenderPipelineState(descriptor: desc)
    }
}
