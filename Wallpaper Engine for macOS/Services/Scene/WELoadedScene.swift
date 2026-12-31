//
//  WELoadedScene.swift
//  Wallpaper Engine for macOS
//
//  GPU-ready scene representation produced by SceneLoader.
//  Contains all Metal resources needed for per-frame rendering.
//
//  Validates: Requirements 6.1, 6.2, 6.3
//

import Foundation
import Metal
import simd

// MARK: - WECameraParallaxSettings

/// Camera parallax configuration parsed from scene.json general section.
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Model/Wallpaper.h:69-75.
public struct WECameraParallaxSettings {
    /// Whether parallax is enabled (cameraparallax, default false).
    public var enabled: Bool
    /// Base parallax amount multiplier (cameraparallaxamount, default 1.0).
    public var amount: Float
    /// Smoothing delay factor (cameraparallaxdelay, default 0.0).
    /// Higher = faster tracking (counterintuitive: ref uses min(delay, dt) as mix factor).
    public var delay: Float
    /// Mouse influence coefficient (cameraparallaxmouseinfluence, default 1.0).
    public var mouseInfluence: Float

    public init(
        enabled: Bool = false,
        amount: Float = 1.0,
        delay: Float = 0.0,
        mouseInfluence: Float = 1.0
    ) {
        self.enabled = enabled
        self.amount = amount
        self.delay = delay
        self.mouseInfluence = mouseInfluence
    }
}

// MARK: - WELoadedScene

public final class WELoadedScene {
    var diagnostics = SceneDiagnostics()
    var perspective: ScenePerspectivePass?
    /// Camera parameters from scene.json.
    public let camera: WESceneCamera
    /// Orthographic projection dimensions.
    public let projection: WEOrthoProjection
    /// Clear color (RGB, 0-1 range).
    public let clearColor: SIMD3<Float>
    /// Field of view in degrees (for perspective particles).
    public let fov: Float
    /// Near plane distance.
    public let nearz: Float
    /// Far plane distance.
    public let farz: Float
    /// Loaded objects sorted by scene ID.
    public private(set) var objects: [WELoadedObject]
    let hasScriptedBones: Bool
    var usesScriptModels = false
    var tracksScriptPointer: Bool { hasScriptedBones || usesScriptModels || perspective != nil }
    var dynamicModelLoader: ((WESceneObject, Int) throws -> WELoadedObject)?
    var dynamicTextLoader: ((WESceneObject) throws -> WELoadedObject)?
    var scriptEffectVisibility: [Int: [Int: Bool]] = [:]
    var compositeSources: Set<Int> = []
    var scriptPassWrites: [Int: [Int: [Int: [String: WESceneSettingValue]]]] = [:]
    var scriptEffectWrites: [Int: [Int: [String: WESceneSettingValue]]] = [:]
    func writePassConstant(objectID: Int, effect: Int, pass: Int, key: String, value: WESceneSettingValue) {
        guard let obj = loadedObjectsByID[objectID],
              obj.effects.indices.contains(effect), obj.effects[effect].passes.indices.contains(pass),
              obj.effects[effect].passes[pass].constantValues[key] != nil else { return }
        scriptPassWrites[objectID, default: [:]][effect, default: [:]][pass, default: [:]][key] = value
    }

    private var loadedObjectsByID: [Int: WELoadedObject]
    /// Original decoded scene nodes with authoring-local transforms. This also
    /// includes payload-free groups that never produce a GPU object but can
    /// own scripts and drive an entire descendant subtree.
    public private(set) var sceneObjects: [WESceneObject]
    private(set) var sceneObjectsByID: [Int: WESceneObject]
    let textObjectIDs: Set<Int>
    /// Loaded particle systems.
    public let particleSystems: [WELoadedParticleSystem]
    /// Unified render order (image + particle objects sorted by scene ID).
    public private(set) var renderOrder: [RenderItem]
    private(set) var compositionChildren: [Int: [Int]] = [:]

    private var cutoutAnchors: [Int: Int] = [:]
    private var anchorOrigins: [Int: SIMD3<Float>] = [:]

    func cutoutParallaxOrigin(for id: Int) -> SIMD3<Float>? {
        guard let anchor = cutoutAnchors[id] else { return nil }
        return anchorOrigins[anchor]
    }

