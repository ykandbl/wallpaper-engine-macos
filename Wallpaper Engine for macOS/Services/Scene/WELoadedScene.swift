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
    public let objects: [WELoadedObject]
    let hasScriptedBones: Bool
    private let loadedObjectsByID: [Int: WELoadedObject]
    /// Original decoded scene nodes with authoring-local transforms. This also
    /// includes payload-free groups that never produce a GPU object but can
    /// own scripts and drive an entire descendant subtree.
    public let sceneObjects: [WESceneObject]
    let sceneObjectsByID: [Int: WESceneObject]
    let textObjectIDs: Set<Int>
    /// Loaded particle systems.
    public let particleSystems: [WELoadedParticleSystem]
    /// Unified render order (image + particle objects sorted by scene ID).
    public let renderOrder: [RenderItem]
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
    private let runtimeTransformPlan: SceneObjectParentResolver.RuntimeTransformPlan
    private let runtimeHierarchyPlan: SceneObjectParentResolver.RuntimeHierarchyPlan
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
            let origin = scriptedPropertyValue(
                objectId: object.id,
                property: .origin
            )?.resolvedVector3Value
                ?? resolvedUserTransform(
                    object: object,
                    property: .origin,
                    overrides: overrides
                )
                ?? object.origin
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
        (object.extras["parallaxDepth"] ?? object.extras["parallaxdepth"])?
            .resolvingUserProperties(overrides)
            .resolvedVector2Value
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
