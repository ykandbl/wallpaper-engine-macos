//
//  SceneLoader.swift
//  Wallpaper Engine for macOS
//
//  Orchestrates loading a Wallpaper Engine scene wallpaper into
//  GPU-ready resources. M2 loads real WE shaders with combo-aware
//  compilation, uniform buffer layout discovery, and effect chains.
//  Falls back to M1 built-in shader on failure (Tier 3).
//
//  Validates: Requirements 6.1, 6.2, 6.3, 6.4, 6.5, 6.6, 8.1-8.6, 9.1-9.6
//

import Foundation
import Metal
import simd
import os.log
import CryptoKit
import CoreGraphics
import ImageIO

public final class SceneLoader {
    private(set) var diagnostics = SceneDiagnostics()
    private var diagnosticObjectID: Int?

    // MARK: - Public

    /// Texture downsample factor from quality settings. Set during load().
    /// Used by texture upload calls throughout the loading pipeline.
    private var textureDownsampleFactor: Float = 1.0
    // Reset on every load, including when the same loader is reused.
    private var inspectSparseLayers = false

    /// Scene-local cache for video-backed texture assets. Wallpaper Engine
    /// scenes may reference the same video texture from multiple objects; a
    /// single player is sufficient because all references share the same
    /// scene playback clock and texture contents.
    private var videoTexturePlayersByAssetPath: [String: WEVideoTexturePlayer] = [:]