    private func rebuildImageGroups() {
        cutoutAnchors = SceneObjectParentResolver.cutoutAnchors(in: sceneObjects)
        anchorOrigins.removeAll(keepingCapacity: true)
        for id in Set(cutoutAnchors.values) { anchorOrigins[id] = sceneObjectsByID[id]?.origin }

        compositionChildren.removeAll(keepingCapacity: true)
        let roots = Set(objects.compactMap { obj -> Int? in
            guard obj.isPassthroughLayer, !obj.copyBackground, !obj.fullscreen,
                  obj.materialPasses.count == 1, obj.materialPasses.first?.shader == "composelayer",
                  !obj.effects.isEmpty, sceneObjectsByID[obj.id]?.colorBlendMode == 0 else { return nil }
            return obj.id
        })
        guard !roots.isEmpty else { return }
        var indices: [Int: Int] = [:]
        var supported = Set<Int>()
        let order = renderOrder.map { item -> Int in
            switch item {
            case .particle(let i): return particleSystems[i].objectId
            case .image(let i):
                let image = objects[i]
                indices[image.id] = i
                if !image.isPassthroughLayer, !image.fullscreen, image.scriptMeshStride == 0,
                   image.materialPasses.count == 1, image.materialPasses.first?.shader == "genericimage4",
                   image.materialPasses.first?.runtimeRenderTargetSlots.isEmpty == true,
                   image.blendMode == .translucent, sceneObjectsByID[image.id]?.colorBlendMode == 0 {
                    supported.insert(image.id)
                }
                return image.id
            }
        }
        compositionChildren = WEPassthroughLayerRenderPolicy.imageGroups(
            order: order, parents: sceneObjectsByID.compactMapValues { $0.parent },
            containers: roots, supported: supported
        ).mapValues { ids in ids.compactMap { indices[$0] } }
    }
    /// Particle loading statistics.
    public let particleStats: ParticleLoadStats?
    /// Camera parallax settings from scene.json general section.
    public private(set) var parallaxSettings: WECameraParallaxSettings
    private let fallbackParallaxSettings: WECameraParallaxSettings
    private let generalSettings: [String: WESceneSettingValue]
    /// Smoothed top-origin pointer used by the KDE-compatible parallax path.
    /// The neutral position is the center of the scene, not the zero corner.
    public var parallaxDisplacement = WEParallaxTransformPolicy.neutralPointer

    /// Scripted text object states (mutable, ticked by SceneRenderer).
    /// Created during scene loading for text objects with `text.script` field.
    var scriptedTextStates: [ScriptedTextState] = []

    /// Runtime states for scripts attached to standard object properties.
    var scriptedPropertyStates: [ScenePropertyScriptKey: ScenePropertyScriptState] = [:]
    var scriptedPropertyKeys: [ScenePropertyScriptKey] = []
    var scriptedLayerValues: [ScenePropertyScriptKey: WESceneSettingValue] = [:]
    var scriptedLayerAlignments: [Int: String] = [:]
    var scriptedLayerParallaxDepths: [Int: SIMD2<Float>] = [:]
    var clonedObjectTemplateIDs: [Int: Int] = [:]
    var dynamicImageObjectLoader: ((WESceneObject) throws -> WELoadedObject)?
    private(set) var structuralGeneration: UInt64 = 0
    var sceneScriptStabilityDiagnostics: SceneScriptStabilityDiagnostics?
    var auxiliaryScriptStates: [
        SceneAuxiliaryScriptTarget: SceneAuxiliaryScriptState
    ] = [:]
    var auxiliaryScriptKeys: [SceneAuxiliaryScriptTarget] = []

    /// Runtime states for authored keyframe animations on object properties.
    var propertyAnimationStates: [
        ScenePropertyAnimationKey: ScenePropertyAnimationState
    ] = [:]
    var propertyAnimationKeys: [ScenePropertyAnimationKey] = []

    /// Exact world transforms and inherited visibility refreshed after each
    /// script/animation tick.
    private var runtimeTransformPlan: SceneObjectParentResolver.RuntimeTransformPlan
    private var runtimeHierarchyPlan: SceneObjectParentResolver.RuntimeHierarchyPlan
    private var runtimeModelMatricesByID: [Int: simd_float4x4] = [:]
    private var runtimeVisibilityByID: [Int: Bool] = [:]
    private var runtimeParallaxDepthByID: [Int: SIMD2<Float>] = [:]
    public private(set) var runtimeCameraCenter: SIMD2<Float>?
    public private(set) var runtimeCameraZoom: Float = 1

    /// Whether the scene graph has a per-frame source that can change model
    /// matrices, inherited visibility, parallax depth, or the runtime camera.
    /// Text/color/effect scripts do not require rebuilding those dictionaries.
    /// Keeping this as a scene-lifetime gate avoids allocating the transform
    /// scratch arrays and resolver dictionaries on every frame for script-heavy
    /// scenes whose scripts only update pixels.
    var requiresRuntimeObjectRefreshEachFrame = false

