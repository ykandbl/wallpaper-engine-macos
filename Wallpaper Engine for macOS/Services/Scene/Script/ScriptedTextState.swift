//
//  ScriptedTextState.swift
//  Wallpaper Engine for macOS
//
//  Holds the mutable runtime state for a scripted text object.
//  Separated from WELoadedObject (which is immutable after creation)
//  to avoid modifying existing structures.
//
//  The SceneRenderer checks this state during M1 fallback rendering:
//  if an object has a corresponding ScriptedTextState (matched by objectId),
//  the renderer uses the state's texture/buffers instead of the
//  WELoadedObject's original resources.
//
//  Validates: Requirements 5.1, 5.2, 5.3
//

import Foundation
import Metal
import simd
import os.log

/// Script descriptors are collected alongside GPU/IO loading, then activated
/// on the serial scene-loading actor. Each loaded scene owns its ScriptEngine;
/// after activation, ownership transfers to MainActor before rendering begins.
struct PendingScriptedTextState {
    let scriptSource: String?
    let scriptProperties: [String: WESceneSettingValue]
    let textUserSetting: WESceneSettingValue?
    let pointSizeUserSetting: WESceneSettingValue?
    let basePointSize: Float
    let baseMaxWidth: Float?
    let colorUserPropertyName: String?
    let initialText: String
    let objectId: Int
    let objectName: String?
    let currentTexture: MTLTexture
    let currentVertexBuffer: MTLBuffer
    let currentIndexBuffer: MTLBuffer
    let rasterConfig: TextRasterizer.Config
    let rasterScale: Float
    let projection: WEOrthoProjection
    let objOrigin: SIMD3<Float>
    let objScale: SIMD3<Float>
    let objAngles: SIMD3<Float>
    let objSize: SIMD2<Float>

    func activated(handle: ScriptLayerHandle?) -> ScriptedTextState {
        ScriptedTextState(
            handle: handle,
            objectId: objectId,
            objectName: objectName,
            scriptProperties: scriptProperties,
            textUserSetting: textUserSetting,
            pointSizeUserSetting: pointSizeUserSetting,
            basePointSize: basePointSize,
            currentPointSize: basePointSize,
            currentMaxWidth: baseMaxWidth,
            colorUserPropertyName: colorUserPropertyName,
            currentColor: rasterConfig.color,
            currentTexture: currentTexture,
            currentVertexBuffer: currentVertexBuffer,
            currentIndexBuffer: currentIndexBuffer,
            lastRenderedText: initialText,
            renderedOrigin: objOrigin,
            renderedScale: objScale,
            renderedAngles: objAngles,
            rasterConfig: rasterConfig,
            rasterScale: rasterScale,
            projection: projection,
            objOrigin: objOrigin,
            objScale: objScale,
            objAngles: objAngles,
            objSize: objSize
        )
    }
}

/// Mutable runtime state for a scripted text object.
/// Created during scene loading for text objects with `text.script` field.
struct ScriptedTextState {
    /// Script engine layer handle for tick/text/destroy calls.
    let handle: ScriptLayerHandle?
    /// Scene object ID (for matching with WELoadedObject during rendering).
    let objectId: Int
    /// Object name (for diagnostics).
    let objectName: String?
    let scriptProperties: [String: WESceneSettingValue]
    let textUserSetting: WESceneSettingValue?
    let pointSizeUserSetting: WESceneSettingValue?
    let basePointSize: Float
    var currentPointSize: Float
    var currentMaxWidth: Float?
    let colorUserPropertyName: String?
    var currentColor: SIMD3<Float>

    // MARK: - Mutable Render Resources

    /// Current rasterized text texture (replaced on text change).
    var currentTexture: MTLTexture
    /// Current vertex buffer for the text quad (rebuilt if texture size changes).
    var currentVertexBuffer: MTLBuffer
    /// Current index buffer for the text quad.
    var currentIndexBuffer: MTLBuffer
    /// The text string that was last rasterized (for change detection).
    var lastRenderedText: String
    var renderedOrigin: SIMD3<Float>
    var renderedScale: SIMD3<Float>
    var renderedAngles: SIMD3<Float>

    // MARK: - Immutable Rasterization Config

    /// TextRasterizer config template (text field will be overridden on re-rasterize).
    let rasterConfig: TextRasterizer.Config
    /// Pixel-to-scene conversion used by the initial rasterization.
    let rasterScale: Float
    /// Orthographic projection for NDC quad computation.
    let projection: WEOrthoProjection
    /// Object origin in scene space.
    let objOrigin: SIMD3<Float>
    /// Object scale.
    let objScale: SIMD3<Float>
    /// Object rotation angles (radians).
    let objAngles: SIMD3<Float>
    /// Object size in scene-space pixels.
    let objSize: SIMD2<Float>
}

struct ScenePropertyScriptKey: Hashable {
    let objectId: Int
    let property: WESceneScriptedProperty
}

struct ScenePropertyScriptState {
    var boundVisibility: WEVisibilityRule?
    var lastBoundVisibility: Bool?
    var followsPanelInput = false
    var readsRigControls = false
    let handle: ScriptLayerHandle
    let objectId: Int
    let objectName: String?
    let property: WESceneScriptedProperty
    let scriptProperties: [String: WESceneSettingValue]
    let cursorEvents: Set<String>
    var currentValue: WESceneSettingValue
}

struct ScenePropertyAnimationKey: Hashable {
    let objectId: Int
    let property: WESceneScriptedProperty
    let animationName: String
}