    /// Same-binary A/B escape hatch used by the installed-scene benchmark.
    private static let sharedSceneVideoTexturePlayersEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableSharedSceneVideoTexturePlayers"
        )

    public struct Progress {
        public let phase: String
        public let current: Int
        public let total: Int
    }

    /// Loads a scene wallpaper into GPU-ready resources.
    func load(
        wallpaperURL: URL,
        engineAssetsURL: URL?,
        device: MTLDevice,
        qualityConfig: SceneQualityConfig = SceneQualityConfig(),
        diagnostics: SceneDiagnostics = SceneDiagnostics(),
        isCancelled: @escaping () -> Bool = { false },
        progress: @escaping (Progress) -> Void
    ) throws -> WELoadedScene {
        let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "SceneLoader")
        self.diagnostics = diagnostics
        diagnosticObjectID = nil
        let checkCancellation = {
            if isCancelled() { throw CancellationError() }
        }

        // Never share a playback timeline across scene loads, including when
        // a loader instance is reused during live wallpaper handoff.
        videoTexturePlayersByAssetPath.removeAll(keepingCapacity: true)

        // Store texture downsample factor for use by texture upload calls.
        self.textureDownsampleFactor = qualityConfig.textureResolution.downsampleFactor
        inspectSparseLayers = WESparseLayerPolicy.isEnabled(for: qualityConfig.sceneOptimizationMode)
        try checkCancellation()

        // 1. Open content reader
        let reader = try WEContentReaderFactory.makeReader(for: wallpaperURL)
        let resolver = AssetResolver(wallpaperReader: reader, engineAssetsURL: engineAssetsURL)

        // 2. Parse scene.json
        guard reader.contains("scene.json") else {
            throw SceneRendererError.sceneParseError("scene.json not found in package")
        }
        let sceneData = try reader.read("scene.json")
        try checkCancellation()
        let scene: WEScene
        do {
            scene = try JSONDecoder().decode(WEScene.self, from: sceneData)
        } catch {
            // Log full error for debugging — DecodingError contains rich path info.
            logger.error("scene.json decode failed: \(String(describing: error))")
            throw SceneRendererError.sceneParseError(String(describing: error))
        }

        let projection = scene.general.orthogonalprojection ?? WEOrthoProjection(width: 1920, height: 1080)

        // === DIAGNOSTIC LOGGING (object-position-misalignment-fix Step A, observability only) ===
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Wallpapers/CScene.cpp:38-67
        // auto orthogonal projection. Computed locally here for hypothesis-analysis logging only;
        // the `projection` value used by makeQuadBuffers / makeM1QuadBuffers is unchanged.
        // DO NOT inline into rendering decisions — this is the H1 evidence-gathering gate.
        let wasAutoProjection = (scene.general.orthogonalprojection == nil)
        var refMaxExtent = SIMD2<Float>(0.0, 0.0)
        for obj in scene.objects {
            // Mirrors CScene.cpp:42-44 — only image objects participate in extent.
            guard obj.image != nil else { continue }
            // Mirrors CScene.cpp:50-51 — origin (vec3) and image->size / 2.0f.
            let origin = obj.origin
            let halfSize = obj.size / 2.0
            // Mirrors CScene.cpp:55-56 — glm::abs + glm::max per axis.
            refMaxExtent.x = max(refMaxExtent.x, abs(origin.x) + halfSize.x)
            refMaxExtent.y = max(refMaxExtent.y, abs(origin.y) + halfSize.y)
        }
        // Mirrors CScene.cpp:59-66 — 2x extent if non-zero, else screen fallback.
        let refAutoProjection = SIMD2<Float>(refMaxExtent.x * 2.0, refMaxExtent.y * 2.0)
        logger.info("[ObjPosDiag] scene projection: width=\(projection.width, privacy: .public) height=\(projection.height, privacy: .public) wasAutoProjection=\(wasAutoProjection, privacy: .public) refAutoProjection=(\(refAutoProjection.x, privacy: .public), \(refAutoProjection.y, privacy: .public)) imageObjectCount=\(scene.objects.filter { $0.image != nil }.count, privacy: .public)")
        // === END DIAGNOSTIC LOGGING ===

        // 3. Build the M1 built-in pipeline (Tier 3 fallback)
        let fallbackPipeline = try Self.makeBuiltInPipeline(device: device)
        let textPipeline = try Self.makeBuiltInTextPipeline(device: device)

        // 4. Create shader transpiler
        let cacheURL = Self.shaderCacheURL()
        let transpiler = ShaderTranspiler(
            device: device, cacheURL: cacheURL,
            lighting: WPEShaderPreprocessor.pointLighting(in: scene)
        )

        // 4.5 Parent origin accumulation pass.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CImage.cpp:36-39
        // (single-layer origin += parent.origin) and extends to recursive
        // multi-layer per its `// TODO: PROPERLY SUPPORT PARENTS, FOR NOW
        // THIS SHOULD BE ENOUGH` note. Applied here at data-load time so
        // the renderer remains hierarchy-unaware.
        // §4.4 (data-layer accumulation) + §5 Algorithm 1.
        let scriptModels = sceneData.range(of: Data("createModelData".utf8)) != nil
        var sceneObjects = scene.objects
        do {
            // The built-in fullscreen filter has no authored quad. Supply the
            // same geometry to initial loading and later script hierarchy rebuilds.
            let extent = SIMD2<Float>(Float(projection.width), Float(projection.height))
            for i in sceneObjects.indices where sceneObjects[i].size == .zero
                && sceneObjects[i].image?.lowercased() == "models/util/fullscreenlayer.json" {
                if !scriptModels {
                    guard let effects = sceneObjects[i].effects, effects.count == 1,
                          let file = effects[0].file, let data = try? resolver.read(file),
                          let filter = try? JSONDecoder().decode(WEEffectDocument.self, from: data),
                          filter.supportsLocalBlur(fullscreenInput: true) || filter.isDirectFilter else { continue }
                }
                sceneObjects[i].size = extent
                sceneObjects[i].origin = SIMD3(extent.x / 2, extent.y / 2, sceneObjects[i].origin.z)
            }
        }
        let resolved = SceneObjectParentResolver.resolve(objects: sceneObjects)
        let resolvedObjects = resolved.objects
        let resolvedModelMatricesByID = resolved.modelMatricesByID
        // Transform and visibility ancestry are deliberately resolved by
        // separate graph passes: payload-free group nodes and non-image
        // parents still contribute visibility even when they do not affect the
        // image-only transform resolver.
        let effectiveVisibilityByID = WEEffectiveVisibilityResolver.resolve(
            objects: resolvedObjects
        )

        // 5. Load image objects
        // A controller can address other layers by name, including initially
        // invisible layers. Keep ordinary scenes on the static fast path.
        let scriptedBones = ScriptTransformer.boneAPINames.contains {
            sceneData.range(of: Data($0.utf8)) != nil
        }
        let cutoutAnchors = SceneObjectParentResolver.cutoutAnchors(in: sceneObjects)
        let imageObjects = resolvedObjects.filter { $0.image != nil }
        let compositeSources = WEEffectDocument.compositeSourceIDs(in: imageObjects) { file in
            guard let data = try? resolver.read(file),
                  let graph = try? JSONDecoder().decode(WEEffectDocument.self, from: data) else { return false }
            return graph.supportsRetainedComposite
        }
        let total = imageObjects.count
        var loadedObjects: [WELoadedObject] = []

        for (idx, obj) in imageObjects.enumerated() {
            try checkCancellation()
            progress(Progress(phase: "loading_object", current: idx, total: total))

            // Skip image objects whose visibility is statically false at
            // load time AND whose visibility cannot be toggled at runtime
            // via user property override. The renderer's visibility gate
            // (SceneRenderer.swift:705 `guard resolvedVisible else { continue }`)
            // would never render them anyway, so the loader-side cost
            // (material pass + effect chain + texture upload + Metal
            // pipeline state creation) is pure waste.
            //
            // for full diagnostic data.
            let effectiveVisibility = effectiveVisibilityByID[obj.id]
                ?? WEEffectiveVisibility(rules: [obj.visibilityRule])
            if !compositeSources.contains(obj.id) && !scriptedBones && !scriptModels && Self.shouldSkipImageObjectLoad(
                obj,
                effectiveVisibility: effectiveVisibility
            ) {
                continue
            }

            do {
                diagnosticObjectID = obj.id
                defer { diagnosticObjectID = nil }
                let loaded = try loadImageObject(
                    obj, resolver: resolver, device: device,
                    projection: projection, transpiler: transpiler,
                    fallbackPipeline: fallbackPipeline, logger: logger,
                    effectiveVisibility: effectiveVisibility,
                    scriptedBones: scriptedBones,
                    attachedCutout: cutoutAnchors[obj.id] != nil,
                    resolvedModelMatrix: resolvedModelMatricesByID[obj.id]
                )
                loadedObjects.append(loaded)
            } catch {
                diagnostics.record(.imageLayer, object: obj.id, reason: .classify(error))
                logger.warning("Failed to load object \(obj.id) '\(obj.name ?? "")': \(error.localizedDescription)")
                logger.info("[ObjLoadFilter] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" loadResult=failed(error=\(error.localizedDescription, privacy: .private)) skipReason=\"\(error.localizedDescription, privacy: .private)\"")
                continue
            }
        }

        progress(Progress(phase: "complete", current: total, total: total))

        // 5.5 Load text objects
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp
        // Text objects have text field in extras, no image/particle field.
        let textObjects = resolvedObjects.filter {
            $0.image == nil && $0.particle == nil && $0.extras["text"] != nil
        }
        var pendingScriptedTextStates: [PendingScriptedTextState] = []
        for obj in textObjects {
            try checkCancellation()
            let effectiveVisibility = effectiveVisibilityByID[obj.id]
                ?? WEEffectiveVisibility(rules: [obj.visibilityRule])
            guard !effectiveVisibility.isPermanentlyHidden else { continue }
            do {
                let (loaded, pendingScriptState) = try loadTextObject(
                    obj, resolver: resolver, device: device,
                    projection: projection, textPipeline: textPipeline,
                    logger: logger,
                    effectiveVisibility: effectiveVisibility
                )
                loadedObjects.append(loaded)
                if let state = pendingScriptState {
                    pendingScriptedTextStates.append(state)
                }
            } catch {
                diagnostics.record(.textLayer, object: obj.id, reason: .classify(error))
                logger.warning("[TextObjDiag] Failed to load text object \(obj.id) '\(obj.name ?? "", privacy: .private)': \(error.localizedDescription, privacy: .private)")
            }
        }

        // Render order follows scene.json array order (not sorted by id).
        // This matches KDE ref WPSceneParser which processes objects in JSON order.
        let sortedObjects = loadedObjects

        // 6. Load particle systems
        try checkCancellation()
        let (particleSystems, particleStats, eventFollowLinkRecords) = loadParticleSystems(
            objects: resolvedObjects,
            resolver: resolver,
            device: device,
            projection: projection,
            transpiler: transpiler,
            particleQuality: qualityConfig.particleQuality,
            effectiveVisibilityByID: effectiveVisibilityByID,
            logger: logger
        )

        // 6b. Wire eventfollow children to their parent systems. Runs
        // exactly once per scene load, after all particle systems exist
        // and before render starts. Failed links degrade to static
        // semantics (L4 fallback per particle-eventfollow-children R9).
        // _Validates: Requirements 1.4 (particle-eventfollow-children)._
        linkParticleEventFollowChildren(
            systems: particleSystems,
            records: eventFollowLinkRecords,
            logger: logger
        )
        try checkCancellation()

        // Propagate scene camera params for perspective particle rendering.
        // Built-in WE preview scenes may author `perspectiveoverridefov` for
        // the particle perspective camera independently of the regular scene
        // FOV; otherwise the general FOV is the correct fallback.
        let particlePerspectiveFOV = scene.general.extras["perspectiveoverridefov"]?.asFloat()
            ?? scene.general.fov
        for ps in particleSystems {
            ps.sceneFOV = particlePerspectiveFOV
            ps.sceneNearZ = scene.general.nearz
            ps.sceneFarZ = scene.general.farz
        }

        // 7. Build unified render order
        let renderOrder = Self.buildRenderOrder(
            imageObjects: sortedObjects,
            particleSystems: particleSystems,
            sceneObjectOrder: resolvedObjects
        )

        // 8. Parse camera parallax settings from general extras
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/WallpaperParser.cpp:54-58.
        let parallaxSettings = Self.parseParallaxSettings(from: scene.general.extras)

        // 9. Extract sound object descriptors for audio playback.
        // Mirrors catsout/wallpaper-scene-renderer/src/WPSoundParser.cpp:20-35
        // (WPSoundParser::Parse iterates sound objects and creates WPSoundStream per object).
        let soundDescriptors: [SoundObjectDescriptor] = resolvedObjects.compactMap { obj in
            guard let descriptor = SoundObjectDescriptor(from: obj) else { return nil }
            logger.info("[SoundObjDiag] id=\(descriptor.objectId) name=\"\(descriptor.objectName ?? "", privacy: .private)\" files=\(descriptor.soundFiles.count) mode=\(descriptor.playbackMode.rawValue, privacy: .private) startSilent=\(descriptor.startSilent) volume=\(descriptor.volume)")
            return descriptor
        }

        let loadedScene = WELoadedScene(
            camera: scene.camera,
            projection: projection,
            clearColor: scene.general.clearenabled ? scene.general.clearcolor : SIMD3<Float>(0, 0, 0),
            fov: scene.general.fov,
            nearz: scene.general.nearz,
            farz: scene.general.farz,
            objects: sortedObjects,
            sceneObjects: sceneObjects,
            particleSystems: particleSystems,
            renderOrder: renderOrder,
            particleStats: particleStats,
            parallaxSettings: parallaxSettings,
            generalSettings: scene.general.extras
        )
        loadedScene.diagnostics = diagnostics
        loadedScene.compositeSources = compositeSources
        if scene.general.orthogonalprojection == nil, scene.objects.contains(where: {
            $0.extras["model"]?.resolvedStringValue?.lowercased().hasSuffix(".mdl") == true
        }) {
            do {
                loadedScene.perspective = try ScenePerspectivePass(
                    scene: scene, device: device, resolver: resolver,
                    downsample: textureDownsampleFactor, diagnostics: diagnostics
                )
            } catch {
                diagnostics.record(.material)
            }
        }
        loadedScene.soundDescriptors = soundDescriptors
        loadedScene.contentReader = reader
        loadedScene.pendingScriptedTextStates = pendingScriptedTextStates
        loadedScene.textureDownsampleFactor = textureDownsampleFactor
        loadedScene.particleQualityMultiplier = Self.qualityMultiplier(for: qualityConfig.particleQuality)
        loadedScene.usesScriptModels = scriptModels
        var meshMaterials: [String: [WELoadedMaterialPass]] = [:]
        loadedScene.dynamicModelLoader = { [self] obj, stride in
            guard let path = obj.image, path.hasPrefix("materials/"), path.hasSuffix(".json"),
                  !path.contains(".."), !path.contains("\\"), stride == 8 || stride == 12 else {
                throw SceneRendererError.sceneParseError("Invalid model material or vertex stream")
            }
            let key = "\(stride):" + path
            if meshMaterials[key] == nil {
                let document = try JSONDecoder().decode(WEMaterialDocument.self, from: resolver.read(path))
                meshMaterials[key] = try document.passes.map {
                    try self.loadSingleMaterialPass(pass: $0, resolver: resolver, device: device,
                        transpiler: transpiler, logger: logger, meshStride: stride)
                }
            }
            guard let passes = meshMaterials[key], let first = passes.first else {
                throw SceneRendererError.sceneParseError("Empty model material")
            }
            let (vb, ib) = self.makeQuadBuffers(device: device, obj: obj, projection: projection)
            let model = WELoadedObject(id: obj.id, name: obj.name,
                modelMatrix: WESceneTransform.modelMatrix(origin: obj.origin, scale: obj.scale, angles: obj.angles),
                baseOrigin: obj.origin, baseScale: obj.scale, baseAngles: obj.angles,
                vertexBuffer: vb, indexBuffer: ib, materialIndexCount: 0,
                alpha: obj.alpha, visible: obj.visible, layerWidth: obj.size.x, objectSize: obj.size,
                color: obj.color, materialPasses: passes, blendMode: first.blendMode)
            model.scriptMeshStride = stride
            return model
        }
        loadedScene.dynamicTextLoader = { [self] obj in
            try self.loadTextObject(obj, resolver: resolver, device: device, projection: projection,
                textPipeline: textPipeline, logger: logger,
                effectiveVisibility: WEEffectiveVisibility(rules: [obj.visibilityRule])).0
        }
        loadedScene.dynamicImageObjectLoader = { [self] dynamicObj in
            try self.loadImageObject(
                dynamicObj,
                resolver: resolver,
                device: device,
                projection: projection,
                transpiler: transpiler,
                fallbackPipeline: fallbackPipeline,
                logger: logger,
                effectiveVisibility: WEEffectiveVisibility(rules: [dynamicObj.visibilityRule]),
                scriptedBones: scriptedBones,
                resolvedModelMatrix: nil
            )
        }

        // 10. Parse supportsaudioprocessing from project.json.
        // The flag lives in project.json under "general.supportsaudioprocessing".
        // project.json is at the wallpaper FOLDER level (not inside scene.pkg),
        // so we read it directly from the filesystem using wallpaperURL.
        // Default false if project.json is absent or the field is missing.
        let projectJsonURL = wallpaperURL.appendingPathComponent("project.json")
        if let projectData = try? Data(contentsOf: projectJsonURL),
           let projectJSON = try? JSONSerialization.jsonObject(with: projectData) as? [String: Any],
           let general = projectJSON["general"] as? [String: Any] {
            if let supportsAudio = general["supportsaudioprocessing"] as? Bool {
                loadedScene.supportsAudioProcessing = supportsAudio
                logger.info("[AudioVisDiag] supportsaudioprocessing=\(supportsAudio)")
            }
            // Also available to the headless renderer, without the property panel.
            loadedScene.scriptUserProperties = WEPropertyParser.parse(projectData: projectData)
        }

        try checkCancellation()
        return loadedScene
    }

    // MARK: - Private: load single image object

    private func loadImageObject(
        _ obj: WESceneObject,
        resolver: AssetResolver,
        device: MTLDevice,
        projection: WEOrthoProjection,
        transpiler: ShaderTranspiler,
        fallbackPipeline: MTLRenderPipelineState,
        logger: Logger,
        effectiveVisibility: WEEffectiveVisibility,
        scriptedBones: Bool,
        attachedCutout: Bool = false,
        resolvedModelMatrix: simd_float4x4? = nil
    ) throws -> WELoadedObject {
        logger.info("[ObjVisibleDiag] (loader) id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" visible=\(obj.visible, privacy: .public)")
        logger.info("[ObjAlphaDiag] (loader) id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" alpha=\(obj.alpha, privacy: .public)")
        // === END Phase 0 diagnostic logging (loader entry) ===

        guard let modelPath = obj.image else {
            throw SceneRendererError.assetNotFound("object \(obj.id) has no image path")
        }

        // 1. Load model JSON → material JSON
        let modelData = try resolver.read(modelPath)
        let model = try JSONDecoder().decode(WEModelDocument.self, from: modelData)
        let matData = try resolver.read(model.material)
        let material = try JSONDecoder().decode(WEMaterialDocument.self, from: matData)

        let isPassthroughLayer = WEPassthroughLayerRenderPolicy.isPassthroughLayer(
            modelPassthrough: model.passthrough ?? false,
            imagePath: obj.image
        )
        let copyBackground = WEPassthroughLayerRenderPolicy.copyBackground(
            fromObjectExtras: obj.extras
        )
        let hasEffectLayer = !(obj.effects ?? []).isEmpty
            || obj.colorBlendMode != 0
        let materialComboOverrides: [String: Int]
        if let clearAlpha = WEPassthroughLayerRenderPolicy.clearAlphaComboOverride(
            isPassthroughLayer: isPassthroughLayer,
            copyBackground: copyBackground
        ) {
            materialComboOverrides = ["CLEARALPHA": clearAlpha]
        } else {
            materialComboOverrides = [:]
        }
        guard !material.passes.isEmpty else {
            throw SceneRendererError.sceneParseError("material has no passes: \(model.material)")
        }

        // 1.5 Parse parallaxDepth from scene object extras and fullscreen from model.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/ObjectParser.cpp:244.
        let parallaxDepth: SIMD2<Float>
        if let pdVal = obj.extras["parallaxdepth"] ?? obj.extras["parallaxDepth"] {
            parallaxDepth = Self.parseVec2FromSettingValue(pdVal) ?? .zero
        } else {
            parallaxDepth = .zero
        }
        let fullscreen = model.fullscreen ?? false
        // layerWidth = object size.x (texture/model width in pixels, used as parallax scale factor).
        // Mirrors CImage.cpp:561 — this->getSize().x
        let layerWidth = obj.size.x

        // 2. Build vertex/index buffers. Puppet layers store an atlas plus an
        // MDLV mesh; drawing that atlas as a quad exposes disconnected body
        // parts. The M2 effect path now renders base geometry into an object-
        // local FBO, so the same mesh is valid with or without an effect chain.
        let (effectCompositeVertexBuffer, effectCompositeIndexBuffer) = makeQuadBuffers(
            device: device, obj: obj, projection: projection
        )
        var vertexBuffer = effectCompositeVertexBuffer
        var indexBuffer = effectCompositeIndexBuffer
        var materialIndexCount = 6
        var puppetAnimator: WEPuppetAnimator?
        var puppetBindAttachmentTranslations: [String: SIMD3<Float>] = [:]
        var puppetVertexBuffers: [MTLBuffer] = []
        var puppetMesh: WEPuppetStaticMesh?
        if let puppetPath = model.puppet, obj.colorBlendMode == 0 {
            do {
                let puppetData = try resolver.read(puppetPath)
                let mesh = try WEPuppetStaticMeshParser.parse(puppetData)
                puppetMesh = mesh
                if let rig = mesh.rig {
                    puppetBindAttachmentTranslations = WEPuppetAttachmentPose
                        .bindTranslations(for: rig)
                }
                let animationLayers = obj.animationLayers ?? []
                var animationFailure: Error?
                if !animationLayers.isEmpty || (scriptedBones && mesh.rig != nil) {
                    do {
                        puppetAnimator = try WEPuppetAnimator(
                            mesh: mesh,
                            layers: animationLayers, scriptDriven: scriptedBones
                        )
                    } catch {
                        if !animationLayers.isEmpty { diagnostics.record(.puppetMotion, object: obj.id) }
                        animationFailure = error
                    }
                }
                let (meshVertexBuffers, meshIndexBuffer) = makePuppetStaticMeshBuffers(
                    device: device,
                    mesh: mesh,
                    bufferCount: puppetAnimator == nil ? 1 : 3
                )
                vertexBuffer = meshVertexBuffers[0]
                indexBuffer = meshIndexBuffer
                if puppetAnimator != nil {
                    puppetVertexBuffers = meshVertexBuffers
                }
                materialIndexCount = mesh.indices.count
                logger.info("[PuppetStaticMeshDiag] objId=\(obj.id, privacy: .public) path=\(puppetPath, privacy: .private) vertices=\(mesh.vertices.count, privacy: .public) indices=\(mesh.indices.count, privacy: .public) result=loaded")
                let availableAnimationIDs = mesh.rig?.animations.map(\.id).sorted() ?? []
                let selectedAnimationIDs = animationLayers.compactMap {
                    $0.resolvedAnimationID()
                }
                if let animator = puppetAnimator {
                    logger.info("[PuppetAnimationDiag] objId=\(obj.id, privacy: .public) path=\(puppetPath, privacy: .private) bones=\(animator.boneCount, privacy: .public) availableAnimations=\(String(describing: availableAnimationIDs), privacy: .public) selectedAnimations=\(String(describing: selectedAnimationIDs), privacy: .public) result=active")
                } else {
                    let reason = animationFailure.map(String.init(describing:))
                        ?? mesh.rigIssue.map(String.init(describing:))
                        ?? (animationLayers.isEmpty ? "noAnimationLayers" : "missingRig")
                    logger.info("[PuppetAnimationDiag] objId=\(obj.id, privacy: .public) path=\(puppetPath, privacy: .private) bones=\(mesh.rig?.bones.count ?? 0, privacy: .public) availableAnimations=\(String(describing: availableAnimationIDs), privacy: .public) selectedAnimations=\(String(describing: selectedAnimationIDs), privacy: .public) result=staticFallback reason=\(reason, privacy: .public)")
                }
            } catch {
                diagnostics.record(.puppetMesh, object: obj.id)
                logger.error("[PuppetStaticMeshDiag] objId=\(obj.id, privacy: .public) path=\(puppetPath, privacy: .private) result=quadFallback error=\(String(describing: error), privacy: .private)")
            }
        } else if let puppetPath = model.puppet {
            logger.info("[PuppetStaticMeshDiag] objId=\(obj.id, privacy: .public) path=\(puppetPath, privacy: .private) result=quadFallback reason=colorBlend")
        }

        // === DIAGNOSTIC LOGGING (object-position-misalignment-fix Step A, observability only) ===
        // One-shot log per image object at load boundary. After Step B+C+D, the
        // NDC corners are produced by `kde-style VP * model * vertex_local` —
        // mirror that same flow here for the diagnostic so the log keeps producing
        // matching evidence post-fix.
        // Mirrors catsout/wallpaper-scene-renderer/src/Utils/include/Utils/Eigen.h:29-44 Ortho.
        let diagProjW = Float(projection.width)
        let diagProjH = Float(projection.height)
        let diagAlignment: String = {
            if let v = obj.extras["alignment"], case .string(let s) = v { return s }
            return "(none)"
        }()
        // kde local-space corners and ortho-projected NDC for the BL/TR corners.
        // BL_local = (-w/2, -h/2), TR_local = (+w/2, +h/2)
        // After translate by origin: BL_world = (origin.x - w/2, origin.y - h/2)
        // After ortho centered on (projW/2, projH/2): NDC = 2 * (world - center) / (projW, projH)
        let diagBL_x = 2 * (obj.origin.x - obj.size.x / 2 - diagProjW / 2) / diagProjW
        let diagBL_y = 2 * (obj.origin.y - obj.size.y / 2 - diagProjH / 2) / diagProjH
        let diagTR_x = 2 * (obj.origin.x + obj.size.x / 2 - diagProjW / 2) / diagProjW
        let diagTR_y = 2 * (obj.origin.y + obj.size.y / 2 - diagProjH / 2) / diagProjH
        logger.info("[ObjPosDiag] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) origin=(\(obj.origin.x, privacy: .public), \(obj.origin.y, privacy: .public), \(obj.origin.z, privacy: .public)) size=(\(obj.size.x, privacy: .public), \(obj.size.y, privacy: .public)) fullscreen=\(model.fullscreen ?? false, privacy: .public) alignment=\(diagAlignment, privacy: .public) parallaxDepth=(\(parallaxDepth.x, privacy: .public), \(parallaxDepth.y, privacy: .public)) ndc_BL=(\(diagBL_x, privacy: .public), \(diagBL_y, privacy: .public)) ndc_TR=(\(diagTR_x, privacy: .public), \(diagTR_y, privacy: .public))")
        // === END DIAGNOSTIC LOGGING ===

        // 3. Compute model matrix
        let modelMatrix = resolvedModelMatrix ?? Self.computeModelMatrix(obj: obj)

        // A transparent texel from one cutout must not erase an earlier
        // part of the same puppet before the effect chain samples the image.
        let materialBlendModeOverride = WEPassthroughLayerRenderPolicy.materialBlendModeOverride(
            isPassthroughLayer: isPassthroughLayer,
            copyBackground: copyBackground,
            hasEffectLayer: hasEffectLayer,
            layeredPuppet: material.passes.count == 1
                && WEBlendMode(from: material.passes[0].blending) == .translucent
                && (puppetMesh?.indexRanges.count ?? 0) > 1
                && puppetMesh?.clippingMasks.isEmpty == true
        )

        // 4. Try M2 material pass loading
        var materialPasses: [WELoadedMaterialPass] = []
        var fallbackTextures: [MTLTexture] = []
        var useFallback = false
        var puppetIndexRanges: [WEPuppetIndexRange] = []
        var puppetClippedMaterialPasses: [WELoadedMaterialPass] = []
        var puppetClippingMasks: [WELoadedPuppetClippingMask] = []

        // Some vertex shaders read bones as control channels in addition to
        // ordinary weighted skinning. Keep those reads in the vertex shader;
        // the existing CPU skinning path cannot reproduce arbitrary shader math.
        var skinInput: MTLBuffer?
        let needsAlpha = puppetAnimator?.skinAlpha.isEmpty == false
        var boundAlpha = false
        // Prefer the material's own weighted vertex alpha. If this variant
        // fails, still try the original scripted palette before CPU fallback.
        for useAlpha in needsAlpha ? [true, false] : [false] {
            guard skinInput == nil, useAlpha || scriptedBones, transpiler.toolsAvailable,
                  let mesh = puppetMesh, let animator = puppetAnimator, mesh.clippingMasks.isEmpty,
                  material.passes.count == 1, let pass = material.passes.first,
                  let source = try? resolver.read("shaders/\(pass.shader).vert") else { break }
            let vertexSource = String(decoding: source, as: UTF8.self)
            if useAlpha {
                guard vertexSource.contains("g_BonesAlpha"),
                      let fragment = try? resolver.read("shaders/\(pass.shader).frag"),
                      String(decoding: fragment, as: UTF8.self).contains("SKINNING_ALPHA") else { continue }
            } else if !WEScriptSkinPolicy.readsBoneChannels(vertexSource) {
                break
            }
            var combos = materialComboOverrides
            combos["SKINNING"] = 1
            combos["BONECOUNT"] = animator.boneCount
            if useAlpha { combos["SKINNING_ALPHA"] = 1 }
            do {
                let variant = try loadSingleMaterialPass(
                    pass: pass, resolver: resolver, device: device, transpiler: transpiler,
                    logger: logger, comboOverrides: combos,
                    blendModeOverride: materialBlendModeOverride, bindSkinAttributes: true
                )
                if let palette = variant.bindings.vertexUBO?.members.first(where: { $0.name == "g_Bones" }),
                   palette.arrayLength == animator.boneCount, palette.arrayStride == 64,
                   palette.dataType == .float4x3,
                   !useAlpha || variant.bindings.vertexUBO?.members.contains(where: {
                       // Metal can collapse a one-element std140 array to a
                       // single scalar. The binder copies only its first four bytes.
                       $0.name == "g_BonesAlpha" && $0.arrayLength == animator.boneCount &&
                           (($0.arrayStride == 16 && ($0.dataType == .float || $0.dataType == .float4)) ||
                            ($0.arrayLength == 1 && $0.arrayStride == 4 && $0.dataType == .float))
                   }) == true,
                   let buffer = Self.makeSkinInput(mesh: mesh, device: device) {
                    materialPasses = [variant]
                    skinInput = buffer
                    boundAlpha = useAlpha
                    puppetVertexBuffers = []
                }
            } catch {
                logger.warning("Puppet shader palette unavailable; using CPU skinning: \(error.localizedDescription, privacy: .private)")
            }
        }
        if (needsAlpha && !boundAlpha) || puppetAnimator?.hasInvalidAlphaTrack == true {
            diagnostics.record(.puppetOpacity, object: obj.id)
        }
        if materialPasses.isEmpty && transpiler.toolsAvailable {
            do {
                materialPasses = try loadMaterialPasses(
                    material: material, resolver: resolver, device: device,
                    transpiler: transpiler, logger: logger,
                    comboOverrides: materialComboOverrides,
                    blendModeOverride: materialBlendModeOverride
                )
            } catch {
                diagnostics.record(.material, object: obj.id, reason: .classify(error))
                logger.error("WE shader failed for object \(obj.id): \(error.localizedDescription, privacy: .private). Using Tier 3 fallback.")
                useFallback = true
            }
        } else if materialPasses.isEmpty {
            diagnostics.record(.shaderTools)
            logger.info("Shader tools not available. Using Tier 3 fallback for object \(obj.id).")
            useFallback = true
        }

        if !useFallback,
           !materialPasses.isEmpty,
           let puppetMesh,
           !puppetMesh.clippingMasks.isEmpty {
            do {
                let clippingRuntime = try loadPuppetClippingRuntime(
                    mesh: puppetMesh,
                    material: material,
                    resolver: resolver,
                    device: device,
                    transpiler: transpiler,
                    logger: logger,
                    materialComboOverrides: materialComboOverrides,
                    materialBlendModeOverride: materialBlendModeOverride
                )
                puppetIndexRanges = clippingRuntime.indexRanges
                puppetClippedMaterialPasses = clippingRuntime.clippedMaterialPasses
                puppetClippingMasks = clippingRuntime.clippingMasks
                logger.info("[PuppetClippingDiag] objId=\(obj.id, privacy: .public) ranges=\(puppetIndexRanges.count, privacy: .public) masks=\(puppetClippingMasks.count, privacy: .public) result=active")
            } catch {
                diagnostics.record(.clipping, object: obj.id)
                logger.warning("[PuppetClippingDiag] objId=\(obj.id, privacy: .public) ranges=\(puppetMesh.indexRanges.count, privacy: .public) masks=\(puppetMesh.clippingMasks.count, privacy: .public) result=staticFallback error=\(String(describing: error), privacy: .private)")
            }
        }

        // 5. Fallback: load primary texture for M1 rendering
        if useFallback || materialPasses.isEmpty {
            useFallback = true
            let tex = loadFallbackTexture(pass: material.passes[0], resolver: resolver, device: device)
            fallbackTextures = [tex]

            // Build M1-compatible vertex buffer (16 bytes: float2 pos + float2 texcoord)
            let (m1VB, m1IB) = makeM1QuadBuffers(device: device, obj: obj, projection: projection)
            // Create alpha uniform buffer
            var alpha = obj.alpha
            let uniformBuf = device.makeBuffer(bytes: &alpha, length: MemoryLayout<Float>.size, options: .storageModeShared)!

            logger.info("[ObjLoadFilter] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" loadResult=loaded skipReason=\"\"")

            return WELoadedObject(
                id: obj.id,
                name: obj.name,
                modelMatrix: modelMatrix,
                baseOrigin: obj.origin,
                baseScale: obj.scale,
                baseAngles: obj.angles,
                pipelineState: fallbackPipeline,
                vertexBuffer: m1VB,
                indexBuffer: m1IB,
                textures: fallbackTextures,
                uniformBuffer: uniformBuf,
                alpha: obj.alpha,
                visible: obj.visible,
                parallaxDepth: parallaxDepth,
                fullscreen: fullscreen,
                isPassthroughLayer: isPassthroughLayer,
                copyBackground: copyBackground,
                disableEventPropagation: obj.disablepropagation,
                layerWidth: layerWidth,
                objectSize: SIMD2<Float>(obj.size.x, obj.size.y),
                // scene-3219908811-multi-object-rendering-fix Phase 1:
                // plumb scene.json `color` / `colorBlendMode` into the
                // GPU-ready object so Phase 2 (SceneRenderer per-object
                // materialContext.color4 wiring) can read them. Mirrors
                // catsout/wallpaper-scene-renderer/src/
                //   WPSceneParser.cpp:612-617 baseConstSvs["g_Color4"].
                color: obj.color,
                colorBlendMode: obj.colorBlendMode,
                // scene-user-property-visible-binding-fix Phase 1 — Commit 1:
                // forward the user-property name to the M1 fallback path
                // so the per-frame visibility gate works regardless of
                // which load path produced the WELoadedObject.
                visibleUserPropertyName: obj.visibleUserPropertyName,
                visibleUserPropertyCondition: obj.visibleUserPropertyCondition,
                effectiveVisibility: effectiveVisibility,
                alphaUserPropertyName: obj.alphaUserPropertyName,
                colorUserPropertyName: obj.colorUserPropertyName,
                propertyScripts: obj.propertyScripts,
                propertyAnimations: obj.propertyAnimations,
                puppetAnimator: puppetAnimator,
                puppetBindAttachmentTranslations: puppetBindAttachmentTranslations
            )
        }

        // 6. Blend mode from first material pass
        let blendMode = WEBlendMode(from: material.passes[0].blending)

        // Only the material samples the padded TEX. Effect intermediates
        // and the final composite cover the full, unpadded object rectangle.
        if attachedCutout, model.autosize == true, model.cropoffset != nil, model.fullscreen != true,
           !isPassthroughLayer, materialPasses.count == 1,
           let pass = materialPasses.first, pass.shader == "genericimage4",
           let rect = pass.contentRect, rect.size == obj.size,
           puppetClippingMasks.isEmpty, pass.runtimeRenderTargetSlots.isEmpty {
            if vertexBuffer === effectCompositeVertexBuffer {
                vertexBuffer = device.makeBuffer(
                    bytes: vertexBuffer.contents(), length: vertexBuffer.length, options: .storageModeShared
                ) ?? vertexBuffer
            }
            // Animated CPU meshes rotate through three copies of the same UVs.
            if vertexBuffer !== effectCompositeVertexBuffer {
                for buffer in puppetVertexBuffers.isEmpty ? [vertexBuffer] : puppetVertexBuffers {
                    let values = buffer.contents().assumingMemoryBound(to: Float.self)
                    let stride = 9
                    for i in 0..<(buffer.length / (stride * MemoryLayout<Float>.stride)) {
                        for offset in [3, 5] {
                            values[i * stride + offset] *= rect.uvMax.x
                            values[i * stride + offset + 1] *= rect.uvMax.y
                        }
                    }
                }
            }
        }

        // 7. Load effects (only if material passes succeeded)
        var loadedEffects: [WELoadedEffect] = []
        if !useFallback, let sceneEffects = obj.effects, !sceneEffects.isEmpty {
            loadedEffects = loadEffects(
                sceneEffects: sceneEffects, fullscreenInput: fullscreen && isPassthroughLayer,
                resolver: resolver, device: device,
                transpiler: transpiler, logger: logger
            )
            for eff in loadedEffects {
            }
        }

        // Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:546-559
        // colorBlendMode != 0 → append effectpassthrough material as last effect.
        // BLENDMODE combo activates ApplyBlending(...) in genericimage3.frag,
        // reading _rt_FullFrameBuffer at g_Texture4 (Commit 1 infra).
        // kde line 557 sets blending="disabled" → our loadEffectPass already hardcodes
        // (.one, .zero) for all effect passes (SceneLoader.swift:1187-1191).
        if !useFallback, obj.colorBlendMode != 0 {
            let syntheticPass = WESceneEffectPass(
                id: nil,
                textures: nil,
                constantshadervalues: nil,
                combos: [
                    "BLENDMODE": obj.colorBlendMode,
                    "BONECOUNT": 1
                ]
            )
            do {
                let injectedPass = try loadEffectPass(
                    materialPath: "materials/util/effectpassthrough.json",
                    sceneEffectPass: syntheticPass,
                    resolver: resolver, device: device,
                    transpiler: transpiler, logger: logger,
                    effectPassTarget: nil, effectPassBind: []
                )
                let injectedEffect = WELoadedEffect(
                    effectId: -1,
                    passes: [injectedPass],
                    visible: true,
                    fbos: [],
                    visibleUserPropertyName: nil,
                    visibleUserPropertyCondition: nil
                )
                loadedEffects.append(injectedEffect)
                logger.info("[BlendModeInjectDiag] objId=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" colorBlendMode=\(obj.colorBlendMode) injectedAtIndex=\(loadedEffects.count - 1)")
            } catch {
                diagnostics.record(.blendPass, object: obj.id, reason: .classify(error))
                logger.error("[BlendModeInjectDiag] FAILED objId=\(obj.id) error=\"\(String(describing: error), privacy: .private)\"")
            }
        }

        // === DIAGNOSTIC LOGGING (object-position-misalignment-fix Step E, white-edge investigation) ===
        // For each object after material decision, log:
        //   - useFallback (M1 vs M2 path)
        //   - First material pass shader name
        //   - blend mode
        //   - Slot-0 texture dims: image (real content) vs Metal texture (POT-padded)
        // Goal: distinguish whether white edges come from M1 fallback path (uses old NDC formula)
        // vs NPOT padding texCoord drift vs blend mode mismatch.
        let diagShaderName: String = {
            if useFallback { return "(M1 fallback)" }
            return material.passes.first?.shader ?? "(unknown)"
        }()
        let diagBlend: String = {
            if useFallback { return "(M1 fallback)" }
            return String(describing: WEBlendMode(from: material.passes[0].blending))
        }()
        let diagTex0Dims: String = {
            if useFallback {
                if let tex = fallbackTextures.first {
                    return "fallback tex=(\(tex.width), \(tex.height))"
                }
                return "fallback (no tex)"
            }
            if let pass = materialPasses.first, let tex = pass.textures.first ?? nil {
                return "M2 g_Texture0=(\(tex.width), \(tex.height))"
            }
            return "M2 (no g_Texture0)"
        }()
        logger.info("[ObjMatDiag] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) path=\(useFallback ? "M1" : "M2", privacy: .public) shader=\(diagShaderName, privacy: .private) blend=\(diagBlend, privacy: .public) \(diagTex0Dims, privacy: .public) effectsCount=\(loadedEffects.count, privacy: .public)")
        // === END DIAGNOSTIC LOGGING ===

        // === DIAGNOSTIC LOGGING (effect-quad-edge-seam-fix Step A — quad-edge seam investigation) ===
        // For each effect-bearing object (loadedEffects.count >= 1), output a one-shot
        // load-boundary log line capturing the data H3 / H4 / H5 hypotheses depend on:
        //   - texture0 dimensions: (textureWidth, textureHeight) vs (imageWidth, imageHeight)
        //     and the derived mipmap_larger flag + mapRate.
        //   - material blending mode (already resolved via WEBlendMode(from:)).
        //   - effect pass combos (notably MASK, which gates shake.frag's mix
        //     left-operand path that reads ppong edge texels).
        //
        // Decision points mirrored:
        //   catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:660-668
        //     (mapRate trigger: nopadding == false AND g_Texture0Resolution exists)
        //   catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:355-360
        //     (resolution semantics: mipmap_larger picks padded vs non-padded form)
        //   catsout/wallpaper-scene-renderer/src/WPTexImageParser.cpp:117-119
        //     (mipmap_larger == mip0_w * mip0_h > mapW * mapH)
        //
        // Output drives Task 2 decision gate (H3 mapRate fix vs switching to H4/H5).
        // Tag: [QuadEdgeSeamDiag] — filter in Console.app.
        // Constraints:
        //   - logger.info only (no print() project convention)
        //   - load boundary, NOT hot path (one entry per object on load, not per frame)
        //   - render output unchanged (Step A is observability only)
        //
        // Cost: re-decodes the slot-0 .tex once per effect-bearing object on load
        // (LZ4 decompression). Load-time cost only; will be removed or replaced by
        // a non-redundant data path in Step B if a permanent log is needed.
        if loadedEffects.count >= 1 {
            // Resolve slot-0 texture name. M2 path uses material.passes[0]; M1
            // fallback path also reads material.passes[0].textures.first via
            // loadFallbackTexture, so the source of truth is the same.
            let slot0Name: String? = material.passes.first?.textures.first ?? nil
            var diagTexW = -1
            var diagTexH = -1
            var diagImgW = -1
            var diagImgH = -1
            if let name = slot0Name, !name.isEmpty {
                let texPath = name.hasSuffix(".tex") ? name : "materials/\(name).tex"
                if let texData = try? resolver.read(texPath),
                   let decoded = try? WETextureDecoder.decode(texData) {
                    diagTexW = decoded.textureWidth
                    diagTexH = decoded.textureHeight
                    diagImgW = decoded.imageWidth
                    diagImgH = decoded.imageHeight
                    // Step A.2 — the GPU-resident mip0 dims may NOT match the .tex
                    // header's textureWidth/Height (e.g. when freeImageFormat is
                    // JPEG/PNG and uploadImageEncoded sizes the GPU texture to
                    // cgImage.width × cgImage.height = imageWidth × imageHeight,
                    // not textureWidth × textureHeight). kde's mipmap_larger uses
                    // the ACTUAL mip0 storage dims (WPTexImageParser.cpp:117-119
                    // `header.mipmap_larger = mip_0_w * mip_0_h > mapWidth *
                    // mapHeight`). Capture both so we can tell which path the
                    // texture follows.
                    let mip0 = decoded.mipmaps.first
                    let mip0W = mip0?.width ?? -1
                    let mip0H = mip0?.height ?? -1
                    let isImageEncoded = decoded.freeImageFormat.needsImageDecoding
                    logger.info("[QuadEdgeSeamDiag2] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) headerTex=(\(diagTexW, privacy: .public),\(diagTexH, privacy: .public)) headerImg=(\(diagImgW, privacy: .public),\(diagImgH, privacy: .public)) mip0=(\(mip0W, privacy: .public),\(mip0H, privacy: .public)) freeImageFormat=\(String(describing: decoded.freeImageFormat), privacy: .public) imageEncoded=\(isImageEncoded, privacy: .public)")

                    // Step A.3 — for image-encoded textures (PNG/JPEG),
                    // re-decode via CGImage and inspect the actual edge
                    // pixel alpha values. If the artist drew non-zero
                    // alpha at the texture edges, that's H4 confirmed
                    // (and the seam is intrinsic to the source asset's
                    // alpha layout, not a sampler/uv/clamp issue).
                    if isImageEncoded, let mip0 = mip0, mip0.width > 0, mip0.height > 0,
                       let cgSource = CGImageSourceCreateWithData(mip0.pixels as CFData, nil),
                       let cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, nil) {
                        let w = cgImage.width
                        let h = cgImage.height
                        let bytesPerRow = w * 4
                        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
                        if let ctx = CGContext(
                            data: &pixels, width: w, height: h,
                            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue
                        ) {
                            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
                            // BGRA layout (premultipliedFirst + byteOrder32Little
                            // → A is at offset 3 of each 4-byte pixel).
                            // Sample alpha at 4 edges, take min/max/mean.
                            func alphaStats(_ samples: [UInt8]) -> (min: UInt8, max: UInt8, mean: Int) {
                                let mn = samples.min() ?? 0
                                let mx = samples.max() ?? 0
                                let sum = samples.reduce(0) { $0 + Int($1) }
                                let mean = samples.isEmpty ? 0 : sum / samples.count
                                return (mn, mx, mean)
                            }
                            let topRow = (0..<w).map { x in pixels[(0 * w + x) * 4 + 3] }
                            let botRow = (0..<w).map { x in pixels[((h - 1) * w + x) * 4 + 3] }
                            let leftCol = (0..<h).map { y in pixels[(y * w + 0) * 4 + 3] }
                            let rightCol = (0..<h).map { y in pixels[(y * w + (w - 1)) * 4 + 3] }
                            let t = alphaStats(topRow)
                            let b = alphaStats(botRow)
                            let l = alphaStats(leftCol)
                            let r = alphaStats(rightCol)
                            logger.info("[QuadEdgeSeamDiag3] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) edgeAlpha top=(min=\(t.min, privacy: .public),max=\(t.max, privacy: .public),mean=\(t.mean, privacy: .public)) bottom=(min=\(b.min, privacy: .public),max=\(b.max, privacy: .public),mean=\(b.mean, privacy: .public)) left=(min=\(l.min, privacy: .public),max=\(l.max, privacy: .public),mean=\(l.mean, privacy: .public)) right=(min=\(r.min, privacy: .public),max=\(r.max, privacy: .public),mean=\(r.mean, privacy: .public))")

                            let qx = w / 4
                            let cx = w / 2
                            let cy = h / 2
                            let q3x = (3 * w) / 4
                            let qy = h / 4
                            let q3y = (3 * h) / 4
                            func alphaAt(_ x: Int, _ y: Int) -> Int {
                                Int(pixels[(y * w + x) * 4 + 3])
                            }
                            let tl = alphaAt(qx, qy)
                            let tm = alphaAt(cx, qy)
                            let tr = alphaAt(q3x, qy)
                            let ml = alphaAt(qx, cy)
                            let cc = alphaAt(cx, cy)
                            let mr = alphaAt(q3x, cy)
                            let bl = alphaAt(qx, q3y)
                            let bm = alphaAt(cx, q3y)
                            let br = alphaAt(q3x, q3y)
                            logger.info("[ObjShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" objAlpha=\(obj.alpha, privacy: .public) regions=[\(tl, privacy: .public),\(tm, privacy: .public),\(tr, privacy: .public),\(ml, privacy: .public),\(cc, privacy: .public),\(mr, privacy: .public),\(bl, privacy: .public),\(bm, privacy: .public),\(br, privacy: .public)]")

                            // Step A.4 — H6 (linear-filter edge artifact) verification.
                            // If the artist drew content right up to the second-to-last
                            // pixel column/row (despite the outermost being alpha=0),
                            // material pass's linear-filter sampler in the texture
                            // (uploaded at imageW×imageH with no transparent padding)
                            // will mix the alpha=0 outermost column with the high-alpha
                            // second-to-last column at ping-pong edge fragments,
                            // producing a 0.5-alpha gray seam.
                            //
                            // Sample alpha at second-to-last and third-to-last rows/cols
                            // to confirm. If any of these is >> 0, H6 is confirmed.
                            if w >= 4 && h >= 4 {
                                let row1 = (0..<w).map { x in pixels[(1 * w + x) * 4 + 3] }
                                let row2 = (0..<w).map { x in pixels[(2 * w + x) * 4 + 3] }
                                let rowH2 = (0..<w).map { x in pixels[((h - 2) * w + x) * 4 + 3] }
                                let rowH3 = (0..<w).map { x in pixels[((h - 3) * w + x) * 4 + 3] }
                                let col1 = (0..<h).map { y in pixels[(y * w + 1) * 4 + 3] }
                                let col2 = (0..<h).map { y in pixels[(y * w + 2) * 4 + 3] }
                                let colW2 = (0..<h).map { y in pixels[(y * w + (w - 2)) * 4 + 3] }
                                let colW3 = (0..<h).map { y in pixels[(y * w + (w - 3)) * 4 + 3] }
                                let r1 = alphaStats(row1)
                                let r2 = alphaStats(row2)
                                let rH2 = alphaStats(rowH2)
                                let rH3 = alphaStats(rowH3)
                                let c1 = alphaStats(col1)
                                let c2 = alphaStats(col2)
                                let cW2 = alphaStats(colW2)
                                let cW3 = alphaStats(colW3)
                                logger.info("[QuadEdgeSeamDiag4] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) row[1]=(\(r1.min, privacy: .public)/\(r1.max, privacy: .public)/\(r1.mean, privacy: .public)) row[2]=(\(r2.min, privacy: .public)/\(r2.max, privacy: .public)/\(r2.mean, privacy: .public)) row[H-2]=(\(rH2.min, privacy: .public)/\(rH2.max, privacy: .public)/\(rH2.mean, privacy: .public)) row[H-3]=(\(rH3.min, privacy: .public)/\(rH3.max, privacy: .public)/\(rH3.mean, privacy: .public)) col[1]=(\(c1.min, privacy: .public)/\(c1.max, privacy: .public)/\(c1.mean, privacy: .public)) col[2]=(\(c2.min, privacy: .public)/\(c2.max, privacy: .public)/\(c2.mean, privacy: .public)) col[W-2]=(\(cW2.min, privacy: .public)/\(cW2.max, privacy: .public)/\(cW2.mean, privacy: .public)) col[W-3]=(\(cW3.min, privacy: .public)/\(cW3.max, privacy: .public)/\(cW3.mean, privacy: .public))")
                            }
                        }
                    }

                    if !isImageEncoded, let mip0 = mip0, mip0.width > 0, mip0.height > 0 {
                        let w = mip0.width
                        let h = mip0.height
                        let formatName = String(describing: decoded.format)
                        let qx = w / 4
                        let cx = w / 2
                        let cy = h / 2
                        let q3x = (3 * w) / 4
                        let qy = h / 4
                        let q3y = (3 * h) / 4
                        let coords: [(Int, Int)] = [
                            (qx, qy), (cx, qy), (q3x, qy),
                            (qx, cy), (cx, cy), (q3x, cy),
                            (qx, q3y), (cx, q3y), (q3x, q3y),
                        ]
                        switch decoded.format {
                        case .argb8888:
                            // Stored as RGBA byte order (4 bytes per pixel, alpha at offset 3).
                            let bpp = 4
                            let needed = w * h * bpp
                            if mip0.pixels.count >= needed {
                                let regions: [Int] = mip0.pixels.withUnsafeBytes { raw -> [Int] in
                                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                        return [Int](repeating: -1, count: 9)
                                    }
                                    return coords.map { (x, y) in Int(base[(y * w + x) * bpp + 3]) }
                                }
                                logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" objAlpha=\(obj.alpha, privacy: .public) format=\(formatName, privacy: .private) regions=[\(regions[0], privacy: .public),\(regions[1], privacy: .public),\(regions[2], privacy: .public),\(regions[3], privacy: .public),\(regions[4], privacy: .public),\(regions[5], privacy: .public),\(regions[6], privacy: .public),\(regions[7], privacy: .public),\(regions[8], privacy: .public)]")
                            } else {
                                logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" unsupported=true reason=mip0BytesShort format=\(formatName, privacy: .private) have=\(mip0.pixels.count, privacy: .public) need=\(needed, privacy: .public)")
                            }
                        case .rg88:
                            // 2 bytes per pixel: R (luminance) at offset 0, G (alpha) at offset 1.
                            let bpp = 2
                            let needed = w * h * bpp
                            if mip0.pixels.count >= needed {
                                let regions: [Int] = mip0.pixels.withUnsafeBytes { raw -> [Int] in
                                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                        return [Int](repeating: -1, count: 9)
                                    }
                                    return coords.map { (x, y) in Int(base[(y * w + x) * bpp + 1]) }
                                }
                                logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" objAlpha=\(obj.alpha, privacy: .public) format=\(formatName, privacy: .private) regions=[\(regions[0], privacy: .public),\(regions[1], privacy: .public),\(regions[2], privacy: .public),\(regions[3], privacy: .public),\(regions[4], privacy: .public),\(regions[5], privacy: .public),\(regions[6], privacy: .public),\(regions[7], privacy: .public),\(regions[8], privacy: .public)]")
                            } else {
                                logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" unsupported=true reason=mip0BytesShort format=\(formatName, privacy: .private) have=\(mip0.pixels.count, privacy: .public) need=\(needed, privacy: .public)")
                            }
                        default:
                            if decoded.format == .dxt5 {
                                let blocksPerRow = (w + 3) / 4
                                let blocksPerCol = (h + 3) / 4
                                let needed = blocksPerRow * blocksPerCol * 16
                                if mip0.pixels.count >= needed {
                                    let regions: [Int] = coords.map { (x, y) in
                                        do {
                                            let a = try WEBC3Decoder.sampleAlpha(
                                                data: mip0.pixels,
                                                x: x, y: y,
                                                width: w, height: h
                                            )
                                            return Int(a)
                                        } catch {
                                            return -1
                                        }
                                    }
                                    logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" objAlpha=\(obj.alpha, privacy: .public) format=\(formatName, privacy: .private) regions=[\(regions[0], privacy: .public),\(regions[1], privacy: .public),\(regions[2], privacy: .public),\(regions[3], privacy: .public),\(regions[4], privacy: .public),\(regions[5], privacy: .public),\(regions[6], privacy: .public),\(regions[7], privacy: .public),\(regions[8], privacy: .public)]")
                                } else {
                                    logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" unsupported=true reason=mip0BytesShortBC3 format=\(formatName, privacy: .private) have=\(mip0.pixels.count, privacy: .public) need=\(needed, privacy: .public)")
                                }
                            } else {
                                // DXT1/3, BC7 (compressed), rgb888/r8 (no alpha),
                                // float formats — CPU sampling would require block
                                // decompression or has no per-pixel alpha. 5b
                                // verification for these objects is deferred.
                                logger.info("[TexShaderAlpha9] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" unsupported=true reason=cpuSamplingNotImplemented format=\(formatName, privacy: .private)")
                            }
                        }
                    }
                }
            }
            // mipmap_larger mirrors WPTexImageParser.cpp:117-119:
            //   bool mipmap_larger = mip0_w * mip0_h > mapWidth * mapHeight;
            // mip0 is the padded-POT surface (textureWidth × textureHeight in our
            // model); mapWidth/Height is the actual content (imageWidth × imageHeight).
            let diagMipLarger: Bool = diagTexW > 0 && diagTexH > 0 && diagImgW > 0 && diagImgH > 0
                && (diagTexW * diagTexH) > (diagImgW * diagImgH)
            // mapRate is equivalent to WPSceneParser.cpp:355-360+660-668's
            // (r[2]/r[0], r[3]/r[1]) when mipmap_larger==true; collapses to
            // (1, 1) when imageW==textureW (mipmap_larger==false).
            let diagMapRateX: Float = diagImgW > 0 && diagTexW > 0
                ? Float(diagImgW) / Float(diagTexW) : 1.0
            let diagMapRateY: Float = diagImgH > 0 && diagTexH > 0
                ? Float(diagImgH) / Float(diagTexH) : 1.0
            // Effect combos: collected from the source scene-level effect passes
            // (combos override material's compile-time combos via
            //  WPImageObject.cpp:67-73 Update/MergePass). MASK is the combo we
            // care about for H5 (shake.frag mix path).
            var diagCombos: [String: Int] = [:]
            for sceneEffect in (obj.effects ?? []) {
                for scenePass in (sceneEffect.passes ?? []) {
                    for (k, v) in (scenePass.combos ?? [:]) {
                        diagCombos[k] = v
                    }
                }
            }
            let diagBlendStr = String(describing: blendMode)
            logger.info("[QuadEdgeSeamDiag] obj id=\(obj.id, privacy: .public) name=\(obj.name ?? "(nil)", privacy: .private) size=(\(obj.size.x, privacy: .public),\(obj.size.y, privacy: .public)) tex=(\(diagTexW, privacy: .public),\(diagTexH, privacy: .public)) img=(\(diagImgW, privacy: .public),\(diagImgH, privacy: .public)) mipmap_larger=\(diagMipLarger, privacy: .public) mapRate=(\(diagMapRateX, privacy: .public),\(diagMapRateY, privacy: .public)) materialBlending=\(diagBlendStr, privacy: .public) effectCombos=\(String(describing: diagCombos), privacy: .public) effectsCount=\(loadedEffects.count, privacy: .public)")
        }
        // === END DIAGNOSTIC LOGGING (effect-quad-edge-seam-fix Step A) ===

        logger.info("[ObjLoadFilter] id=\(obj.id, privacy: .public) name=\"\(obj.name ?? "", privacy: .private)\" loadResult=loaded skipReason=\"\"")

        return WELoadedObject(
            id: obj.id,
            name: obj.name,
            modelMatrix: modelMatrix,
            baseOrigin: obj.origin,
            baseScale: obj.scale,
            baseAngles: obj.angles,
            vertexBuffer: vertexBuffer,
            indexBuffer: indexBuffer,
            effectCompositeVertexBuffer: effectCompositeVertexBuffer,
            effectCompositeIndexBuffer: effectCompositeIndexBuffer,
            materialIndexCount: materialIndexCount,
            alpha: obj.alpha,
            visible: obj.visible,
            parallaxDepth: parallaxDepth,
            fullscreen: fullscreen,
            isPassthroughLayer: isPassthroughLayer,
            copyBackground: copyBackground,
            disableEventPropagation: obj.disablepropagation,
            layerWidth: layerWidth,
            objectSize: SIMD2<Float>(obj.size.x, obj.size.y),
            // scene-3219908811-multi-object-rendering-fix Phase 1:
            // plumb scene.json `color` / `colorBlendMode` into the
            // GPU-ready object so Phase 2 (SceneRenderer per-object
            // materialContext.color4 wiring) can read them. Mirrors
            // catsout/wallpaper-scene-renderer/src/
            //   WPSceneParser.cpp:612-617 baseConstSvs["g_Color4"].
            color: obj.color,
            colorBlendMode: obj.colorBlendMode,
            materialPasses: useFallback ? [] : materialPasses,
            effects: loadedEffects,
            hasEffectLayer: hasEffectLayer,
            blendMode: blendMode,
            fallbackPipelineState: useFallback ? fallbackPipeline : nil,
            fallbackTextures: fallbackTextures,
            // scene-user-property-visible-binding-fix Phase 1 — Commit 1:
            // forward the user-property name retained at decode time so
            // SceneRenderer's per-frame visibility gate (commit 2) can
            // resolve it against userPropertyOverrides. nil for non-user-
            // bound objects.
            visibleUserPropertyName: obj.visibleUserPropertyName,
            visibleUserPropertyCondition: obj.visibleUserPropertyCondition,
            effectiveVisibility: effectiveVisibility,
            alphaUserPropertyName: obj.alphaUserPropertyName,
            colorUserPropertyName: obj.colorUserPropertyName,
            propertyScripts: obj.propertyScripts,
            propertyAnimations: obj.propertyAnimations,
            puppetAnimator: puppetAnimator,
            puppetBindAttachmentTranslations: puppetBindAttachmentTranslations,
            puppetVertexBuffers: puppetVertexBuffers,
            skinInput: skinInput,
            puppetIndexRanges: puppetIndexRanges,
            puppetClippedMaterialPasses: puppetClippedMaterialPasses,
            puppetClippingMasks: puppetClippingMasks
        )
    }


    // MARK: - Material Pass Loading (M2)

    private func loadMaterialPasses(
        material: WEMaterialDocument,
        resolver: AssetResolver,
        device: MTLDevice,
        transpiler: ShaderTranspiler,
        logger: Logger,
        comboOverrides: [String: Int],
        blendModeOverride: WEBlendMode?
    ) throws -> [WELoadedMaterialPass] {
        var passes: [WELoadedMaterialPass] = []

        for pass in material.passes {
            let loaded = try loadSingleMaterialPass(
                pass: pass, resolver: resolver, device: device,
                transpiler: transpiler, logger: logger,
                comboOverrides: comboOverrides,
                blendModeOverride: blendModeOverride
            )
            passes.append(loaded)
        }

        return passes
    }

    private func loadPuppetClippingRuntime(
        mesh: WEPuppetStaticMesh,
        material: WEMaterialDocument,
        resolver: AssetResolver,
        device: MTLDevice,
        transpiler: ShaderTranspiler,
        logger: Logger,
        materialComboOverrides: [String: Int],
        materialBlendModeOverride: WEBlendMode?
    ) throws -> (
        indexRanges: [WEPuppetIndexRange],
        clippedMaterialPasses: [WELoadedMaterialPass],
        clippingMasks: [WELoadedPuppetClippingMask]
    ) {
        guard !mesh.indexRanges.isEmpty, !mesh.clippingMasks.isEmpty else {
            throw SceneRendererError.sceneParseError("Puppet clipping metadata is incomplete")
        }

        let orderedRanges = mesh.indexRanges.sorted { lhs, rhs in
            lhs.indexStart < rhs.indexStart
        }
        var expectedIndexStart = 0
        for range in orderedRanges {
            guard range.indexStart == expectedIndexStart else {
                throw SceneRendererError.sceneParseError("Puppet clipping ranges do not cover the index buffer")
            }
            expectedIndexStart += range.indexCount
        }
        guard expectedIndexStart == mesh.indices.count else {
            throw SceneRendererError.sceneParseError("Puppet clipping ranges do not cover the index buffer")
        }

        var sourceRanges = Set<Int>()
        var targetRanges = Set<Int>()
        for mask in mesh.clippingMasks {
            guard mask.flags == 0 else {
                throw SceneRendererError.sceneParseError("Unsupported composite or inverted Puppet clipping mask")
            }
            for sourceRange in mask.sourceRangeIndices {
                guard sourceRanges.insert(sourceRange).inserted else {
                    throw SceneRendererError.sceneParseError("Puppet range uses multiple clipping masks")
                }
            }
            targetRanges.formUnion(mask.targetRangeIndices)
        }
        guard sourceRanges.isDisjoint(with: targetRanges) else {
            throw SceneRendererError.sceneParseError("Nested Puppet clipping masks are not supported")
        }

        var clippingComboOverrides = materialComboOverrides
        clippingComboOverrides["CLIPPINGTARGET"] = 1
        // genericimage4 declares the screen-space clipping coordinate only for
        // CLIPPINGUVS; the native clipping-target variant enables both combos.
        clippingComboOverrides["CLIPPINGUVS"] = 1
        let clippedMaterialPasses = try loadMaterialPasses(
            material: material,
            resolver: resolver,
            device: device,
            transpiler: transpiler,
            logger: logger,
            comboOverrides: clippingComboOverrides,
            blendModeOverride: materialBlendModeOverride
        )

        guard let atlasTexturePath = material.passes.first?.textures.first ?? nil else {
            throw SceneRendererError.sceneParseError("Puppet clipping material has no atlas texture")
        }
        var loadedMasks: [WELoadedPuppetClippingMask] = []
        loadedMasks.reserveCapacity(mesh.clippingMasks.count)
        for mask in mesh.clippingMasks {
            let maskPass = try loadSingleMaterialPass(
                pass: WEMaterialPass(
                    shader: "clippingmaskimage4",
                    textures: [atlasTexturePath, mask.texturePath],
                    blending: "translucent",
                    cullmode: "nocull",
                    depthtest: "disabled",
                    depthwrite: "disabled"
                ),
                resolver: resolver,
                device: device,
                transpiler: transpiler,
                logger: logger
            )
            guard maskPass.textures.count >= 2,
                  maskPass.textures[0] != nil,
                  maskPass.textures[1] != nil else {
                throw SceneRendererError.assetNotFound("Puppet clipping mask texture: \(mask.texturePath)")
            }
            loadedMasks.append(.init(
                flags: mask.flags,
                sourceRangeIndices: mask.sourceRangeIndices,
                targetRangeIndices: mask.targetRangeIndices,
                materialPass: maskPass
            ))
        }

        return (mesh.indexRanges, clippedMaterialPasses, loadedMasks)
    }

    func loadSingleMaterialPass(
        pass: WEMaterialPass,
        resolver: AssetResolver,
        device: MTLDevice,
        transpiler: ShaderTranspiler,
        logger: Logger,
        comboOverrides: [String: Int] = [:],
        blendModeOverride: WEBlendMode? = nil,
        bindSkinAttributes: Bool = false,
        meshStride: Int = 0
    ) throws -> WELoadedMaterialPass {
        // 1. Load shader source
        let vertPath = "shaders/\(pass.shader).vert"
        let fragPath = "shaders/\(pass.shader).frag"

        let vertSource: String
        let fragSource: String
        let vertexSourceSHA256: String
        let fragmentSourceSHA256: String
        do {
            let vertData = try resolver.read(vertPath)
            vertSource = String(data: vertData, encoding: .utf8) ?? ""
            vertexSourceSHA256 = Self.sha256Hex(vertData)
            let fragData = try resolver.read(fragPath)
            fragSource = String(data: fragData, encoding: .utf8) ?? ""
            fragmentSourceSHA256 = Self.sha256Hex(fragData)
        } catch {
            throw SceneRendererError.assetNotFound("Shader not found: \(pass.shader)")
        }

        // 2. Parse metadata from both shaders (fragment overrides vertex on name conflict)
        let vertMetadata = WEShaderMetadataParser.parse(source: vertSource)
        let fragMetadata = WEShaderMetadataParser.parse(source: fragSource)
        let combinedMetadata = Self.mergeMetadata(vertex: vertMetadata, fragment: fragMetadata)

        // 3. Resolve combos
        let effectivePassCombos = (pass.combos ?? [:]).merging(
            comboOverrides,
            uniquingKeysWith: { _, override in override }
        )
        let resolvedCombos = WEComboResolver.resolve(
            passCombos: effectivePassCombos.isEmpty ? nil : effectivePassCombos,
            metadataDefaults: combinedMetadata.combos
        )

        // 4. Preprocess shaders
        let includeResolver: @Sendable (String) throws -> String = { path in
            // Try the path as-is first, then with shaders/ prefix
            if let data = try? resolver.read(path) {
                return String(data: data, encoding: .utf8) ?? ""
            }
            let shadersPath = "shaders/\(path)"
            let data = try resolver.read(shadersPath)
            return String(data: data, encoding: .utf8) ?? ""
        }

        // A loose uniform array consumes one Metal argument slot per bone
        // with glslang -G. Make it a single reflected std140 palette instead.
        var vertexProgram = vertSource
        if bindSkinAttributes {
            var members = "mat4x3 g_Bones[BONECOUNT];"
            if comboOverrides["SKINNING_ALPHA"] == 1 {
                // The binder reflects a single vertex block, so keep both
                // arrays together instead of emitting a second binding.
                vertexProgram = vertexProgram.replacingOccurrences(
                    of: #"\buniform\s+float\s+g_BonesAlpha\s*\[\s*BONECOUNT\s*\]\s*;"#,
                    with: "", options: .regularExpression
                )
                members += " float g_BonesAlpha[BONECOUNT];"
            }
            vertexProgram = vertexProgram.replacingOccurrences(
                of: #"\buniform\s+mat4x3\s+g_Bones\s*\[\s*BONECOUNT\s*\]\s*;"#,
                with: "layout(std140) uniform WESkinPalette { \(members) };",
                options: .regularExpression
            )
        }
        let vertInput = WPEShaderPreprocessor.Input(
            source: vertexProgram, stage: .vertex,
            defines: resolvedCombos, resolveInclude: includeResolver
        )
        let fragInput = WPEShaderPreprocessor.Input(
            source: fragSource, stage: .fragment,
            defines: resolvedCombos, resolveInclude: includeResolver
        )

        let vertOutput = try WPEShaderPreprocessor.preprocess(vertInput)
        let fragOutput = try WPEShaderPreprocessor.preprocess(fragInput)

        // 5. Compile shaders (combo-aware cache key)
        let comboCacheComponent = WEComboResolver.cacheKeyComponent(combos: resolvedCombos)

        let libraries = try transpiler.transpilePair(vertex: ShaderTranspiler.Request(
            glsl330Source: vertOutput.glsl330,
            stage: .vertex,
            cacheKey: comboCacheComponent,
            materialPath: pass.shader
        ), fragment: ShaderTranspiler.Request(
            glsl330Source: fragOutput.glsl330,
            stage: .fragment,
            cacheKey: comboCacheComponent,
            materialPath: pass.shader
        ))
        let vertLibrary = libraries.vertex
        let fragLibrary = libraries.fragment

        // 6. Get MTLFunctions
        guard let vertFunc = vertLibrary.makeFunction(name: "main0") else {
            throw SceneRendererError.metalError("No 'main0' in vertex library for \(pass.shader)")
        }
        guard let fragFunc = fragLibrary.makeFunction(name: "main0") else {
            throw SceneRendererError.metalError("No 'main0' in fragment library for \(pass.shader)")
        }

        // 7. Create pipeline state (with reflection for uniform layout discovery)
        let pipelineDesc = MTLRenderPipelineDescriptor()
        pipelineDesc.vertexFunction = vertFunc
        pipelineDesc.fragmentFunction = fragFunc
        pipelineDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        // Blend mode
        let blendMode = blendModeOverride ?? WEBlendMode(from: pass.blending)
        if blendMode.isBlendingEnabled {
            pipelineDesc.colorAttachments[0].isBlendingEnabled = true
            pipelineDesc.colorAttachments[0].sourceRGBBlendFactor = Self.metalBlendFactor(blendMode.sourceRGB)
            pipelineDesc.colorAttachments[0].destinationRGBBlendFactor = Self.metalBlendFactor(blendMode.destinationRGB)
            pipelineDesc.colorAttachments[0].sourceAlphaBlendFactor = Self.metalBlendFactor(blendMode.sourceAlpha)
            pipelineDesc.colorAttachments[0].destinationAlphaBlendFactor = Self.metalBlendFactor(blendMode.destinationAlpha)
        }

        // Vertex descriptor for WE shaders: a_Position(float3) + a_TexCoord(float2) + a_TexCoordVec4(float4)
        // Use buffer index 30 to avoid conflict with spirv-cross uniform buffers (0-10)
        var vertexDesc = MTLVertexDescriptor()
        vertexDesc.attributes[0].format = .float3
        vertexDesc.attributes[0].offset = 0
        vertexDesc.attributes[0].bufferIndex = 30
        vertexDesc.attributes[1].format = .float2
        vertexDesc.attributes[1].offset = 12
        vertexDesc.attributes[1].bufferIndex = 30
        vertexDesc.attributes[2].format = .float4
        vertexDesc.attributes[2].offset = 20
        vertexDesc.attributes[2].bufferIndex = 30
        vertexDesc.layouts[30].stride = 36
        vertexDesc.layouts[30].stepFunction = .perVertex
        if meshStride != 0 {
            vertexDesc = MTLVertexDescriptor()
            for input in vertFunc.vertexAttributes ?? [] where input.isActive {
                let attribute = vertexDesc.attributes[input.attributeIndex]!
                attribute.bufferIndex = 30
                switch input.name {
                case "a_Position": attribute.format = .float3; attribute.offset = 0
                case "a_Normal": attribute.format = .float3; attribute.offset = 12
                case "a_TexCoord": attribute.format = .float2; attribute.offset = 24
                case "a_Color" where meshStride == 12: attribute.format = .float4; attribute.offset = 32
                default: throw SceneRendererError.metalError("Unsupported model vertex input: " + input.name)
                }
            }
            vertexDesc.layouts[30].stride = meshStride * MemoryLayout<Float>.stride
        } else if bindSkinAttributes {
            // Declaration order varies across authors. Use the linked Metal
            // attribute locations instead of assuming a_Position is first.
            let attributes = vertFunc.vertexAttributes ?? []
            guard !attributes.isEmpty else { throw SceneRendererError.metalError("Missing skin inputs") }
            for input in attributes where input.isActive {
                let attribute = vertexDesc.attributes[input.attributeIndex]!
                attribute.bufferIndex = 30
                switch input.name {
                case "a_Position": attribute.format = .float3; attribute.offset = 0
                case "a_TexCoord": attribute.format = .float2; attribute.offset = 12
                case "a_BlendIndices": attribute.format = .uint4; attribute.offset = 20
                case "a_BlendWeights": attribute.format = .float4; attribute.offset = 36
                default: throw SceneRendererError.metalError("Unsupported skin vertex input: " + input.name)
                }
            }
            vertexDesc.layouts[30].stride = 52
        }
        pipelineDesc.vertexDescriptor = vertexDesc

        // Create with reflection
        var reflection: MTLRenderPipelineReflection?
        let pipelineState: MTLRenderPipelineState
        do {
            pipelineState = try device.makeRenderPipelineState(
                descriptor: pipelineDesc,
                options: .argumentInfo,
                reflection: &reflection
            )
        } catch {
            throw SceneRendererError.metalError("Pipeline state failed for \(pass.shader): \(error.localizedDescription)")
        }

        // 8. Discover uniform buffer layouts from reflection
        // 8. Discover uniform bindings from reflection
        var vertexLayout: WEUniformBufferLayout?
        var fragmentLayout: WEUniformBufferLayout?
        var bindings = WEUniformBindings()
        if let refl = reflection {
            vertexLayout = WEUniformBufferLayout.fromReflection(
                reflection: refl, stage: .vertex, bufferIndex: 1
            )
            fragmentLayout = WEUniformBufferLayout.fromReflection(
                reflection: refl, stage: .fragment, bufferIndex: 0
            )
            bindings = WEUniformBindings.fromReflection(refl, vertexBufferIndexForVertices: 30)
        }

        // 9. Load textures
        // Pre-pass: split `pass.textures` entries into VFS paths vs runtime
        // render-target names (`_rt_*`). Mirrors
        // catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:220-244
        // (`ParseSpecTexName` — recognizes `_rt_FullFrameBuffer` etc. as
        // engine-managed render targets, not VFS files).
        //
        // Without this split, `loadPassTextures` would try to read
        // `materials/_rt_FullFrameBuffer.tex` from the wallpaper package and
        // silently fall back to nil, leaving the composelayer material's
        // `g_Texture0` unbound at draw time (visible as a (1,1,1,0) center
        // pixel — the audio-visualization bug surfaced on object 159 of
        // wallpaper 2842323353).
        var runtimeRenderTargetSlots: [UInt: String] = [:]
        let prefilteredTextures: [String?] = pass.textures.enumerated().map { (slot, name) in
            guard let name = name, !name.isEmpty else { return name }
            if name.hasPrefix("_rt_") {
                runtimeRenderTargetSlots[UInt(slot)] = name
                return nil
            }
            return name
        }
        var support: WETexturePixelBounds?
        let inspect = inspectSparseLayers && blendMode == .disabled
            && WESparseLayerPolicy.isPlainImage(
                vertex: Self.sha256Hex(Data(vertOutput.glsl330.utf8)),
                fragment: Self.sha256Hex(Data(fragOutput.glsl330.utf8))
            )
        var contentRect: WEImageContentRect?
        let initialTextureLoad = loadPassTexturesWithMetadata(
            prefilteredTextures,
            resolver: resolver,
            device: device,
            logger: logger,
            captureContentRect: { contentRect = $0 },
            captureSupport: inspect ? { support = $0 } : nil
        )
        var textures = initialTextureLoad.textures
        var videoTexturesBySlot = initialTextureLoad.videoTexturesBySlot
        var texturesByName: [String: MTLTexture] = [:]

        // Material passes can also declare sampler defaults that resolve to
        // runtime render targets such as `_rt_FullFrameBuffer` (for
        // composelayer / copybackground objects). Mirror the effect-pass path:
        // carry `_rt_*` slots forward for per-frame resolution instead of
        // trying to load them from package VFS.
        let samplerDefaults = Self.extractSamplerDefaults(vertSource: vertSource, fragSource: fragSource)
        let maxSlot = samplerDefaults.keys.max() ?? -1
        if maxSlot >= textures.count {
            textures.append(contentsOf: Array<MTLTexture?>(repeating: nil, count: maxSlot - textures.count + 1))
        }
        for (slot, texPath) in samplerDefaults {
            if slot < textures.count, let existing = textures[slot] {
                texturesByName["g_Texture\(slot)"] = existing
                continue
            }
            // Slot already routed to a runtime RT by the pre-pass above —
            // skip VFS lookup attempts.
            if runtimeRenderTargetSlots[UInt(slot)] != nil { continue }
            guard let texPath = texPath, !texPath.isEmpty else { continue }
            if texPath.hasPrefix("_rt_") {
                runtimeRenderTargetSlots[UInt(slot)] = texPath
                continue
            }
            let candidates = [
                texPath.hasSuffix(".tex") ? texPath : "materials/\(texPath).tex",
                "materials/\(texPath).tex"
            ]
            for candidate in candidates {
                if let texData = try? resolver.read(candidate),
                   let decoded = try? WETextureDecoder.decode(texData) {
                    let videoPlayer = videoTexturePlayer(
                        image: decoded,
                        device: device,
                        diagnosticPath: candidate
                    )
                    guard let texture = videoPlayer?.currentTexture
                        ?? WETextureUploader.upload(
                            decoded,
                            device: device,
                            downsampleFactor: textureDownsampleFactor,
                            diagPath: candidate
                        ) else { continue }
                    textures[slot] = texture
                    texturesByName["g_Texture\(slot)"] = texture
                    if let videoPlayer {
                        videoTexturesBySlot[slot] = videoPlayer
                    }
                    break
                }
            }
        }
        for (slot, tex) in textures.enumerated() {
            if let tex = tex, texturesByName["g_Texture\(slot)"] == nil {
                texturesByName["g_Texture\(slot)"] = tex
            }
        }

        // Sampler defaults come from pre-specialization shader source, while
        // `bindings` comes from the compiled Metal pipeline. Combo folding can
        // remove source-declared `_rt_*` samplers entirely; retaining those
        // dead slots makes the render graph look frame-dependent and also
        // issues pointless texture bindings every frame. Match by logical
        // `g_TextureN` name, then remap to Metal's reflected argument index;
        // specialization is free to reorder those indices.
        runtimeRenderTargetSlots = runtimeRenderTargetSlots.reduce(into: [:]) { live, entry in
            guard let binding = bindings.fragmentTextures.first(where: {
                $0.name == "g_Texture\(entry.key)"
            }) else { return }
            live[UInt(binding.index)] = entry.value
        }

        // 10. Cull mode and depth test
        let cullModeEnum = WECullMode(from: pass.cullmode)
        let cullMode: MTLCullMode
        switch cullModeEnum {
        case .none: cullMode = .none
        case .front: cullMode = .front
        case .back: cullMode = .back
        }

        let depthTestEnum = WEDepthTest(from: pass.depthtest)
        let depthTest: MTLCompareFunction?
        switch depthTestEnum {
        case .disabled: depthTest = nil
        case .less: depthTest = .less
        case .lessEqual: depthTest = .lessEqual
        case .equal: depthTest = .equal
        }

        var result = WELoadedMaterialPass(
            pipelineState: pipelineState,
            spriteTimeline: resolvedCombos["SPRITESHEET"] == 1 ? initialTextureLoad.spriteTimeline : nil,
            vertexLayout: vertexLayout,
            fragmentLayout: fragmentLayout,
            bindings: bindings,
            textures: textures,
            texturesByName: texturesByName,
            videoTexturesBySlot: videoTexturesBySlot,
            constantValues: pass.constantshadervalues ?? [:],
            blendMode: blendMode,
            cullMode: cullMode,
            depthTest: depthTest,
            metadata: combinedMetadata,
            shader: pass.shader,
            runtimeRenderTargetSlots: runtimeRenderTargetSlots,
            hasUniformFullFrameSamplerCertificate: WEPendingFullFrameClearPolicy
                .certifiesUniformSampler(
                    vertexSHA256: vertexSourceSHA256,
                    fragmentSHA256: fragmentSourceSHA256
                )
        )
        result.contentRect = contentRect
        if let support, let initial = initialTextureLoad.textures.first ?? nil,
           let bound = textures.first ?? nil, initial === bound,
           runtimeRenderTargetSlots.isEmpty, videoTexturesBySlot.isEmpty,
           bindings.fragmentTextures.count == 1, bindings.fragmentTextures.first?.index == 0 {
            result.sparseSupport = support
        }
        return result
    }


    // MARK: - Effect Chain Loading (M2)

    private func loadEffects(
        sceneEffects: [WESceneEffect],
        fullscreenInput: Bool,
        resolver: AssetResolver,
        device: MTLDevice,
        transpiler: ShaderTranspiler,
        logger: Logger
    ) -> [WELoadedEffect] {
        var results: [WELoadedEffect] = []

        for sceneEffect in sceneEffects {
            guard let effectFile = sceneEffect.file, !effectFile.isEmpty else {
                continue
            }

            do {
                let loaded = try loadSingleEffect(
                    sceneEffect: sceneEffect, effectFile: effectFile, fullscreenInput: fullscreenInput,
                    resolver: resolver, device: device,
                    transpiler: transpiler, logger: logger
                )
                results.append(loaded)
            } catch {
                diagnostics.record(.effect, object: diagnosticObjectID,
                                   effect: sceneEffect.id, reason: .classify(error))
                logger.warning(
                    "Effect '\(sceneEffect.name ?? effectFile, privacy: .private)' file='\(effectFile, privacy: .public)' load failed: \(String(reflecting: error), privacy: .private). Skipping."
                )
                continue
            }
        }

        return results
    }

    // Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPImageObject.cpp:80-134
    // WPImageEffect::FromFileJson — effect material paths resolve from package root.
    // Command passes (no "material" key, only "command") are skipped and do not count
    // toward the material pass index used for scene pass override alignment.
    private func loadSingleEffect(
        sceneEffect: WESceneEffect,
        effectFile: String,
        fullscreenInput: Bool,
        resolver: AssetResolver,
        device: MTLDevice,
        transpiler: ShaderTranspiler,
        logger: Logger
    ) throws -> WELoadedEffect {
        // 1. Load effect document
        let effectData = try resolver.read(effectFile)
        let effectDoc = try JSONDecoder().decode(WEEffectDocument.self, from: effectData)
        let retained = effectDoc.supportsRetainedComposite

        logger.info("[EffectLoad] effect='\(sceneEffect.name ?? effectFile, privacy: .private)' file='\(effectFile, privacy: .public)' docPassCount=\(effectDoc.passes?.count ?? 0, privacy: .public)")

        // 2. Load each effect pass
        // Mirrors WPImageObject.cpp:93-129 — command passes are skipped (only record afterpos),
        // material passes are loaded sequentially. Scene pass overrides align to material pass index.
        var loadedPasses: [WELoadedEffectPass] = []
        var materialPassIdx = 0  // Index into scene pass overrides (excludes command passes)
        if let passes = effectDoc.passes {
            for effectPass in passes {
                // Command pass: skip, do not increment materialPassIdx
                // Mirrors WPImageObject.cpp:95-100
                guard let materialPath = effectPass.material, !materialPath.isEmpty else {
                    continue
                }

                do {
                    // Mirrors WPImageObject.cpp:107-110 — material path resolves from package root.
                    // fs::GetFileContent(vfs, "/assets/" + matPath) ≡ resolver.read(matPath)
                    // No effectDir concatenation. AssetResolver already reads from package root.
                    let resolvedMatPath = materialPath

                    logger.info("[EffectLoad]   pass material='\(materialPath, privacy: .private)' resolved='\(resolvedMatPath, privacy: .private)' scenePassIdx=\(materialPassIdx, privacy: .public)")

                    let loaded = try loadEffectPass(
                        materialPath: resolvedMatPath,
                        sceneEffectPass: sceneEffect.passes?[safe: materialPassIdx],
                        resolver: resolver, device: device,
                        transpiler: transpiler, logger: logger,
                        outputFormat: Self.effectTargetFormat(
                            effectDoc.fbos?.first(where: { $0.name == effectPass.target }), retained: retained
                        ),
                        effectPassTarget: effectPass.target,
                        effectPassBind: effectPass.bind?.map { (name: $0.name, index: $0.index) } ?? []
                    )
                    loadedPasses.append(loaded)
                } catch {
                    // A failed pass must not shift later per-pass script bindings.
                    materialPassIdx += 1
                    diagnostics.record(.effectPass, object: diagnosticObjectID, pass: materialPassIdx,
                                       effect: sceneEffect.id, reason: .classify(error))
                    logger.warning("[EffectLoad]   pass \(materialPassIdx, privacy: .public) FAILED: material='\(materialPath, privacy: .private)' error=\(String(describing: error), privacy: .private)")
                    continue
                }
                materialPassIdx += 1
            }
        }

        logger.info("[EffectLoad] effect='\(sceneEffect.name ?? effectFile, privacy: .private)' loadedPasses=\(loadedPasses.count, privacy: .public)")

        // A partial filter cannot reconstruct its input. Do not composite
        // a fullscreen copy or run the remaining passes against missing data.
        let localBlur = effectDoc.supportsLocalBlur(fullscreenInput: fullscreenInput)
        if localBlur && loadedPasses.count != effectDoc.passes?.count {
            return WELoadedEffect(effectId: sceneEffect.id, passes: [], scriptName: sceneEffect.name)
        }

        // Build runtime fbo declarations from effect.json `fbos` array.
        // Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPImageObject.h:39-40.
        // Empty for single-pass effects (shake / waterwaves).
        let loadedFbos: [WELoadedEffectFbo] = (effectDoc.fbos ?? []).map { fbo in
            WELoadedEffectFbo(name: fbo.name, scale: max(1, fbo.scale), format: fbo.format, fit: fbo.fit, unique: fbo.unique)
        }

        let passesWithTarget = loadedPasses.filter { $0.target?.isEmpty == false }.count
        let passesWithBind = loadedPasses.filter { !$0.bind.isEmpty }.count
        logger.info("[EffectLoad] effect='\(sceneEffect.name ?? effectFile, privacy: .private)' fbos=\(loadedFbos.count, privacy: .public) passesWithTarget=\(passesWithTarget, privacy: .public) passesWithBind=\(passesWithBind, privacy: .public)")

        return WELoadedEffect(
            effectId: sceneEffect.id,
            passes: loadedPasses,
            visible: sceneEffect.visible,
            fbos: loadedFbos,
            supportsSignedFeedback: effectDoc.supportsSignedFeedback
                && loadedPasses.count == effectDoc.passes?.count,
            supportsScreenCache: effectDoc.supportsScreenCache
                && loadedPasses.count == effectDoc.passes?.count,
            supportsRetainedComposite: retained && loadedPasses.count == effectDoc.passes?.count,
            supportsLocalBlur: localBlur,
            scriptName: sceneEffect.name,
            // scene-user-property-visible-binding-fix Phase 1 — Commit 1
            // HONEST FLAG paired with WESceneObject.visibleUserPropertyName.
            // Forwards the user-property name retained at WESceneEffect
            // decode so the renderer's effect-level visibility resolution
            // (commit 2) can consult userPropertyOverrides per frame.
            // nil for non-user-bound effects.
            visibleUserPropertyName: sceneEffect.visibleUserPropertyName,
            visibleUserPropertyCondition: sceneEffect.visibleUserPropertyCondition
        )
    }

    private func loadEffectPass(
        materialPath: String,
        sceneEffectPass: WESceneEffectPass?,
        resolver: AssetResolver,
        device: MTLDevice,
        transpiler: ShaderTranspiler,
        logger: Logger,
        outputFormat: MTLPixelFormat = .bgra8Unorm,
        effectPassTarget: String? = nil,
        effectPassBind: [(name: String, index: Int)] = []
    ) throws -> WELoadedEffectPass {
        // 1. Load effect material
        let matData = try resolver.read(materialPath)
        let material = try JSONDecoder().decode(WEMaterialDocument.self, from: matData)

        guard let pass = material.passes.first else {
            throw SceneRendererError.sceneParseError("Effect material has no passes: \(materialPath)")
        }

        // 2. Load shader source
        let vertPath = "shaders/\(pass.shader).vert"
        let fragPath = "shaders/\(pass.shader).frag"

        let vertSource: String
        let fragSource: String
        let vertexSourceSHA256: String
        let fragmentSourceSHA256: String
        do {
            let vertData = try resolver.read(vertPath)
            vertSource = String(data: vertData, encoding: .utf8) ?? ""
            vertexSourceSHA256 = Self.sha256Hex(vertData)
            let fragData = try resolver.read(fragPath)
            fragSource = String(data: fragData, encoding: .utf8) ?? ""
            fragmentSourceSHA256 = Self.sha256Hex(fragData)
        } catch {
            throw SceneRendererError.assetNotFound("Effect shader not found: \(pass.shader)")
        }

        // 3. Parse metadata (fragment overrides vertex on name conflict)
        let vertMetadata = WEShaderMetadataParser.parse(source: vertSource)
        let fragMetadata = WEShaderMetadataParser.parse(source: fragSource)
        let combinedMetadata = Self.mergeMetadata(vertex: vertMetadata, fragment: fragMetadata)

        // 3.5. Extract per-slot sampler info from shader source (default path + combo name)
        let samplerInfo = Self.extractSamplerInfo(vertSource: vertSource, fragSource: fragSource)

        // 3.6. Auto-derive combos: if scene provides a non-empty texture at slot N,
        // and that slot has a combo annotation, set the combo to 1.
        var autoCombos: [String: Int] = [:]
        if let sceneTextures = sceneEffectPass?.textures {
            for (slot, texName) in sceneTextures.enumerated() {
                if let texName = texName, !texName.isEmpty,
                   let info = samplerInfo[slot], let combo = info.combo {
                    autoCombos[combo] = 1
                }
            }
        }

        // 3.7. Merge scene pass combos (e.g. DIRECTION, PERSPECTIVE).
        // Mirrors kde-wallpaper-plugin-ref WPImageObject.cpp:67-73 —
        // scene passes merge combos into effect material via MergePass.
        // Scene combos override auto-derived combos.
        if let sceneCombos = sceneEffectPass?.combos {
            for (key, value) in sceneCombos {
                autoCombos[key] = value
            }
        }

        // 4. Resolve combos (auto-derived + scene combos count as effect-level overrides)
        let resolvedCombos = WEComboResolver.resolve(
            passCombos: pass.combos,
            effectCombos: autoCombos,
            metadataDefaults: combinedMetadata.combos
        )

        // 5. Preprocess
        let includeResolver: @Sendable (String) throws -> String = { path in
            if let data = try? resolver.read(path) {
                return String(data: data, encoding: .utf8) ?? ""
            }
            let shadersPath = "shaders/\(path)"
            let data = try resolver.read(shadersPath)
            return String(data: data, encoding: .utf8) ?? ""
        }

        let vertOutput = try WPEShaderPreprocessor.preprocess(
            WPEShaderPreprocessor.Input(source: vertSource, stage: .vertex,
                                        defines: resolvedCombos, resolveInclude: includeResolver)
        )
        let fragOutput = try WPEShaderPreprocessor.preprocess(
            WPEShaderPreprocessor.Input(source: fragSource, stage: .fragment,
                                        defines: resolvedCombos, resolveInclude: includeResolver)
        )

        // 6. Compile
        let comboCacheComponent = WEComboResolver.cacheKeyComponent(combos: resolvedCombos)
        let libraries = try transpiler.transpilePair(vertex: ShaderTranspiler.Request(
            glsl330Source: vertOutput.glsl330, stage: .vertex,
            cacheKey: comboCacheComponent, materialPath: materialPath
        ), fragment: ShaderTranspiler.Request(
            glsl330Source: fragOutput.glsl330, stage: .fragment,
            cacheKey: comboCacheComponent, materialPath: materialPath
        ))
        let vertLibrary = libraries.vertex
        let fragLibrary = libraries.fragment

        guard let vertFunc = vertLibrary.makeFunction(name: "main0"),
              let fragFunc = fragLibrary.makeFunction(name: "main0") else {
            throw SceneRendererError.metalError("No 'main0' in effect shader library")
        }

        // 7. Pipeline state
        let pipelineDesc = MTLRenderPipelineDescriptor()
        pipelineDesc.vertexFunction = vertFunc
        pipelineDesc.fragmentFunction = fragFunc
        pipelineDesc.colorAttachments[0].pixelFormat = outputFormat

        // Mirrors kde-wallpaper-plugin-ref SceneImageEffectLayer::ResolveEffect —
        // effect passes use BlendMode::Normal which in KDE ref means src=ONE, dst=ZERO
        // (complete overwrite). See PassCommon.hpp:13-20.
        // Do NOT use the material's blending field here.
        pipelineDesc.colorAttachments[0].isBlendingEnabled = true
        pipelineDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        pipelineDesc.colorAttachments[0].destinationRGBBlendFactor = .zero
        pipelineDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        pipelineDesc.colorAttachments[0].destinationAlphaBlendFactor = .zero

        // Effect shaders use same vertex format (buffer index 30)
        let vertexDesc = MTLVertexDescriptor()
        vertexDesc.attributes[0].format = .float3
        vertexDesc.attributes[0].offset = 0
        vertexDesc.attributes[0].bufferIndex = 30
        vertexDesc.attributes[1].format = .float2
        vertexDesc.attributes[1].offset = 12
        vertexDesc.attributes[1].bufferIndex = 30
        vertexDesc.attributes[2].format = .float4
        vertexDesc.attributes[2].offset = 20
        vertexDesc.attributes[2].bufferIndex = 30
        vertexDesc.layouts[30].stride = 36
        vertexDesc.layouts[30].stepFunction = .perVertex
        pipelineDesc.vertexDescriptor = vertexDesc

        var reflection: MTLRenderPipelineReflection?
        let pipelineState = try device.makeRenderPipelineState(
            descriptor: pipelineDesc, options: .argumentInfo, reflection: &reflection
        )

        // 8. Uniform layouts
        // 8. Uniform bindings + layouts
        var vertexLayout: WEUniformBufferLayout?
        var fragmentLayout: WEUniformBufferLayout?
        var bindings = WEUniformBindings()
        if let refl = reflection {
            vertexLayout = WEUniformBufferLayout.fromReflection(reflection: refl, stage: .vertex, bufferIndex: 1)
            fragmentLayout = WEUniformBufferLayout.fromReflection(reflection: refl, stage: .fragment, bufferIndex: 0)
            bindings = WEUniformBindings.fromReflection(refl, vertexBufferIndexForVertices: 30)
        }

        // 9. Load textures
        // Parse sampler bindings from shader source to find default texture paths
        let rg88VectorFieldSlots = Self.extractRG88VectorFieldSamplerSlots(
            vertSource: vertSource,
            fragSource: fragSource
        )
        let r8OpacityMaskSlots = Self.extractOpacityMaskSamplerSlots(
            vertSource: vertSource,
            fragSource: fragSource
        )
        let initialTextureLoad = loadPassTexturesWithMetadata(
            pass.textures,
            resolver: resolver,
            device: device,
            logger: logger,
            rg88VectorFieldSlots: rg88VectorFieldSlots,
            r8OpacityMaskSlots: r8OpacityMaskSlots
        )
        var textures = initialTextureLoad.textures
        var flowMaskBounds = initialTextureLoad.flowMaskBounds
        var opacityMaskBounds = initialTextureLoad.opacityMaskBounds
        var texturesByName: [String: MTLTexture] = [:]
        var clampUVsByName: [String: Bool] = [:]
        for (slot, flags) in initialTextureLoad.flags.enumerated() {
            if let flags {
                clampUVsByName["g_Texture\(slot)"] = flags.contains(.clampUVs)
            }
        }

        // Extract sampler defaults from shader source
        let samplerDefaults = Self.extractSamplerDefaults(vertSource: vertSource, fragSource: fragSource)
        let maxSlot = samplerDefaults.keys.max() ?? -1
        if maxSlot >= textures.count {
            textures.append(contentsOf: Array<MTLTexture?>(repeating: nil, count: maxSlot - textures.count + 1))
        }
        // scene-3219908811-color-blend-mode-effectpassthrough Commit 1:
        // Collect _rt_* annotations for runtime resolution by SceneRenderer
        // instead of attempting VFS load (which would fail silently).
        // Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:850
        // SceneImageEffectLayer resolution of _rt_*-annotated sampler defaults.
        var runtimeRenderTargetSlots: [UInt: String] = [:]
        for (slot, texPath) in samplerDefaults {
            // Already loaded from material's textures field?
            if slot < textures.count, let existing = textures[slot] {
                texturesByName["g_Texture\(slot)"] = existing
                continue
            }
            guard let texPath = texPath, !texPath.isEmpty else { continue }
            // _rt_* annotations are runtime render targets, not VFS files.
            // Route to runtimeRenderTargetSlots for per-frame resolution by SceneRenderer.
            if texPath.hasPrefix("_rt_") {
                runtimeRenderTargetSlots[UInt(slot)] = texPath
                continue
            }
            // Try to load the texture
            let candidates = [
                texPath.hasSuffix(".tex") ? texPath : "materials/\(texPath).tex",
                "materials/\(texPath).tex"
            ]
            for candidate in candidates {
                if let texData = try? resolver.read(candidate),
                   let decoded = try? WETextureDecoder.decode(texData),
                   let texture = WETextureUploader.upload(
                       decoded,
                       device: device,
                       downsampleFactor: textureDownsampleFactor,
                       diagPath: candidate,
                       rg88Usage: rg88VectorFieldSlots.contains(slot) ? .vectorField : .luminanceAlpha
                   ) {
                    textures[slot] = texture
                    texturesByName["g_Texture\(slot)"] = texture
                    clampUVsByName["g_Texture\(slot)"] = decoded.flags.contains(.clampUVs)
                    if rg88VectorFieldSlots.contains(slot) {
                        let mipLevel = textureDownsampleFactor < 1.0 && decoded.mipmaps.count > 1 ? 1 : 0
                        flowMaskBounds[slot] = WETextureDecoder.rg88FlowMaskBounds(
                            in: decoded,
                            mipLevel: mipLevel
                        )
                    }
                    if r8OpacityMaskSlots.contains(slot) {
                        let mipLevel = textureDownsampleFactor < 1.0 && decoded.mipmaps.count > 1 ? 1 : 0
                        opacityMaskBounds[slot] = WETextureDecoder.r8NonZeroMaskBounds(
                            in: decoded,
                            mipLevel: mipLevel
                        )
                    }
                    break
                }
            }
            if textures[slot] == nil {
            }
        }
        // Also include any explicitly loaded material textures by their slot name
        for (slot, tex) in textures.enumerated() {
            if let tex = tex, texturesByName["g_Texture\(slot)"] == nil {
                texturesByName["g_Texture\(slot)"] = tex
            }
        }

        // Source annotations can name render targets that a specialized
        // shader no longer reads. Reflection is authoritative for the active
        // pipeline: match logical names and retain the reflected Metal index.
        runtimeRenderTargetSlots = runtimeRenderTargetSlots.reduce(into: [:]) { live, entry in
            guard let binding = bindings.fragmentTextures.first(where: {
                $0.name == "g_Texture\(entry.key)"
            }) else { return }
            live[UInt(binding.index)] = entry.value
        }

        // 9.5. Apply scene-level texture overrides (e.g., MASK textures from scene.json)
        if let sceneTextures = sceneEffectPass?.textures {
            for (slot, texName) in sceneTextures.enumerated() {
                guard let texName = texName, !texName.isEmpty else { continue }
                let candidates = [
                    texName.hasSuffix(".tex") ? texName : "materials/\(texName).tex",
                    "materials/\(texName).tex"
                ]
                for candidate in candidates {
                    if let texData = try? resolver.read(candidate),
                       let decoded = try? WETextureDecoder.decode(texData),
                       let texture = WETextureUploader.upload(
                           decoded,
                           device: device,
                           downsampleFactor: textureDownsampleFactor,
                           diagPath: candidate,
                           rg88Usage: rg88VectorFieldSlots.contains(slot) ? .vectorField : .luminanceAlpha
                       ) {
                        if slot >= textures.count {
                            textures.append(contentsOf: Array<MTLTexture?>(repeating: nil, count: slot - textures.count + 1))
                        }
                        textures[slot] = texture
                        texturesByName["g_Texture\(slot)"] = texture
                        clampUVsByName["g_Texture\(slot)"] = decoded.flags.contains(.clampUVs)
                        if rg88VectorFieldSlots.contains(slot) {
                            let mipLevel = textureDownsampleFactor < 1.0 && decoded.mipmaps.count > 1 ? 1 : 0
                            flowMaskBounds[slot] = WETextureDecoder.rg88FlowMaskBounds(
                                in: decoded,
                                mipLevel: mipLevel
                            )
                        }
                        if r8OpacityMaskSlots.contains(slot) {
                            let mipLevel = textureDownsampleFactor < 1.0 && decoded.mipmaps.count > 1 ? 1 : 0
                            opacityMaskBounds[slot] = WETextureDecoder.r8NonZeroMaskBounds(
                                in: decoded,
                                mipLevel: mipLevel
                            )
                        }
                        break
                    }
                }
            }
        }

        // 10. Merge constant values from material + scene override
        var constantValues = pass.constantshadervalues ?? [:]
        if let sceneOverride = sceneEffectPass?.constantshadervalues {
            for (k, v) in sceneOverride {
                constantValues[k] = v
            }
        }

        let liveTextureNames = Set(bindings.fragmentTextures.map(\.name))
        let liveFlowMaskBounds = flowMaskBounds.filter {
            liveTextureNames.contains("g_Texture\($0.key)")
        }
        let liveOpacityMaskBounds = opacityMaskBounds.filter {
            liveTextureNames.contains("g_Texture\($0.key)")
        }
        let energySavingROI: WELoadedEffectPassROI? = {
            // Sampler metadata describes a texture, but custom shaders remain
            // free to do unrelated full-frame work. Only exact source variants
            // whose outside-mask identity behavior has been audited may use
            // ROI. Unknown or modified shaders stay on the full-target path.
            let sourceCertificate = FlowMaskShaderSourceCertificate(
                vertexSHA256: vertexSourceSHA256,
                fragmentSHA256: fragmentSourceSHA256
            )
            guard runtimeRenderTargetSlots.isEmpty,
                  effectPassTarget?.isEmpty != false,
                  effectPassBind.isEmpty else {
                return nil
            }

            guard let rule = Self.certifiedMaskLocalShaderSources[sourceCertificate],
                  rule.requiredCombos.allSatisfy({ (resolvedCombos[$0.key] ?? 0) == $0.value }) else {
                return nil
            }

            let bounds: WETexturePixelBounds?
            switch rule.kind {
            case .rg88Flow:
                bounds = liveFlowMaskBounds[rule.textureSlot]
            case .r8Opacity:
                bounds = liveOpacityMaskBounds[rule.textureSlot]
            }
            guard let bounds else { return nil }
            return WELoadedEffectPassROI(textureSlot: rule.textureSlot, bounds: bounds)
        }()

        var userTexturePropertiesBySlot: [Int: String] = [:]
        if let userTextures = sceneEffectPass?.usertextures {
            for (slot, rawValue) in userTextures.enumerated() {
                guard case .string(let propertyName)? = rawValue,
                      !propertyName.isEmpty,
                      !propertyName.hasPrefix("$") else {
                    continue
                }
                userTexturePropertiesBySlot[slot] = propertyName
            }
        }

        var result = WELoadedEffectPass(
            pipelineState: pipelineState,
            vertexLayout: vertexLayout,
            fragmentLayout: fragmentLayout,
            bindings: bindings,
            textures: textures,
            texturesByName: texturesByName,
            clampUVsByName: clampUVsByName,
            userTexturePropertiesBySlot: userTexturePropertiesBySlot,
            energySavingROI: energySavingROI,
            constantValues: constantValues,
            blendMode: .disabled,  // Effect pass blend is hardcoded in pipeline (src=ONE, dst=ZERO)
            metadata: combinedMetadata,
            target: effectPassTarget,
            bind: effectPassBind,
            runtimeRenderTargetSlots: runtimeRenderTargetSlots
        )
        if inspectSparseLayers,
           userTexturePropertiesBySlot.isEmpty, runtimeRenderTargetSlots.isEmpty,
           effectPassTarget?.isEmpty != false, effectPassBind.isEmpty,
           let flow = texturesByName["g_Texture1"],
           [.rg8Unorm, .rgba8Unorm, .bgra8Unorm].contains(flow.pixelFormat) {
            result.hasBoundedShakeCertificate = WESparseLayerPolicy.isBoundedShake(
                vertex: Self.sha256Hex(Data(vertOutput.glsl330.utf8)),
                fragment: Self.sha256Hex(Data(fragOutput.glsl330.utf8))
            )
        }
        return result
    }

    // MARK: - Texture Loading

    /// Extracts default texture paths and combo names for sampler2D uniforms from shader source.
    /// Returns map from slot index → (default path, combo name)
    /// Example: `uniform sampler2D g_Texture2; // {"default":"util/noise"}` → [2: ("util/noise", nil)]
    /// Example: `uniform sampler2D g_Texture1; // {"combo":"MASK"}` → [1: (nil, "MASK")]
    static func extractSamplerInfo(vertSource: String, fragSource: String) -> [Int: (defaultPath: String?, combo: String?)] {
        var result: [Int: (defaultPath: String?, combo: String?)] = [:]
        for source in [vertSource, fragSource] {
            for line in source.components(separatedBy: "\n") {
                guard line.contains("uniform sampler") else { continue }
                guard let nameMatch = Self.matchSamplerName(line) else { continue }
                let (_, slot) = nameMatch

                var defaultPath: String? = nil
                var comboName: String? = nil

                if let jsonRange = line.range(of: "// {") {
                    var jsonStr = String(line[jsonRange.lowerBound...])
                    jsonStr = String(jsonStr.dropFirst(3))
                    if let data = jsonStr.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let hidden = obj["hidden"] as? Bool ?? false
                        if let def = obj["default"] as? String, !def.isEmpty {
                            if !hidden || def.hasPrefix("_rt_") {
                                defaultPath = def
                            }
                        }
                        if let combo = obj["combo"] as? String, !combo.isEmpty {
                            comboName = combo
                        }
                    }
                }

                result[slot] = (defaultPath, comboName)
            }
        }
        return result
    }

    /// Extracts default texture paths for sampler2D uniforms from shader source.
    /// Returns map from slot index → texture path (or nil for "hidden" samplers).
    /// Example: `uniform sampler2D g_Texture2; // {"default":"util/noise"}` → [2: "util/noise"]
    static func extractSamplerDefaults(vertSource: String, fragSource: String) -> [Int: String?] {
        let info = extractSamplerInfo(vertSource: vertSource, fragSource: fragSource)
        return info.mapValues { $0.defaultPath }
    }

    /// Finds sampler slots whose shader metadata declares a two-channel flow
    /// vector. Their RG88 textures must remain RG, rather than being expanded
    /// with the sprite-oriented luminance/alpha swizzle.
    static func extractRG88VectorFieldSamplerSlots(
        vertSource: String,
        fragSource: String
    ) -> Set<Int> {
        var slots: Set<Int> = []
        for source in [vertSource, fragSource] {
            for line in source.components(separatedBy: "\n") {
                guard line.contains("uniform sampler"),
                      let (_, slot) = Self.matchSamplerName(line),
                      let jsonRange = line.range(of: "// {") else { continue }

                let json = String(line[jsonRange.lowerBound...].dropFirst(3))
                guard let data = json.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let mode = object["mode"] as? String else { continue }

                if mode.caseInsensitiveCompare("flowmask") == .orderedSame {
                    slots.insert(slot)
                }
            }
        }
        return slots
    }

    /// Finds sampler slots whose source metadata declares an opacity mask.
    /// Bounds are only consumed after the complete vertex/fragment source pair
    /// passes the certificate gate below; metadata alone never authorizes ROI.
    static func extractOpacityMaskSamplerSlots(
        vertSource: String,
        fragSource: String
    ) -> Set<Int> {
        var slots: Set<Int> = []
        for source in [vertSource, fragSource] {
            for line in source.components(separatedBy: "\n") {
                guard line.contains("uniform sampler"),
                      let (_, slot) = Self.matchSamplerName(line),
                      let jsonRange = line.range(of: "// {") else { continue }

                let json = String(line[jsonRange.lowerBound...].dropFirst(3))
                guard let data = json.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let mode = object["mode"] as? String else { continue }

                if mode.caseInsensitiveCompare("opacitymask") == .orderedSame {
                    slots.insert(slot)
                }
            }
        }
        return slots
    }

    /// Audited Wallpaper Engine flow-mask shaders for which a neutral
    /// `(127, 127)` mask texel leaves the input unchanged apart from the tiny
    /// UNORM quantization drift documented by energy-saving mode. Hashing the
    /// source, rather than trusting a shader path, prevents a custom wallpaper
    /// from reusing a familiar name with different full-frame semantics.
    private struct FlowMaskShaderSourceCertificate: Hashable {
        let vertexSHA256: String
        let fragmentSHA256: String
    }

    /// A source certificate is deliberately coupled to the exact semantic
    /// mask kind, texture slot, and combo state that made the shader audit
    /// safe. Metadata alone is never enough to authorize cropped rendering.
    private enum CertifiedMaskKind {
        case rg88Flow
        case r8Opacity
    }

    private struct CertifiedMaskLocalRule {
        let kind: CertifiedMaskKind
        let textureSlot: Int
        let requiredCombos: [String: Int]
    }

    private static let certifiedFlowMaskShaderSources: Set<FlowMaskShaderSourceCertificate> = [
        // Built-in waterflow variants. The executable code is mask-local;
        // the source revisions differ in editor metadata only.
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "45803f340c80659ca4726cdea107eb017e7638a64a1b9ff7d30093d1938a738e",
            fragmentSHA256: "20928cfc8b69497820cd70dc98d18f32398ba4737077720ffc026fa30eb62"
        ),
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "45803f340c80659ca4726cdea107eb017e7638a64a1b9ff7d30093d1938a738e",
            fragmentSHA256: "20928cfc8b69497820cd70dc98d18f32398ba473707e1c72363670707af6dc7f"
        ),
        // Audited Workshop waterflow variant (metadata ordering differs).
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "45803f340c80659ca4726cdea107eb017e7638a64a1b9ff7d30093d1938a738e",
            fragmentSHA256: "bc10c3984305dd601abb73f3314f733fae3c573e9b73f2fe99e86a2f4d3b1304"
        ),
        // Built-in shake. A neutral RG88 direction vector leaves only the
        // same tiny UNORM quantization drift accepted by Energy Saving.
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "9b884c23ad3e38cb7fa76330bf98d8f7029653c3a73f7a732f1cfd3c3829c4bc",
            fragmentSHA256: "9f3d003499dea2870d2f49692c7d859e38499f35f82574daaebccbce0b0d57ac"
        ),
        // Older built-in shake source: identical outside-mask behavior; only
        // the optional time-offset sampler declaration differs.
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "9b884c23ad3e38cb7fa76330bf98d8f7029653c3a73f7a732f1cfd3c3829c4bc",
            fragmentSHA256: "f8734c9237d2393bab81b06db8d54cfa6afb64d1687edbf7572db3be52ee27cf"
        )
    ]

    /// Audited opacity-mask effects whose output is the input texture wherever
    /// the controlling R8 mask is zero. Source-pair hashing makes this a
    /// renderer-wide semantic certificate rather than a wallpaper-id special
    /// case. Pixel Exact never consults these bounds.
    private static let certifiedOpacityMaskShaderSources: Set<FlowMaskShaderSourceCertificate> = [
        // Built-in iris: zero mask multiplies displacement to zero.
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "369a7485ca3211761120fbf84de55e9592c2bb7e0b4e1f7d866a9fcaaf32d5ed",
            fragmentSHA256: "f768ff800f6fccaf1e5d2e0fd032932a9e5ff41863e4114989e8351e14074651"
        ),
        // Built-in water ripple: zero mask leaves texCoord unchanged.
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "e1347f6f4dbec03106514592f652e9f63e6a75dc6e6c3cd8c76138c34dc2e7a4",
            fragmentSHA256: "21bcc2216765fd09804331dec96b9aa94aa4b15e4b5957c6b001371e1e82e38a"
        ),
        // Older water-ripple source; executable code matches the built-in
        // variant and differs only in uniform range metadata.
        FlowMaskShaderSourceCertificate(
            vertexSHA256: "e1347f6f4dbec03106514592f652e9f63e6a75dc6e6c3cd8c76138c34dc2e7a4",
            fragmentSHA256: "d4202837797487b72c746ef9f95a718ee270a901cf1c27a8259474855af856be"
        )
    ]

    /// Renderer-wide allow-list for mask-local effects. Every entry is based
    /// on a complete source audit; custom or updated shader sources fall back
    /// to full-target rendering until they are audited independently.
    private static let certifiedMaskLocalShaderSources: [
        FlowMaskShaderSourceCertificate: CertifiedMaskLocalRule
    ] = {
        var rules = Dictionary(uniqueKeysWithValues: certifiedFlowMaskShaderSources.map {
            (
                $0,
                CertifiedMaskLocalRule(
                    kind: .rg88Flow,
                    textureSlot: 1,
                    requiredCombos: [:]
                )
            )
        })

        for certificate in certifiedOpacityMaskShaderSources {
            let isIris = certificate.vertexSHA256 ==
                "369a7485ca3211761120fbf84de55e9592c2bb7e0b4e1f7d866a9fcaaf32d5ed"
            rules[certificate] = CertifiedMaskLocalRule(
                kind: .r8Opacity,
                textureSlot: 1,
                requiredCombos: isIris
                    ? ["MASK": 1, "BACKGROUND": 0]
                    : ["MASK": 1, "SPECULAR": 0]
            )
        }
        return rules
    }()

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Parses a uniform sampler line to extract the name and slot index.
    /// `uniform sampler2D g_Texture2; ...` → ("g_Texture2", 2)
    private static func matchSamplerName(_ line: String) -> (String, Int)? {
        // Find sampler name after "sampler2D " or "samplerCube "
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let samplerRange = trimmed.range(of: "sampler") else { return nil }
        let afterSampler = trimmed[samplerRange.upperBound...]
        // Skip "2D " or "Cube " etc
        guard let spaceIdx = afterSampler.firstIndex(of: " ") else { return nil }
        let afterType = afterSampler[afterSampler.index(after: spaceIdx)...].trimmingCharacters(in: .whitespaces)

        // Extract name up to ; or [ or space
        var name = ""
        for ch in afterType {
            if ch == ";" || ch == " " || ch == "[" || ch == "\t" { break }
            name.append(ch)
        }
        guard name.hasPrefix("g_Texture") else { return nil }
        let suffix = String(name.dropFirst("g_Texture".count))
        guard let slot = Int(suffix) else { return nil }
        return (name, slot)
    }

    func loadPassTextures(
        _ textureNames: [String?],
        resolver: AssetResolver,
        device: MTLDevice,
        logger: Logger
    ) -> [MTLTexture?] {
        let result = loadPassTexturesWithMetadata(textureNames, resolver: resolver, device: device, logger: logger)
        return result.textures
    }

    /// Same as loadPassTextures but also returns spritesheet metadata for the first texture (slot 0).
    func loadPassTexturesWithMetadata(
        _ textureNames: [String?],
        resolver: AssetResolver,
        device: MTLDevice,
        logger: Logger,
        rg88VectorFieldSlots: Set<Int> = [],
        r8OpacityMaskSlots: Set<Int> = [],
        captureContentRect: ((WEImageContentRect) -> Void)? = nil,
        captureSupport: ((WETexturePixelBounds) -> Void)? = nil
    ) -> (
        textures: [MTLTexture?],
        spritesheets: [WETextureSpritesheet?],
        spriteTimeline: WESpriteTimeline?,
        flags: [WETextureFlags?],
        flowMaskBounds: [Int: WETexturePixelBounds],
        opacityMaskBounds: [Int: WETexturePixelBounds],
        videoTexturesBySlot: [Int: WEVideoTexturePlayer]
    ) {
        var textures: [MTLTexture?] = []
        var spritesheets: [WETextureSpritesheet?] = []
        var spriteTimeline: WESpriteTimeline?
        var flags: [WETextureFlags?] = []
        var flowMaskBounds: [Int: WETexturePixelBounds] = [:]
        var opacityMaskBounds: [Int: WETexturePixelBounds] = [:]
        var videoTexturesBySlot: [Int: WEVideoTexturePlayer] = [:]
        for (slot, name) in textureNames.enumerated() {
            guard let name = name, !name.isEmpty else {
                textures.append(nil)
                spritesheets.append(nil)
                flags.append(nil)
                continue
            }
            do {
                let texPath = name.hasSuffix(".tex") ? name : "materials/\(name).tex"
                let texData = try resolver.read(texPath)
                let decoded = try WETextureDecoder.decode(texData)
                let videoPlayer = videoTexturePlayer(
                    image: decoded,
                    device: device,
                    diagnosticPath: texPath
                )
                let texture = videoPlayer?.currentTexture ?? WETextureUploader.upload(
                        decoded,
                        device: device,
                        downsampleFactor: textureDownsampleFactor,
                        diagPath: texPath,
                        rg88Usage: rg88VectorFieldSlots.contains(slot) ? .vectorField : .luminanceAlpha,
                        captureSupport: slot == 0 && decoded.spritesheet == nil ? captureSupport : nil
                    )
                textures.append(texture)
                spritesheets.append(decoded.spritesheet)
                if slot == 0 {
                    spriteTimeline = decoded.spriteTimeline
                    if texture != nil, let captureContentRect, let rect = WEImageContentRect(decoded) {
                        captureContentRect(rect)
                    }
                }
                flags.append(decoded.flags)
                if let videoPlayer {
                    videoTexturesBySlot[slot] = videoPlayer
                    logger.info("[VideoTextureDiag] path=\(texPath, privacy: .private) size=\(texture?.width ?? 0)x\(texture?.height ?? 0) result=active")
                }
                if texture != nil, rg88VectorFieldSlots.contains(slot) {
                    let mipLevel = textureDownsampleFactor < 1.0 && decoded.mipmaps.count > 1 ? 1 : 0
                    flowMaskBounds[slot] = WETextureDecoder.rg88FlowMaskBounds(
                        in: decoded,
                        mipLevel: mipLevel
                    )
                }
                if texture != nil, r8OpacityMaskSlots.contains(slot) {
                    let mipLevel = textureDownsampleFactor < 1.0 && decoded.mipmaps.count > 1 ? 1 : 0
                    opacityMaskBounds[slot] = WETextureDecoder.r8NonZeroMaskBounds(
                        in: decoded,
                        mipLevel: mipLevel
                    )
                }
            } catch {
                // A sampler default may still supply this input. Do not call it
                // a missing visible layer, or report runtime render targets as files.
                if !name.hasPrefix("_rt_"), let id = diagnosticObjectID {
                    diagnostics.record(.textureInput, object: id)
                }
                logger.warning("Texture load failed for '\(name)': \(String(describing: error))")
                textures.append(nil)
                spritesheets.append(nil)
                flags.append(nil)
            }
        }
        return (
            textures,
            spritesheets,
            spriteTimeline,
            flags,
            flowMaskBounds,
            opacityMaskBounds,
            videoTexturesBySlot
        )
    }

    /// Returns one player per video asset for the lifetime of the current
    /// scene load. Non-video images deliberately bypass the cache and retain
    /// the existing static upload path.
    private func videoTexturePlayer(
        image: WETextureImage,
        device: MTLDevice,
        diagnosticPath: String
    ) -> WEVideoTexturePlayer? {
        guard image.isVideo else { return nil }

        if Self.sharedSceneVideoTexturePlayersEnabled,
           let existing = videoTexturePlayersByAssetPath[diagnosticPath] {
            return existing
        }

        guard let player = WEVideoTexturePlayer(
            image: image,
            device: device,
            diagnosticPath: diagnosticPath
        ) else {
            return nil
        }

        if Self.sharedSceneVideoTexturePlayersEnabled {
            videoTexturePlayersByAssetPath[diagnosticPath] = player
        }
        return player
    }

    private func loadFallbackTexture(
        pass: WEMaterialPass,
        resolver: AssetResolver,
        device: MTLDevice
    ) -> MTLTexture {
        if let texName = pass.textures.first, let name = texName, !name.isEmpty {
            let texPath = name.hasSuffix(".tex") ? name : "materials/\(name).tex"
            if let texData = try? resolver.read(texPath),
               let decoded = try? WETextureDecoder.decode(texData),
               let texture = WETextureUploader.upload(decoded, device: device, downsampleFactor: textureDownsampleFactor, diagPath: texPath) {
                return texture
            }
        }
        // Tier 3 fallback was previously a 1x1 magenta texture, which produced a
        // visible magenta block whenever a Workshop shader had GLSL it could not
        // compile (e.g. HLSL-permissive `max(0, vec3)` / `mix(vec4, vec3, ...)` —
        // both of which are common in third-party effect materials and CANNOT be
        // safely auto-rewritten without a full GLSL type checker). The magenta
        // block was actually highlighting the failure but to end users it just
        // looked like a broken wallpaper. Switch to a 1x1 transparent black texture
        // so the failed object renders with whatever blend mode it has into a
        // transparent quad — visually equivalent to "the shader is broken so this
        // layer just shows through to whatever's behind". This degrades gracefully
        // for buggy Workshop shaders while costing zero to working ones (working
        // ones never fall through to this branch).
        return Self.makeTransparentFallbackTexture(device: device)
    }

    /// 1x1 transparent black texture used when a material's shader cannot compile
    /// and the object has no usable primary texture either. See loadFallbackTexture.
    private static func makeTransparentFallbackTexture(device: MTLDevice) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        var pixel: [UInt8] = [0, 0, 0, 0]
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                        withBytes: &pixel, bytesPerRow: 4)
        return texture
    }

    // MARK: - Geometry

    /// M1-compatible quad buffers (16 bytes stride: float2 pos + float2 texcoord).
    ///
    /// **NOTE — object-position-misalignment-fix Step B**:
    /// M1 fallback path **bypasses** the kde scene-graph MVP pipeline introduced
    /// for M2. M1 vertex buffer continues to use the legacy NDC-direct-write
    /// formula (with the cy negation that was identified as buggy for M2).
    /// M1 is preserved as-is for two reasons:
    ///   1. M1 has its own dedicated render pipeline that does NOT consume
    ///      `WERenderContext.viewProjectionMatrix` (it uses identity MVP in
    ///      its own pipeline shader).
    ///   2. Touching M1 here would expand the blast radius beyond the spec.
    /// If a future bugfix needs to align M1 with the kde architecture, that
    /// belongs in a separate spec.
    private func makeM1QuadBuffers(
        device: MTLDevice, obj: WESceneObject, projection: WEOrthoProjection
    ) -> (MTLBuffer, MTLBuffer) {
        let projW = Float(projection.width)
        let projH = Float(projection.height)
        let halfW = obj.size.x / 2.0
        let halfH = obj.size.y / 2.0
        let cx = (obj.origin.x / projW) * 2.0 - 1.0
        let cy = -((obj.origin.y / projH) * 2.0 - 1.0)
        let sx = (halfW / projW) * 2.0
        let sy = (halfH / projH) * 2.0

        let vertices: [Float] = [
            cx - sx, cy - sy,  0, 1,  // bottom-left
            cx + sx, cy - sy,  1, 1,  // bottom-right
            cx + sx, cy + sy,  1, 0,  // top-right
            cx - sx, cy + sy,  0, 0,  // top-left
        ]
        let indices: [UInt16] = [0, 1, 2, 0, 2, 3]

        let vb = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Float>.size, options: .storageModeShared)!
        let ib = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt16>.size, options: .storageModeShared)!
        return (vb, ib)
    }

    /// M2 WE quad buffers (36 bytes stride: float3 pos + float2 texcoord + float4 texcoordVec4)
    ///
    /// Mirrors `catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:65-95 GenCardMesh`.
    /// Vertex coordinates are LOCAL (object-space, not NDC, not scene-space).
    /// Placement to scene-space is done by `computeModelMatrix` (origin translate).
    /// Camera ortho is then applied via `WERenderContext.viewProjectionMatrix`.
    /// Do NOT bake origin or projection into vertex buffer.
    private func makeQuadBuffers(
        device: MTLDevice, obj: WESceneObject, projection: WEOrthoProjection
    ) -> (MTLBuffer, MTLBuffer) {
        // Local-space corners in pixels — kde GenCardMesh layout.
        let left:   Float = -(obj.size.x / 2.0)
        let right:  Float =  (obj.size.x / 2.0)
        let bottom: Float = -(obj.size.y / 2.0)
        let top:    Float =  (obj.size.y / 2.0)

        // Vertex order matches existing pipeline (BL, BR, TR, TL).
        // texcoord (u, v) follows kde GenCardMesh:
        //   BL=(0, 1), TL=(0, 0), BR=(1, 1), TR=(1, 0)
        // (mapRate default = (1, 1), v is 0 at top of texture.)
        // Index buffer [0, 1, 2, 0, 2, 3] traverses BL→BR→TR + BL→TR→TL.
        // WE vertex format: a_Position(float3) + a_TexCoord(float2) + a_TexCoordVec4(float4) = 36 bytes
        let vertices: [Float] = [
            // pos.x,  pos.y, pos.z, tex.u, tex.v, texVec4.x, texVec4.y, texVec4.z, texVec4.w
            left,  bottom, 0,  0, 1,  0, 1, 0, 0,  // 0 BL
            right, bottom, 0,  1, 1,  1, 1, 0, 0,  // 1 BR
            right, top,    0,  1, 0,  1, 0, 0, 0,  // 2 TR
            left,  top,    0,  0, 0,  0, 0, 0, 0,  // 3 TL
        ]
        let indices: [UInt16] = [0, 1, 2, 0, 2, 3]

        _ = projection // projection no longer used here — VP handles canvas mapping

        let vb = device.makeBuffer(
            bytes: vertices, length: vertices.count * MemoryLayout<Float>.size,
            options: .storageModeShared
        )!
        let ib = device.makeBuffer(
            bytes: indices, length: indices.count * MemoryLayout<UInt16>.size,
            options: .storageModeShared
        )!
        return (vb, ib)
    }

    private static func makeSkinInput(mesh: WEPuppetStaticMesh, device: MTLDevice) -> MTLBuffer? {
        guard let rig = mesh.rig, !mesh.vertices.isEmpty,
              let buffer = device.makeBuffer(length: mesh.vertices.count * 52, options: .storageModeShared)
        else { return nil }
        let out = buffer.contents().assumingMemoryBound(to: UInt32.self)
        for (i, v) in mesh.vertices.enumerated() {
            let base = 13 * i
            for j in 0..<3 { out[base + j] = v.position[j].bitPattern }
            for j in 0..<2 { out[base + 3 + j] = v.texCoord[j].bitPattern }
            for j in 0..<4 {
                // Even zero-weight lanes can be indexed by the vertex shader.
                out[base + 5 + j] = v.blendIndices[j] < UInt32(rig.bones.count) ? v.blendIndices[j] : 0
                out[base + 9 + j] = v.blendWeights[j].bitPattern
            }
        }
        return buffer
    }

    /// Packs a parsed MDLV bind-pose mesh into the existing genericimage4
    /// vertex layout: float3 position + float2 UV + float4 UV.
    private func makePuppetStaticMeshBuffers(
        device: MTLDevice,
        mesh: WEPuppetStaticMesh,
        bufferCount: Int
    ) -> ([MTLBuffer], MTLBuffer) {
        var vertices: [Float] = []
        vertices.reserveCapacity(mesh.vertices.count * 9)
        for vertex in mesh.vertices {
            vertices.append(contentsOf: [
                vertex.position.x, vertex.position.y, vertex.position.z,
                vertex.texCoord.x, vertex.texCoord.y,
                vertex.texCoord.x, vertex.texCoord.y, 0, 0,
            ])
        }

        let vertexBuffers = (0..<max(bufferCount, 1)).map { _ in
            device.makeBuffer(
                bytes: vertices,
                length: vertices.count * MemoryLayout<Float>.size,
                options: .storageModeShared
            )!
        }
        let ib = device.makeBuffer(
            bytes: mesh.indices,
            length: mesh.indices.count * MemoryLayout<UInt16>.size,
            options: .storageModeShared
        )!
        return (vertexBuffers, ib)
    }

    // MARK: - Model Matrix

    /// Mirrors `catsout/wallpaper-scene-renderer/src/Scene/SceneNode.cpp:9-22 GetLocalTrans`.
    ///
    /// Eigen `Affine3d` composition: `prescale → prerotate(X) → prerotate(Y) → prerotate(Z) → pretranslate`.
    /// `prescale`/`prerotate`/`pretranslate` left-multiply, so the effective transform applied to
    /// a vertex p is `T_translate · R_z · R_y · R_x · S · p`.
    /// In Metal column-major simd, that's `translate * rotZ * rotY * rotX * scale`.
    ///
    /// Rotation angles are NOT negated. The legacy `negZ = -angles.z; negX = -angles.x` hack
    /// (with comment "Y-flipped coordinate system") was a compensation for the legacy
    /// NDC-direct-write vertex pipeline. Under the new kde-mirror architecture the vertex is in
    /// local space and origin is supplied via translate — the rotation no longer needs sign flips.
    static func computeModelMatrix(obj: WESceneObject) -> simd_float4x4 {
        WESceneTransform.modelMatrix(
            origin: obj.origin,
            scale: obj.scale,
            angles: obj.angles
        )
    }

    // MARK: - Shader Cache URL

    /// Merges vertex + fragment shader metadata. Fragment overrides vertex on name conflict.
    static func mergeMetadata(
        vertex: WEShaderMetadataParser.WEShaderMetadata,
        fragment: WEShaderMetadataParser.WEShaderMetadata
    ) -> WEShaderMetadataParser.WEShaderMetadata {
        // Fragment uniforms override vertex uniforms with the same name
        var uniformsByName: [String: WEShaderMetadataParser.WEUniformDescriptor] = [:]
        for u in vertex.uniforms { uniformsByName[u.name] = u }
        for u in fragment.uniforms { uniformsByName[u.name] = u }  // override

        // Combos: merge by name, fragment overrides
        var combosByName: [String: WEShaderMetadataParser.WEComboDescriptor] = [:]
        for c in vertex.combos { combosByName[c.name] = c }
        for c in fragment.combos { combosByName[c.name] = c }

        return WEShaderMetadataParser.WEShaderMetadata(
            uniforms: Array(uniformsByName.values),
            combos: Array(combosByName.values)
        )
    }

    private static func shaderCacheURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent(WallpaperLibrary.namespace)
            .appendingPathComponent("ShaderCache")
    }

    /// Returns true if the image object's visibility is statically false at
    /// load time AND cannot be toggled at runtime via user property override.
    ///
    /// Such objects can be safely skipped during scene load to save GPU
    /// resources — the renderer's visibility gate
    /// (`SceneRenderer.swift:705 guard resolvedVisible else { continue }`)
    /// would never render them anyway, since
    /// `visibleUserPropertyName == nil` means runtime user property
    /// override cannot make `obj.visible` flip to true.
    ///
    /// Counterexample protection: when `visibleUserPropertyName != nil`
    /// the user can flip the property at runtime to make the object
    /// visible — those objects MUST be loaded so the renderer has GPU
    /// resources ready when toggled.
    ///
    /// Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:543
    /// ParseImageObj entry guard `if (!wpimgobj.visible) return;`. We
    /// preserve user-binding paths (visible=false but propname!=nil) which
    /// kde does not support at all.
    ///
    /// for diagnostic data and rationale.
    internal static func shouldSkipImageObjectLoad(
        _ obj: WESceneObject,
        effectiveVisibility: WEEffectiveVisibility? = nil
    ) -> Bool {
        let visibility = effectiveVisibility
            ?? WEEffectiveVisibility(rules: [obj.visibilityRule])
        return visibility.isPermanentlyHidden
    }

    static func effectTargetFormat(_ fbo: WEEffectFbo?, retained: Bool) -> MTLPixelFormat {
        if fbo?.isSignedRG == true { return .rg16Float }
        if retained, fbo?.format == "rgba16161616f" { return .rgba16Float }
        return .bgra8Unorm
    }

    // MARK: - Camera Parallax Parsing

    /// Parse camera parallax settings from scene.json general extras.
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/WallpaperParser.cpp:54-58.
    static func parseParallaxSettings(from extras: [String: WESceneSettingValue]) -> WECameraParallaxSettings {
        let enabled: Bool
        if let val = extras["cameraparallax"] {
            enabled = WEParticleValueExtractor.boolValue(from: val) ?? false
        } else {
            enabled = false
        }

        let amount: Float
        if let val = extras["cameraparallaxamount"] {
            amount = WEParticleValueExtractor.floatValue(from: val) ?? 1.0
        } else {
            amount = 1.0
        }

        let delay: Float
        if let val = extras["cameraparallaxdelay"] {
            delay = WEParticleValueExtractor.floatValue(from: val) ?? 0.0
        } else {
            delay = 0.0
        }

        let mouseInfluence: Float
        if let val = extras["cameraparallaxmouseinfluence"] {
            mouseInfluence = WEParticleValueExtractor.floatValue(from: val) ?? 1.0
        } else {
            mouseInfluence = 1.0
        }

        return WECameraParallaxSettings(
            enabled: enabled,
            amount: amount,
            delay: delay,
            mouseInfluence: mouseInfluence
        )
    }

    // MARK: - Blend Factor Conversion

    /// Parse a SIMD2<Float> from a WESceneSettingValue.
    /// Handles: .string("0.3 0.2"), .object({"value": "0.3 0.2"})
    static func parseVec2FromSettingValue(_ value: WESceneSettingValue) -> SIMD2<Float>? {
        switch value {
        case .string(let s):
            return try? WEVectorParser.parseVec2(s)
        case .object(let dict):
            if let inner = dict["value"] {
                return parseVec2FromSettingValue(inner)
            }
            return nil
        default:
            return nil
        }
    }

    static func metalBlendFactor(_ factor: WEBlendFactor) -> MTLBlendFactor {
        switch factor {
        case .zero: return .zero
        case .one: return .one
        case .sourceAlpha: return .sourceAlpha
        case .oneMinusSourceAlpha: return .oneMinusSourceAlpha
        }
    }

    // MARK: - Built-in M1 shader (Tier 3 fallback)

    private static let builtInShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float2 position [[attribute(0)]];
        float2 texCoord [[attribute(1)]];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut scene_vertex(VertexIn in [[stage_in]]) {
        VertexOut out;
        out.position = float4(in.position, 0.0, 1.0);
        out.texCoord = in.texCoord;
        return out;
    }

    fragment float4 scene_fragment(VertexOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   constant float &alpha [[buffer(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        float4 color = tex.sample(s, in.texCoord);
        color.a *= alpha;
        return color;
    }
    """

    /// Mirrors the regular-font path shipped in the official Android assets:
    /// `font.frag` samples an R8 glyph coverage texture and multiplies it by
    /// `g_Color4`. The first component stays alpha so the generic M1 shader
    /// can share the same render-time parameter binding.
    private static let builtInTextShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float2 position [[attribute(0)]];
        float2 texCoord [[attribute(1)]];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut text_vertex(VertexIn in [[stage_in]]) {
        VertexOut out;
        out.position = float4(in.position, 0.0, 1.0);
        out.texCoord = in.texCoord;
        return out;
    }

    fragment float4 text_fragment(VertexOut in [[stage_in]],
                                  texture2d<float> coverageTexture [[texture(0)]],
                                  constant float4 &params [[buffer(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        float coverage = coverageTexture.sample(s, in.texCoord).r;
        return float4(params.yzw, coverage * params.x);
    }
    """

    private static func makeBuiltInPipeline(device: MTLDevice) throws -> MTLRenderPipelineState {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: builtInShaderSource, options: nil)
        } catch {
            throw SceneRendererError.metalError("Built-in shader compile failed: \(error.localizedDescription)")
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "scene_vertex")
        desc.fragmentFunction = library.makeFunction(name: "scene_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        // Blending (premultiplied alpha)
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        // Vertex descriptor: float2 position + float2 texCoord = 16 bytes stride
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

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw SceneRendererError.metalError("Built-in pipeline failed: \(error.localizedDescription)")
        }
    }

    private static func makeBuiltInTextPipeline(
        device: MTLDevice
    ) throws -> MTLRenderPipelineState {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(
                source: builtInTextShaderSource,
                options: nil
            )
        } catch {
            throw SceneRendererError.metalError(
                "Built-in text shader compile failed: \(error.localizedDescription)"
            )
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "text_vertex")
        desc.fragmentFunction = library.makeFunction(name: "text_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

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

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw SceneRendererError.metalError(
                "Built-in text pipeline failed: \(error.localizedDescription)"
            )
        }
    }
}