    private static let usesRuntimeTransformPlan = !ProcessInfo.processInfo
        .arguments.contains("-disableSceneRuntimeTransformPlan")
    private static let usesRuntimeHierarchyPlan = !ProcessInfo.processInfo
        .arguments.contains("-disableSceneRuntimeHierarchyPlan")
    static let sceneScriptStabilityDiagnosticsEnabled = ProcessInfo.processInfo
        .arguments.contains("-enableSceneScriptStabilityDiagnostics")

    /// JavaScript globals such as `this.shared` are wallpaper-instance state.
    /// During a live handoff two scenes briefly render concurrently, so each
    /// scene owns a separate JSContext instead of sharing the process singleton.
    var scriptEngine: ScriptEngine?
    var scriptUserProperties: [WEPropertyDescriptor] = []

    /// Script descriptors prepared by the background loader. They are consumed
    /// exactly once on that serial loader before MainActor receives the scene.
    var pendingScriptedTextStates: [PendingScriptedTextState] = []

    /// Sound object descriptors for audio playback (scene-audio-playback).
    /// Populated during scene loading from objects with non-empty `sound` arrays.
    public var soundDescriptors: [SoundObjectDescriptor] = []

    /// Content reader used during scene loading. Retained for audio file loading
    /// which may happen after the initial scene load (e.g., deferred on mute).
    public var contentReader: WEContentReader?

    /// Whether this wallpaper declares supportsaudioprocessing in project.json.
    /// Parsed during scene load; default false if absent or project.json unreadable.
    public var supportsAudioProcessing: Bool = false

    /// Actual texture downsample factor used during this scene load (for render info display).
    public var textureDownsampleFactor: Float = 1.0
    /// Actual particle quality multiplier used during this scene load (for render info display).
    public var particleQualityMultiplier: Float = 1.0

