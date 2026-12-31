//
//  ScriptEngine.swift
//  Wallpaper Engine for macOS
//
//  JavaScriptCore wrapper with layer-script lifecycle API for scripted
//  text objects. Mirrors the linux ref's QuickJS-based ScriptEngine but
//  uses Apple's built-in JavaScriptCore framework.
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Scripting/ScriptEngine.cpp
//  (full file — createLayerScript:270-350, tickLayer:352-395,
//   layerText:397-420, destroyLayer:422-450, ensureLayerRegistry).
//
//  Key design decisions (from design.md §"前置管线对账表"):
//  - One JSContext shared across all layers (matches linux ref 1 runtime + 1 context)
//  - globalThis.__layers registry holds per-layer state
//  - globalThis.__sceneCtx updated on each tick with time/dt/fps
//  - Handle is 1-based Int, 0 = invalid (matches linux ref)
//  - No timeout/infinite-loop protection (matches linux ref scope)
//
//  Validates: Requirements 1.1–1.9, 2.4–2.6, 3.1–3.4, 4.1–4.4,
//             8.1–8.5, 9.2–9.4, 10.1–10.4
//

import Foundation
import JavaScriptCore
import simd
import os.log

/// Opaque handle identifying a layer script instance. 0 = invalid.
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Scripting/ScriptEngine.h
public typealias ScriptLayerHandle = Int

/// Sentinel value for an invalid/failed layer script handle.
public let kInvalidLayerHandle: ScriptLayerHandle = 0

enum SceneScriptHostAction: Equatable {
    case playSound(String)
    case pauseSound(String)
    case stopSound(String)
    case openUserShortcut(String)
    case playAnimation(
        layer: String,
        animation: String,
        property: WESceneScriptedProperty?
    )
    case pauseAnimation(
        layer: String,
        animation: String,
        property: WESceneScriptedProperty?
    )
}

struct SceneScriptRuntimePropertyBatchEntry: Equatable {
    let handle: ScriptLayerHandle
    let property: WESceneScriptedProperty
}

struct SceneScriptDynamicLayerCreation: Equatable {
    let id: Int
    let asset: String
    let name: String
    let workshopId: String
    let creatorId: Int?
    let origin: SIMD3<Float>
    let scale: SIMD3<Float>
    let anglesRadians: SIMD3<Float>
    let alpha: Float
    let color: SIMD3<Float>
    let visible: Bool
    let alignment: String
    let parallaxDepth: SIMD2<Float>
    var meshStride = 0
    var text: String?
    var font = ""
    var pointSize: Double = 32
}

struct SceneScriptStructuralState: Equatable {
    let createdLayers: [SceneScriptDynamicLayerCreation]
    let destroyedLayerIDs: Set<Int>
    let orderedLayerIDs: [Int]
    var parents: [Int: Int] = [:]

    // Dynamic IDs are monotonically allocated. Destruction is terminal even
    // when both events arrive before the renderer drains the first batch.
    var liveCreations: [SceneScriptDynamicLayerCreation] {
        guard !destroyedLayerIDs.isEmpty else { return createdLayers }
        return createdLayers.filter { !destroyedLayerIDs.contains($0.id) }
    }

    var isEmpty: Bool {
        createdLayers.isEmpty && destroyedLayerIDs.isEmpty && orderedLayerIDs.isEmpty && parents.isEmpty
    }
}

struct SceneScriptLayerExtraMutation: Equatable {
    var alignment: String?
    var parallaxDepth: SIMD2<Float>?
}

private struct SceneScriptPropertyFactoryKey: Hashable {
    let source: String
    let property: WESceneScriptedProperty
}

struct SceneScriptDependencyIndicators: OptionSet, Equatable, Sendable {
    let rawValue: UInt16

    static let timing = Self(rawValue: 1 << 0)
    static let audio = Self(rawValue: 1 << 1)
    static let pointer = Self(rawValue: 1 << 2)
    static let crossLayer = Self(rawValue: 1 << 3)
    static let sharedState = Self(rawValue: 1 << 4)
    static let nondeterministic = Self(rawValue: 1 << 5)
    static let scriptProperties = Self(rawValue: 1 << 6)
    static let cursorEvents = Self(rawValue: 1 << 7)
    static let hostActions = Self(rawValue: 1 << 8)

    static func inspect(
        source: String,
        hasScriptProperties: Bool,
        hasCursorEvents: Bool
    ) -> Self {
        let source = source.lowercased()
        var result: Self = []
        if source.contains("engine.runtime")
            || source.contains("engine.frametime")
            || source.contains("__scenectx.fps")
            || source.contains("performance.now") {
            result.insert(.timing)
        }
        if source.contains("audio16")
            || source.contains("audio32")
            || source.contains("audio64")
            || source.contains("audiobuffer")
            || source.contains("weaudioprocessing")
            || source.contains("registeraudiobuffers") {
            result.insert(.audio)
        }
        if source.contains("cursor")
            || source.contains("mouse")
            || source.contains("pointer") {
            result.insert(.pointer)
        }
        if source.contains("thisscene.getlayer")
            || source.contains("thisscene.getlayerbyid") {
            result.insert(.crossLayer)
        }
        if source.contains("shared") {
            result.insert(.sharedState)
        }
        if source.contains("math.random")
            || source.contains("new date")
            || source.contains("date.now")
            || source.contains("settimeout")
            || source.contains("setinterval") {
            result.insert(.nondeterministic)
        }
        if hasScriptProperties {
            result.insert(.scriptProperties)
        }
        if hasCursorEvents {
            result.insert(.cursorEvents)
        }
        if source.contains("playsound")
            || source.contains("pausesound")
            || source.contains("openusershortcut")
            || source.contains("playanimation")
            || source.contains("pauseanimation") {
            result.insert(.hostActions)
        }
        return result
    }

    var diagnosticNames: [String] {
        var result: [String] = []
        if contains(.timing) { result.append("timing") }
        if contains(.audio) { result.append("audio") }
        if contains(.pointer) { result.append("pointer") }
        if contains(.crossLayer) { result.append("crossLayer") }
        if contains(.sharedState) { result.append("shared") }
        if contains(.nondeterministic) { result.append("nondeterministic") }
        if contains(.scriptProperties) { result.append("properties") }
        if contains(.cursorEvents) { result.append("cursorEvents") }
        if contains(.hostActions) { result.append("hostActions") }
        return result
    }
}

struct SceneScriptStabilitySeed: Equatable, Sendable {
    let objectID: Int
    let property: WESceneScriptedProperty
    let source: String
    let hasScriptProperties: Bool
    let hasCursorEvents: Bool
    let initialValue: WESceneSettingValue
}

struct SceneScriptStabilitySummary: Equatable, Sendable {
    let frames: Int
    let scripts: Int
    let samples: Int
    let changedSamples: Int
    let unchangedSamples: Int
    let everChangedScripts: Int
    let neverChangedScripts: Int
    let scriptsWithKnownDynamicIndicators: Int
    let observedStableWithoutKnownDynamicIndicators: Int
    let timingScripts: Int
    let audioScripts: Int
    let pointerScripts: Int
    let crossLayerScripts: Int
    let sharedStateScripts: Int
    let nondeterministicScripts: Int
    let scriptPropertyScripts: Int
    let cursorEventScripts: Int
    let hostActionScripts: Int
    let candidateLabels: [String]
}

struct SceneScriptStabilityDiagnostics: Sendable {
    private struct Identity: Hashable, Sendable {
        let objectID: Int
        let property: WESceneScriptedProperty

        var label: String {
            "\(objectID):\(property.rawValue)"
        }
    }

    private struct Entry: Sendable {
        let identity: Identity
        let indicators: SceneScriptDependencyIndicators
        var lastValue: WESceneSettingValue
        var samples = 0
        var changedSamples = 0
        var unchangedSamples = 0
        var currentUnchangedStreak = 0
        var longestUnchangedStreak = 0

        mutating func record(_ value: WESceneSettingValue) {
            samples += 1
            if SceneScriptStabilityDiagnostics.strictlyEqual(
                lastValue,
                value
            ) {
                unchangedSamples += 1
                currentUnchangedStreak += 1
                longestUnchangedStreak = max(
                    longestUnchangedStreak,
                    currentUnchangedStreak
                )
            } else {
                changedSamples += 1
                currentUnchangedStreak = 0
                lastValue = value
            }
        }
    }

    private(set) var frames = 0
    private let frameWindow: Int
    private var entries: [Identity: Entry]

    init(seeds: [SceneScriptStabilitySeed], frameWindow: Int = 300) {
        self.frameWindow = max(1, frameWindow)
        entries = Dictionary(
            seeds.map { seed in
                let identity = Identity(
                    objectID: seed.objectID,
                    property: seed.property
                )
                let indicators = SceneScriptDependencyIndicators.inspect(
                    source: seed.source,
                    hasScriptProperties: seed.hasScriptProperties,
                    hasCursorEvents: seed.hasCursorEvents
                )
                return (
                    identity,
                    Entry(
                        identity: identity,
                        indicators: indicators,
                        lastValue: seed.initialValue
                    )
                )
            },
            uniquingKeysWith: { _, newest in newest }
        )
    }

    mutating func record(
        objectID: Int,
        property: WESceneScriptedProperty,
        value: WESceneSettingValue
    ) {
        let identity = Identity(objectID: objectID, property: property)
        entries[identity]?.record(value)
    }

    mutating func finishFrame() -> SceneScriptStabilitySummary? {
        frames += 1
        guard frames.isMultiple(of: frameWindow) else { return nil }
        return summary()
    }

    func summary() -> SceneScriptStabilitySummary {
        let values = Array(entries.values)
        let stableWithoutKnownDynamic = values.filter {
            $0.samples > 0
                && $0.changedSamples == 0
                && $0.indicators.isEmpty
        }
        let candidates = stableWithoutKnownDynamic
            .sorted {
                if $0.longestUnchangedStreak != $1.longestUnchangedStreak {
                    return $0.longestUnchangedStreak
                        > $1.longestUnchangedStreak
                }
                return $0.identity.label < $1.identity.label
            }
            .prefix(24)
            .map {
                "\($0.identity.label):streak=\($0.longestUnchangedStreak)"
            }

        return SceneScriptStabilitySummary(
            frames: frames,
            scripts: values.count,
            samples: values.reduce(0) { $0 + $1.samples },
            changedSamples: values.reduce(0) {
                $0 + $1.changedSamples
            },
            unchangedSamples: values.reduce(0) {
                $0 + $1.unchangedSamples
            },
            everChangedScripts: values.count {
                $0.changedSamples > 0
            },
            neverChangedScripts: values.count {
                $0.samples > 0 && $0.changedSamples == 0
            },
            scriptsWithKnownDynamicIndicators: values.count {
                !$0.indicators.isEmpty
            },
            observedStableWithoutKnownDynamicIndicators:
                stableWithoutKnownDynamic.count,
            timingScripts: values.count {
                $0.indicators.contains(.timing)
            },
            audioScripts: values.count {
                $0.indicators.contains(.audio)
            },
            pointerScripts: values.count {
                $0.indicators.contains(.pointer)
            },
            crossLayerScripts: values.count {
                $0.indicators.contains(.crossLayer)
            },
            sharedStateScripts: values.count {
                $0.indicators.contains(.sharedState)
            },
            nondeterministicScripts: values.count {
                $0.indicators.contains(.nondeterministic)
            },
            scriptPropertyScripts: values.count {
                $0.indicators.contains(.scriptProperties)
            },
            cursorEventScripts: values.count {
                $0.indicators.contains(.cursorEvents)
            },
            hostActionScripts: values.count {
                $0.indicators.contains(.hostActions)
            },
            candidateLabels: Array(candidates)
        )
    }

    private static func strictlyEqual(
        _ lhs: WESceneSettingValue,
        _ rhs: WESceneSettingValue
    ) -> Bool {
        switch (lhs, rhs) {
        case (.bool(let lhs), .bool(let rhs)):
            return lhs == rhs
        case (.int(let lhs), .int(let rhs)):
            return lhs == rhs
        case (.double(let lhs), .double(let rhs)):
            return lhs.bitPattern == rhs.bitPattern
        case (.string(let lhs), .string(let rhs)):
            return lhs == rhs
        case (.object(let lhs), .object(let rhs)):
            guard lhs.count == rhs.count else { return false }
            return lhs.allSatisfy { key, value in
                guard let rhsValue = rhs[key] else { return false }
                return strictlyEqual(value, rhsValue)
            }
        case (.array(let lhs), .array(let rhs)):
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy(strictlyEqual)
        case (.null, .null):
            return true
        default:
            return false
        }
    }
}

/// JavaScriptCore-based script engine for WE text object scripts.
/// Singleton pattern mirrors linux ref `ScriptEngine::instance()`.
///
/// Thread safety: JSContext is not thread-safe. All methods should be called
/// from the same thread. In practice, createLayerScript is called during
/// scene loading (which may be on a background thread), and tick/destroy
/// are called from the main thread (SceneRenderer). Since scene loading
/// completes before rendering begins, there is no concurrent access.
public final class ScriptEngine {

    private struct RuntimePropertyBatchPlan {
        let entries: [SceneScriptRuntimePropertyBatchEntry]
        let runFunction: JSValue
        let takeFailureFunction: JSValue
        let outputCount: Int
    }

    private struct RuntimeTextBatchPlan {
        let handles: [ScriptLayerHandle]
        let runFunction: JSValue
        let takeFailureFunction: JSValue
        let outputCount: Int
    }

    private struct DirectAudioBufferTarget {
        let resolution: Int
        let array: JSValue
    }

    private struct DirectAudioBufferPlan {
        let guardFunction: JSValue
        let targets: [DirectAudioBufferTarget]
    }

    // MARK: - Singleton

    /// Shared instance. Mirrors linux ref ScriptEngine::instance().
    public static let shared = ScriptEngine()