struct ScenePropertyAnimationState {
    let objectName: String?
    let descriptor: WEScenePropertyAnimation
    var elapsed: TimeInterval
    var isPlaying: Bool
    var hasStarted: Bool
    var currentValue: WESceneSettingValue?
}

enum SceneAuxiliaryScriptTarget: Hashable {
    case materialConstant(
        objectId: Int,
        passIndex: Int,
        name: String
    )
    case effectVisible(objectId: Int, effectIndex: Int)
    case effectConstant(
        objectId: Int,
        effectIndex: Int,
        passIndex: Int,
        name: String
    )
    case textMaxWidth(objectId: Int)

    var objectId: Int {
        switch self {
        case .materialConstant(let objectId, _, _),
             .effectVisible(let objectId, _),
             .effectConstant(let objectId, _, _, _),
             .textMaxWidth(let objectId):
            return objectId
        }
    }

    var propertyName: String {
        switch self {
        case .materialConstant(_, _, let name):
            return name
        case .effectVisible:
            return "visible"
        case .effectConstant(_, _, _, let name):
            return name
        case .textMaxWidth:
            return "maxwidth"
        }
    }
}

struct SceneAuxiliaryScriptState {
    let handle: ScriptLayerHandle
    let target: SceneAuxiliaryScriptTarget
    let scriptProperties: [String: WESceneSettingValue]
    let valueKind: SceneScriptValueKind
    let events: Set<String>
    var currentValue: WESceneSettingValue
}

private struct SceneAuxiliaryScriptSource {
    let target: SceneAuxiliaryScriptTarget
    let descriptor: WEScenePropertyScript
}

private struct ScenePropertyScriptSource {
    let id: Int
    let name: String?
    let parent: Int?
    let alignment: String?
    let origin: SIMD3<Float>
    let scale: SIMD3<Float>
    let angles: SIMD3<Float>
    let size: SIMD2<Float>
    let visible: Bool
    let alpha: Float
    let color: SIMD3<Float>
    let scripts: [WESceneScriptedProperty: WEScenePropertyScript]
    let playing: Bool

    init(_ object: WESceneObject) {
        id = object.id
        name = object.name
        parent = object.parent
        playing = object.sound?.isEmpty == false && !object.startSilent
        alignment = object.extras["alignment"]?.resolvedStringValue
        origin = object.origin
        scale = object.scale
        angles = object.angles
        size = object.size
        visible = object.visible
        alpha = object.alpha
        color = object.color
        scripts = object.propertyScripts
    }

    init(_ object: WELoadedObject) {
        id = object.id
        name = object.name
        parent = nil
        alignment = nil
        playing = false
        origin = object.baseOrigin
        scale = object.baseScale
        angles = object.baseAngles
        size = object.objectSize
        visible = object.visible
        alpha = object.alpha
        color = object.color
        scripts = object.propertyScripts
    }
}