// MARK: - Array safe subscript

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// Static scene inputs belong to the loader, not the standalone shader toolchain.
extension WPEShaderPreprocessor {
    /// The editor generates this function per scene. Use the material's own
    /// BRDF for static, unshadowed point lights. Never interpolate script text.
    static func pointLighting(in scene: WEScene) -> String? {
        let lights = scene.objects.filter { $0.extras["light"] != nil && $0.visible }
        guard (1...8).contains(lights.count) else { return nil }
        func vector(_ v: SIMD3<Float>) -> String? {
            guard v.x.isFinite, v.y.isFinite, v.z.isFinite else { return nil }
            return "vec3(\(v.x), \(v.y), \(v.z))"
        }
        guard let ambient = vector(scene.general.ambientcolor) else { return nil }
        var lines = ["#define g_LightAmbientColor \(ambient)",
                     "vec3 PerformLighting_V1(vec3 p, vec3 a, vec3 n, vec3 v, vec3 tint, vec3 f, float r, float m) {",
                     "    vec3 sum = vec3(0.0);"]
        for light in lights {
            guard light.extras["light"] == .string("lpoint"), light.parent == nil,
                  light.extras["castshadow"] != .bool(true),
                  let pos = vector(light.origin),
                  let radius = light.extras["radius"]?.asFloat(), radius.isFinite, radius > 0,
                  let exponent = light.extras["exponent"]?.asFloat(), exponent.isFinite, exponent >= 0,
                  let intensity = light.extras["intensity"]?.asFloat(), intensity >= 0,
                  let rgb = vector(light.color * intensity) else { return nil }
            lines.append("    if (distance(\(pos), p) > 0.0001) sum += ComputePBRLightShadow(" +
                         "n, \(pos) - p, v, a, \(rgb), \(radius), \(exponent), tint, f, r, m, 1.0);")
        }
        return (lines + ["    return sum;", "}", ""]).joined(separator: "\n")
    }
}