    // MARK: - Private State

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.openwe",
        category: "ScriptEngine"
    )

    /// The single JSContext for all layer scripts.
    /// Mirrors linux ref: 1 JSRuntime + 1 JSContext.
    private var context: JSContext?

    /// Whether the __layers registry has been initialized on the context.
    private var layerRegistryReady = false

    /// Next handle to assign (1-based, incrementing).
    /// Mirrors linux ref m_nextLayerId.
    private var nextLayerId: ScriptLayerHandle = 1

    /// Tracks which layers have had their _init hook called.
    /// Mirrors linux ref m_layerInitialized map.
    private var layerInitialized: [ScriptLayerHandle: Bool] = [:]

    /// Set of currently active layer handles (for destroyAllLayers).
    private var activeHandles: Set<ScriptLayerHandle> = []

    /// Last exception message captured by exceptionHandler (for diagnostics).
    private var lastException: String?
    var diagnostics: SceneDiagnostics?
    private var diagnosticLayers: [ScriptLayerHandle: Int] = [:]

    func identify(_ handle: ScriptLayerHandle, object: Int) {
        if handle == kInvalidLayerHandle {
            diagnostics?.record(.scriptCreate, object: object)
        } else {
            diagnosticLayers[handle] = object
        }
    }

    private func report(_ code: SceneDiagnostics.Code, handle: ScriptLayerHandle,
                        exception: String? = nil) {
        diagnostics?.record(code, object: diagnosticLayers[handle],
                            reason: exception.flatMap(SceneDiagnostics.Issue.Reason.javascript))
    }

    /// Whether the context is in an unrecoverable state (graceful degradation).
    private var contextDisabled = false

    private var updateSceneContextFunction: JSValue?
    private var initLayerFunction: JSValue?
    private var tickLayerFunction: JSValue?
    private var layerTextFunction: JSValue?
    private var setAudioBuffersFunction: JSValue?
    private var makeDirectAudioBufferSnapshotFunction: JSValue?
    private var makeDirectAudioBufferGuardFunction: JSValue?
    private var directAudioBufferPrerequisiteFunction: JSValue?
    private var originalRegisterAudioBuffersFunction: JSValue?
    private var originalSetAudioBuffersFunction: JSValue?
    private var originalAudioBufferRegistry: JSValue?
    private var originalNumberFunction: JSValue?
    private var originalIsFiniteFunction: JSValue?
    private var originalFloat32ArrayFunction: JSValue?
    private var directAudioBufferPlan: DirectAudioBufferPlan?
    private var didAttemptDirectAudioBufferPlan = false
    #if DEBUG
    private(set) var directAudioBufferUpdateCount = 0
    #endif
    private var boolValueFunction: JSValue?
    private var numberValueFunction: JSValue?
    private var stringValueFunction: JSValue?
    private var vec2ValueFunction: JSValue?
    private var vec3ValueFunction: JSValue?
    private var vec4ValueFunction: JSValue?
    private var drainHostActionsFunction: JSValue?
    private var drainLayerMutationsFunction: JSValue?
    private var drainAcknowledgedLayerMutationsFunction: JSValue?
    private var drainStructuralEventsFunction: JSValue?
    private var pendingExtraLayerMutations: [Int: SceneScriptLayerExtraMutation] = [:]
    private var makeRuntimePropertyBatchFunction: JSValue?
    private var makeRuntimeTextBatchFunction: JSValue?
    private var runtimePropertyBatchPlan: RuntimePropertyBatchPlan?
    private var runtimeTextBatchPlan: RuntimeTextBatchPlan?
    private var propertyScriptFactories: [
        SceneScriptPropertyFactoryKey: JSValue
    ] = [:]
    private var prepareSceneTimingFunction: JSValue?
    private var resetSceneTimingFunction: JSValue?
    private var tickPreparedLayerFunction: JSValue?
    private var tickPreparedTextFunction: JSValue?
    private var tickPreparedBoolFunction: JSValue?
    private var tickPreparedNumberFunction: JSValue?
    private var tickPreparedStringFunction: JSValue?
    private var tickPreparedVec2Function: JSValue?
    private var tickPreparedVec3Function: JSValue?
    private var tickPreparedVec4Function: JSValue?
    private var fusedExceptionPhaseFunction: JSValue?
    private var preparedSceneTiming: (time: Double, dt: Double, fps: Double)?

    var cachedPropertyScriptFactoryCount: Int {
        propertyScriptFactories.count
    }

    // MARK: - Init

    /// Scene handoff uses one engine/context per live scene. The singleton is
    /// retained for source compatibility, but production scene ownership no
    /// longer shares JavaScript globals across overlapping wallpapers.
    init() {
        let ctx = JSContext()
        guard let ctx = ctx else {
            logger.error("[ScriptTextError] Failed to create JSContext")
            contextDisabled = true
            return
        }

        // Set up exception handler.
        // Mirrors linux ref logJSException helper (ScriptEngine.cpp:197).
        ctx.exceptionHandler = { [weak self] _, exception in
            guard let exception = exception else { return }
            let msg = exception.toString() ?? "unknown error"
            self?.lastException = msg
        }

        self.context = ctx
    }

    // MARK: - Layer Registry

    /// Ensures globalThis.__layers and globalThis.__sceneCtx exist.
    /// Mirrors linux ref ScriptEngine::ensureLayerRegistry().
    private func ensureLayerRegistry() {
        guard !layerRegistryReady, let ctx = context else { return }
        ctx.evaluateScript("globalThis.__layers = {}; globalThis.__sceneCtx = {}; globalThis.__hostActions = [];")
        // Install the scene value types before loading any layer.
        ctx.evaluateScript(ScriptStdlib.bootstrap)
        ctx.setObject(
            Self.indexedSceneScriptMutationDrainEnabled,
            forKeyedSubscript:
                "__indexedSceneScriptMutationDrainEnabled" as NSString
        )
        ctx.evaluateScript(ScriptTransformer.hostBootstrap)
        let vec3Type = ctx.evaluateScript("typeof Vec3")?.toString() ?? "?"
        if vec3Type != "function" {
            logger.error("[ScriptStdlibError] Vec3 injection failed: typeof Vec3=\(vec3Type, privacy: .public)")
        } else {
            logger.info("[ScriptStdlibDiag] stdlib injected (typeof Vec3=\(vec3Type, privacy: .public))")
        }
        ensureCachedRuntimeFunctions(in: ctx)
        layerRegistryReady = true
    }

    private func ensureCachedRuntimeFunctions(in ctx: JSContext) {
        guard updateSceneContextFunction == nil else { return }
        updateSceneContextFunction = ctx.evaluateScript("""
        (function(time, dt, fps) {
          globalThis.__sceneCtx = globalThis.__sceneCtx || {};
          globalThis.__sceneCtx.time = time;
          globalThis.__sceneCtx.dt = dt;
          globalThis.__sceneCtx.fps = fps;
        })
        """)
        initLayerFunction = ctx.evaluateScript("""
        (function(handle) {
          var __l = globalThis.__layers[handle];
          if (__l && __l._init) { __l._init(); }
        })
        """)
        tickLayerFunction = ctx.evaluateScript("""
        (function(handle) {
          var __l = globalThis.__layers[handle];
          if (__l && __l._tick) { __l._tick(); }
        })
        """)
        layerTextFunction = ctx.evaluateScript("""
        (function(handle) {
          return globalThis.__layers[handle]
            ? String(globalThis.__layers[handle].thisLayer.text)
            : '';
        })
        """)
        setAudioBuffersFunction = ctx.evaluateScript("""
        (function() {
          globalThis.__setAudioBuffers(16, globalThis.__audioSeed16, globalThis.__audioSeed16);
          globalThis.__setAudioBuffers(32, globalThis.__audioSeed32, globalThis.__audioSeed32);
          globalThis.__setAudioBuffers(64, globalThis.__audioSeed64, globalThis.__audioSeed64);
        })
        """)
        originalRegisterAudioBuffersFunction = ctx.objectForKeyedSubscript(
            "__registerAudioBuffers"
        )
        originalSetAudioBuffersFunction = ctx.objectForKeyedSubscript(
            "__setAudioBuffers"
        )
        originalAudioBufferRegistry = ctx.objectForKeyedSubscript(
            "__audioBuffersByResolution"
        )
        originalNumberFunction = ctx.objectForKeyedSubscript("Number")
        originalIsFiniteFunction = ctx.objectForKeyedSubscript("isFinite")
        originalFloat32ArrayFunction = ctx.objectForKeyedSubscript(
            "Float32Array"
        )
        directAudioBufferPrerequisiteFunction = ctx.evaluateScript("""
        (function(register, setter, registry, number, finite, typedArray) {
          var own = Object.getOwnPropertyDescriptor;
          function dataProperty(object, name, value) {
            var descriptor = own(object, name);
            return !!descriptor && !descriptor.get && !descriptor.set
              && descriptor.value === value;
          }
          return function() {
            return dataProperty(globalThis, '__registerAudioBuffers', register)
              && dataProperty(globalThis, '__setAudioBuffers', setter)
              && dataProperty(globalThis, '__audioBuffersByResolution', registry)
              && dataProperty(globalThis, 'Number', number)
              && dataProperty(globalThis, 'isFinite', finite)
              && dataProperty(globalThis, 'Float32Array', typedArray);
          };
        })(globalThis.__registerAudioBuffers, globalThis.__setAudioBuffers,
           globalThis.__audioBuffersByResolution, globalThis.Number,
           globalThis.isFinite, globalThis.Float32Array)
        """)
        makeDirectAudioBufferSnapshotFunction = ctx.evaluateScript("""
        (function(register, registry) {
          var own = Object.getOwnPropertyDescriptor;
          function dataDescriptor(object, name) {
            var descriptor = own(object, name);
            return descriptor && !descriptor.get && !descriptor.set
              ? descriptor : null;
          }
          return function(resolution) {
            var registryDescriptor = own(registry, String(resolution));
            var buffers;
            if (!registryDescriptor) {
              buffers = register(resolution);
            } else {
              if (registryDescriptor.get || registryDescriptor.set) return null;
              buffers = registryDescriptor.value;
            }
            if (!buffers) return null;
            var left = dataDescriptor(buffers, 'left');
            var right = dataDescriptor(buffers, 'right');
            var average = dataDescriptor(buffers, 'average');
            if (!left || !right || !average) return null;
            return [buffers, left.value, right.value, average.value];
          };
        })(globalThis.__registerAudioBuffers,
           globalThis.__audioBuffersByResolution)
        """)
        makeDirectAudioBufferGuardFunction = ctx.evaluateScript("""
        (function(register, setter, registry, number, finite, typedArray,
                  b16, l16, r16, a16, b32, l32, r32, a32,
                  b64, l64, r64, a64) {
          var own = Object.getOwnPropertyDescriptor;
          function dataProperty(object, name, value) {
            var descriptor = own(object, name);
            return !!descriptor && !descriptor.get && !descriptor.set
              && descriptor.value === value;
          }
          function validBuffers(resolution, buffers, left, right, average) {
            return dataProperty(globalThis.__audioBuffersByResolution,
                                String(resolution), buffers)
              && dataProperty(buffers, 'left', left)
              && dataProperty(buffers, 'right', right)
              && dataProperty(buffers, 'average', average);
          }
          return function() {
            return dataProperty(globalThis, '__registerAudioBuffers', register)
              && dataProperty(globalThis, '__setAudioBuffers', setter)
              && dataProperty(globalThis, '__audioBuffersByResolution', registry)
              && dataProperty(globalThis, 'Number', number)
              && dataProperty(globalThis, 'isFinite', finite)
              && dataProperty(globalThis, 'Float32Array', typedArray)
              && validBuffers(16, b16, l16, r16, a16)
              && validBuffers(32, b32, l32, r32, a32)
              && validBuffers(64, b64, l64, r64, a64);
          };
        })
        """)
        boolValueFunction = ctx.evaluateScript("""
        (function(handle) {
          return Boolean(globalThis.__layers[handle]._value());
        })
        """)
        numberValueFunction = ctx.evaluateScript("""
        (function(handle) {
          return Number(globalThis.__layers[handle]._value());
        })
        """)
        stringValueFunction = ctx.evaluateScript("""
        (function(handle) {
          return String(globalThis.__layers[handle]._value());
        })
        """)
        vec2ValueFunction = ctx.evaluateScript(Self.vectorValueFunctionSource(
            componentNames: ["x", "y"]
        ))
        vec3ValueFunction = ctx.evaluateScript(Self.vectorValueFunctionSource(
            componentNames: ["x", "y", "z"]
        ))
        vec4ValueFunction = ctx.evaluateScript(Self.vectorValueFunctionSource(
            componentNames: ["x", "y", "z", "w"]
        ))
        drainHostActionsFunction = ctx.evaluateScript(Self.drainHostActionsSource)
        drainLayerMutationsFunction = ctx.evaluateScript(
            Self.drainLayerMutationsSource
        )
        drainStructuralEventsFunction = ctx.evaluateScript(
            Self.drainStructuralEventsSource
        )
        let preparedRuntime = ctx.evaluateScript(
            Self.preparedTickReadbackSource
        )
        prepareSceneTimingFunction = preparedRuntime?.forProperty("prepare")
        resetSceneTimingFunction = preparedRuntime?.forProperty("reset")
        tickPreparedLayerFunction = preparedRuntime?.forProperty("tick")
        tickPreparedTextFunction = preparedRuntime?.forProperty("text")
        tickPreparedBoolFunction = preparedRuntime?.forProperty("boolValue")
        tickPreparedNumberFunction = preparedRuntime?.forProperty("numberValue")
        tickPreparedStringFunction = preparedRuntime?.forProperty("stringValue")
        tickPreparedVec2Function = preparedRuntime?.forProperty("vec2Value")
        tickPreparedVec3Function = preparedRuntime?.forProperty("vec3Value")
        tickPreparedVec4Function = preparedRuntime?.forProperty("vec4Value")
        fusedExceptionPhaseFunction = preparedRuntime?.forProperty(
            "exceptionPhase"
        )
        drainAcknowledgedLayerMutationsFunction = preparedRuntime?.forProperty(
            "drainMutations"
        )
        makeRuntimePropertyBatchFunction = preparedRuntime?.forProperty(
            "makePropertyBatch"
        )
        makeRuntimeTextBatchFunction = preparedRuntime?.forProperty(
            "makeTextBatch"
        )
    }

    // MARK: - Public API

    /// Creates a layer script from source, returning a handle for subsequent
    /// tick/text/destroy calls. Returns `kInvalidLayerHandle` on failure.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Scripting/ScriptEngine.cpp:270-350
    ///
    /// - Parameters:
    ///   - source: Raw ES6 module script source from scene.json `text.script`.
    ///   - scriptProperties: Property overrides from scene.json `text.scriptproperties`.
    ///   - initialText: The initial text value (from `text.value` or "").
    /// - Returns: A valid handle (≥1) on success, or `kInvalidLayerHandle` (0) on failure.
    public func createLayerScript(
        source: String,
        scriptProperties: [String: Any],
        initialText: String,
        layerSeed: [String: Any] = [:],
        canvasSize: SIMD2<Float> = .zero
    ) -> ScriptLayerHandle {
        guard !contextDisabled, let ctx = context else {
            logger.warning("[ScriptTextError] phase=\"create\" error=\"context disabled or nil\"")
            return kInvalidLayerHandle
        }

        ensureLayerRegistry()

        let handle = nextLayerId
        nextLayerId += 1
        var effectiveLayerSeed = Self.scriptLayerSeed(from: layerSeed)
        if effectiveLayerSeed["id"] == nil {
            effectiveLayerSeed["id"] = -handle
        }

        // Seed initial scriptProperties as a temporary global the IIFE reads.
        // Mirrors linux ref: JS_SetPropertyStr(ctx, globalObj, "__layerSeedProps", seedProps)
        let seedProps = JSValue(newObjectIn: ctx)!
        for (key, value) in scriptProperties {
            seedProps.setObject(value, forKeyedSubscript: key as NSString)
        }
        ctx.setObject(seedProps, forKeyedSubscript: "__layerSeedProps" as NSString)

        // Seed initial text.
        // Mirrors linux ref: JS_SetPropertyStr(ctx, globalObj, "__layerSeedText", ...)
        ctx.setObject(initialText, forKeyedSubscript: "__layerSeedText" as NSString)
        ctx.setObject(
            effectiveLayerSeed,
            forKeyedSubscript: "__propertySeedLayer" as NSString
        )
        updateCanvasSize(canvasSize, in: ctx)

        // Transform and evaluate.
        lastException = nil
        let iife = ScriptTransformer.transform(source: source, layerId: handle)
        ctx.evaluateScript(iife)

        // Clean up seeds so they don't leak into the next createLayerScript call.
        // Mirrors linux ref: JS_SetPropertyStr(ctx, globalObj, "__layerSeedProps", JS_UNDEFINED)
        ctx.setObject(nil, forKeyedSubscript: "__layerSeedProps" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__layerSeedText" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__propertySeedLayer" as NSString)

        // Check for exception during evaluation.
        if let exc = lastException {
            logger.warning("[ScriptTextError] phase=\"create\" error=\"\(exc, privacy: .private)\"")
            return kInvalidLayerHandle
        }

        // Verify the layer was actually registered in __layers.
        let checkScript = "globalThis.__layers[\(handle)] !== undefined"
        let checkResult = ctx.evaluateScript(checkScript)
        guard checkResult?.toBool() == true else {
            logger.warning("[ScriptTextError] phase=\"create\" error=\"layer not registered after eval\"")
            return kInvalidLayerHandle
        }

        layerInitialized[handle] = false
        activeHandles.insert(handle)

        // Diagnostic log.
        let srcLen = source.count
        let propCount = scriptProperties.count
        let truncInitial = String(initialText.prefix(30))
        logger.info("[ScriptTextDiag] created handle=\(handle) srcLen=\(srcLen) propCount=\(propCount) initialText=\"\(truncInitial, privacy: .public)\"")

        return handle
    }

    func createPropertyScript(
        source: String,
        scriptProperties: [String: Any],
        initialValue: Any,
        layerSeed: [String: Any],
        canvasSize: SIMD2<Float>,
        property: WESceneScriptedProperty
    ) -> ScriptLayerHandle {
        guard !contextDisabled, let ctx = context else {
            logger.warning("[SceneScriptError] phase=\"create\" error=\"context disabled or nil\"")
            return kInvalidLayerHandle
        }

        ensureLayerRegistry()
        let handle = nextLayerId
        nextLayerId += 1
        var effectiveLayerSeed = Self.scriptLayerSeed(from: layerSeed)
        if effectiveLayerSeed["id"] == nil {
            effectiveLayerSeed["id"] = -handle
        }

        ctx.setObject(scriptProperties, forKeyedSubscript: "__layerSeedProps" as NSString)
        ctx.setObject(
            Self.scriptInitialValue(initialValue, for: property),
            forKeyedSubscript: "__propertySeedValue" as NSString
        )
        ctx.setObject(
            effectiveLayerSeed,
            forKeyedSubscript: "__propertySeedLayer" as NSString
        )
        updateCanvasSize(canvasSize, in: ctx)

        lastException = nil
        if Self.cachedSceneScriptPropertyFactoriesEnabled {
            let key = SceneScriptPropertyFactoryKey(
                source: source,
                property: property
            )
            let factory: JSValue?
            if let cached = propertyScriptFactories[key] {
                factory = cached
            } else {
                let compiled = ctx.evaluateScript(
                    ScriptTransformer.transformPropertyFactory(
                        source: source,
                        property: property
                    )
                )
                if let compiled, !compiled.isNull, !compiled.isUndefined,
                   lastException == nil {
                    propertyScriptFactories[key] = compiled
                    factory = compiled
                } else {
                    factory = nil
                }
            }
            if let factory {
                factory.call(withArguments: [handle])
            }
        } else {
            ctx.evaluateScript(ScriptTransformer.transformProperty(
                source: source,
                layerId: handle,
                property: property
            ))
        }

        ctx.setObject(nil, forKeyedSubscript: "__layerSeedProps" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__propertySeedValue" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__propertySeedLayer" as NSString)

        if let exception = lastException {
            logger.warning("[SceneScriptError] phase=\"create\" property=\"\(property.rawValue, privacy: .public)\" error=\"\(exception, privacy: .public)\"")
            return kInvalidLayerHandle
        }

        guard ctx.evaluateScript(
            "globalThis.__layers[\(handle)] !== undefined"
        )?.toBool() == true else {
            logger.warning("[SceneScriptError] phase=\"create\" property=\"\(property.rawValue, privacy: .public)\" error=\"layer not registered after eval\"")
            return kInvalidLayerHandle
        }

        layerInitialized[handle] = false
        activeHandles.insert(handle)
        logger.info("[SceneScriptDiag] created handle=\(handle) property=\"\(property.rawValue, privacy: .public)\" srcLen=\(source.count)")
        return handle
    }

    func createValueScript(
        source: String,
        scriptProperties: [String: Any],
        initialValue: Any,
        valueKind: SceneScriptValueKind,
        propertyName: String,
        layerSeed: [String: Any],
        canvasSize: SIMD2<Float>
    ) -> ScriptLayerHandle {
        guard !contextDisabled, let ctx = context else {
            logger.warning("[SceneScriptError] phase=\"createValue\" error=\"context disabled or nil\"")
            return kInvalidLayerHandle
        }
        ensureLayerRegistry()
        let handle = nextLayerId
        nextLayerId += 1
        var effectiveLayerSeed = Self.scriptLayerSeed(from: layerSeed)
        if effectiveLayerSeed["id"] == nil {
            effectiveLayerSeed["id"] = -handle
        }

        ctx.setObject(scriptProperties, forKeyedSubscript: "__layerSeedProps" as NSString)
        ctx.setObject(initialValue, forKeyedSubscript: "__propertySeedValue" as NSString)
        ctx.setObject(
            effectiveLayerSeed,
            forKeyedSubscript: "__propertySeedLayer" as NSString
        )
        ctx.setObject(
            propertyName,
            forKeyedSubscript: "__settingPropertyName" as NSString
        )
        updateCanvasSize(canvasSize, in: ctx)

        lastException = nil
        ctx.evaluateScript(ScriptTransformer.transformValue(
            source: source,
            layerId: handle,
            kind: valueKind
        ))

        ctx.setObject(nil, forKeyedSubscript: "__layerSeedProps" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__propertySeedValue" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__propertySeedLayer" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__settingPropertyName" as NSString)

        if let exception = lastException {
            logger.warning("[SceneScriptError] phase=\"createValue\" property=\"\(propertyName, privacy: .private)\" error=\"\(exception, privacy: .public)\"")
            return kInvalidLayerHandle
        }
        guard ctx.evaluateScript(
            "globalThis.__layers[\(handle)] !== undefined"
        )?.toBool() == true else {
            logger.warning("[SceneScriptError] phase=\"createValue\" property=\"\(propertyName, privacy: .private)\" error=\"layer not registered after eval\"")
            return kInvalidLayerHandle
        }

        layerInitialized[handle] = false
        activeHandles.insert(handle)
        return handle
    }

    func valueScriptValue(
        handle: ScriptLayerHandle,
        kind: SceneScriptValueKind
    ) -> WESceneSettingValue? {
        guard !contextDisabled, context != nil,
              activeHandles.contains(handle) else {
            return nil
        }

        guard Self.cachedSceneScriptReadbackEnabled else {
            return legacyValueScriptValue(handle: handle, kind: kind)
        }

        switch kind {
        case .bool:
            guard let function = boolValueFunction else {
                return legacyValueScriptValue(handle: handle, kind: kind)
            }
            return function.call(withArguments: [handle]).map {
                .bool($0.toBool())
            }
        case .number:
            guard let function = numberValueFunction else {
                return legacyValueScriptValue(handle: handle, kind: kind)
            }
            guard let value = function.call(withArguments: [handle])?.toDouble(),
                  value.isFinite else {
                return nil
            }
            return .double(value)
        case .string:
            guard let function = stringValueFunction else {
                return legacyValueScriptValue(handle: handle, kind: kind)
            }
            return function.call(withArguments: [handle])?
                .toString()
                .map(WESceneSettingValue.string)
        case .vec2, .vec3, .vec4:
            let function: JSValue?
            let componentCount: Int
            switch kind {
            case .vec2:
                function = vec2ValueFunction
                componentCount = 2
            case .vec3:
                function = vec3ValueFunction
                componentCount = 3
            case .vec4:
                function = vec4ValueFunction
                componentCount = 4
            default:
                function = nil
                componentCount = 0
            }
            guard let function else {
                return legacyValueScriptValue(handle: handle, kind: kind)
            }
            guard let numbers = Self.finiteVectorComponents(
                function.call(withArguments: [handle]),
                count: componentCount
            ) else { return nil }
            return .string(numbers.map { String($0) }.joined(separator: " "))
        }
    }

    func propertyValue(
        handle: ScriptLayerHandle,
        property: WESceneScriptedProperty
    ) -> WESceneSettingValue? {
        guard !contextDisabled, context != nil,
              activeHandles.contains(handle) else {
            return nil
        }

        guard Self.cachedSceneScriptReadbackEnabled else {
            return legacyPropertyValue(handle: handle, property: property)
        }

        switch property {
        case .origin, .scale, .angles, .color:
            guard let function = vec3ValueFunction else {
                return legacyPropertyValue(handle: handle, property: property)
            }
            guard let components = Self.finiteVectorComponents(
                function.call(withArguments: [handle]),
                count: 3
            ) else { return nil }
            let internalComponents = Self.internalVectorComponents(
                x: components[0],
                y: components[1],
                z: components[2],
                for: property
            )
            return .string(
                internalComponents.map { String($0) }.joined(separator: " ")
            )

        case .visible:
            guard let function = boolValueFunction else {
                return legacyPropertyValue(handle: handle, property: property)
            }
            return function.call(withArguments: [handle]).map {
                .bool($0.toBool())
            }

        case .alpha:
            guard let function = numberValueFunction else {
                return legacyPropertyValue(handle: handle, property: property)
            }
            guard let value = function.call(withArguments: [handle])?.toDouble(),
                  value.isFinite else { return nil }
            return .double(value)
        }
    }

    func tickValueScriptValue(
        handle: ScriptLayerHandle,
        kind: SceneScriptValueKind,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> WESceneSettingValue? {
        let function: JSValue?
        switch kind {
        case .bool: function = tickPreparedBoolFunction
        case .number: function = tickPreparedNumberFunction
        case .string: function = tickPreparedStringFunction
        case .vec2: function = tickPreparedVec2Function
        case .vec3: function = tickPreparedVec3Function
        case .vec4: function = tickPreparedVec4Function
        }
        guard canFuseTickReadback(handle: handle, function: function),
              prepareSceneTiming(time: time, deltaTime: deltaTime, fps: fps),
              let function else {
            tickLayer(
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
            return valueScriptValue(handle: handle, kind: kind)
        }

        lastException = nil
        let result = function.call(withArguments: [handle])
        if let exception = lastException {
            guard shouldReadBackAfterFusedException(
                exception,
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            ) else { return nil }
            return valueScriptValue(handle: handle, kind: kind)
        }
        return Self.valueScriptValue(from: result, kind: kind)
    }

    func tickPropertyValue(
        handle: ScriptLayerHandle,
        property: WESceneScriptedProperty,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> WESceneSettingValue? {
        tickPropertyValue(
            handle: handle,
            property: property,
            time: time,
            deltaTime: deltaTime,
            fps: fps,
            acknowledgeOwnMutation: false
        )
    }

    func tickRuntimePropertyValue(
        handle: ScriptLayerHandle,
        property: WESceneScriptedProperty,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> WESceneSettingValue? {
        tickPropertyValue(
            handle: handle,
            property: property,
            time: time,
            deltaTime: deltaTime,
            fps: fps,
            acknowledgeOwnMutation:
                Self.sceneScriptOwnMutationAcknowledgementEnabled
        )
    }

    @discardableResult
    func prepareRuntimePropertyBatch(
        _ entries: [SceneScriptRuntimePropertyBatchEntry]
    ) -> Bool {
        runtimePropertyBatchPlan = nil
        guard Self.sceneScriptPropertyBatchEnabled,
              !entries.isEmpty,
              context != nil,
              let makeRuntimePropertyBatchFunction,
              entries.allSatisfy({
                  $0.handle != kInvalidLayerHandle
                      && activeHandles.contains($0.handle)
              }) else {
            return false
        }

        lastException = nil
        guard let holder = makeRuntimePropertyBatchFunction.call(
            withArguments: [
                entries.map(\.handle),
                entries.map { $0.property.rawValue },
                Self.sceneScriptOwnMutationAcknowledgementEnabled,
                Self.reusableSceneScriptBatchVectorScratchEnabled,
            ]
        ), !holder.isNull, !holder.isUndefined,
              let runFunction = holder.forProperty("run"),
              let takeFailureFunction = holder.forProperty("takeFailure"),
              lastException == nil else {
            return false
        }

        runtimePropertyBatchPlan = RuntimePropertyBatchPlan(
            entries: entries,
            runFunction: runFunction,
            takeFailureFunction: takeFailureFunction,
            outputCount: 3 + entries.count * 3
        )
        return true
    }

    func tickRuntimePropertyBatch(
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> [WESceneSettingValue?]? {
        guard Self.sceneScriptPropertyBatchEnabled,
              !contextDisabled,
              let ctx = context,
              let plan = runtimePropertyBatchPlan,
              plan.entries.allSatisfy({
                  activeHandles.contains($0.handle)
                      && (layerInitialized[$0.handle] ?? true)
              }) else {
            return nil
        }

        lastException = nil
        guard let result = plan.runFunction.call(
            withArguments: [time, deltaTime, fps]
        ), lastException == nil,
              let rawValues = Self.copyFloat64Array(
                result,
                expectedCount: plan.outputCount,
                in: ctx
              ) else {
            return nil
        }

        let failurePhase = Int(rawValues[0])
        let failureIndex = Int(rawValues[1])
        let timingWasPrepared = rawValues[2] != 0
        preparedSceneTiming = timingWasPrepared
            ? (time: time, dt: deltaTime, fps: fps)
            : nil

        var values = plan.entries.enumerated().map { index, entry in
            Self.runtimePropertyBatchValue(
                rawValues,
                entry: entry,
                index: index
            )
        }
        guard failurePhase != 0 else { return values }
        guard failureIndex >= 0, failureIndex < plan.entries.count else {
            return values
        }

        let failedEntry = plan.entries[failureIndex]
        switch failurePhase {
        case 1:
            tickInitializedLayerUsingLegacyBridge(
                handle: failedEntry.handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
            values[failureIndex] = propertyValue(
                handle: failedEntry.handle,
                property: failedEntry.property
            )
        case 2:
            lastException = nil
            let exception = plan.takeFailureFunction.call(
                withArguments: []
            )?.toString() ?? "unknown"
            logTickException(exception, handle: failedEntry.handle)
            values[failureIndex] = propertyValue(
                handle: failedEntry.handle,
                property: failedEntry.property
            )
        case 3:
            report(.scriptRead, handle: failedEntry.handle)
            values[failureIndex] = nil
        default:
            return values
        }

        guard failureIndex + 1 < plan.entries.count else { return values }
        for index in (failureIndex + 1)..<plan.entries.count {
            let entry = plan.entries[index]
            values[index] = tickPropertyValue(
                handle: entry.handle,
                property: entry.property,
                time: time,
                deltaTime: deltaTime,
                fps: fps,
                acknowledgeOwnMutation:
                    Self.sceneScriptOwnMutationAcknowledgementEnabled
            )
        }
        return values
    }

    @discardableResult
    func prepareRuntimeTextBatch(
        _ handles: [ScriptLayerHandle]
    ) -> Bool {
        runtimeTextBatchPlan = nil
        guard Self.sceneScriptTextBatchEnabled,
              !handles.isEmpty,
              context != nil,
              let makeRuntimeTextBatchFunction,
              handles.allSatisfy({
                  $0 != kInvalidLayerHandle && activeHandles.contains($0)
              }) else {
            return false
        }

        lastException = nil
        guard let holder = makeRuntimeTextBatchFunction.call(
            withArguments: [handles]
        ), !holder.isNull, !holder.isUndefined,
              let runFunction = holder.forProperty("run"),
              let takeFailureFunction = holder.forProperty("takeFailure"),
              lastException == nil else {
            return false
        }

        runtimeTextBatchPlan = RuntimeTextBatchPlan(
            handles: handles,
            runFunction: runFunction,
            takeFailureFunction: takeFailureFunction,
            outputCount: 3 + handles.count
        )
        return true
    }

    func tickRuntimeTextBatch(
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> [String]? {
        guard Self.sceneScriptTextBatchEnabled,
              !contextDisabled,
              context != nil,
              let plan = runtimeTextBatchPlan,
              plan.handles.allSatisfy({
                  activeHandles.contains($0)
                      && (layerInitialized[$0] ?? true)
              }) else {
            return nil
        }

        lastException = nil
        guard let result = plan.runFunction.call(
            withArguments: [time, deltaTime, fps]
        ), lastException == nil,
              let rawValues = result.toArray(),
              rawValues.count == plan.outputCount,
              let failurePhaseValue = Self.finiteDouble(rawValues[0]),
              let failureIndexValue = Self.finiteDouble(rawValues[1]),
              let timingPreparedValue = Self.finiteDouble(rawValues[2]) else {
            return nil
        }

        let failurePhase = Int(failurePhaseValue)
        let failureIndex = Int(failureIndexValue)
        preparedSceneTiming = timingPreparedValue != 0
            ? (time: time, dt: deltaTime, fps: fps)
            : nil

        var values = rawValues.dropFirst(3).map { raw -> String in
            if let value = raw as? String {
                return value
            }
            if let value = raw as? NSString {
                return value as String
            }
            return ""
        }
        guard failurePhase != 0 else { return values }
        guard failureIndex >= 0, failureIndex < plan.handles.count else {
            return values
        }

        let failedHandle = plan.handles[failureIndex]
        switch failurePhase {
        case 1:
            tickInitializedLayerUsingLegacyBridge(
                handle: failedHandle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
            values[failureIndex] = layerText(handle: failedHandle)
        case 2:
            lastException = nil
            let exception = plan.takeFailureFunction.call(
                withArguments: []
            )?.toString() ?? "unknown"
            logTickException(exception, handle: failedHandle)
            values[failureIndex] = layerText(handle: failedHandle)
        case 3:
            report(.scriptRead, handle: failedHandle)
            values[failureIndex] = ""
        default:
            return values
        }

        guard failureIndex + 1 < plan.handles.count else { return values }
        for index in (failureIndex + 1)..<plan.handles.count {
            values[index] = tickLayerText(
                handle: plan.handles[index],
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
        }
        return values
    }

    private func tickPropertyValue(
        handle: ScriptLayerHandle,
        property: WESceneScriptedProperty,
        time: Double,
        deltaTime: Double,
        fps: Double,
        acknowledgeOwnMutation: Bool
    ) -> WESceneSettingValue? {
        let function: JSValue?
        switch property {
        case .origin, .scale, .angles, .color:
            function = tickPreparedVec3Function
        case .visible:
            function = tickPreparedBoolFunction
        case .alpha:
            function = tickPreparedNumberFunction
        }
        guard canFuseTickReadback(handle: handle, function: function),
              prepareSceneTiming(time: time, deltaTime: deltaTime, fps: fps),
              let function else {
            tickLayer(
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
            return propertyValue(handle: handle, property: property)
        }

        lastException = nil
        let result = function.call(withArguments: [
            handle,
            property.rawValue,
            acknowledgeOwnMutation,
        ])
        if let exception = lastException {
            guard shouldReadBackAfterFusedException(
                exception,
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            ) else { return nil }
            return propertyValue(handle: handle, property: property)
        }
        return Self.propertyValue(from: result, property: property)
    }

    func tickLayerText(
        handle: ScriptLayerHandle,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> String {
        guard canFuseTickReadback(
            handle: handle,
            function: tickPreparedTextFunction
        ), prepareSceneTiming(
            time: time,
            deltaTime: deltaTime,
            fps: fps
        ), let tickPreparedTextFunction else {
            tickLayer(
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
            return layerText(handle: handle)
        }

        lastException = nil
        let result = tickPreparedTextFunction.call(withArguments: [handle])
        if let exception = lastException {
            guard shouldReadBackAfterFusedException(
                exception,
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            ) else { return "" }
            return layerText(handle: handle)
        }
        return result?.toString() ?? ""
    }

    private func canFuseTickReadback(
        handle: ScriptLayerHandle,
        function: JSValue?
    ) -> Bool {
        Self.fusedSceneScriptTickReadbackEnabled
            && Self.cachedSceneScriptReadbackEnabled
            && !contextDisabled
            && context != nil
            && handle != kInvalidLayerHandle
            && activeHandles.contains(handle)
            && (layerInitialized[handle] ?? true)
            && function != nil
    }

    private static func valueScriptValue(
        from result: JSValue?,
        kind: SceneScriptValueKind
    ) -> WESceneSettingValue? {
        switch kind {
        case .bool:
            return result.map { .bool($0.toBool()) }
        case .number:
            guard let value = result?.toDouble(), value.isFinite else {
                return nil
            }
            return .double(value)
        case .string:
            return result?.toString().map(WESceneSettingValue.string)
        case .vec2, .vec3, .vec4:
            let count: Int
            switch kind {
            case .vec2: count = 2
            case .vec3: count = 3
            case .vec4: count = 4
            default: count = 0
            }
            guard let values = finiteVectorComponents(result, count: count) else {
                return nil
            }
            return .string(values.map { String($0) }.joined(separator: " "))
        }
    }

    private static func propertyValue(
        from result: JSValue?,
        property: WESceneScriptedProperty
    ) -> WESceneSettingValue? {
        switch property {
        case .origin, .scale, .angles, .color:
            guard let values = finiteVectorComponents(result, count: 3) else {
                return nil
            }
            let internalValues = internalVectorComponents(
                x: values[0],
                y: values[1],
                z: values[2],
                for: property
            )
            return .string(
                internalValues.map { String($0) }.joined(separator: " ")
            )
        case .visible:
            return result.map { .bool($0.toBool()) }
        case .alpha:
            guard let value = result?.toDouble(), value.isFinite else {
                return nil
            }
            return .double(value)
        }
    }

    private static func runtimePropertyBatchValue(
        _ rawValues: [Double],
        entry: SceneScriptRuntimePropertyBatchEntry,
        index: Int
    ) -> WESceneSettingValue? {
        let offset = 3 + index * 3
        switch entry.property {
        case .origin, .scale, .angles, .color:
            let x = rawValues[offset]
            let y = rawValues[offset + 1]
            let z = rawValues[offset + 2]
            guard x.isFinite, y.isFinite, z.isFinite else { return nil }
            let components = internalVectorComponents(
                x: x,
                y: y,
                z: z,
                for: entry.property
            )
            // The batch bridge already copied typed Float64 lanes out of
            // JavaScriptCore. Preserve those lanes as numeric scene values so
            // the frame path does not stringify here and parse the same vector
            // again in WELoadedScene. Legacy/failure readback stays string-
            // backed to preserve its existing mutation-facing behavior.
            return .array(components.map(WESceneSettingValue.double))
        case .visible:
            let value = rawValues[offset]
            guard value.isFinite else { return nil }
            return .bool(value != 0)
        case .alpha:
            let value = rawValues[offset]
            guard value.isFinite else { return nil }
            return .double(value)
        }
    }

    private static func copyFloat64Array(
        _ array: JSValue,
        expectedCount: Int,
        in ctx: JSContext
    ) -> [Double]? {
        let contextRef = ctx.jsGlobalContextRef
        var exception: JSValueRef?
        guard let object = JSValueToObject(
            contextRef,
            array.jsValueRef,
            &exception
        ), exception == nil,
              JSObjectGetTypedArrayLength(
                contextRef,
                object,
                &exception
              ) == expectedCount,
              exception == nil,
              let bytes = JSObjectGetTypedArrayBytesPtr(
                contextRef,
                object,
                &exception
              ), exception == nil else {
            return nil
        }

        // The pointer is valid only until the next JavaScriptCore API call.
        // Copy the complete transport buffer before touching JSC again.
        let source = bytes.assumingMemoryBound(to: Double.self)
        return Array(UnsafeBufferPointer(start: source, count: expectedCount))
    }

    private func legacyValueScriptValue(
        handle: ScriptLayerHandle,
        kind: SceneScriptValueKind
    ) -> WESceneSettingValue? {
        guard let ctx = context else { return nil }
        switch kind {
        case .bool:
            return ctx.evaluateScript(
                "Boolean(globalThis.__layers[\(handle)]._value())"
            ).map { .bool($0.toBool()) }
        case .number:
            guard let value = ctx.evaluateScript(
                "Number(globalThis.__layers[\(handle)]._value())"
            )?.toDouble(), value.isFinite else {
                return nil
            }
            return .double(value)
        case .string:
            return ctx.evaluateScript(
                "String(globalThis.__layers[\(handle)]._value())"
            )?.toString().map(WESceneSettingValue.string)
        case .vec2, .vec3, .vec4:
            let componentNames: [String]
            switch kind {
            case .vec2: componentNames = ["x", "y"]
            case .vec3: componentNames = ["x", "y", "z"]
            case .vec4: componentNames = ["x", "y", "z", "w"]
            default: componentNames = []
            }
            let expression = componentNames.map {
                "Number(v.\($0))"
            }.joined(separator: ",")
            let values = ctx.evaluateScript("""
            (function(){
              var v=globalThis.__layers[\(handle)]._value();
              return [\(expression)];
            })()
            """)?.toArray() ?? []
            guard values.count == componentNames.count else { return nil }
            let numbers = values.compactMap(Self.finiteDouble)
            guard numbers.count == componentNames.count else { return nil }
            return .string(numbers.map { String($0) }.joined(separator: " "))
        }
    }

    private func legacyPropertyValue(
        handle: ScriptLayerHandle,
        property: WESceneScriptedProperty
    ) -> WESceneSettingValue? {
        guard let ctx = context else { return nil }
        switch property {
        case .origin, .scale, .angles, .color:
            let result = ctx.evaluateScript("""
            (function(){
              var l=globalThis.__layers[\(handle)];
              if(!l||!l._value)return null;
              var v=l._value();
              return v==null?null:[Number(v.x),Number(v.y),Number(v.z)];
            })()
            """)
            guard let values = result?.toArray(), values.count >= 3,
                  let x = Self.finiteDouble(values[0]),
                  let y = Self.finiteDouble(values[1]),
                  let z = Self.finiteDouble(values[2]) else {
                return nil
            }
            let internalComponents = Self.internalVectorComponents(
                x: x,
                y: y,
                z: z,
                for: property
            )
            return .string(
                internalComponents.map { String($0) }.joined(separator: " ")
            )
        case .visible:
            let result = ctx.evaluateScript(
                "Boolean(globalThis.__layers[\(handle)]._value())"
            )
            return result.map { .bool($0.toBool()) }
        case .alpha:
            let result = ctx.evaluateScript(
                "Number(globalThis.__layers[\(handle)]._value())"
            )
            guard let value = result?.toDouble(), value.isFinite else { return nil }
            return .double(value)
        }
    }

    // Project controls and scriptProperties are different namespaces. Use the
    // declared type, since shader bindings turn checkboxes into numeric values.
    func setSceneUserProperties(
        _ controls: [WEPropertyDescriptor],
        overrides: [String: WESceneSettingValue]
    ) {
        guard !contextDisabled, let ctx = context else { return }
        ensureLayerRegistry()
        var values: [String: Any] = [:]
        for control in controls {
            let key = control.id
            guard !["__proto__", "constructor", "prototype"].contains(key) else { continue }
            let value = overrides[key]
            switch (control.type, control.defaultValue) {
            case (.bool, .bool(let fallback)):
                values[key] = value?.resolvedBoolValue ?? fallback
            case (.slider, .float(let fallback)):
                let number = value?.resolvedDoubleValue ?? fallback
                if number.isFinite { values[key] = number }
            case (.color, .color(let r, let g, let b)):
                let rgb = value?.resolvedVector3Value.map { [Double($0.x), Double($0.y), Double($0.z)] } ?? [r, g, b]
                if rgb.allSatisfy(\.isFinite) { values[key] = rgb }
            case (.combo, .string(let fallback)), (.textinput, .string(let fallback)):
                values[key] = value?.resolvedStringValue ?? fallback
            default:
                // Do not publish shortcuts, file paths or presentation-only rows.
                continue
            }
        }
        lastException = nil
        _ = ctx.objectForKeyedSubscript("__setProjectControls")?.call(withArguments: [values])
        if let exception = lastException {
            diagnostics?.record(.scriptHost, reason: .javascript(exception))
        }
    }

    func setPropertyScriptProperties(
        handle: ScriptLayerHandle,
        values: [String: Any],
        visibility: Bool? = nil
    ) {
        guard !contextDisabled, let ctx = context,
              activeHandles.contains(handle) else {
            return
        }
        ctx.setObject(values, forKeyedSubscript: "__changedPropertySeed" as NSString)
        lastException = nil
        ctx.evaluateScript("""
        (function(){
          var l=globalThis.__layers[\(handle)];
          if(l && l._setBoundVisibility && \(visibility != nil)) l._setBoundVisibility(\(visibility ?? false));
          if(l&&l._setProperties)l._setProperties(globalThis.__changedPropertySeed||{});
        })()
        """)
        ctx.setObject(nil, forKeyedSubscript: "__changedPropertySeed" as NSString)
        if let exception = lastException {
            report(.scriptProperties, handle: handle, exception: exception)
            logger.warning("[SceneScriptError] phase=\"applyUserProperties\" handle=\(handle) error=\"\(exception, privacy: .public)\"")
        }
    }

    func dispatchCursorEvent(
        handle: ScriptLayerHandle,
        name: String,
        worldPosition: SIMD3<Float>
    ) {
        setCursorState(worldPosition: worldPosition)
        dispatchEvent(
            handle: handle,
            name: name,
            payload: ["worldPosition": Self.vectorSeed(worldPosition)]
        )
    }

    func dispatchEvent(
        handle: ScriptLayerHandle,
        name: String,
        payload: [String: Any]
    ) {
        guard !contextDisabled, let ctx = context,
              activeHandles.contains(handle) else {
            return
        }
        ctx.setObject(payload, forKeyedSubscript: "__sceneEventSeed" as NSString)
        ctx.setObject(name, forKeyedSubscript: "__sceneEventName" as NSString)
        lastException = nil
        ctx.evaluateScript("""
        (function(){
          var l=globalThis.__layers[\(handle)];
          if(l&&l._event)l._event(
            String(globalThis.__sceneEventName||''),
            globalThis.__sceneEventSeed||{}
          );
        })()
        """)
        ctx.setObject(nil, forKeyedSubscript: "__sceneEventSeed" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__sceneEventName" as NSString)
        if let exception = lastException {
            report(.scriptEvent, handle: handle, exception: exception)
            logger.warning("[SceneScriptError] phase=\"event\" handle=\(handle) event=\"\(name, privacy: .private)\" error=\"\(exception, privacy: .public)\"")
        }
    }

    func hasCursorEvent(
        handle: ScriptLayerHandle,
        name: String
    ) -> Bool {
        hasEvent(handle: handle, name: name)
    }

    func hasEvent(
        handle: ScriptLayerHandle,
        name: String
    ) -> Bool {
        guard !contextDisabled, let ctx = context,
              activeHandles.contains(handle) else {
            return false
        }
        ctx.setObject(name, forKeyedSubscript: "__sceneEventName" as NSString)
        let result = ctx.evaluateScript("""
        Boolean(
          globalThis.__layers[\(handle)]._eventNames[
            String(globalThis.__sceneEventName||'')
          ]
        )
        """)?.toBool() == true
        ctx.setObject(nil, forKeyedSubscript: "__sceneEventName" as NSString)
        return result
    }

    func drainHostActions() -> [SceneScriptHostAction] {
        guard !contextDisabled, let ctx = context else { return [] }
        let result: JSValue?
        if Self.cachedSceneScriptReadbackEnabled,
           let drainHostActionsFunction {
            result = drainHostActionsFunction.call(withArguments: [])
        } else {
            result = ctx.evaluateScript("(\(Self.drainHostActionsSource))()")
        }
        guard let rawActions = result?.toArray() else { return [] }
        return rawActions.compactMap { raw in
            guard let action = raw as? [String: Any],
                  let type = action["type"] as? String else {
                return nil
            }
            let name = action["name"] as? String ?? ""
            let animation = action["animation"] as? String ?? ""
            let property = (action["property"] as? String)
                .flatMap(WESceneScriptedProperty.init(rawValue:))
            switch type {
            case "playSound": return .playSound(name)
            case "pauseSound": return .pauseSound(name)
            case "stopSound": return .stopSound(name)
            case "openUserShortcut": return .openUserShortcut(name)
            case "playAnimation":
                return .playAnimation(
                    layer: name,
                    animation: animation,
                    property: property
                )
            case "pauseAnimation":
                return .pauseAnimation(
                    layer: name,
                    animation: animation,
                    property: property
                )
            default: return nil
            }
        }
    }

    func drainLayerMutations() -> [
        Int: [WESceneScriptedProperty: WESceneSettingValue]
    ] {
        guard !contextDisabled, let ctx = context else { return [:] }
        let result: JSValue?
        if Self.sceneScriptOwnMutationAcknowledgementEnabled,
           let drainAcknowledgedLayerMutationsFunction {
            result = drainAcknowledgedLayerMutationsFunction.call(
                withArguments: []
            )
        } else if Self.cachedSceneScriptReadbackEnabled,
           let drainLayerMutationsFunction {
            result = drainLayerMutationsFunction.call(withArguments: [])
        } else {
            result = ctx.evaluateScript("(\(Self.drainLayerMutationsSource))()")
        }
        guard let json = result?.toString(),
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            return [:]
        }

        var mutations: [
            Int: [WESceneScriptedProperty: WESceneSettingValue]
        ] = [:]
        var extraMutations: [Int: SceneScriptLayerExtraMutation] = [:]
        for (rawID, rawFields) in root {
            guard let id = Int(rawID), id >= 0,
                  let fields = rawFields as? [String: Any] else {
                continue
            }
            var converted: [WESceneScriptedProperty: WESceneSettingValue] = [:]
            var extra = SceneScriptLayerExtraMutation()
            var hasExtra = false
            for (rawProperty, rawValue) in fields {
                if rawProperty == "alignment", let alignment = rawValue as? String {
                    extra.alignment = alignment
                    hasExtra = true
                    continue
                }
                if rawProperty == "parallaxDepth",
                   let values = rawValue as? [Any], values.count >= 2,
                   let x = Self.finiteDouble(values[0]),
                   let y = Self.finiteDouble(values[1]) {
                    extra.parallaxDepth = SIMD2<Float>(Float(x), Float(y))
                    hasExtra = true
                    continue
                }
                guard let property = WESceneScriptedProperty(
                    rawValue: rawProperty
                ), let value = Self.sceneSettingValue(
                    rawValue,
                    for: property
                ) else {
                    continue
                }
                converted[property] = value
            }
            if !converted.isEmpty {
                mutations[id] = converted
            }
            if hasExtra {
                extraMutations[id] = extra
            }
        }
        if !extraMutations.isEmpty {
            for (id, extra) in extraMutations {
                var merged = pendingExtraLayerMutations[id] ?? SceneScriptLayerExtraMutation()
                if let alignment = extra.alignment { merged.alignment = alignment }
                if let parallaxDepth = extra.parallaxDepth { merged.parallaxDepth = parallaxDepth }
                pendingExtraLayerMutations[id] = merged
            }
        }
        return mutations
    }

    func drainExtraLayerMutations() -> [Int: SceneScriptLayerExtraMutation] {
        guard !pendingExtraLayerMutations.isEmpty else { return [:] }
        let drained = pendingExtraLayerMutations
        pendingExtraLayerMutations.removeAll(keepingCapacity: true)
        return drained
    }

    // Only the app supplies this URL. Headless checks must not read or
    // overwrite a user's choices. Store JSON, not executable script source.
    private static let storageQueue = DispatchQueue(label: "SceneScript.localStorage", qos: .utility)
    private static let storageLimit = 256 * 1024
    private var storageURL: URL?
    private var pendingWrite: DispatchWorkItem?

    func configureLocalStorage(at url: URL) {
        storageURL = url
        let data: Data? = Self.storageQueue.sync {
            guard let meta = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                  meta.isSymbolicLink == false, let size = meta.fileSize, size <= Self.storageLimit else { return nil }
            return try? Data(contentsOf: url)
        }
        guard let data, data.count <= Self.storageLimit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        context?.setObject(object, forKeyedSubscript: "__localStorageData" as NSString)
    }

    func saveLocalStorageIfNeeded() {
        guard let url = storageURL, let ctx = context,
              ctx.objectForKeyedSubscript("__localStorageDirty")?.toBool() == true else { return }
        ctx.setObject(false, forKeyedSubscript: "__localStorageDirty" as NSString)
        guard let value = ctx.evaluateScript("JSON.stringify(globalThis.__localStorageData)"),
              value.isString, let data = value.toString()?.data(using: .utf8),
              data.count <= Self.storageLimit else { return }
        pendingWrite?.cancel()
        let write = DispatchWorkItem {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                Logger(subsystem: "org.openwallpaperengine.mac", category: "SceneScript")
                    .error("Unable to save this scene's local settings")
            }
        }
        pendingWrite = write
        Self.storageQueue.async(execute: write)
    }

    // Keep typed arrays inside JSCore. Copy their bytes synchronously, before
    // any further VM calls; never serialize per-frame geometry through JSON.
    func withModelVertices<T>(id: Int, stride: Int, _ body: (UnsafeRawBufferPointer) -> T?) -> T? {
        guard !contextDisabled, let ctx = context, stride == 8 || stride == 12,
              let model = ctx.objectForKeyedSubscript("__modelStreams")?.forProperty(String(id)),
              let buffer = model.forProperty("buffer"), buffer.isObject else { return nil }
        let ref = ctx.jsGlobalContextRef
        var error: JSValueRef?
        guard JSValueGetTypedArrayType(ref, buffer.jsValueRef, &error) == kJSTypedArrayTypeFloat32Array,
              error == nil, let obj = JSValueToObject(ref, buffer.jsValueRef, &error), error == nil,
              JSObjectGetTypedArrayByteOffset(ref, obj, &error) == 0, error == nil else { return nil }
        let bytes = JSObjectGetTypedArrayByteLength(ref, obj, &error)
        guard error == nil, bytes > 0, bytes <= 16 * 1024 * 1024,
              bytes.isMultiple(of: 3 * stride * MemoryLayout<Float>.stride),
              let ptr = JSObjectGetTypedArrayBytesPtr(ref, obj, &error), error == nil else { return nil }
        return body(UnsafeRawBufferPointer(start: ptr, count: bytes))
    }

    // A null property key denotes a visibility write. Keep material names
    // (including "visible") independent from the script effect's own flag.
    func drainEffectWrites() -> [(Int, Int, String?, Double)] {
        guard let queue = context?.objectForKeyedSubscript("__effectWrites"),
              let count = queue.forProperty("length")?.toInt32(), count > 0 else { return [] }
        guard count <= 4096 else {
            queue.setValue(0, forProperty: "length")
            return []
        }
        defer { queue.setValue(0, forProperty: "length") }
        return (queue.toArray() ?? []).compactMap { item in
            guard let fields = item as? [Any], fields.count == 4,
                  let id = fields[0] as? Int, let effect = fields[1] as? Int,
                  fields[2] is String || fields[2] is NSNull,
                  let number = fields[3] as? Double,
                  number.isFinite else { return nil }
            return (id, effect, fields[2] as? String, number)
        }
    }

    func drainPassWrites() -> [(Int, Int, Int, String, WESceneSettingValue)] {
        guard let queue = context?.objectForKeyedSubscript("__passWrites"),
              let count = queue.forProperty("length")?.toInt32(), count > 0 else { return [] }
        defer { queue.setValue(0, forProperty: "length") }
        guard count <= 4096 else { return [] }
        return (queue.toArray() ?? []).compactMap { item in
            guard let parts = item as? [Any], parts.count == 5,
                  let id = parts[0] as? Int, let index = parts[1] as? Int,
                  let pass = parts[2] as? Int, let key = parts[3] as? String, key.utf8.count <= 256,
                  let values = parts[4] as? [Double], (1...4).contains(values.count),
                  values.allSatisfy({ Float($0).isFinite }) else { return nil }
            let value: WESceneSettingValue = values.count == 1
                ? .double(values[0]) : .string(values.map { String($0) }.joined(separator: " "))
            return (id, index, pass, key, value)
        }
    }

    func drainStructuralChanges() -> SceneScriptStructuralState {
        guard !contextDisabled, let ctx = context else {
            return SceneScriptStructuralState(createdLayers: [], destroyedLayerIDs: [], orderedLayerIDs: [])
        }
        let result: JSValue?
        if let drainStructuralEventsFunction {
            result = drainStructuralEventsFunction.call(withArguments: [])
        } else {
            result = ctx.evaluateScript("(\(Self.drainStructuralEventsSource))()")
        }
        guard let result, !result.isNull, !result.isUndefined,
              let json = result.toString(),
              !json.isEmpty,
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SceneScriptStructuralState(createdLayers: [], destroyedLayerIDs: [], orderedLayerIDs: [])
        }
        let rawEvents = root["events"] as? [[String: Any]] ?? []
        let rawOrder = root["order"] as? [Any] ?? []
        var parents: [Int: Int] = [:]
        var created: [SceneScriptDynamicLayerCreation] = []
        var destroyed = Set<Int>()
        for event in rawEvents {
            guard let type = event["type"] as? String else { continue }
            let id = (event["id"] as? NSNumber)?.intValue ?? (event["id"] as? Int) ?? -1
            guard id >= 0 else { continue }
            switch type {
            case "createLayer":
                let asset = event["asset"] as? String ?? ""
                let name = event["name"] as? String ?? ""
                let workshopId = event["workshopId"] as? String ?? ""
                let rawCreatorId = (event["creatorId"] as? NSNumber)?.intValue ?? (event["creatorId"] as? Int) ?? -1
                let creatorId = rawCreatorId >= 0 ? rawCreatorId : nil
                func vec3(_ key: String, fallback: SIMD3<Float>) -> SIMD3<Float> {
                    guard let arr = event[key] as? [Any], arr.count >= 3,
                          let x = Self.finiteDouble(arr[0]),
                          let y = Self.finiteDouble(arr[1]),
                          let z = Self.finiteDouble(arr[2]) else {
                        return fallback
                    }
                    return SIMD3<Float>(Float(x), Float(y), Float(z))
                }
                func vec2(_ key: String, fallback: SIMD2<Float>) -> SIMD2<Float> {
                    guard let arr = event[key] as? [Any], arr.count >= 2,
                          let x = Self.finiteDouble(arr[0]),
                          let y = Self.finiteDouble(arr[1]) else {
                        return fallback
                    }
                    return SIMD2<Float>(Float(x), Float(y))
                }
                let anglesDeg = vec3("angles", fallback: .zero)
                let degToRad = Float.pi / 180.0
                let alpha = event["alpha"].flatMap(Self.finiteDouble).map(Float.init) ?? 1.0
                let visible = (event["visible"] as? Bool) ?? true
                let alignment = event["alignment"] as? String ?? ""
                created.append(SceneScriptDynamicLayerCreation(
                    id: id,
                    asset: asset,
                    name: name,
                    workshopId: workshopId,
                    creatorId: creatorId,
                    origin: vec3("origin", fallback: .zero),
                    scale: vec3("scale", fallback: .one),
                    anglesRadians: anglesDeg * degToRad,
                    alpha: alpha,
                    color: vec3("color", fallback: .one),
                    visible: visible,
                    alignment: alignment,
                    parallaxDepth: vec2("parallaxDepth", fallback: .zero),
                    meshStride: event["meshStride"] as? Int ?? 0,
                    text: event["text"] as? String,
                    font: event["font"] as? String ?? "",
                    pointSize: (event["pointSize"] as? NSNumber)?.doubleValue ?? 32
                ))
            case "parent":
                parents[id] = event["parent"] as? Int ?? -1
            case "destroyLayer":
                destroyed.insert(id)
            default:
                break
            }
        }
        let orderedIDs = rawOrder.compactMap { item -> Int? in
            if let num = item as? NSNumber { return num.intValue }
            return item as? Int
        }.filter { $0 >= 0 }
        return SceneScriptStructuralState(
            createdLayers: created,
            destroyedLayerIDs: destroyed,
            orderedLayerIDs: orderedIDs, parents: parents
        )
    }

    private static func vectorValueFunctionSource(
        componentNames: [String]
    ) -> String {
        let expression = componentNames.map { "Number(v.\($0))" }
            .joined(separator: ",")
        return """
        (function(handle) {
          var l=globalThis.__layers[handle];
          if(!l||!l._value)return null;
          var v=l._value();
          return v==null?null:[\(expression)];
        })
        """
    }

    private static let preparedTickReadbackSource = """
    (function() {
      var timing = {time: 0, dt: 0, fps: 60};
      var exceptionPhase = 'none';
      var acknowledgedMutations = {};
      var NativeFloat64Array = globalThis.Float64Array;
      function finiteNumber(value) {
        return value === value && value !== Infinity && value !== -Infinity;
      }
      function sameNumber(lhs, rhs) {
        return lhs === rhs && (lhs !== 0 || 1 / lhs === 1 / rhs);
      }
      function acknowledge(layer, property, value, enabled) {
        if (!enabled || !layer || !layer.thisLayer || !property) return;
        var id = Number(layer.thisLayer.id);
        if (!finiteNumber(id) || id < 0) return;
        var snapshot;
        if (property === 'origin' || property === 'scale'
            || property === 'angles' || property === 'color') {
          if (!value || value.length < 3
              || !finiteNumber(value[0]) || !finiteNumber(value[1])
              || !finiteNumber(value[2])) return;
          snapshot = [value[0], value[1], value[2]];
        } else if (property === 'visible') {
          snapshot = Boolean(value);
        } else if (property === 'alpha') {
          if (!finiteNumber(value)) return;
          snapshot = value;
        } else {
          return;
        }
        var key = String(id);
        var values = acknowledgedMutations[key];
        if (!values) values = acknowledgedMutations[key] = {};
        values[property] = snapshot;
      }
      function applyTiming() {
        globalThis.__sceneCtx = globalThis.__sceneCtx || {};
        globalThis.__sceneCtx.time = timing.time;
        globalThis.__sceneCtx.dt = timing.dt;
        globalThis.__sceneCtx.fps = timing.fps;
      }
      function tick(handle) {
        exceptionPhase = 'timing';
        applyTiming();
        var layer = globalThis.__layers[handle];
        exceptionPhase = 'tick';
        if (layer && layer._tick) layer._tick();
        exceptionPhase = 'readback';
        return layer;
      }
      function vector(handle, names, property, acknowledgeMutation) {
        var layer = tick(handle);
        if (!layer || !layer._value) return null;
        var value = layer._value();
        if (value == null) return null;
        var result = [];
        for (var i = 0; i < names.length; ++i) {
          result.push(Number(value[names[i]]));
        }
        acknowledge(layer, property, result, acknowledgeMutation);
        return result;
      }
      function scalar(handle, property, acknowledgeMutation, convert) {
        var layer = tick(handle);
        var value = convert(layer._value());
        acknowledge(layer, property, value, acknowledgeMutation);
        return value;
      }
      function reusableBatchVector(
        handle, property, acknowledgeMutation, scratch
      ) {
        var layer = tick(handle);
        if (!layer || !layer._value) return null;
        var value = layer._value();
        if (value == null) return null;
        scratch[0] = Number(value.x);
        scratch[1] = Number(value.y);
        scratch[2] = Number(value.z);
        acknowledge(layer, property, scratch, acknowledgeMutation);
        return scratch;
      }
      function drainMutations() {
        var acknowledged = acknowledgedMutations;
        acknowledgedMutations = {};
        var result = {};
        var layers = globalThis.__sceneLayersById || {};
        var indexed = globalThis.__indexedSceneScriptMutationDrainEnabled;
        var dirtyLayerIds = globalThis.__dirtySceneLayerIds || [];
        var layerIds = indexed
          ? dirtyLayerIds.splice(0, dirtyLayerIds.length)
          : Object.keys(layers);
        layerIds.forEach(function(key){
          var layer = layers[key];
          var dirty = layer && layer.__dirtyFields;
          if (!dirty || Object.keys(dirty).length === 0) {
            if (indexed && dirty) dirty.__queuedForDrain = false;
            return;
          }
          var values = {};
          var captured = acknowledged[key];
          ['origin', 'scale', 'angles', 'color'].forEach(function(name){
            if (!dirty[name]) return;
            var value = layer[name] || {};
            var current = [
              Number(value.x), Number(value.y), Number(value.z)
            ];
            var previous = captured && captured[name];
            if (!previous || !sameNumber(current[0], previous[0])
                || !sameNumber(current[1], previous[1])
                || !sameNumber(current[2], previous[2])) {
              values[name] = current;
            }
          });
          if (dirty.visible) {
            var visible = Boolean(layer.visible);
            if (!captured || captured.visible !== visible) {
              values.visible = visible;
            }
          }
          if (dirty.alpha) {
            var alpha = Number(layer.alpha);
            if (!captured || !sameNumber(captured.alpha, alpha)) {
              values.alpha = alpha;
            }
          }
          if (dirty.alignment) {
            values.alignment = String(layer.alignment || '');
          }
          if (dirty.parallaxDepth) {
            var pd = layer.parallaxDepth || {};
            values.parallaxDepth = [Number(pd.x || 0), Number(pd.y || 0)];
          }
          Object.keys(dirty).forEach(function(name){ delete dirty[name]; });
          if (indexed) dirty.__queuedForDrain = false;
          if (Object.keys(values).length !== 0) result[key] = values;
        });
        return JSON.stringify(result);
      }
      function makePropertyBatch(
        handles, properties, acknowledgeMutation, reuseVectorScratch
      ) {
        if (!handles || !properties || handles.length !== properties.length) {
          return null;
        }
        var output = new NativeFloat64Array(3 + handles.length * 3);
        // Internal-only scratch. Each result is copied into output before the
        // next script runs, and acknowledge() snapshots its own array.
        var vectorScratch = [0, 0, 0];
        var failure = null;
        function fail(index, error) {
          var phase = exceptionPhase === 'timing' ? 1
            : exceptionPhase === 'tick' ? 2 : 3;
          output[0] = phase;
          output[1] = index;
          failure = error;
        }
        return {
          run: function(time, dt, fps) {
            for (var clear = 0; clear < output.length; ++clear) {
              output[clear] = NaN;
            }
            output[0] = 0;
            output[1] = -1;
            output[2] = 0;
            failure = null;
            timing.time = time;
            timing.dt = dt;
            timing.fps = fps;
            exceptionPhase = 'timing';
            try {
              applyTiming();
              output[2] = 1;
            } catch (error) {
              fail(0, error);
              return output;
            }
            for (var i = 0; i < handles.length; ++i) {
              var offset = 3 + i * 3;
              var property = properties[i];
              try {
                var value;
                if (property === 'origin' || property === 'scale'
                    || property === 'angles' || property === 'color') {
                  value = reuseVectorScratch
                    ? reusableBatchVector(
                        handles[i], property, acknowledgeMutation,
                        vectorScratch
                      )
                    : vector(
                        handles[i], ['x', 'y', 'z'], property,
                        acknowledgeMutation
                      );
                  if (value != null) {
                    output[offset] = value[0];
                    output[offset + 1] = value[1];
                    output[offset + 2] = value[2];
                  }
                } else if (property === 'visible') {
                  value = scalar(
                    handles[i], property, acknowledgeMutation, Boolean
                  );
                  output[offset] = value ? 1 : 0;
                } else if (property === 'alpha') {
                  output[offset] = scalar(
                    handles[i], property, acknowledgeMutation, Number
                  );
                }
              } catch (error) {
                fail(i, error);
                return output;
              }
            }
            return output;
          },
          takeFailure: function() {
            var result = failure;
            failure = null;
            return result;
          }
        };
      }
      function makeTextBatch(handles) {
        if (!handles || handles.length === 0) return null;
        var output = new Array(3 + handles.length);
        var failure = null;
        function fail(index, error) {
          var phase = exceptionPhase === 'timing' ? 1
            : exceptionPhase === 'tick' ? 2 : 3;
          output[0] = phase;
          output[1] = index;
          failure = error;
        }
        return {
          run: function(time, dt, fps) {
            output[0] = 0;
            output[1] = -1;
            output[2] = 0;
            for (var clear = 3; clear < output.length; ++clear) {
              output[clear] = '';
            }
            failure = null;
            timing.time = time;
            timing.dt = dt;
            timing.fps = fps;
            for (var i = 0; i < handles.length; ++i) {
              try {
                exceptionPhase = 'timing';
                applyTiming();
                output[2] = 1;
                var layer = globalThis.__layers[handles[i]];
                exceptionPhase = 'tick';
                if (layer && layer._tick) layer._tick();
                exceptionPhase = 'readback';
                output[3 + i] = layer
                  ? String(layer.thisLayer.text)
                  : '';
              } catch (error) {
                fail(i, error);
                return output;
              }
            }
            return output;
          },
          takeFailure: function() {
            var result = failure;
            failure = null;
            return result;
          }
        };
      }
      return {
        prepare: function(time, dt, fps) {
          timing.time = time;
          timing.dt = dt;
          timing.fps = fps;
          applyTiming();
        },
        reset: applyTiming,
        tick: function(handle) { tick(handle); },
        text: function(handle) {
          var layer = tick(handle);
          return layer ? String(layer.thisLayer.text) : '';
        },
        boolValue: function(handle, property, acknowledgeMutation) {
          return scalar(
            handle, property, acknowledgeMutation, Boolean
          );
        },
        numberValue: function(handle, property, acknowledgeMutation) {
          return scalar(
            handle, property, acknowledgeMutation, Number
          );
        },
        stringValue: function(handle) {
          return String(tick(handle)._value());
        },
        vec2Value: function(handle, property, acknowledgeMutation) {
          return vector(
            handle, ['x', 'y'], property, acknowledgeMutation
          );
        },
        vec3Value: function(handle, property, acknowledgeMutation) {
          return vector(
            handle, ['x', 'y', 'z'], property, acknowledgeMutation
          );
        },
        vec4Value: function(handle, property, acknowledgeMutation) {
          return vector(
            handle, ['x', 'y', 'z', 'w'], property, acknowledgeMutation
          );
        },
        exceptionPhase: function() { return exceptionPhase; },
        drainMutations: drainMutations,
        makePropertyBatch: makePropertyBatch,
        makeTextBatch: makeTextBatch
      };
    })()
    """

    private static let drainHostActionsSource = """
    (function(){
      var actions=globalThis.__hostActions||[];
      globalThis.__hostActions=[];
      return actions;
    })
    """

    private static let drainStructuralEventsSource = #"""
    (function(){
      var events = globalThis.__sceneStructuralEvents;
      if (!events || events.length === 0) return null;
      globalThis.__sceneStructuralEvents = [];
      var order = (globalThis.__sceneLayerOrder || []).map(function(layer){
        return Number(layer && layer.id);
      });
      return JSON.stringify({events: events, order: order});
    })
    """#

    private static let drainLayerMutationsSource = #"""
    (function(){
      var result = {};
      var layers = globalThis.__sceneLayersById || {};
      var indexed = globalThis.__indexedSceneScriptMutationDrainEnabled;
      var dirtyLayerIds = globalThis.__dirtySceneLayerIds || [];
      var layerIds = indexed
        ? dirtyLayerIds.splice(0, dirtyLayerIds.length)
        : Object.keys(layers);
      layerIds.forEach(function(key){
        var layer = layers[key];
        var dirty = layer && layer.__dirtyFields;
        if (!dirty || Object.keys(dirty).length === 0) {
          if (indexed && dirty) dirty.__queuedForDrain = false;
          return;
        }
        var values = {};
        ['origin', 'scale', 'angles', 'color'].forEach(function(name){
          if (!dirty[name]) return;
          var value = layer[name] || {};
          values[name] = [Number(value.x), Number(value.y), Number(value.z)];
        });
        if (dirty.visible) values.visible = Boolean(layer.visible);
        if (dirty.alpha) values.alpha = Number(layer.alpha);
        if (dirty.alignment) values.alignment = String(layer.alignment || '');
        if (dirty.parallaxDepth) {
          var pd = layer.parallaxDepth || {};
          values.parallaxDepth = [Number(pd.x || 0), Number(pd.y || 0)];
        }
        Object.keys(dirty).forEach(function(name){ delete dirty[name]; });
        if (indexed) dirty.__queuedForDrain = false;
        result[key] = values;
      });
      return JSON.stringify(result);
    })
    """#

    private static func finiteVectorComponents(
        _ value: JSValue?,
        count: Int
    ) -> [Double]? {
        guard let value, !value.isNull, !value.isUndefined else { return nil }
        var result: [Double] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let component = value.atIndex(index)?.toDouble() ?? .nan
            guard component.isFinite else { return nil }
            result.append(component)
        }
        return result
    }

    private static func finiteDouble(_ value: Any) -> Double? {
        let number: Double?
        if let value = value as? Double {
            number = value
        } else if let value = value as? NSNumber {
            number = value.doubleValue
        } else if let value = value as? String {
            number = Double(value)
        } else {
            number = nil
        }
        guard let number, number.isFinite else { return nil }
        return number
    }

    private static func sceneSettingValue(
        _ value: Any,
        for property: WESceneScriptedProperty
    ) -> WESceneSettingValue? {
        switch property {
        case .origin, .scale, .angles, .color:
            guard let values = value as? [Any], values.count >= 3,
                  let x = finiteDouble(values[0]),
                  let y = finiteDouble(values[1]),
                  let z = finiteDouble(values[2]) else {
                return nil
            }
            let internalComponents = internalVectorComponents(
                x: x,
                y: y,
                z: z,
                for: property
            )
            // Host-side runtime state consumes vectors numerically. The JS
            // layer registry remains the source of truth for script-visible
            // mutations, so avoid a Swift string round trip here.
            return .array(
                internalComponents.map(WESceneSettingValue.double)
            )
        case .visible:
            if let value = value as? Bool {
                return .bool(value)
            }
            if let value = finiteDouble(value) {
                return .bool(value != 0)
            }
            return nil
        case .alpha:
            guard let value = finiteDouble(value) else { return nil }
            return .double(value)
        }
    }

    /// Scene files store layer Euler angles in radians, while the official
    /// SceneScript API exposes `ILayer.angles` in degrees.
    private static func scriptLayerSeed(
        from seed: [String: Any]
    ) -> [String: Any] {
        var converted = seed
        if let angles = seed["angles"],
           let degrees = convertedAngleValue(
                angles,
                multiplier: 180.0 / Double.pi
           ) {
            converted["angles"] = degrees
        }
        return converted
    }

    private static func scriptInitialValue(
        _ value: Any,
        for property: WESceneScriptedProperty
    ) -> Any {
        guard property == .angles else { return value }
        return convertedAngleValue(
            value,
            multiplier: 180.0 / Double.pi
        ) ?? value
    }

    private static func convertedAngleValue(
        _ value: Any,
        multiplier: Double
    ) -> Any? {
        if let values = value as? [Any] {
            let converted = values.compactMap(finiteDouble)
            guard converted.count == values.count else { return nil }
            return converted.map { $0 * multiplier }
        }
        if let values = value as? NSDictionary {
            guard let x = finiteDouble(values["x"] as Any),
                  let y = finiteDouble(values["y"] as Any),
                  let z = finiteDouble(values["z"] as Any) else {
                return nil
            }
            return [
                "x": x * multiplier,
                "y": y * multiplier,
                "z": z * multiplier,
            ]
        }
        if let value = value as? String {
            let components = value.split(whereSeparator: \.isWhitespace)
            let converted = components.compactMap { Double($0) }
            guard converted.count == components.count else { return nil }
            return converted.map { String($0 * multiplier) }
                .joined(separator: " ")
        }
        return finiteDouble(value).map { $0 * multiplier }
    }

    private static func internalVectorComponents(
        x: Double,
        y: Double,
        z: Double,
        for property: WESceneScriptedProperty
    ) -> [Double] {
        let multiplier = property == .angles ? Double.pi / 180.0 : 1.0
        return [x * multiplier, y * multiplier, z * multiplier]
    }

    /// Updates every registered SceneScript AudioBuffers object in place.
    /// The current capture path is mono, so left and right receive the same
    /// spectrum and `average` remains identical to the shader-visible data.
    func setAudioSpectrum(_ spectrum: WEAudioSpectrumData) {
        guard !contextDisabled, let ctx = context else { return }
        ensureLayerRegistry()

        if Self.directSceneAudioBufferUpdateEnabled,
           updateAudioBuffersDirectly(spectrum, in: ctx) {
            #if DEBUG
            directAudioBufferUpdateCount += 1
            #endif
            return
        }

        setAudioSpectrumUsingLegacyBridge(spectrum, in: ctx)
    }

    private func setAudioSpectrumUsingLegacyBridge(
        _ spectrum: WEAudioSpectrumData,
        in ctx: JSContext
    ) {

        ctx.setObject(
            spectrum.audio16.map { Double($0) },
            forKeyedSubscript: "__audioSeed16" as NSString
        )
        ctx.setObject(
            spectrum.audio32.map { Double($0) },
            forKeyedSubscript: "__audioSeed32" as NSString
        )
        ctx.setObject(
            spectrum.audio64.map { Double($0) },
            forKeyedSubscript: "__audioSeed64" as NSString
        )
        setAudioBuffersFunction?.call(withArguments: [])
        ctx.setObject(nil, forKeyedSubscript: "__audioSeed16" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__audioSeed32" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__audioSeed64" as NSString)
    }

    private func updateAudioBuffersDirectly(
        _ spectrum: WEAudioSpectrumData,
        in ctx: JSContext
    ) -> Bool {
        if directAudioBufferPlan == nil, !didAttemptDirectAudioBufferPlan {
            didAttemptDirectAudioBufferPlan = true
            directAudioBufferPlan = makeDirectAudioBufferPlan(in: ctx)
        }
        guard let plan = directAudioBufferPlan else { return false }

        lastException = nil
        guard plan.guardFunction.call(withArguments: [])?.toBool() == true,
              lastException == nil else {
            return false
        }

        for target in plan.targets {
            let values: [Float]
            switch target.resolution {
            case 16: values = spectrum.audio16
            case 32: values = spectrum.audio32
            case 64: values = spectrum.audio64
            default: return false
            }
            guard Self.writeAudioValuesDirectly(
                values,
                to: target.array,
                expectedCount: target.resolution,
                in: ctx
            ) else {
                return false
            }
        }
        return true
    }

    private func makeDirectAudioBufferPlan(
        in ctx: JSContext
    ) -> DirectAudioBufferPlan? {
        lastException = nil
        guard let register = originalRegisterAudioBuffersFunction,
              let setter = originalSetAudioBuffersFunction,
              let registry = originalAudioBufferRegistry,
              let number = originalNumberFunction,
              let finite = originalIsFiniteFunction,
              let typedArray = originalFloat32ArrayFunction,
              let prerequisite = directAudioBufferPrerequisiteFunction,
              let makeSnapshot = makeDirectAudioBufferSnapshotFunction,
              let makeGuard = makeDirectAudioBufferGuardFunction,
              prerequisite.call(withArguments: [])?.toBool() == true,
              lastException == nil else {
            return nil
        }

        var arguments: [Any] = [
            register, setter, registry, number, finite, typedArray,
        ]
        var targets: [DirectAudioBufferTarget] = []
        targets.reserveCapacity(9)

        for resolution in [16, 32, 64] {
            guard let snapshot = makeSnapshot.call(
                withArguments: [resolution]
            ), !snapshot.isNull, !snapshot.isUndefined,
                  let buffers = snapshot.atIndex(0),
                  let left = snapshot.atIndex(1),
                  let right = snapshot.atIndex(2),
                  let average = snapshot.atIndex(3),
                  Self.isDirectAudioBufferArray(
                    left,
                    expectedCount: resolution,
                    in: ctx
                  ),
                  Self.isDirectAudioBufferArray(
                    right,
                    expectedCount: resolution,
                    in: ctx
                  ),
                  Self.isDirectAudioBufferArray(
                    average,
                    expectedCount: resolution,
                    in: ctx
                  ), lastException == nil else {
                return nil
            }
            arguments.append(contentsOf: [buffers, left, right, average])
            targets.append(DirectAudioBufferTarget(
                resolution: resolution,
                array: left
            ))
            targets.append(DirectAudioBufferTarget(
                resolution: resolution,
                array: right
            ))
            targets.append(DirectAudioBufferTarget(
                resolution: resolution,
                array: average
            ))
        }

        guard let guardFunction = makeGuard.call(withArguments: arguments),
              lastException == nil,
              guardFunction.call(withArguments: [])?.toBool() == true,
              lastException == nil else {
            return nil
        }
        return DirectAudioBufferPlan(
            guardFunction: guardFunction,
            targets: targets
        )
    }

    private static func writeAudioValuesDirectly(
        _ values: [Float],
        to array: JSValue,
        expectedCount: Int,
        in ctx: JSContext
    ) -> Bool {
        let contextRef = ctx.jsGlobalContextRef
        var exception: JSValueRef?
        guard let object = JSValueToObject(
            contextRef,
            array.jsValueRef,
            &exception
        ), exception == nil,
              JSObjectGetTypedArrayLength(
                contextRef,
                object,
                &exception
              ) == expectedCount,
              exception == nil,
              let bytes = JSObjectGetTypedArrayBytesPtr(
                contextRef,
                object,
                &exception
              ), exception == nil else {
            return false
        }

        // Apple's JSC contract makes `bytes` temporary until the next JSC API
        // call. Perform the complete write now, before touching JSC again.
        let destination = bytes.assumingMemoryBound(to: Float.self)
        for index in 0..<expectedCount {
            let value = index < values.count ? values[index] : 0
            destination[index] = value.isFinite && value != 0 ? value : 0
        }
        return true
    }

    private static func isDirectAudioBufferArray(
        _ array: JSValue,
        expectedCount: Int,
        in ctx: JSContext
    ) -> Bool {
        let contextRef = ctx.jsGlobalContextRef
        var exception: JSValueRef?
        guard let object = JSValueToObject(
            contextRef,
            array.jsValueRef,
            &exception
        ), exception == nil else {
            return false
        }
        return JSObjectGetTypedArrayLength(
            contextRef,
            object,
            &exception
        ) == expectedCount && exception == nil
    }

    var hasUninitializedLayers: Bool {
        layerInitialized.values.contains(false)
    }

    func hasUninitializedLayer(_ handle: ScriptLayerHandle) -> Bool {
        guard handle != kInvalidLayerHandle, activeHandles.contains(handle) else {
            return false
        }
        return layerInitialized[handle] == false
    }

    /// Runs a layer script's `_init` hook at most once without immediately
    /// executing `_tick`. Used to complete all scene `init()` hooks before any
    /// first-frame `update()` reads cross-script `shared` state.
    func initializeLayerIfNeeded(
        handle: ScriptLayerHandle,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) {
        guard !contextDisabled, context != nil else { return }
        guard handle != kInvalidLayerHandle, activeHandles.contains(handle) else { return }
        guard layerInitialized[handle] == false else { return }

        let usePreparedTick = Self.fusedSceneScriptTickReadbackEnabled
            && tickPreparedLayerFunction != nil
            && resetSceneTimingFunction != nil
            && prepareSceneTiming(
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
        if usePreparedTick {
            resetSceneTimingFunction?.call(withArguments: [])
        } else {
            updateSceneContextFunction?.call(
                withArguments: [time, deltaTime, fps]
            )
        }

        lastException = nil
        initLayerFunction?.call(withArguments: [handle])
        if let exc = lastException {
            report(.scriptInit, handle: handle, exception: exc)
            logger.warning("[ScriptTextError] phase=\"init\" handle=\(handle) error=\"\(exc, privacy: .private)\"")
        }
        layerInitialized[handle] = true
    }

    /// Advances a layer by one tick. Calls _init on first tick, then _tick
    /// on subsequent ticks.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Scripting/ScriptEngine.cpp:352-395
    ///
    /// - Parameters:
    ///   - handle: The layer handle returned by `createLayerScript`.
    ///   - time: Current scene elapsed time in seconds.
    ///   - deltaTime: Delta time since last tick in seconds.
    ///   - fps: Measured scene frames per second.
    public func tickLayer(
        handle: ScriptLayerHandle,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) {
        guard !contextDisabled, context != nil else { return }
        guard handle != kInvalidLayerHandle else { return }
        guard activeHandles.contains(handle) else { return }

        let usePreparedTick = Self.fusedSceneScriptTickReadbackEnabled
            && tickPreparedLayerFunction != nil
            && resetSceneTimingFunction != nil
            && prepareSceneTiming(
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )

        if !usePreparedTick {
            // Same-binary control and conservative fallback preserve the old
            // per-layer timing bridge exactly.
            updateSceneContextFunction?.call(
                withArguments: [time, deltaTime, fps]
            )
        }

        // Call _init on first tick, then _tick on subsequent ticks.
        // Mirrors linux ref tickLayer logic with m_layerInitialized map.
        let initialized = layerInitialized[handle] ?? true
        if !initialized {
            if usePreparedTick {
                // A previous layer may have mutated the script-visible timing
                // object. Reset before init, but not between init and tick.
                resetSceneTimingFunction?.call(withArguments: [])
            }
            lastException = nil
            initLayerFunction?.call(withArguments: [handle])
            if let exc = lastException {
                report(.scriptInit, handle: handle, exception: exc)
                logger.warning("[ScriptTextError] phase=\"init\" handle=\(handle) error=\"\(exc, privacy: .private)\"")
            }
            layerInitialized[handle] = true
        }

        // Call _tick (which wraps the user's update() function).
        lastException = nil
        if usePreparedTick && initialized {
            tickPreparedLayerFunction?.call(withArguments: [handle])
        } else {
            // The first tick intentionally follows init without another timing
            // reset, matching the legacy call ordering.
            tickLayerFunction?.call(withArguments: [handle])
        }
        if let exc = lastException {
            if usePreparedTick && fusedExceptionPhase() == "timing" {
                tickInitializedLayerUsingLegacyBridge(
                    handle: handle,
                    time: time,
                    deltaTime: deltaTime,
                    fps: fps
                )
            } else {
                logTickException(exc, handle: handle)
            }
        }
    }

    private func shouldReadBackAfterFusedException(
        _ exception: String,
        handle: ScriptLayerHandle,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> Bool {
        switch fusedExceptionPhase() {
        case "tick":
            logTickException(exception, handle: handle)
            return true
        case "timing":
            tickInitializedLayerUsingLegacyBridge(
                handle: handle,
                time: time,
                deltaTime: deltaTime,
                fps: fps
            )
            return true
        default:
            report(.scriptRead, handle: handle, exception: exception)
            // The tick completed and the readback itself threw. Retrying here
            // would execute an author-visible `_value()` side effect twice.
            return false
        }
    }

    private func fusedExceptionPhase() -> String {
        fusedExceptionPhaseFunction?.call(withArguments: [])?.toString()
            ?? "unknown"
    }

    private func tickInitializedLayerUsingLegacyBridge(
        handle: ScriptLayerHandle,
        time: Double,
        deltaTime: Double,
        fps: Double
    ) {
        updateSceneContextFunction?.call(
            withArguments: [time, deltaTime, fps]
        )
        lastException = nil
        tickLayerFunction?.call(withArguments: [handle])
        if let exception = lastException {
            logTickException(exception, handle: handle)
        }
    }

    private func prepareSceneTiming(
        time: Double,
        deltaTime: Double,
        fps: Double
    ) -> Bool {
        guard Self.fusedSceneScriptTickReadbackEnabled,
              let prepareSceneTimingFunction else {
            return false
        }
        if let preparedSceneTiming,
           preparedSceneTiming.time == time,
           preparedSceneTiming.dt == deltaTime,
           preparedSceneTiming.fps == fps {
            return true
        }
        lastException = nil
        prepareSceneTimingFunction.call(
            withArguments: [time, deltaTime, fps]
        )
        guard lastException == nil else { return false }
        preparedSceneTiming = (time, deltaTime, fps)
        return true
    }

    private func logTickException(
        _ exception: String,
        handle: ScriptLayerHandle
    ) {
        report(.scriptTick, handle: handle, exception: exception)
        logger.warning("[ScriptTextError] phase=\"tick\" handle=\(handle) error=\"\(exception, privacy: .public)\"")
    }

    /// Reads the current `thisLayer.text` value for a layer.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Scripting/ScriptEngine.cpp:397-420
    ///
    /// - Parameter handle: The layer handle.
    /// - Returns: The current text string, or empty string if handle is invalid.
    public func layerText(handle: ScriptLayerHandle) -> String {
        guard !contextDisabled, context != nil else { return "" }
        guard handle != kInvalidLayerHandle else { return "" }
        guard activeHandles.contains(handle) else { return "" }

        let result = layerTextFunction?.call(withArguments: [handle])
        return result?.toString() ?? ""
    }

    // One VM-owned array, laid out per rig as 8 floats per joint
    // (xyz Euler, dirty, xyz translation, dirty), clip controls, then attachment matrices.
    // Per clip: blend, dirty, playback, rate, dirty, requested frame (-1 = no seek).
    private static let clipStride = 6
    private var boneTargets: [(id: Int, animator: WEPuppetAnimator)] = []
    private var boneBuffer: JSValue?
    private var boneLanes = 0
    private var needsPoseRefresh = false

    private static func laneCount(_ rig: WEPuppetAnimator) -> Int {
        8 * rig.boneCount + clipStride * rig.layerCount + 16 * rig.attachments.count
    }

    func configureScriptBones(_ targets: [(id: Int, animator: WEPuppetAnimator)]) {
        boneTargets = []
        boneBuffer = nil
        boneLanes = 0
        needsPoseRefresh = false
        guard !targets.isEmpty, let ctx = context, !contextDisabled else { return }
        let lanes = targets.reduce(0) { $0 + Self.laneCount($1.animator) }
        guard lanes > 0, lanes <= 8 * 1_048_576 else { return }
        let seeds: [[String: Any]] = targets.map {
            ["id": $0.id, "names": $0.animator.boneNames, "layers": $0.animator.layerCount,
             "layerNames": $0.animator.layerNames,
             "attachments": $0.animator.attachments.map(\.name)]
        }
        guard let install = ctx.evaluateScript(ScriptTransformer.installBoneBindings),
              let buffer = install.call(withArguments: [seeds, lanes, Self.clipStride]),
              buffer.isObject else { return }
        boneBuffer = buffer
        boneTargets = targets
        boneLanes = lanes
        needsPoseRefresh = targets.contains { $0.animator.layerCount > 0 || !$0.animator.attachments.isEmpty }
        withBoneLanes { rig, ptr in
            for i in 0..<rig.layerCount {
                let clip = ptr + 8 * rig.boneCount + Self.clipStride * i
                clip[0] = rig.layerBlend(i)
                clip[3] = rig.layerRate(i)
                clip[5] = -1
            }
            Self.exportPose(rig, ptr)
            Self.exportAttachments(rig, ptr)
        }
    }

    // JSCore's bytes are only valid until the next VM call. The body must be native.
    private func withBoneLanes(_ body: (WEPuppetAnimator, UnsafeMutablePointer<Float>) -> Void) {
        guard let buffer = boneBuffer, let ctx = context else { return }
        let ref = ctx.jsGlobalContextRef
        var exception: JSValueRef?
        guard let obj = JSValueToObject(ref, buffer.jsValueRef, &exception), exception == nil,
              JSObjectGetTypedArrayByteLength(ref, obj, &exception) == boneLanes * MemoryLayout<Float>.stride,
              exception == nil,
              let bytes = JSObjectGetTypedArrayBytesPtr(ref, obj, &exception), exception == nil else { return }
        var ptr = bytes.assumingMemoryBound(to: Float.self)
        for (_, rig) in boneTargets {
            body(rig, ptr)
            ptr += Self.laneCount(rig)
        }
    }

    private static func exportPose(_ rig: WEPuppetAnimator, _ ptr: UnsafeMutablePointer<Float>) {
        for i in 0..<rig.boneCount {
            let p = ptr + 8 * i
            let (angles, origin) = rig.localPose(i)
            p[0] = angles.x; p[1] = angles.y; p[2] = angles.z; p[3] = 0
            p[4] = origin.x; p[5] = origin.y; p[6] = origin.z; p[7] = 0
        }
    }

    private static func exportAttachments(_ rig: WEPuppetAnimator, _ ptr: UnsafeMutablePointer<Float>) {
        let start = ptr + 8 * rig.boneCount + clipStride * rig.layerCount
        for (i, attachment) in rig.attachments.enumerated() {
            guard var matrix = rig.attachmentTransform(attachment) else { continue }
            withUnsafeBytes(of: &matrix) { bytes in
                UnsafeMutableRawPointer(start + i * 16).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
        }
    }

    func prepareScriptBones(deltaTime: TimeInterval, overrides: [String: WESceneSettingValue]) {
        guard needsPoseRefresh else { return }
        withBoneLanes { rig, ptr in
            // Read the last composed pose, including script-only rigs without clips.
            Self.exportAttachments(rig, ptr)
            guard rig.layerCount > 0 else { return }
            for i in 0..<rig.layerCount {
                let clip = ptr + 8 * rig.boneCount + Self.clipStride * i
                switch clip[2] {
                case 1: rig.controlLayer(i, .play)
                case 2: rig.controlLayer(i, .pause)
                case 3: rig.controlLayer(i, .stop)
                case 4:
                    rig.controlLayer(i, .stop)
                    rig.controlLayer(i, .play)
                default: break
                }
                clip[2] = 0
                if clip[1] != 0 {
                    rig.setLayerBlend(i, clip[0])
                    clip[1] = 0
                }
                if clip[4] != 0 {
                    rig.setLayerRate(i, clip[3])
                    clip[4] = 0
                }
                if clip[5] >= 0 {
                    rig.seekLayer(i, frame: clip[5])
                    clip[5] = -1
                }
                clip[0] = rig.layerBlend(i, overrides: overrides)
                clip[3] = rig.layerRate(i, overrides: overrides)
            }
            rig.prepareScriptPose(deltaTime: deltaTime, overrides: overrides)
            Self.exportPose(rig, ptr)
        }
    }

    func applyScriptBones() {
        withBoneLanes { rig, ptr in
            for i in 0..<rig.boneCount {
                let p = ptr + i * 8
                if p[3] != 0 {
                    rig.setLocalBoneAngles(i, SIMD3(p[0], p[1], p[2]))
                    p[3] = 0
                }
                if p[7] != 0 {
                    rig.setLocalBoneOrigin(i, SIMD3(p[4], p[5], p[6]))
                    p[7] = 0
                }
            }
        }
    }

    func configureSceneLayers(
        _ layerSeeds: [[String: Any]],
        canvasSize: SIMD2<Float>
    ) {
        guard !contextDisabled, let ctx = context else { return }
        ensureLayerRegistry()
        updateCanvasSize(canvasSize, in: ctx)
        ctx.setObject(
            layerSeeds.map(Self.scriptLayerSeed(from:)),
            forKeyedSubscript: "__sceneLayerSeeds" as NSString
        )
        lastException = nil
        ctx.evaluateScript(
            "globalThis.__configureSceneLayers(globalThis.__sceneLayerSeeds || []);"
        )
        ctx.setObject(nil, forKeyedSubscript: "__sceneLayerSeeds" as NSString)
        if let exception = lastException {
            diagnostics?.record(.scriptHost, reason: .javascript(exception))
            logger.warning("[SceneScriptError] phase=\"configureSceneLayers\" error=\"\(exception, privacy: .public)\"")
        }
    }

    func setCursorState(
        worldPosition: SIMD3<Float>,
        screenPosition: SIMD3<Float>? = nil,
        leftDown: Bool? = nil
    ) {
        guard !contextDisabled, let ctx = context else { return }
        ensureLayerRegistry()
        ctx.setObject(
            Self.vectorSeed(worldPosition),
            forKeyedSubscript: "__cursorWorldSeed" as NSString
        )
        if let screenPosition {
            ctx.setObject(
                Self.vectorSeed(screenPosition),
                forKeyedSubscript: "__cursorScreenSeed" as NSString
            )
        } else {
            ctx.setObject(nil, forKeyedSubscript: "__cursorScreenSeed" as NSString)
        }
        if let leftDown {
            ctx.setObject(
                leftDown,
                forKeyedSubscript: "__cursorLeftDownSeed" as NSString
            )
        } else {
            ctx.setObject(nil, forKeyedSubscript: "__cursorLeftDownSeed" as NSString)
        }
        ctx.evaluateScript("""
        globalThis.__sceneCtx = globalThis.__sceneCtx || {};
        globalThis.__sceneCtx.cursorWorldPosition = globalThis.__cursorWorldSeed;
        if (globalThis.__cursorScreenSeed != null) {
          globalThis.__sceneCtx.cursorScreenPosition = globalThis.__cursorScreenSeed;
        }
        if (globalThis.__cursorLeftDownSeed != null) {
          globalThis.__sceneCtx.cursorLeftDown = Boolean(globalThis.__cursorLeftDownSeed);
        }
        """)
        ctx.setObject(nil, forKeyedSubscript: "__cursorWorldSeed" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__cursorScreenSeed" as NSString)
        ctx.setObject(nil, forKeyedSubscript: "__cursorLeftDownSeed" as NSString)
    }

    /// Destroys a layer, calling its _destroy hook if defined, then removing
    /// it from the __layers registry.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Scripting/ScriptEngine.cpp:422-450
    ///
    /// - Parameter handle: The layer handle to destroy.
    public func destroyLayer(handle: ScriptLayerHandle) {
        guard !contextDisabled, let ctx = context else { return }
        guard handle != kInvalidLayerHandle else { return }
        guard activeHandles.contains(handle) else { return }

        // Call _destroy hook if defined.
        lastException = nil
        let destroyScript = """
        (function() {
          var __l = globalThis.__layers[\(handle)];
          if (__l && __l._destroy) { __l._destroy(); }
          delete globalThis.__layers[\(handle)];
        })();
        """
        ctx.evaluateScript(destroyScript)
        if let exc = lastException {
            logger.warning("[ScriptTextError] phase=\"destroy\" handle=\(handle) error=\"\(exc, privacy: .private)\"")
        }

        layerInitialized.removeValue(forKey: handle)
        activeHandles.remove(handle)

        logger.info("[ScriptTextDiag] destroyed handle=\(handle)")
    }

    /// Destroys all active layer scripts. Called on scene unload.
    /// Mirrors linux ref pattern of iterating all active handles.
    public func destroyAllLayers() {
        let handles = activeHandles
        for handle in handles {
            destroyLayer(handle: handle)
        }
    }

    private func updateCanvasSize(_ size: SIMD2<Float>, in ctx: JSContext) {
        ctx.setObject(
            ["x": Double(size.x), "y": Double(size.y), "z": 0],
            forKeyedSubscript: "__canvasSizeSeed" as NSString
        )
        ctx.evaluateScript("""
        globalThis.__sceneCtx = globalThis.__sceneCtx || {};
        globalThis.__sceneCtx.canvasSize = globalThis.__canvasSizeSeed;
        """)
        ctx.setObject(nil, forKeyedSubscript: "__canvasSizeSeed" as NSString)
    }

    private static func vectorSeed(_ value: SIMD3<Float>) -> [String: Double] {
        ["x": Double(value.x), "y": Double(value.y), "z": Double(value.z)]
    }

    /// Same-binary A/B control. Production caches fixed readback/drain source;
    /// the launch argument restores per-call evaluateScript and NSArray bridge.
    private static let cachedSceneScriptReadbackEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableCachedSceneScriptReadback"
        )

    /// Same-binary A/B control for the steady-state timing + tick + readback
    /// fusion. The launch argument restores three separate host crossings.
    private static let fusedSceneScriptTickReadbackEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableFusedSceneScriptTickReadback"
        )

    /// Same-binary A/B control for the certified direct update of the stable
    /// SceneScript Float32Array audio buffers.
    private static let directSceneAudioBufferUpdateEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableDirectSceneAudioBufferUpdate"
        )

    /// Same-binary A/B control. The optimized runtime suppresses only an own
    /// property write whose exact value was already returned to the host.
    private static let sceneScriptOwnMutationAcknowledgementEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableSceneScriptOwnMutationAcknowledgement"
        )

    /// Same-binary A/B control for the steady-state ordered property-script
    /// batch. The launch argument restores one host crossing per property.
    private static let sceneScriptPropertyBatchEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableSceneScriptPropertyBatch"
        )

    /// Same-binary A/B control for ordered scripted-text tick/readback batching.
    /// The launch argument restores one host crossing per scripted text layer.
    private static let sceneScriptTextBatchEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableSceneScriptTextBatch"
        )

    /// Same-binary A/B control for the property-batch-only reusable Vec3
    /// readback scratch. Results are copied into the typed output before the
    /// scratch is reused; standalone/legacy readback remains unchanged.
    private static let reusableSceneScriptBatchVectorScratchEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableReusableSceneScriptBatchVectorScratch"
        )

    /// Same-binary A/B control for draining only layers whose tracked setters
    /// ran since the previous drain. Script execution and visible dirty-field
    /// lifetime remain unchanged.
    private static let indexedSceneScriptMutationDrainEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableIndexedSceneScriptMutationDrain"
        )

    /// Same-binary A/B control for exact-source property factories. Each call
    /// creates an isolated module closure; only JavaScriptCore code is shared.
    private static let cachedSceneScriptPropertyFactoriesEnabled =
        !ProcessInfo.processInfo.arguments.contains(
            "-disableCachedSceneScriptPropertyFactories"
        )

}