extension WELoadedScene {
    /// Creates JavaScript layer handles on the serial background loader before
    /// the scene is transferred to MainActor. JavaScriptCore supports access
    /// from arbitrary threads and serializes a VM's concurrent entry; this
    /// scene's VM has no other owner until the method returns.
    func activatePendingTextScripts(
        isCancelled: () -> Bool = { false }
    ) throws {
        if isCancelled() { throw CancellationError() }
        let propertySources = sceneObjects.isEmpty
            ? objects.map(ScenePropertyScriptSource.init)
            : sceneObjects.map(ScenePropertyScriptSource.init)
        let hasPropertyScripts = propertySources.contains { !$0.scripts.isEmpty }
        var auxiliarySources = Self.auxiliaryScriptSources(
            from: sceneObjects,
            loadedObjects: objects
        )
        if let world = perspective {
            // One script owner per model/submesh, even when several parts have the same uniform.
            for part in world.parts where !part.plane {
                for key in part.constants.keys.sorted() {
                    guard let descriptor = part.constants[key]?.scenePropertyScript else { continue }
                    auxiliarySources.append(SceneAuxiliaryScriptSource(
                        target: .materialConstant(objectId: part.object, passIndex: part.materialIndex, name: key),
                        descriptor: descriptor
                    ))
                }
            }
        }
        guard !pendingScriptedTextStates.isEmpty
                || hasPropertyScripts
                || !auxiliarySources.isEmpty else {
            return
        }
        let engine = ScriptEngine()
        engine.diagnostics = diagnostics
        engine.setSceneUserProperties(scriptUserProperties, overrides: [:])
        scriptEngine = engine
        let canvasSize = SIMD2<Float>(
            Float(projection.width),
            Float(projection.height)
        )
        let propertySourcesByID = Dictionary(
            propertySources.map { ($0.id, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
        let loadedByID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        engine.configureSceneLayers(
            propertySources.map { source in
                var seed = Self.layerSeed(for: source)
                if let layer = loadedByID[source.id], !layer.effects.isEmpty {
                    seed["effects"] = layer.effects.map { effect in
                        ["name": effect.scriptName ?? "", "visible": effect.visible,
                         "materials": effect.passes.map { $0.constantValues.keys.sorted() }] as [String: Any]
                    }
                }
                return seed
            },
            canvasSize: canvasSize
        )
        if hasScriptedBones {
            engine.configureScriptBones(objects.compactMap { object in
                guard let rig = object.puppetAnimator, rig.acceptsScriptAngles else { return nil }
                return (id: object.id, animator: rig)
            })
        }
        let logger = Logger(
            subsystem: "org.openwallpaperengine.mac",
            category: "SceneLoader"
        )
        var activated: [ScriptedTextState] = []
        activated.reserveCapacity(pendingScriptedTextStates.count)

        for pending in pendingScriptedTextStates {
            if isCancelled() { throw CancellationError() }
            var handle: ScriptLayerHandle?
            if let source = pending.scriptSource, !source.isEmpty {
                let created = engine.createLayerScript(
                    source: source,
                    scriptProperties: Self.resolvedScriptProperties(
                        pending.scriptProperties,
                        overrides: [:]
                    ),
                    initialText: pending.initialText,
                    layerSeed: propertySourcesByID[pending.objectId].map(
                        Self.layerSeed(for:)
                    ) ?? Self.layerSeed(for: pending),
                    canvasSize: canvasSize
                )
                engine.identify(created, object: pending.objectId)
                if created != kInvalidLayerHandle {
                    handle = created
                } else if pending.textUserSetting == nil
                            && pending.pointSizeUserSetting == nil
                            && pending.colorUserPropertyName == nil {
                    logger.warning("[ScriptTextError] id=\(pending.objectId, privacy: .public) name=\"\(pending.objectName ?? "", privacy: .private)\" createLayerScript failed — falling back to static text")
                    continue
                }
            }
            activated.append(pending.activated(handle: handle))
            logger.info("[ScriptTextDiag] id=\(pending.objectId, privacy: .public) name=\"\(pending.objectName ?? "", privacy: .private)\" scriptHandle=\(handle ?? kInvalidLayerHandle) activatedOnLoader=true")
        }

        scriptedTextStates = activated
        _ = engine.prepareRuntimeTextBatch(
            activated.compactMap(\.handle)
        )
        pendingScriptedTextStates.removeAll(keepingCapacity: false)

        var propertyStates: [ScenePropertyScriptKey: ScenePropertyScriptState] = [:]
        var propertyKeys: [ScenePropertyScriptKey] = []
        var stabilitySeeds: [SceneScriptStabilitySeed]? =
            Self.sceneScriptStabilityDiagnosticsEnabled ? [] : nil
        let eventNames = [
            "cursorClick", "cursorDown", "cursorUp", "cursorMove",
            "cursorEnter", "cursorLeave",
        ]
        for object in propertySources {
            if isCancelled() { throw CancellationError() }
            let sortedProperties = object.scripts.keys.sorted {
                $0.rawValue < $1.rawValue
            }
            for property in sortedProperties {
                guard let descriptor = object.scripts[property] else { continue }
                let handle = engine.createPropertyScript(
                    source: descriptor.source,
                    scriptProperties: Self.resolvedScriptProperties(
                        descriptor.scriptProperties,
                        overrides: [:]
                    ),
                    initialValue: Self.foundationValue(
                        descriptor.initialValue,
                        overrides: [:]
                    ),
                    layerSeed: Self.layerSeed(for: object),
                    canvasSize: canvasSize,
                    property: property
                )
                engine.identify(handle, object: object.id)
                guard handle != kInvalidLayerHandle else {
                    logger.warning("[SceneScriptError] id=\(object.id, privacy: .public) name=\"\(object.name ?? "", privacy: .private)\" property=\"\(property.rawValue, privacy: .public)\" create failed")
                    continue
                }
                let events = Set(eventNames.filter {
                    engine.hasCursorEvent(handle: handle, name: $0)
                })
                let key = ScenePropertyScriptKey(
                    objectId: object.id,
                    property: property
                )
                propertyKeys.append(key)
                propertyStates[key] = ScenePropertyScriptState(
                    boundVisibility: property == .visible ? sceneObjects.first {
                        $0.id == object.id && $0.visibleUserPropertyName != nil
                    }?.visibilityRule : nil,
                    readsRigControls: hasScriptedBones && descriptor.scriptProperties.isEmpty
                        && descriptor.source.contains("applyUserProperties")
                        && ScriptTransformer.boneAPINames.contains(where: { descriptor.source.contains($0) }),
                    handle: handle,
                    objectId: object.id,
                    objectName: object.name,
                    property: property,
                    scriptProperties: descriptor.scriptProperties,
                    cursorEvents: events,
                    currentValue: descriptor.initialValue
                )
                stabilitySeeds?.append(SceneScriptStabilitySeed(
                    objectID: object.id,
                    property: property,
                    source: descriptor.source,
                    hasScriptProperties: !descriptor.scriptProperties.isEmpty,
                    hasCursorEvents: !events.isEmpty,
                    initialValue: descriptor.initialValue
                ))
                logger.info("[SceneScriptDiag] id=\(object.id, privacy: .public) name=\"\(object.name ?? "", privacy: .private)\" property=\"\(property.rawValue, privacy: .public)\" handle=\(handle) events=\"\(events.sorted().joined(separator: ","), privacy: .public)\"")
            }
        }
        scriptedPropertyStates = propertyStates
        scriptedPropertyKeys = propertyKeys
        if propertyKeys.contains(where: {
            WELoadedScene.propertyAffectsRuntimeObjectState($0.property)
        }) {
            requiresRuntimeObjectRefreshEachFrame = true
        }
        if let stabilitySeeds {
            sceneScriptStabilityDiagnostics = SceneScriptStabilityDiagnostics(
                seeds: stabilitySeeds
            )
            logger.info("[SceneScriptStabilityDiag] enabled=true scripts=\(stabilitySeeds.count, privacy: .public) windowFrames=300 observationalOnly=true")
        } else {
            sceneScriptStabilityDiagnostics = nil
        }
        _ = engine.prepareRuntimePropertyBatch(propertyKeys.compactMap { key in
            propertyStates[key].map {
                SceneScriptRuntimePropertyBatchEntry(
                    handle: $0.handle,
                    property: $0.property
                )
            }
        })

        var auxiliaryStates: [
            SceneAuxiliaryScriptTarget: SceneAuxiliaryScriptState
        ] = [:]
        var auxiliaryKeys: [SceneAuxiliaryScriptTarget] = []
        let auxiliaryEventNames = [
            "cursorClick", "cursorDown", "cursorUp", "cursorMove",
            "cursorEnter", "cursorLeave", "mediaPlaybackChanged",
            "mediaTimelineChanged", "mediaThumbnailChanged",
            "mediaPropertiesChanged",
        ]
        for source in auxiliarySources {
            if isCancelled() { throw CancellationError() }
            guard let owner = propertySourcesByID[source.target.objectId] else {
                continue
            }
            let kind = Self.valueKind(for: source.descriptor.initialValue)
            let handle = engine.createValueScript(
                source: source.descriptor.source,
                scriptProperties: Self.resolvedScriptProperties(
                    source.descriptor.scriptProperties,
                    overrides: [:]
                ),
                initialValue: Self.foundationValue(
                    source.descriptor.initialValue,
                    overrides: [:]
                ),
                valueKind: kind,
                propertyName: source.target.propertyName,
                layerSeed: Self.layerSeed(for: owner),
                canvasSize: canvasSize
            )
            engine.identify(handle, object: owner.id)
            guard handle != kInvalidLayerHandle else {
                logger.warning("[SceneScriptError] id=\(owner.id, privacy: .public) target=\"\(String(describing: source.target), privacy: .private)\" create failed")
                continue
            }
            let events = Set(auxiliaryEventNames.filter {
                engine.hasEvent(handle: handle, name: $0)
            })
            auxiliaryKeys.append(source.target)
            auxiliaryStates[source.target] = SceneAuxiliaryScriptState(
                handle: handle,
                target: source.target,
                scriptProperties: source.descriptor.scriptProperties,
                valueKind: kind,
                events: events,
                currentValue: source.descriptor.initialValue
            )
        }
        auxiliaryScriptStates = auxiliaryStates
        auxiliaryScriptKeys = auxiliaryKeys
        applyDynamicLayerStructuralState(engine.drainStructuralChanges())
        applyScriptLayerMutations(
            engine.drainLayerMutations(),
            extras: engine.drainExtraLayerMutations()
        )
    }

    @MainActor
    func applyScriptUserProperties(
        _ overrides: [String: WESceneSettingValue]
    ) {
        guard let scriptEngine else { return }
        scriptEngine.setSceneUserProperties(scriptUserProperties, overrides: overrides)
        for state in scriptedTextStates {
            guard let handle = state.handle else { continue }
            scriptEngine.setPropertyScriptProperties(
                handle: handle,
                values: Self.resolvedScriptProperties(
                    state.scriptProperties,
                    overrides: overrides
                )
            )
        }
        for key in scriptedPropertyKeys {
            guard let state = scriptedPropertyStates[key] else { continue }
            // A user binding and a script can coexist on the same property.
            // Only reseed on an actual change, not when moving an unrelated slider.
            var visibility: Bool?
            if let rule = state.boundVisibility, let name = rule.userPropertyName,
               overrides[name] != nil || state.lastBoundVisibility != nil {
                let value = rule.resolve(overrides: overrides)
                if value != state.lastBoundVisibility {
                    visibility = value
                    scriptedPropertyStates[key]?.lastBoundVisibility = value
                    scriptedPropertyStates[key]?.currentValue = .bool(value)
                }
            }
            // A first-frame cross-layer write can shadow later script output.
            // Only transfer ownership for actual panel bindings. Controllers
            // that animate unrelated layers keep their existing precedence.
            if !state.followsPanelInput && (visibility != nil || state.scriptProperties.values.contains {
                guard let name = $0.userPropertyReference?.name else { return false }
                return overrides[name] != nil
            }) {
                scriptedPropertyStates[key]?.followsPanelInput = true
                scriptedLayerValues.removeValue(forKey: key)
            }
            // A rig controller may consume wallpaper controls directly, without
            // local script-property bindings. Keep explicit bindings isolated.
            let values = state.readsRigControls
                ? overrides.filter { !["__proto__", "prototype", "constructor"].contains($0.key) }
                : state.scriptProperties
            scriptEngine.setPropertyScriptProperties(
                handle: state.handle,
                values: Self.resolvedScriptProperties(
                    values,
                    overrides: overrides
                ),
                visibility: visibility
            )
        }
        for key in auxiliaryScriptKeys {
            guard let state = auxiliaryScriptStates[key] else { continue }
            scriptEngine.setPropertyScriptProperties(
                handle: state.handle,
                values: Self.resolvedScriptProperties(
                    state.scriptProperties,
                    overrides: overrides
                )
            )
        }
    }

    @MainActor
    func tickPropertyScripts(
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> [SceneScriptHostAction] {
        guard let scriptEngine else { return [] }
        let hadUninitializedLayers = scriptEngine.hasUninitializedLayers
        if hadUninitializedLayers {
            for key in scriptedPropertyKeys {
                guard let state = scriptedPropertyStates[key] else { continue }
                scriptEngine.initializeLayerIfNeeded(
                    handle: state.handle,
                    time: time,
                    deltaTime: deltaTime,
                    fps: fps
                )
            }
            for key in auxiliaryScriptKeys {
                guard let state = auxiliaryScriptStates[key] else { continue }
                scriptEngine.initializeLayerIfNeeded(
                    handle: state.handle,
                    time: time,
                    deltaTime: deltaTime,
                    fps: fps
                )
            }
            applyDynamicLayerStructuralState(scriptEngine.drainStructuralChanges())
        }
        if !hadUninitializedLayers,
           let batch = scriptEngine.tickRuntimePropertyBatch(
            time: time,
            deltaTime: deltaTime,
            fps: fps
        ), batch.count == scriptedPropertyKeys.count {
            for (index, key) in scriptedPropertyKeys.enumerated() {
                guard let value = batch[index],
                      var state = scriptedPropertyStates[key] else {
                    continue
                }
                state.currentValue = value
                scriptedPropertyStates[key] = state
            }
        } else {
            for key in scriptedPropertyKeys {
                guard var state = scriptedPropertyStates[key] else { continue }
                let nextValue = hadUninitializedLayers
                    ? scriptEngine.tickPropertyValue(
                        handle: state.handle,
                        property: state.property,
                        time: time,
                        deltaTime: deltaTime,
                        fps: fps
                    )
                    : scriptEngine.tickRuntimePropertyValue(
                        handle: state.handle,
                        property: state.property,
                        time: time,
                        deltaTime: deltaTime,
                        fps: fps
                    )
                if let value = nextValue {
                    state.currentValue = value
                    scriptedPropertyStates[key] = state
                }
            }
        }
        for key in auxiliaryScriptKeys {
            guard var state = auxiliaryScriptStates[key] else { continue }
            if let value = scriptEngine.tickValueScriptValue(
                handle: state.handle,
                kind: state.valueKind,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            ) {
                state.currentValue = value
                auxiliaryScriptStates[key] = state
            }
        }
        applyDynamicLayerStructuralState(scriptEngine.drainStructuralChanges())
        applyScriptLayerMutations(
            scriptEngine.drainLayerMutations(),
            extras: scriptEngine.drainExtraLayerMutations()
        )
        scriptEngine.applyScriptBones()
        recordSceneScriptStabilityIfEnabled()
        return scriptEngine.drainHostActions()
    }

    private func recordSceneScriptStabilityIfEnabled() {
        guard var diagnostics = sceneScriptStabilityDiagnostics else {
            return
        }
        for key in scriptedPropertyKeys {
            guard let state = scriptedPropertyStates[key] else { continue }
            diagnostics.record(
                objectID: state.objectId,
                property: state.property,
                value: state.currentValue
            )
        }
        let summary = diagnostics.finishFrame()
        sceneScriptStabilityDiagnostics = diagnostics
        if let summary {
            logSceneScriptStability(summary)
        }
    }

    private func logSceneScriptStability(
        _ summary: SceneScriptStabilitySummary
    ) {
        let logger = Logger(
            subsystem: "org.openwallpaperengine.mac",
            category: "SceneScriptStability"
        )
        let indicators = [
            "timing:\(summary.timingScripts)",
            "audio:\(summary.audioScripts)",
            "pointer:\(summary.pointerScripts)",
            "crossLayer:\(summary.crossLayerScripts)",
            "shared:\(summary.sharedStateScripts)",
            "nondeterministic:\(summary.nondeterministicScripts)",
            "properties:\(summary.scriptPropertyScripts)",
            "cursorEvents:\(summary.cursorEventScripts)",
            "hostActions:\(summary.hostActionScripts)",
        ].joined(separator: ",")
        let candidates = summary.candidateLabels.joined(separator: ",")
        logger.info("[SceneScriptStabilityDiag] frames=\(summary.frames, privacy: .public) scripts=\(summary.scripts, privacy: .private) samples=\(summary.samples, privacy: .public) changedSamples=\(summary.changedSamples, privacy: .public) unchangedSamples=\(summary.unchangedSamples, privacy: .public) everChanged=\(summary.everChangedScripts, privacy: .private) neverChanged=\(summary.neverChangedScripts, privacy: .private) knownDynamic=\(summary.scriptsWithKnownDynamicIndicators, privacy: .private) observedStableWithoutKnownDynamic=\(summary.observedStableWithoutKnownDynamicIndicators, privacy: .public) indicators=\"\(indicators, privacy: .public)\" candidates=\"\(candidates, privacy: .public)\" observationalOnly=true")
    }

    func tickPropertyAnimations(deltaTime: TimeInterval) {
        guard deltaTime.isFinite, deltaTime >= 0 else { return }
        for key in propertyAnimationKeys {
            guard var state = propertyAnimationStates[key],
                  state.isPlaying else {
                continue
            }
            let duration = state.descriptor.duration
            state.elapsed += deltaTime

            let sampleTime: TimeInterval
            switch state.descriptor.mode {
            case .single:
                sampleTime = min(state.elapsed, duration)
                if state.elapsed >= duration {
                    state.elapsed = duration
                    state.isPlaying = false
                }
            case .loop:
                if duration > 0 {
                    state.elapsed.formTruncatingRemainder(dividingBy: duration)
                }
                sampleTime = state.elapsed
            case .mirror:
                if duration > 0 {
                    let cycle = duration * 2
                    state.elapsed.formTruncatingRemainder(dividingBy: cycle)
                    sampleTime = state.elapsed <= duration
                        ? state.elapsed
                        : cycle - state.elapsed
                } else {
                    sampleTime = 0
                }
            }

            state.currentValue = state.descriptor.value(at: sampleTime)
            propertyAnimationStates[key] = state
        }
    }

    @discardableResult
    func playPropertyAnimation(
        layerName: String,
        animationName: String,
        property: WESceneScriptedProperty? = nil
    ) -> Bool {
        let objectId = sceneObjects.isEmpty
            ? objects.first(where: { $0.name == layerName })?.id
            : sceneObjects.first(where: { $0.name == layerName })?.id
        guard let objectId,
        let key = propertyAnimationKeys.first(where: {
            $0.objectId == objectId
                && (property == nil || $0.property == property)
                && (animationName.isEmpty || $0.animationName == animationName)
        }),
        var state = propertyAnimationStates[key] else {
            return false
        }

        if !state.hasStarted
            || (state.descriptor.mode == .single
                && state.elapsed >= state.descriptor.duration) {
            state.elapsed = 0
        }
        state.hasStarted = true
        state.isPlaying = true
        state.currentValue = state.descriptor.value(at: state.elapsed)
        propertyAnimationStates[key] = state
        return true
    }

    @discardableResult
    func pausePropertyAnimation(
        layerName: String,
        animationName: String,
        property: WESceneScriptedProperty? = nil
    ) -> Bool {
        let objectId = sceneObjects.isEmpty
            ? objects.first(where: { $0.name == layerName })?.id
            : sceneObjects.first(where: { $0.name == layerName })?.id
        guard let objectId,
        let key = propertyAnimationKeys.first(where: {
            $0.objectId == objectId
                && (property == nil || $0.property == property)
                && (animationName.isEmpty || $0.animationName == animationName)
        }),
        var state = propertyAnimationStates[key] else {
            return false
        }
        state.isPlaying = false
        propertyAnimationStates[key] = state
        return true
    }

    func scriptedPropertyValue(
        objectId: Int,
        property: WESceneScriptedProperty
    ) -> WESceneSettingValue? {
        for key in propertyAnimationKeys where key.objectId == objectId
            && key.property == property {
            if let state = propertyAnimationStates[key],
               state.hasStarted,
               let value = state.currentValue {
                return value
            }
        }
        if let value = scriptedLayerValues[
            ScenePropertyScriptKey(objectId: objectId, property: property)
        ] {
            return value
        }
        return scriptedPropertyStates[
            ScenePropertyScriptKey(objectId: objectId, property: property)
        ]?.currentValue
    }

    /// Property animations produce local scene-graph values. A directly bound
    /// origin SceneScript, however, receives and returns the editor-visible
    /// world position. Report whether that script is the active value source
    /// so the parent resolver can avoid applying the parent transform twice.
    func isPropertyScriptValueActive(
        objectId: Int,
        property: WESceneScriptedProperty
    ) -> Bool {
        for key in propertyAnimationKeys where key.objectId == objectId
            && key.property == property {
            if let state = propertyAnimationStates[key],
               state.hasStarted,
               state.currentValue != nil {
                return false
            }
        }
        return scriptedPropertyStates[
            ScenePropertyScriptKey(objectId: objectId, property: property)
        ] != nil
    }

    func scriptedEffectVisible(
        objectId: Int,
        effectIndex: Int
    ) -> Bool? {
        auxiliaryScriptStates[
            .effectVisible(objectId: objectId, effectIndex: effectIndex)
        ]?.currentValue.resolvedBoolValue
    }

    func scriptedEffectConstants(
        objectId: Int,
        effectIndex: Int,
        passIndex: Int
    ) -> [String: WESceneSettingValue] {
        let effectiveObjectID = clonedObjectTemplateIDs[objectId] ?? objectId
        var values = scriptEffectWrites[objectId]?[effectIndex] ?? [:]
        if let overrides = scriptPassWrites[objectId]?[effectIndex]?[passIndex] {
            values.merge(overrides) { _, pass in pass }
        }
        for key in auxiliaryScriptKeys {
            guard case .effectConstant(
                let candidateObjectID,
                let candidateEffectIndex,
                let candidatePassIndex,
                let name
            ) = key,
                  candidateObjectID == effectiveObjectID,
                  candidateEffectIndex == effectIndex,
                  candidatePassIndex == passIndex,
                  let state = auxiliaryScriptStates[key] else {
                continue
            }
            values[name] = state.currentValue
        }
        return values
    }

    func scriptedMaterialConstants(
        objectId: Int,
        passIndex: Int
    ) -> [String: WESceneSettingValue] {
        let effectiveObjectID = clonedObjectTemplateIDs[objectId] ?? objectId
        var values: [String: WESceneSettingValue] = [:]
        for key in auxiliaryScriptKeys {
            guard case .materialConstant(
                let candidateObjectID,
                let candidatePassIndex,
                let name
            ) = key,
                  candidateObjectID == effectiveObjectID,
                  candidatePassIndex == passIndex,
                  let state = auxiliaryScriptStates[key] else {
                continue
            }
            values[name] = state.currentValue
        }
        return values
    }

    func scriptedTextMaxWidth(objectId: Int) -> Float? {
        guard let value = auxiliaryScriptStates[
            .textMaxWidth(objectId: objectId)
        ]?.currentValue.resolvedDoubleValue,
              value.isFinite,
              value > 0 else {
            return nil
        }
        return Float(value)
    }

    func hasAuxiliaryScripts(objectId: Int) -> Bool {
        auxiliaryScriptKeys.contains { $0.objectId == objectId }
    }

    func hasCursorEvent(objectId: Int, name: String) -> Bool {
        scriptedPropertyKeys.contains { key in
            key.objectId == objectId
                && scriptedPropertyStates[key]?.cursorEvents.contains(name) == true
        } || auxiliaryScriptKeys.contains { key in
            key.objectId == objectId
                && auxiliaryScriptStates[key]?.events.contains(name) == true
        }
    }

    @MainActor
    func dispatchCursorEvent(
        objectId: Int,
        name: String,
        worldPosition: SIMD3<Float>
    ) -> [SceneScriptHostAction] {
        guard let scriptEngine else { return [] }
        for key in scriptedPropertyKeys where key.objectId == objectId {
            guard let state = scriptedPropertyStates[key],
                  state.cursorEvents.contains(name) else {
                continue
            }
            scriptEngine.dispatchCursorEvent(
                handle: state.handle,
                name: name,
                worldPosition: worldPosition
            )
        }
        for key in auxiliaryScriptKeys where key.objectId == objectId {
            guard let state = auxiliaryScriptStates[key],
                  state.events.contains(name) else {
                continue
            }
            scriptEngine.dispatchCursorEvent(
                handle: state.handle,
                name: name,
                worldPosition: worldPosition
            )
            if let value = scriptEngine.valueScriptValue(
                handle: state.handle,
                kind: state.valueKind
            ) {
                var updated = state
                updated.currentValue = value
                auxiliaryScriptStates[key] = updated
            }
        }
        applyDynamicLayerStructuralState(scriptEngine.drainStructuralChanges())
        applyScriptLayerMutations(
            scriptEngine.drainLayerMutations(),
            extras: scriptEngine.drainExtraLayerMutations()
        )
        return scriptEngine.drainHostActions()
    }

    /// Releases only the script handles owned by this scene.
    ///
    /// Scene transitions may briefly keep the presented scene alive while a
    /// second renderer prepares its first frame. Calling
    /// `ScriptEngine.destroyAllLayers()` when the old renderer retires would
    /// also destroy handles that already belong to the new scene. Per-scene
    /// destruction keeps the overlap bounded without crossing ownership.
    @MainActor
    func destroyActivatedTextScripts() {
        guard let scriptEngine else {
            scriptedTextStates.removeAll(keepingCapacity: false)
            scriptedPropertyStates.removeAll(keepingCapacity: false)
            scriptedPropertyKeys.removeAll(keepingCapacity: false)
            scriptedLayerValues.removeAll(keepingCapacity: false)
            scriptedLayerAlignments.removeAll(keepingCapacity: false)
            scriptedLayerParallaxDepths.removeAll(keepingCapacity: false)
            clonedObjectTemplateIDs.removeAll(keepingCapacity: false)
            requiresRuntimeObjectRefreshEachFrame = false
            sceneScriptStabilityDiagnostics = nil
            auxiliaryScriptStates.removeAll(keepingCapacity: false)
            auxiliaryScriptKeys.removeAll(keepingCapacity: false)
            return
        }
        for state in scriptedTextStates {
            if let handle = state.handle {
                scriptEngine.destroyLayer(handle: handle)
            }
        }
        for key in scriptedPropertyKeys {
            if let state = scriptedPropertyStates[key] {
                scriptEngine.destroyLayer(handle: state.handle)
            }
        }
        for key in auxiliaryScriptKeys {
            if let state = auxiliaryScriptStates[key] {
                scriptEngine.destroyLayer(handle: state.handle)
            }
        }
        scriptedTextStates.removeAll(keepingCapacity: false)
        scriptedPropertyStates.removeAll(keepingCapacity: false)
        scriptedPropertyKeys.removeAll(keepingCapacity: false)
        scriptedLayerValues.removeAll(keepingCapacity: false)
        requiresRuntimeObjectRefreshEachFrame = false
        sceneScriptStabilityDiagnostics = nil
        auxiliaryScriptStates.removeAll(keepingCapacity: false)
        auxiliaryScriptKeys.removeAll(keepingCapacity: false)
        self.scriptEngine = nil
    }

    private static func resolvedScriptProperties(
        _ properties: [String: WESceneSettingValue],
        overrides: [String: WESceneSettingValue]
    ) -> [String: Any] {
        properties.mapValues { foundationValue($0, overrides: overrides) }
    }

    private static func foundationValue(
        _ value: WESceneSettingValue,
        overrides: [String: WESceneSettingValue]
    ) -> Any {
        let resolved = value.resolvingUserProperties(overrides)
        switch resolved {
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        case .object(let values):
            return values.mapValues { foundationValue($0, overrides: overrides) }
        case .array(let values):
            return values.map { foundationValue($0, overrides: overrides) }
        case .null:
            return NSNull()
        }
    }

    private static func layerSeed(
        for object: ScenePropertyScriptSource
    ) -> [String: Any] {
        var seed: [String: Any] = [
            "id": object.id,
            "name": object.name ?? "",
            "origin": vectorSeed(object.origin),
            "scale": vectorSeed(object.scale),
            "angles": vectorSeed(object.angles),
            "size": vectorSeed(SIMD3<Float>(object.size.x, object.size.y, 0)),
            "visible": object.visible,
            "playing": object.playing,
            "alpha": Double(object.alpha),
            "color": vectorSeed(object.color),
        ]
        if let parent = object.parent {
            seed["parent"] = parent
        }
        if let alignment = object.alignment {
            seed["alignment"] = alignment
        }
        return seed
    }

    private static func auxiliaryScriptSources(
        from objects: [WESceneObject],
        loadedObjects: [WELoadedObject] = []
    ) -> [SceneAuxiliaryScriptSource] {
        let loadedByID = Dictionary(
            loadedObjects.map { ($0.id, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
        var sources: [SceneAuxiliaryScriptSource] = []
        for object in objects {
            if let loaded = loadedByID[object.id] {
                for (passIndex, pass) in loaded.materialPasses.enumerated() {
                    for name in pass.constantValues.keys.sorted() {
                        guard let rawValue = pass.constantValues[name],
                              let descriptor = rawValue.scenePropertyScript else {
                            continue
                        }
                        sources.append(SceneAuxiliaryScriptSource(
                            target: .materialConstant(
                                objectId: object.id,
                                passIndex: passIndex,
                                name: name
                            ),
                            descriptor: descriptor
                        ))
                    }
                }
            }
            for (effectIndex, effect) in (object.effects ?? []).enumerated() {
                if let descriptor = effect.visibleScript {
                    sources.append(SceneAuxiliaryScriptSource(
                        target: .effectVisible(
                            objectId: object.id,
                            effectIndex: effectIndex
                        ),
                        descriptor: descriptor
                    ))
                }
                for (passIndex, pass) in (effect.passes ?? []).enumerated() {
                    for name in (pass.constantshadervalues ?? [:]).keys.sorted() {
                        guard let rawValue = pass.constantshadervalues?[name],
                              let descriptor = rawValue.scenePropertyScript else {
                            continue
                        }
                        sources.append(SceneAuxiliaryScriptSource(
                            target: .effectConstant(
                                objectId: object.id,
                                effectIndex: effectIndex,
                                passIndex: passIndex,
                                name: name
                            ),
                            descriptor: descriptor
                        ))
                    }
                }
            }
            if let descriptor = object.extras["maxwidth"]?.scenePropertyScript {
                sources.append(SceneAuxiliaryScriptSource(
                    target: .textMaxWidth(objectId: object.id),
                    descriptor: descriptor
                ))
            }
        }
        return sources
    }

    private static func valueKind(
        for value: WESceneSettingValue
    ) -> SceneScriptValueKind {
        switch value {
        case .bool:
            return .bool
        case .int, .double:
            return .number
        case .string(let value):
            let components = value.split(whereSeparator: \.isWhitespace)
            guard components.allSatisfy({ Double($0) != nil }) else {
                return .string
            }
            switch components.count {
            case 2: return .vec2
            case 3: return .vec3
            case 4: return .vec4
            default: return .string
            }
        case .array(let values):
            switch values.count {
            case 2: return .vec2
            case 3: return .vec3
            case 4: return .vec4
            default: return .string
            }
        case .object, .null:
            return .string
        }
    }

    private static func layerSeed(
        for pending: PendingScriptedTextState
    ) -> [String: Any] {
        [
            "id": pending.objectId,
            "name": pending.objectName ?? "",
            "origin": vectorSeed(pending.objOrigin),
            "scale": vectorSeed(pending.objScale),
            "angles": vectorSeed(pending.objAngles),
            "size": vectorSeed(SIMD3<Float>(
                pending.objSize.x,
                pending.objSize.y,
                0
            )),
            "visible": true,
            "alpha": 1.0,
            "color": vectorSeed(pending.rasterConfig.color),
        ]
    }

    private func applyScriptLayerMutations(
        _ mutations: [
            Int: [WESceneScriptedProperty: WESceneSettingValue]
        ],
        extras: [Int: SceneScriptLayerExtraMutation] = [:]
    ) {
        for (objectID, values) in mutations {
            for (property, value) in values {
                if WELoadedScene.propertyAffectsRuntimeObjectState(property) {
                    requiresRuntimeObjectRefreshEachFrame = true
                }
                let key = ScenePropertyScriptKey(objectId: objectID, property: property)
                // Drain into the script's own state when it exists. A separate
                // permanent override would mask later batch updates (e.g. an
                // origin slider would move in JavaScript but not on screen).
                if let owner = scriptedPropertyStates[key],
                   property == .alpha || property == .color || owner.followsPanelInput
                    || (property == .angles && perspective != nil
                        && sceneObjectsByID[objectID]?.extras["model"] != nil) {
                    scriptedPropertyStates[key]?.currentValue = value
                } else {
                    scriptedLayerValues[key] = value
                }
            }
        }
        if !extras.isEmpty {
            requiresRuntimeObjectRefreshEachFrame = true
            for (objectID, extra) in extras {
                if let alignment = extra.alignment {
                    scriptedLayerAlignments[objectID] = alignment
                }
                if let parallaxDepth = extra.parallaxDepth {
                    scriptedLayerParallaxDepths[objectID] = parallaxDepth
                }
            }
        }
    }

    private static func vectorSeed(_ value: SIMD3<Float>) -> [String: Double] {
        ["x": Double(value.x), "y": Double(value.y), "z": Double(value.z)]
    }
}