// Perspective background pass for static, textured scene models. The screen
// filter chain consumes this color attachment, not a projected 2D placeholder.
final class ScenePerspectivePass {
    struct Part {
        let object: Int
        let fallback: simd_float4x4
        let visible: Bool
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let count: Int
        let texture: MTLTexture
        let plane: Bool
        let materialIndex: Int
        let constants: [String: WESceneSettingValue]
        let masks: MTLTexture?
    }
    let parts: [Part]
    let worldImages: Set<Int>
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var depth: MTLTexture?
    private let view: simd_float4x4
    private let focal: Float
    private let near: Float
    private let far: Float
    private let lighting: SIMD4<Float>
    private let bloom: PerspectiveBloom?
    @MainActor func compositeGlow(cmd: MTLCommandBuffer, target: MTLTexture, pool: WEFBOProvider,
                       overrides: [String: WESceneSettingValue]) -> Bool {
        bloom?.encode(cmd, target: target, pool: pool, overrides: overrides) ?? true
    }
    private let eye: SIMD3<Float>
    private let lightObjects: [WESceneObject]
    private let fogRange: SIMD4<Float>
    private let fogColor: SIMD3<Float>
    private struct Spot {
        var positionRadius: SIMD4<Float>
        var directionExponent: SIMD4<Float>
        var colorIntensity: SIMD4<Float>
        var cones: SIMD4<Float>
    }
    private struct Environment {
        var eyeAndCount: SIMD4<Float>
        var fogRange: SIMD4<Float>
        var fogColor: SIMD4<Float>
    }