    public init(
        camera: WESceneCamera,
        projection: WEOrthoProjection,
        clearColor: SIMD3<Float>,
        fov: Float = 50,
        nearz: Float = 0.01,
        farz: Float = 10000,
        objects: [WELoadedObject],
        sceneObjects: [WESceneObject] = [],
        particleSystems: [WELoadedParticleSystem] = [],
        renderOrder: [RenderItem]? = nil,
        particleStats: ParticleLoadStats? = nil,
        parallaxSettings: WECameraParallaxSettings = WECameraParallaxSettings(),
        generalSettings: [String: WESceneSettingValue] = [:]
    ) {
        self.camera = camera
        self.projection = projection
        self.clearColor = clearColor
        self.fov = fov
        self.nearz = nearz
        self.farz = farz
        self.objects = objects
        self.hasScriptedBones = objects.contains { $0.puppetAnimator?.acceptsScriptAngles == true }
        self.loadedObjectsByID = Dictionary(
            objects.map { ($0.id, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
        self.sceneObjects = sceneObjects
        self.sceneObjectsByID = Dictionary(
            sceneObjects.map { ($0.id, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
        self.runtimeTransformPlan = SceneObjectParentResolver
            .makeRuntimeTransformPlan(objects: sceneObjects)
        self.runtimeHierarchyPlan = SceneObjectParentResolver
            .makeRuntimeHierarchyPlan(objects: sceneObjects)
        self.textObjectIDs = Set(sceneObjects.compactMap { object in
            object.image == nil
                && object.particle == nil
                && object.extras["text"] != nil
                ? object.id
                : nil
        })
        self.particleSystems = particleSystems
        self.renderOrder = renderOrder ?? objects.enumerated().map { .image(index: $0.offset) }
        self.particleStats = particleStats
        self.parallaxSettings = parallaxSettings
        self.fallbackParallaxSettings = parallaxSettings
        self.generalSettings = generalSettings

        if !sceneObjects.isEmpty {
            if Self.usesRuntimeTransformPlan {
                runtimeModelMatricesByID = SceneObjectParentResolver
                    .resolveModelMatrices(
                        plan: runtimeTransformPlan,
                        localTransformsByIndex: sceneObjects.map {
                            SceneObjectParentResolver.LocalTransform(object: $0)
                        },
                        puppetAttachmentTranslationsByParentID:
                            currentPuppetAttachmentTranslationsByParentID()
                    )
            } else {
                runtimeModelMatricesByID = SceneObjectParentResolver
                    .resolveModelMatrices(
                    objects: sceneObjects,
                    puppetAttachmentTranslationsByParentID:
                        currentPuppetAttachmentTranslationsByParentID()
                )
            }
            let visibility = WEEffectiveVisibilityResolver.resolve(
                objects: sceneObjects
            )
            runtimeVisibilityByID = visibility.mapValues {
                $0.resolve(overrides: [:])
            }
        }

        rebuildImageGroups()
        let animationSources: [(
            id: Int,
            name: String?,
            animations: [WESceneScriptedProperty: WEScenePropertyAnimation]
        )] = sceneObjects.isEmpty
            ? objects.map { ($0.id, $0.name, $0.propertyAnimations) }
            : sceneObjects.map { ($0.id, $0.name, $0.propertyAnimations) }
        for object in animationSources {
            for property in object.animations.keys.sorted(by: {
                $0.rawValue < $1.rawValue
            }) {
                guard let descriptor = object.animations[property] else {
                    continue
                }
                let key = ScenePropertyAnimationKey(
                    objectId: object.id,
                    property: property,
                    animationName: descriptor.name
                )
                let startsPlaying = !descriptor.startPaused
                propertyAnimationKeys.append(key)
                propertyAnimationStates[key] = ScenePropertyAnimationState(
                    objectName: object.name,
                    descriptor: descriptor,
                    elapsed: 0,
                    isPlaying: startsPlaying,
                    hasStarted: true,
                    currentValue: descriptor.initialRuntimeValue
                )
            }
        }
        requiresRuntimeObjectRefreshEachFrame = propertyAnimationKeys.contains {
            Self.propertyAffectsRuntimeObjectState($0.property)
        }
        refreshRuntimeObjectState(overrides: [:])
    }

    /// Standard scene-property values that participate in the hierarchy
    /// resolver. Alpha and color are consumed directly by the renderer and do
    /// not require rebuilding runtime model/visibility/camera state.
    static func propertyAffectsRuntimeObjectState(
        _ property: WESceneScriptedProperty
    ) -> Bool {
        switch property {
        case .origin, .scale, .angles, .visible:
            return true
        case .alpha, .color:
            return false
        }
    }

    /// Rebuilds the live visual scene graph from authored local transforms and
    /// the latest script/animation values. The graph is small (typically tens
    /// of nodes), and the pure resolver includes cycle and missing-parent
    /// fallbacks, so malformed workshop content cannot stall a frame.
    func refreshRuntimeObjectState(
        overrides: [String: WESceneSettingValue]
    ) {
        guard !sceneObjects.isEmpty else { return }

        parallaxSettings = resolvedParallaxSettings(overrides: overrides)

        var localTransforms: [SceneObjectParentResolver.LocalTransform] = []
        localTransforms.reserveCapacity(sceneObjects.count)
        for object in sceneObjects {
            var origin = scriptedPropertyValue(
                objectId: object.id,
                property: .origin
            )?.resolvedVector3Value
                ?? resolvedUserTransform(
                    object: object,
                    property: .origin,
                    overrides: overrides
                )
                ?? object.origin
            if object.image != nil,
               scriptedLayerAlignments[object.id] != nil,
               let staticAlignment = object.extras["alignment"]?.resolvedStringValue {
                let staticOffset = SceneObjectParentResolver.imageAlignedOrigin(
                    origin: .zero,
                    size: object.size,
                    alignment: staticAlignment
                )
                origin -= staticOffset
            }
            let scale = scriptedPropertyValue(
                objectId: object.id,
                property: .scale
            )?.resolvedVector3Value
                ?? resolvedUserTransform(
                    object: object,
                    property: .scale,
                    overrides: overrides
                )
                ?? object.scale
            let angles = scriptedPropertyValue(
                objectId: object.id,
                property: .angles
            )?.resolvedVector3Value
                ?? resolvedUserTransform(
                    object: object,
                    property: .angles,
                    overrides: overrides
                )
                ?? object.angles
            if !anchorOrigins.isEmpty, anchorOrigins[object.id] != nil {
                anchorOrigins[object.id] = origin
            }
            localTransforms.append(.init(
                origin: origin,
                scale: scale,
                angles: angles
            ))
        }
        if Self.usesRuntimeTransformPlan {
            runtimeModelMatricesByID = SceneObjectParentResolver
                .resolveModelMatrices(
                    plan: runtimeTransformPlan,
                    localTransformsByIndex: localTransforms,
                    puppetAttachmentTranslationsByParentID:
                        currentPuppetAttachmentTranslationsByParentID()
                )
        } else {
            var localTransformsByID: [
                Int: SceneObjectParentResolver.LocalTransform
            ] = [:]
            localTransformsByID.reserveCapacity(sceneObjects.count)
            for (index, object) in sceneObjects.enumerated() {
                localTransformsByID[object.id] = localTransforms[index]
            }
            runtimeModelMatricesByID = SceneObjectParentResolver
                .resolveModelMatrices(
                    objects: sceneObjects,
                    localTransformsByID: localTransformsByID,
                    puppetAttachmentTranslationsByParentID:
                        currentPuppetAttachmentTranslationsByParentID()
                )
        }
        if !scriptedLayerAlignments.isEmpty {
            for (objectID, alignment) in scriptedLayerAlignments {
                guard let object = sceneObjectsByID[objectID],
                      object.image != nil,
                      let baseMatrix = runtimeModelMatricesByID[objectID] else {
                    continue
                }
                let pivotOffset = SceneObjectParentResolver.imageAlignedOrigin(
                    origin: .zero,
                    size: object.size,
                    alignment: alignment
                )
                if pivotOffset != .zero {
                    runtimeModelMatricesByID[objectID] = baseMatrix
                        * WESceneTransform.modelMatrix(
                            origin: pivotOffset,
                            scale: .one,
                            angles: .zero
                        )
                }
            }
        }

        if Self.usesRuntimeHierarchyPlan {
            let ownVisibilityByIndex = sceneObjects.map {
                runtimeVisibility(for: $0, overrides: overrides)
            }
            let localParallaxDepthByIndex = sceneObjects.map {
                resolvedParallaxDepth(for: $0, overrides: overrides)
            }
            if let values = SceneObjectParentResolver.resolveRuntimeHierarchy(
                plan: runtimeHierarchyPlan,
                ownVisibilityByIndex: ownVisibilityByIndex,
                localParallaxDepthByIndex: localParallaxDepthByIndex
            ) {
                runtimeVisibilityByID = values.visibilityByID
                runtimeParallaxDepthByID = values.parallaxDepthByID
            } else {
                refreshRuntimeHierarchyLegacy(overrides: overrides)
            }
        } else {
            refreshRuntimeHierarchyLegacy(overrides: overrides)
        }
        refreshRuntimeCamera(overrides: overrides)
    }

    private func currentPuppetAttachmentTranslationsByParentID() -> [
        Int: [String: SIMD3<Float>]
    ] {
        var result: [Int: [String: SIMD3<Float>]] = [:]
        for (objectID, object) in loadedObjectsByID {
            let translations = object.currentPuppetAttachmentTranslations()
            if !translations.isEmpty {
                result[objectID] = translations
            }
        }
        return result
    }

    func runtimeModelMatrix(
        objectId: Int,
        fallback: simd_float4x4
    ) -> simd_float4x4 {
        runtimeModelMatricesByID[objectId] ?? fallback
    }

    func runtimeVisibility(
        objectId: Int,
        fallback: Bool
    ) -> Bool {
        runtimeVisibilityByID[objectId] ?? fallback
    }

    func runtimeParallaxDepth(
        objectId: Int,
        fallback: SIMD2<Float>
    ) -> SIMD2<Float> {
        runtimeParallaxDepthByID[objectId] ?? fallback
    }

    func runtimeViewProjectionMatrix() -> simd_float4x4 {
        WERenderContext.makeKdeViewProjection(
            orthoW: Float(projection.width),
            orthoH: Float(projection.height),
            cameraCenter: runtimeCameraCenter,
            zoom: runtimeCameraZoom
        )
    }

    private func resolvedUserTransform(
        object: WESceneObject,
        property: WESceneScriptedProperty,
        overrides: [String: WESceneSettingValue]
    ) -> SIMD3<Float>? {
        object.propertyUserSettings[property]?
            .resolvingUserProperties(overrides)
            .resolvedVector3Value
    }

    private func resolvedParallaxSettings(
        overrides: [String: WESceneSettingValue]
    ) -> WECameraParallaxSettings {
        func resolved(_ key: String) -> WESceneSettingValue? {
            generalSettings[key]?.resolvingUserProperties(overrides)
        }
        return WECameraParallaxSettings(
            enabled: resolved("cameraparallax")?.resolvedBoolValue
                ?? fallbackParallaxSettings.enabled,
            amount: resolved("cameraparallaxamount")?.resolvedDoubleValue.map(Float.init)
                ?? fallbackParallaxSettings.amount,
            delay: resolved("cameraparallaxdelay")?.resolvedDoubleValue.map(Float.init)
                ?? fallbackParallaxSettings.delay,
            mouseInfluence: resolved("cameraparallaxmouseinfluence")?
                .resolvedDoubleValue.map(Float.init)
                ?? fallbackParallaxSettings.mouseInfluence
        )
    }

    private func refreshRuntimeHierarchyLegacy(
        overrides: [String: WESceneSettingValue]
    ) {
        var visibilityByID: [Int: Bool] = [:]
        visibilityByID.reserveCapacity(sceneObjects.count)
        for object in sceneObjects {
            let ownVisibility = runtimeVisibility(
                for: object,
                overrides: overrides
            )
            var visible = ownVisibility
            var visited = Set([object.id])
            var cursor = object
            var encounteredCycle = false
            while let parentID = cursor.parent {
                guard visited.insert(parentID).inserted else {
                    encounteredCycle = true
                    break
                }
                guard let parent = sceneObjectsByID[parentID] else { break }
                visible = visible && runtimeVisibility(
                    for: parent,
                    overrides: overrides
                )
                cursor = parent
            }
            visibilityByID[object.id] = encounteredCycle
                ? ownVisibility
                : visible
        }
        runtimeVisibilityByID = visibilityByID

        var result: [Int: SIMD2<Float>] = [:]
        result.reserveCapacity(sceneObjects.count)
        for object in sceneObjects {
            var depth = resolvedParallaxDepth(
                for: object,
                overrides: overrides
            ) ?? .zero
            var visited = Set([object.id])
            var cursor = object
            while let parentID = cursor.parent,
                  visited.insert(parentID).inserted,
                  let parent = sceneObjectsByID[parentID] {
                if parent.disablepropagation { break }
                if let parentDepth = resolvedParallaxDepth(
                    for: parent,
                    overrides: overrides
                ) {
                    depth = parentDepth
                }
                cursor = parent
            }
            result[object.id] = depth
        }
        runtimeParallaxDepthByID = result
    }

    private func resolvedParallaxDepth(
        for object: WESceneObject,
        overrides: [String: WESceneSettingValue]
    ) -> SIMD2<Float>? {
        if let scripted = scriptedLayerParallaxDepths[object.id] {
            return scripted
        }
        return (object.extras["parallaxDepth"] ?? object.extras["parallaxdepth"])?
            .resolvingUserProperties(overrides)
            .resolvedVector2Value
    }

    func applyDynamicLayerStructuralState(_ state: SceneScriptStructuralState) {
        guard !state.isEmpty else { return }
        var changed = false

        if !state.destroyedLayerIDs.isEmpty {
            let destroyed = state.destroyedLayerIDs
            let prevObjCount = objects.count
            let prevSceneCount = sceneObjects.count
            objects.removeAll { destroyed.contains($0.id) }
            sceneObjects.removeAll { destroyed.contains($0.id) }
            scriptedLayerValues = scriptedLayerValues.filter { !destroyed.contains($0.key.objectId) }
            for id in destroyed {
                loadedObjectsByID.removeValue(forKey: id)
                sceneObjectsByID.removeValue(forKey: id)
                scriptedLayerAlignments.removeValue(forKey: id)
                scriptedLayerParallaxDepths.removeValue(forKey: id)
                clonedObjectTemplateIDs.removeValue(forKey: id)
                scriptEffectWrites.removeValue(forKey: id)
                scriptPassWrites.removeValue(forKey: id)
                scriptEffectVisibility.removeValue(forKey: id)
            }
            if objects.count != prevObjCount || sceneObjects.count != prevSceneCount {
                changed = true
            }
        }

        for creation in state.liveCreations where loadedObjectsByID[creation.id] == nil {
            if creation.meshStride != 0 || creation.text != nil {
                var object = WESceneObject(id: creation.id, name: creation.name, origin: creation.origin,
                    scale: creation.scale, angles: creation.anglesRadians, visible: creation.visible,
                    alpha: creation.alpha, image: creation.meshStride != 0 ? creation.asset : nil, color: creation.color)
                object.size = SIMD2(Float(projection.width), Float(projection.height))
                do {
                    let loaded: WELoadedObject?
                    if let text = creation.text {
                        object.extras["text"] = .string(String(text.prefix(4096)))
                        object.extras["font"] = .string(creation.font)
                        object.extras["pointsize"] = .double(min(256, max(1, creation.pointSize)))
                        loaded = try dynamicTextLoader?(object)
                    } else {
                        loaded = try dynamicModelLoader?(object, creation.meshStride)
                    }
                    guard let loaded else {
                        diagnostics.record(.imageLayer, object: creation.id)
                        continue
                    }
                    object.size = loaded.objectSize
                    sceneObjects.append(object)
                    sceneObjectsByID[object.id] = object
                    objects.append(loaded)
                    loadedObjectsByID[object.id] = loaded
                    scriptedLayerParallaxDepths[object.id] = creation.parallaxDepth
                    changed = true
                } catch {
                    diagnostics.record(.imageLayer, object: creation.id, reason: .classify(error))
                }
                continue
            }
            let candidatePaths = Self.candidateDynamicAssetPaths(
                asset: creation.asset,
                workshopId: creation.workshopId
            )
            var matchedTemplate: (sceneObj: WESceneObject, loadedObj: WELoadedObject)?
            if let creatorId = creation.creatorId,
               let creatorScene = sceneObjectsByID[creatorId],
               let creatorLoaded = loadedObjectsByID[creatorId],
               let creatorImage = creatorScene.image,
               candidatePaths.contains(where: { $0.caseInsensitiveCompare(creatorImage) == .orderedSame }) {
                matchedTemplate = (creatorScene, creatorLoaded)
            }
            if matchedTemplate == nil {
                for sceneObj in sceneObjects {
                    guard let img = sceneObj.image,
                          let loaded = loadedObjectsByID[sceneObj.id],
                          candidatePaths.contains(where: { $0.caseInsensitiveCompare(img) == .orderedSame }) else {
                        continue
                    }
                    matchedTemplate = (sceneObj, loaded)
                    break
                }
            }

            if let (templateScene, templateLoaded) = matchedTemplate {
                var newSceneObj = templateScene
                newSceneObj.id = creation.id
                newSceneObj.name = creation.name.isEmpty ? templateScene.name : creation.name
                newSceneObj.parent = nil
                newSceneObj.origin = creation.origin
                newSceneObj.scale = creation.scale
                newSceneObj.angles = creation.anglesRadians
                newSceneObj.alpha = creation.alpha
                newSceneObj.color = creation.color
                newSceneObj.visible = creation.visible
                newSceneObj.visibleUserPropertyName = nil
                newSceneObj.visibleUserPropertyCondition = nil
                newSceneObj.alphaUserPropertyName = nil
                newSceneObj.colorUserPropertyName = nil
                newSceneObj.propertyScripts = [:]
                newSceneObj.propertyAnimations = [:]
                newSceneObj.propertyUserSettings = [:]
                newSceneObj.extras.removeValue(forKey: "alignment")

                let modelMatrix = WESceneTransform.modelMatrix(
                    origin: creation.origin,
                    scale: creation.scale,
                    angles: creation.anglesRadians
                )
                let clonedLoaded = WELoadedObject(
                    id: creation.id,
                    name: newSceneObj.name,
                    modelMatrix: modelMatrix,
                    baseOrigin: creation.origin,
                    baseScale: creation.scale,
                    baseAngles: creation.anglesRadians,
                    vertexBuffer: templateLoaded.vertexBuffer,
                    indexBuffer: templateLoaded.indexBuffer,
                    effectCompositeVertexBuffer: templateLoaded.effectCompositeVertexBuffer,
                    effectCompositeIndexBuffer: templateLoaded.effectCompositeIndexBuffer,
                    materialIndexCount: templateLoaded.materialIndexCount,
                    alpha: creation.alpha,
                    visible: creation.visible,
                    parallaxDepth: creation.parallaxDepth,
                    fullscreen: templateLoaded.fullscreen,
                    isPassthroughLayer: templateLoaded.isPassthroughLayer,
                    copyBackground: templateLoaded.copyBackground,
                    disableEventPropagation: templateLoaded.disableEventPropagation,
                    layerWidth: templateLoaded.layerWidth,
                    objectSize: templateLoaded.objectSize,
                    color: creation.color,
                    colorBlendMode: templateLoaded.colorBlendMode,
                    materialPasses: templateLoaded.materialPasses,
                    effects: templateLoaded.effects,
                    hasEffectLayer: templateLoaded.hasEffectLayer,
                    blendMode: templateLoaded.blendMode,
                    fallbackPipelineState: templateLoaded.fallbackPipelineState,
                    fallbackTextures: templateLoaded.fallbackTextures
                )
                sceneObjects.append(newSceneObj)
                sceneObjectsByID[creation.id] = newSceneObj
                objects.append(clonedLoaded)
                loadedObjectsByID[creation.id] = clonedLoaded
                clonedObjectTemplateIDs[creation.id] = templateLoaded.id
                if !creation.alignment.isEmpty {
                    scriptedLayerAlignments[creation.id] = creation.alignment
                }
                scriptedLayerParallaxDepths[creation.id] = creation.parallaxDepth
                changed = true
            } else {
                guard let loader = dynamicImageObjectLoader else {
                    diagnostics.record(.imageLayer, object: creation.id)
                    continue
                }
                var reason: SceneDiagnostics.Issue.Reason? = candidatePaths.isEmpty ? .missingResource : nil
                for path in candidatePaths {
                    let candidateObj = WESceneObject(
                        id: creation.id,
                        name: creation.name.isEmpty ? nil : creation.name,
                        origin: creation.origin,
                        scale: creation.scale,
                        angles: creation.anglesRadians,
                        visible: creation.visible,
                        alpha: creation.alpha,
                        image: path,
                        color: creation.color
                    )
                    do {
                        let loaded = try loader(candidateObj)
                        var finalizedSceneObj = candidateObj
                        finalizedSceneObj.size = loaded.objectSize
                        sceneObjects.append(finalizedSceneObj)
                        sceneObjectsByID[creation.id] = finalizedSceneObj
                        objects.append(loaded)
                        loadedObjectsByID[creation.id] = loaded
                        if !creation.alignment.isEmpty {
                            scriptedLayerAlignments[creation.id] = creation.alignment
                        }
                        scriptedLayerParallaxDepths[creation.id] = creation.parallaxDepth
                        changed = true
                        break
                    } catch AssetResolverError.notFound {
                        reason = reason ?? .missingResource
                    } catch is DecodingError {
                        reason = .parse
                    } catch {
                        reason = .classify(error) ?? reason
                    }
                }
                // A missing short path is normal for Workshop assets. Only
                // report a failure after exhausting the alternative paths.
                if loadedObjectsByID[creation.id] == nil {
                    diagnostics.record(.imageLayer, object: creation.id, reason: reason)
                }
            }
        }

        for (id, parent) in state.parents {
            guard id != parent, parent == -1 || sceneObjectsByID[parent] != nil,
                  let index = sceneObjects.firstIndex(where: { $0.id == id }) else { continue }
            sceneObjects[index].parent = parent == -1 ? nil : parent
            sceneObjectsByID[id] = sceneObjects[index]
            changed = true
        }
        if !state.orderedLayerIDs.isEmpty {
            var orderIndexByID: [Int: Int] = [:]
            for (idx, id) in state.orderedLayerIDs.enumerated() {
                orderIndexByID[id] = idx
            }
            var reorderedSceneObjects = sceneObjects.enumerated().map { ($0.offset, $0.element) }
            reorderedSceneObjects.sort { lhs, rhs in
                let li = orderIndexByID[lhs.1.id] ?? (state.orderedLayerIDs.count + lhs.0)
                let ri = orderIndexByID[rhs.1.id] ?? (state.orderedLayerIDs.count + rhs.0)
                return li != ri ? li < ri : lhs.0 < rhs.0
            }
            let nextSceneObjects = reorderedSceneObjects.map(\.1)
            if nextSceneObjects.map(\.id) != sceneObjects.map(\.id) {
                sceneObjects = nextSceneObjects
                changed = true
            }
        }

        guard changed else { return }
        runtimeTransformPlan = SceneObjectParentResolver.makeRuntimeTransformPlan(
            objects: sceneObjects
        )
        runtimeHierarchyPlan = SceneObjectParentResolver.makeRuntimeHierarchyPlan(
            objects: sceneObjects
        )
        renderOrder = SceneLoader.buildRenderOrder(
            imageObjects: objects,
            particleSystems: particleSystems,
            sceneObjectOrder: sceneObjects
        )
        requiresRuntimeObjectRefreshEachFrame = true
        rebuildImageGroups()
        structuralGeneration &+= 1
    }

    private static func candidateDynamicAssetPaths(
        asset: String,
        workshopId: String
    ) -> [String] {
        let trimmed = asset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var candidates = [trimmed]
        if !workshopId.isEmpty {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("models/") && !lower.hasPrefix("models/workshop/") {
                let suffix = trimmed.dropFirst("models/".count)
                candidates.append("models/workshop/\(workshopId)/\(suffix)")
            } else if !trimmed.contains("/") {
                candidates.append("models/workshop/\(workshopId)/\(trimmed)")
            }
        }
        return candidates
    }

    private func refreshRuntimeCamera(
        overrides: [String: WESceneSettingValue]
    ) {
        let baseZoom = generalSettings["zoom"]?
            .resolvingUserProperties(overrides)
            .resolvedDoubleValue.map(Float.init) ?? 1
        runtimeCameraCenter = nil
        runtimeCameraZoom = max(baseZoom, 0.001)

        for object in sceneObjects where object.extras["camera"] != nil {
            guard runtimeVisibilityByID[object.id] ?? object.visible else { continue }
            if let matrix = runtimeModelMatricesByID[object.id] {
                runtimeCameraCenter = SIMD2<Float>(
                    matrix.columns.3.x,
                    matrix.columns.3.y
                )
            }
            let objectZoom = object.extras["zoom"]?
                .resolvingUserProperties(overrides)
                .resolvedDoubleValue.map(Float.init) ?? 1
            runtimeCameraZoom = max(baseZoom * objectZoom, 0.001)
        }
    }

    private func runtimeVisibility(
        for object: WESceneObject,
        overrides: [String: WESceneSettingValue]
    ) -> Bool {
        scriptedPropertyValue(
            objectId: object.id,
            property: .visible
        )?.resolvedBoolValue ?? object.visibilityRule.resolve(
            overrides: overrides
        )
    }
}