    init(scene: WEScene, device: MTLDevice, resolver: AssetResolver,
         downsample: Float, diagnostics: SceneDiagnostics) throws {
        var c = scene.camera
        var fieldOfView = scene.general.fov
        if let camera = scene.objects.first(where: { $0.extras["camera"]?.resolvedStringValue == "default" }) {
            let a = camera.angles
            let forward = SIMD3<Float>(sin(a.y) * cos(a.x), sin(a.x), -cos(a.y) * cos(a.x))
            c = WESceneCamera(eye: camera.origin, center: camera.origin + forward, up: SIMD3(0,1,0))
            if let f = camera.extras["fov"]?.resolvedDoubleValue { fieldOfView = Float(f) }
        }
        let z = simd_normalize(c.eye - c.center)
        let x = simd_normalize(simd_cross(c.up, z))
        let y = simd_cross(z, x)
        let g = scene.general
        guard x.x.isFinite, y.x.isFinite, z.x.isFinite,
              g.nearz > 0, g.farz > g.nearz, g.farz.isFinite, (1...175).contains(fieldOfView)
        else { throw SceneRendererError.sceneParseError("Perspective camera") }
        view = simd_float4x4(columns: (
            SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0),
            SIMD4(x.z, y.z, z.z, 0), SIMD4(-simd_dot(x, c.eye), -simd_dot(y, c.eye), -simd_dot(z, c.eye), 1)
        ))
        near = g.nearz
        far = g.farz
        focal = 1 / tan(fieldOfView * Float.pi / 360)
        lighting = SIMD4(g.ambientcolor, 1)
        eye = c.eye
        if g.bloom && g.extras["hdr"]?.resolvedBoolValue != true {
            do { bloom = try PerspectiveBloom(device: device, settings: g.extras) }
            catch {
                bloom = nil
                diagnostics.record(.effect)
            }
        } else {
            bloom = nil
        }
        lightObjects = Array(scene.objects.lazy.filter {
            $0.extras["light"]?.resolvedStringValue == "lspot"
        }.prefix(16))
        func fogValue(_ key: String, _ fallback: Float) -> Float {
            let v = Float(g.extras[key]?.resolvedDoubleValue ?? Double(fallback))
            return v.isFinite ? v : fallback
        }
        if g.extras["fogdistance"]?.resolvedBoolValue == true {
            let start = fogValue("fogdistancestart", 0)
            let end = fogValue("fogdistanceend", g.farz)
            fogRange = SIMD4(start, max(end - start, 0.001), fogValue("fogdistancestartdensity", 0),
                             fogValue("fogdistanceenddensity", 1))
        } else {
            fogRange = SIMD4(0, 1, 0, 0)
        }
        fogColor = g.extras["fogdistancecolor"]?.resolvedVector3Value ?? .zero

        let lib = try device.makeLibrary(source: Self.source, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "worldVertex")
        d.fragmentFunction = lib.makeFunction(name: "worldFragment")
        d.depthAttachmentPixelFormat = .depth32Float
        let color = d.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        let ds = MTLDepthStencilDescriptor()
        ds.isDepthWriteEnabled = true
        ds.depthCompareFunction = .lessEqual
        guard let state = device.makeDepthStencilState(descriptor: ds) else {
            throw SceneRendererError.metalError("Depth state")
        }
        depthState = state

        var textures: [String: MTLTexture] = [:]
        var loaded: [Part] = []
        var planes: Set<Int> = []
        var budget = 128 * 1024 * 1024
        var textureBudget = 512 * 1024 * 1024
        func buffer(_ data: Data) throws -> MTLBuffer {
            guard !data.isEmpty, budget >= data.count else {
                throw SceneRendererError.metalError("Model buffer budget")
            }
            budget -= data.count
            let result = data.withUnsafeBytes { bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            }
            guard let result else { throw SceneRendererError.metalError("Model buffers") }
            return result
        }
        func texture(_ path: String) throws -> MTLTexture {
            if let texture = textures[path] { return texture }
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(".."), !path.contains("\\") else {
                throw SceneRendererError.textureError("Invalid model texture path")
            }
            let key = "materials/" + path + ".tex"
            let decoded = try WETextureDecoder.decode(resolver.read(key))
            guard let tex = WETextureUploader.upload(decoded, device: device, downsampleFactor: downsample, diagPath: key)
            else { throw SceneRendererError.textureError("Perspective texture") }
            guard tex.allocatedSize <= textureBudget else {
                throw SceneRendererError.metalError("Perspective texture budget")
            }
            textureBudget -= tex.allocatedSize
            textures[path] = tex
            return tex
        }
        for obj in scene.objects {
            let model = obj.extras["model"]?.resolvedStringValue
            let plane = model == nil
            let start = loaded.count
            do {
                let meshes: [WEPuppetStaticMeshParser.StaticPart]
                if let model, model.lowercased().hasSuffix(".mdl") {
                    guard model.hasPrefix("models/"), !model.contains(".."), !model.contains("\\") else {
                        throw SceneRendererError.sceneParseError("Invalid model path")
                    }
                    meshes = try WEPuppetStaticMeshParser.staticParts(resolver.read(model))
                } else if let image = obj.image, !obj.fullscreen,
                          obj.size.x > 0, obj.size.y > 0, obj.origin.z != 0,
                          image.lowercased() != "models/util/fullscreenlayer.json" {
                    let asset = try JSONDecoder().decode(WEModelDocument.self, from: resolver.read(image))
                    let w = obj.size.x / 2, h = obj.size.y / 2
                    let v: [Float] = [
                        -w,-h,0, 0,0,1, 1,0,0,1, 0,1,   w,-h,0, 0,0,1, 1,0,0,1, 1,1,
                        -w, h,0, 0,0,1, 1,0,0,1, 0,0,   w, h,0, 0,0,1, 1,0,0,1, 1,0
                    ]
                    let i: [UInt16] = [0,1,2, 2,1,3]
                    meshes = [.init(material: asset.material, vertices: v.withUnsafeBytes { Data($0) },
                                    indices: i.withUnsafeBytes { Data($0) })]
                } else { continue }
                for (materialIndex, mesh) in meshes.enumerated() {
                    let material = try JSONDecoder().decode(WEMaterialDocument.self, from: resolver.read(mesh.material))
                    guard material.passes.count == 1, let pass = material.passes.first,
                          let name = pass.textures.first ?? nil,
                          ["generic4","genericimage4"].contains(pass.shader.lowercased()) else {
                        if plane { continue }
                        throw SceneRendererError.textureError("Missing model material")
                    }
                    let tex = try texture(name)
                    let maskName = !plane && pass.textures.count > 2 ? pass.textures[2] : nil
                    let mask = try maskName.flatMap { $0.isEmpty ? nil : try texture($0) }
                    let matrix = WESceneTransform.modelMatrix(origin: obj.origin, scale: obj.scale, angles: obj.angles)
                    loaded.append(Part(object: obj.id, fallback: matrix, visible: obj.visible,
                                       vertices: try buffer(mesh.vertices), indices: try buffer(mesh.indices),
                                       count: mesh.indices.count / 2, texture: tex, plane: plane,
                                       materialIndex: materialIndex, constants: pass.constantshadervalues ?? [:],
                                       masks: mask))
                    if plane { planes.insert(obj.id) }
                }
            } catch {
                // Keep a failed material from leaving a partial submesh on screen.
                loaded.removeSubrange(start...)
                planes.remove(obj.id)
                if !plane { diagnostics.record(.material, object: obj.id) }
            }
        }
        guard loaded.contains(where: { !$0.plane }) else {
            throw SceneRendererError.sceneParseError("No supported perspective model")
        }
        parts = loaded
        worldImages = planes
    }

    func draw(_ scene: WELoadedScene, _ cmd: MTLCommandBuffer, _ target: MTLTexture, _ clear: MTLClearColor,
              overrides: [String: WESceneSettingValue], filteredPlanes: [Int: MTLTexture]) -> Bool {
        if depth?.width != target.width || depth?.height != target.height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: target.width,
                                                              height: target.height, mipmapped: false)
            desc.storageMode = .private
            desc.usage = .renderTarget
            depth = target.device.makeTexture(descriptor: desc)
        }
        guard let depth else { return false }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = clear
        rp.colorAttachments[0].storeAction = .store
        rp.depthAttachment.texture = depth
        rp.depthAttachment.loadAction = .clear
        rp.depthAttachment.clearDepth = 1
        rp.depthAttachment.storeAction = .dontCare
        guard let encoder = cmd.makeRenderCommandEncoder(descriptor: rp) else { return false }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        let aspect = Float(target.width) / Float(target.height)
        let q = far / (near - far)
        let vp = simd_float4x4(columns: (
            SIMD4(focal / aspect,0,0,0), SIMD4(0,focal,0,0),
            SIMD4(0,0,q,-1), SIMD4(0,0,near*q,0)
        )) * view
        var spots: [Spot] = []
        for light in lightObjects where scene.runtimeVisibility(objectId: light.id, fallback: light.visible) {
            func number(_ key: String, _ fallback: Float) -> Float {
                let v = Float(light.extras[key]?.resolvingUserProperties(overrides).resolvedDoubleValue ?? Double(fallback))
                return v.isFinite ? v : fallback
            }
            let color = light.colorUserPropertyName.flatMap { overrides[$0]?.resolvedVector3Value } ?? light.color
            let transform = scene.runtimeModelMatrix(objectId: light.id, fallback: WESceneTransform.modelMatrix(
                origin: light.origin, scale: .one, angles: light.angles
            ))
            let axis = transform.columns.0
            let direction = simd_normalize(SIMD3(axis.x, axis.y, axis.z))
            guard direction.x.isFinite, direction.y.isFinite, direction.z.isFinite else { continue }
            let outer = min(max(number("outercone", 45), 0.1), 179)
            let inner = min(max(number("innercone", 0), 0), outer - 0.01)
            var center = transform.columns.3
            center.w = max(0.001, number("radius", 1))
            spots.append(.init(positionRadius: center,
                               directionExponent: SIMD4(direction, max(0, number("exponent", 2))),
                               colorIntensity: SIMD4(color, max(0, number("intensity", 1))),
                               cones: SIMD4(cos(outer * .pi / 180), cos(inner * .pi / 180), 0, 0)))
        }
        var environment = Environment(eyeAndCount: SIMD4(eye, Float(spots.count)),
                                      fogRange: fogRange, fogColor: SIMD4(fogColor, 1))
        encoder.setFragmentBytes(&environment, length: MemoryLayout<Environment>.stride, index: 2)
        if spots.isEmpty {
            spots.append(.init(positionRadius: .zero, directionExponent: .zero, colorIntensity: .zero, cones: .zero))
        }
        spots.withUnsafeBytes { data in
            encoder.setFragmentBytes(data.baseAddress!, length: data.count, index: 3)
        }
        for p in parts where scene.runtimeVisibility(objectId: p.object, fallback: p.visible) {
            let model = scene.runtimeModelMatrix(objectId: p.object, fallback: p.fallback)
            var mvp = vp * model
            var ambient = p.plane ? SIMD4<Float>(1, 1, 1, 0) : lighting
            let filtered = p.plane ? filteredPlanes[p.object] : nil
            if filtered == nil, let obj = scene.sceneObjectsByID[p.object] {
                let tint = obj.colorUserPropertyName.flatMap { overrides[$0]?.resolvedVector3Value } ?? obj.color
                ambient *= SIMD4(tint * obj.brightness, 1)
            }
            let basis = simd_float3x3(columns: (
                SIMD3(model.columns.0.x,model.columns.0.y,model.columns.0.z),
                SIMD3(model.columns.1.x,model.columns.1.y,model.columns.1.z),
                SIMD3(model.columns.2.x,model.columns.2.y,model.columns.2.z)
            ))
            guard abs(simd_determinant(basis)) > 1e-15 else { continue }
            var normal = simd_transpose(simd_inverse(basis))
            var world = model
            encoder.setVertexBytes(&world, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            encoder.setVertexBytes(&normal, length: MemoryLayout<simd_float3x3>.stride, index: 3)
            var emission = SIMD4<Float>.zero
            if !p.plane && (p.masks != nil || p.constants["emissivebrightness"] != nil) {
                let scripts = scene.scriptedMaterialConstants(objectId: p.object, passIndex: p.materialIndex)
                func resolved(_ key: String) -> WESceneSettingValue? {
                    scripts[key] ?? p.constants[key]?.resolvingUserProperties(overrides)
                }
                let gain = Float(resolved("emissivebrightness")?.resolvedDoubleValue ?? 1)
                let tint = resolved("emissivecolor")?.resolvedVector3Value ?? SIMD3<Float>(repeating: 1)
                if gain.isFinite, tint.x.isFinite, tint.y.isFinite, tint.z.isFinite {
                    emission = SIMD4(tint * min(100, max(0, gain)), p.masks == nil ? 0 : 1)
                }
            }
            encoder.setFragmentTexture(p.masks ?? p.texture, index: 1)
            encoder.setFragmentBytes(&emission, length: 16, index: 1)
            encoder.setVertexBuffer(p.vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            encoder.setFragmentTexture(filtered ?? p.texture, index: 0)
            encoder.setFragmentBytes(&ambient, length: 16, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: p.count, indexType: .uint16,
                                          indexBuffer: p.indices, indexBufferOffset: 0)
        }
        return true
    }
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Geometry { packed_float3 pos; packed_float3 normal; packed_float4 tangent; packed_float2 uv; };
    struct Out { float4 pos [[position]]; float2 uv; float3 position; float3 normal; };
    struct Environment { float4 eyeAndCount, fogRange, fogColor; };
    struct Spot { float4 positionRadius, directionExponent, colorIntensity, cones; };
    vertex Out worldVertex(uint id [[vertex_id]], device const Geometry *geometry [[buffer(0)]],
                           constant float4x4 &mvp [[buffer(1)]],
                           constant float4x4 &model [[buffer(2)]], constant float3x3 &normal [[buffer(3)]]) {
        Geometry v = geometry[id];
        float4 p = float4(float3(v.pos),1);
        return {mvp * p, float2(v.uv), (model * p).xyz, normal * float3(v.normal)};
    }
    fragment float4 worldFragment(Out in [[stage_in]], texture2d<float> color [[texture(0)]],
                                  constant float4 &ambient [[buffer(0)]],
                                  texture2d<float> masks [[texture(1)]],
                                  constant float4 &emission [[buffer(1)]],
                                  constant Environment &env [[buffer(2)]], constant Spot *lights [[buffer(3)]]) {
        constexpr sampler s(address::repeat, filter::linear, mip_filter::linear);
        float4 c = color.sample(s,in.uv);
        if (c.a < 0.01) discard_fragment();
        float coverage = emission.a > 0 ? masks.sample(s, in.uv).a : 1.0;
        float3 irradiance = ambient.rgb;
        float3 n = in.normal * rsqrt(max(dot(in.normal, in.normal), 1e-12f));
        if (ambient.a > 0) {
            for (int i=0; i<int(env.eyeAndCount.w); ++i) {
                Spot l = lights[i];
                float3 delta = in.position - l.positionRadius.xyz;
                float distance = max(length(delta), 1e-5f);
                if (distance >= l.positionRadius.w) continue;
                float3 d = delta / distance;
                float cone = smoothstep(l.cones.x,l.cones.y,dot(d,l.directionExponent.xyz));
                float falloff = pow(saturate(1.0f - distance/l.positionRadius.w), l.directionExponent.w);
                irradiance += l.colorIntensity.rgb * (l.colorIntensity.a * saturate(dot(n, -d)) * cone * falloff / M_PI_F);
            }
        }
        float3 lit = c.rgb * irradiance + emission.rgb * coverage;
        float depth = length(in.position - env.eyeAndCount.xyz);
        float amount = saturate((depth - env.fogRange.x) / env.fogRange.y);
        float fog = saturate(mix(env.fogRange.z, env.fogRange.w, amount));
        return float4(mix(lit, env.fogColor.rgb, fog), c.a);
    }
    """
}

// LDR bloom uses two pooled quarter-size targets. Accumulate only color into
// the original attachment; never read a texture that the pass is writing.
private final class PerspectiveBloom {
    private let extract: MTLRenderPipelineState
    private let blur: MTLRenderPipelineState
    private let add: MTLRenderPipelineState
    private let settings: [String: WESceneSettingValue]

    init(device: MTLDevice, settings: [String: WESceneSettingValue]) throws {
        self.settings = settings
        let library = try device.makeLibrary(source: Self.source, options: nil)
        func pipeline(_ name: String, additive: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "bloomQuad")
            descriptor.fragmentFunction = library.makeFunction(name: name)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            if additive {
                color.isBlendingEnabled = true
                color.writeMask = [.red, .green, .blue]
                // A normalized target has no HDR headroom. Screen the halo into the remaining range.
                color.sourceRGBBlendFactor = .oneMinusDestinationColor
                color.destinationRGBBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        extract = try pipeline("bloomExtract")
        blur = try pipeline("bloomBlur")
        add = try pipeline("bloomAdd", additive: true)
    }

    @MainActor func encode(_ cmd: MTLCommandBuffer, target: MTLTexture, pool: WEFBOProvider,
                overrides: [String: WESceneSettingValue]) -> Bool {
        func number(_ key: String, _ fallback: Float) -> Float {
            let value = Float(settings[key]?.resolvingUserProperties(overrides).resolvedDoubleValue ?? Double(fallback))
            return value.isFinite ? value : fallback
        }
        let strength = min(8, max(0, number("bloomstrength", 1)))
        if strength == 0 { return true }
        let threshold = max(0, min(1, number("bloomthreshold", 0.8)))
        let tint = settings["bloomtint"]?.resolvingUserProperties(overrides).resolvedVector3Value ?? .one
        let w = max(target.width / 4, 1), h = max(target.height / 4, 1)
        guard tint.x.isFinite, tint.y.isFinite, tint.z.isFinite,
              let a = pool.getOrCreate(name: "_we_perspective_glow_a", width: w, height: h),
              let b = pool.getOrCreate(name: "_we_perspective_glow_b", width: w, height: h)
        else { return false }
        func render(_ state: MTLRenderPipelineState, from src: MTLTexture, to dst: MTLTexture,
                    parameters: SIMD4<Float>, load: Bool = false) -> Bool {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = dst
            pass.colorAttachments[0].loadAction = load ? .load : .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { return false }
            var params = parameters
            encoder.setRenderPipelineState(state)
            encoder.setFragmentTexture(src, index: 0)
            encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            return true
        }
        return render(extract, from: target, to: a, parameters: SIMD4(1/Float(target.width), 1/Float(target.height), threshold, 0))
            && render(blur, from: a, to: b, parameters: SIMD4(1/Float(w), 0, 0, 0))
            && render(blur, from: b, to: a, parameters: SIMD4(0, 1/Float(h), 0, 0))
            && render(add, from: a, to: target, parameters: SIMD4(tint, strength), load: true)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Blit { float4 position [[position]]; float2 uv; };
    vertex Blit bloomQuad(uint id [[vertex_id]]) {
        float2 p = float2((id << 1u) & 2u, id & 2u);
        return {float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), p};
    }
    constexpr sampler linearClamp(address::clamp_to_edge, filter::linear);
    fragment float4 bloomExtract(Blit f [[stage_in]], texture2d<float> tex [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float3 result = 0;
        for (int y=-1; y<=1; y+=2) for (int x=-1; x<=1; x+=2) {
            float3 c = tex.sample(linearClamp, f.uv + p.xy * float2(x,y)).rgb;
            float brightness = max(max(c.r,c.g),c.b);
            result += c * saturate((brightness - p.z) / max(brightness, 0.0001f));
        }
        return float4(result * 0.25f, 1);
    }
    fragment float4 bloomBlur(Blit f [[stage_in]], texture2d<float> tex [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float3 c = tex.sample(linearClamp, f.uv).rgb * 0.227027f;
        for (int i=-1; i<=1; i+=2) {
            c += tex.sample(linearClamp, f.uv + p.xy * (i * 1.384615f)).rgb * 0.316216f;
            c += tex.sample(linearClamp, f.uv + p.xy * (i * 3.230769f)).rgb * 0.070270f;
        }
        return float4(c, 1);
    }
    fragment float4 bloomAdd(Blit f [[stage_in]], texture2d<float> tex [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        return float4(tex.sample(linearClamp, f.uv).rgb * p.rgb * p.a, 0);
    }
    """
}
