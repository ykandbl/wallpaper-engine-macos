//
//  WESceneObject.swift
//  Wallpaper Engine for macOS
//
//  Represents a single object in a Wallpaper Engine scene. Objects
//  can be image layers, particles, sounds, or text. Each has an
//  optional effects array.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.4
//

import Foundation
import simd
import os.log

// MARK: - Puppet animation layer

/// One standard `scene.json.animationlayers` entry.
///
/// Scalar authoring values stay in `WESceneSettingValue` form so Wallpaper
/// Engine's recursive `{user,value}` envelopes round-trip without losing the
/// property binding. Runtime users resolve them against the current property
/// snapshot through the helpers below.
public struct WEPuppetAnimationLayer: Equatable, Sendable {
    public var id: Int
    public var name: String?
    public var animation: WESceneSettingValue
    public var rate: WESceneSettingValue
    public var visible: WESceneSettingValue
    public var blend: WESceneSettingValue
    public var additive: Bool
    public var blendIn: Bool
    public var blendOut: Bool
    public var blendTime: Float

    public init(
        id: Int = 0,
        name: String? = nil,
        animation: WESceneSettingValue = .int(0),
        rate: WESceneSettingValue = .double(1),
        visible: WESceneSettingValue = .bool(true),
        blend: WESceneSettingValue = .double(1),
        additive: Bool = false,
        blendIn: Bool = false,
        blendOut: Bool = false,
        blendTime: Float = 0.5
    ) {
        self.id = id
        self.name = name
        self.animation = animation
        self.rate = rate
        self.visible = visible
        self.blend = blend
        self.additive = additive
        self.blendIn = blendIn
        self.blendOut = blendOut
        self.blendTime = blendTime
    }

    public func resolvedAnimationID(
        overrides: [String: WESceneSettingValue] = [:]
    ) -> Int? {
        guard let value = animation
            .resolvingUserProperties(overrides)
            .resolvedDoubleValue,
              value.isFinite,
              value >= Double(Int.min), value <= Double(Int.max) else {
            return nil
        }
        return Int(value)
    }

    public func resolvedRate(
        overrides: [String: WESceneSettingValue] = [:]
    ) -> Float {
        let value = rate
            .resolvingUserProperties(overrides)
            .resolvedDoubleValue ?? 1
        return value.isFinite ? Float(value) : 1
    }

    public func resolvedVisible(
        overrides: [String: WESceneSettingValue] = [:]
    ) -> Bool {
        visible
            .resolvingUserProperties(overrides)
            .resolvedBoolValue ?? true
    }

    public func resolvedBlend(
        overrides: [String: WESceneSettingValue] = [:]
    ) -> Float {
        let value = blend
            .resolvingUserProperties(overrides)
            .resolvedDoubleValue ?? 1
        return value.isFinite ? min(max(Float(value), 0), 1) : 1
    }
}

extension WEPuppetAnimationLayer: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, animation, rate, visible, blend, additive
        case blendIn = "blendin"
        case blendOut = "blendout"
        case blendTime = "blendtime"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name)
        animation = try c.decodeIfPresent(WESceneSettingValue.self, forKey: .animation) ?? .int(0)
        rate = try c.decodeIfPresent(WESceneSettingValue.self, forKey: .rate) ?? .double(1)
        visible = try c.decodeIfPresent(WESceneSettingValue.self, forKey: .visible) ?? .bool(true)
        blend = try c.decodeIfPresent(WESceneSettingValue.self, forKey: .blend) ?? .double(1)
        additive = try c.decodeIfPresent(Bool.self, forKey: .additive) ?? false
        blendIn = try c.decodeIfPresent(Bool.self, forKey: .blendIn) ?? false
        blendOut = try c.decodeIfPresent(Bool.self, forKey: .blendOut) ?? false
        blendTime = try c.decodeIfPresent(Float.self, forKey: .blendTime) ?? 0.5
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(animation, forKey: .animation)
        try c.encode(rate, forKey: .rate)
        try c.encode(visible, forKey: .visible)
        try c.encode(blend, forKey: .blend)
        try c.encode(additive, forKey: .additive)
        try c.encode(blendIn, forKey: .blendIn)
        try c.encode(blendOut, forKey: .blendOut)
        try c.encode(blendTime, forKey: .blendTime)
    }
}

// MARK: - WESceneObject

public enum WESceneScriptedProperty: String, Equatable, Hashable, Sendable {
    case origin
    case scale
    case angles
    case visible
    case alpha
    case color
}

/// Preserves a standard scene-property script wrapper without flattening away
/// its source or user-bound script properties during JSON decoding.
public struct WEScenePropertyScript: Equatable, Sendable {
    public var source: String
    public var scriptProperties: [String: WESceneSettingValue]
    public var initialValue: WESceneSettingValue

    public init(
        source: String,
        scriptProperties: [String: WESceneSettingValue] = [:],
        initialValue: WESceneSettingValue
    ) {
        self.source = source
        self.scriptProperties = scriptProperties
        self.initialValue = initialValue
    }

    var encodedEnvelope: WESceneSettingValue {
        var envelope: [String: WESceneSettingValue] = [
            "script": .string(source),
            "value": initialValue,
        ]
        if !scriptProperties.isEmpty {
            envelope["scriptproperties"] = .object(scriptProperties)
        }
        return .object(envelope)
    }
}

extension WESceneSettingValue {
    var scenePropertyScript: WEScenePropertyScript? {
        guard case .object(let envelope) = self,
              case .string(let source)? = envelope["script"],
              !source.isEmpty else {
            return nil
        }
        let scriptProperties: [String: WESceneSettingValue]
        if case .object(let values)? = envelope["scriptproperties"] {
            scriptProperties = values
        } else {
            scriptProperties = [:]
        }
        return WEScenePropertyScript(
            source: source,
            scriptProperties: scriptProperties,
            initialValue: envelope["value"] ?? .null
        )
    }
}

public enum WEScenePropertyAnimationMode: String, Equatable, Sendable {
    case loop
    case mirror
    case single
}

public struct WEScenePropertyAnimationKeyframe: Equatable, Sendable {
    public let frame: Double
    public let value: Double

    public init(frame: Double, value: Double) {
        self.frame = frame
        self.value = value
    }
}

/// Typed view of a standard `{animation,value}` scene-property envelope.
/// The original envelope is retained so unsupported curve metadata still
/// round-trips while the runtime consumes the common numeric channels.
public struct WEScenePropertyAnimation: Equatable, Sendable {
    public let rawEnvelope: WESceneSettingValue
    public let initialValue: WESceneSettingValue
    public let name: String
    public let mode: WEScenePropertyAnimationMode
    public let fps: Double
    public let length: Double
    public let startPaused: Bool
    public let relative: Bool
    public let channels: [[WEScenePropertyAnimationKeyframe]]

    public init?(envelope rawEnvelope: WESceneSettingValue) {
        guard case .object(let envelope) = rawEnvelope,
              case .object(let animation)? = envelope["animation"] else {
            return nil
        }

        let options: [String: WESceneSettingValue]
        if case .object(let value)? = animation["options"] {
            options = value
        } else {
            options = [:]
        }

        var decodedChannels: [(
            index: Int,
            frames: [WEScenePropertyAnimationKeyframe]
        )] = []
        for (key, rawFrames) in animation where key.hasPrefix("c") {
            guard let index = Int(key.dropFirst()),
                  case .array(let frameValues) = rawFrames else {
                continue
            }
            let frames = frameValues.compactMap {
                rawFrame -> WEScenePropertyAnimationKeyframe? in
                guard case .object(let frame) = rawFrame,
                      let position = frame["frame"]?.resolvedDoubleValue,
                      let value = frame["value"]?.resolvedDoubleValue,
                      position.isFinite,
                      value.isFinite else {
                    return nil
                }
                return WEScenePropertyAnimationKeyframe(
                    frame: position,
                    value: value
                )
            }.sorted { $0.frame < $1.frame }
            if !frames.isEmpty {
                decodedChannels.append((index, frames))
            }
        }
        decodedChannels.sort { $0.index < $1.index }

        let decodedFPS = options["fps"]?.resolvedDoubleValue ?? 30
        let lastKeyframe = decodedChannels
            .flatMap(\.frames)
            .map(\.frame)
            .max() ?? 0
        let decodedLength = options["length"]?.resolvedDoubleValue
            ?? lastKeyframe
        guard decodedFPS.isFinite, decodedFPS > 0,
              decodedLength.isFinite, decodedLength >= 0 else {
            return nil
        }

        let modeString: String
        if case .string(let value)? = options["mode"] {
            modeString = value
        } else {
            modeString = "loop"
        }

        self.rawEnvelope = rawEnvelope
        self.initialValue = envelope["value"] ?? .double(0)
        if case .string(let value)? = options["name"] {
            self.name = value
        } else {
            self.name = ""
        }
        self.mode = WEScenePropertyAnimationMode(rawValue: modeString) ?? .loop
        self.fps = decodedFPS
        self.length = decodedLength
        self.startPaused = options["startpaused"]?.resolvedBoolValue ?? false
        self.relative = animation["relative"]?.resolvedBoolValue ?? false
        self.channels = decodedChannels.map(\.frames)
    }

    public var duration: TimeInterval {
        fps > 0 ? length / fps : 0
    }

    /// The value visible before the animation clock advances. A paused
    /// animation is already active at frame zero; the envelope's `value` is
    /// only the fallback when the curve cannot be sampled.
    public var initialRuntimeValue: WESceneSettingValue {
        value(at: 0) ?? initialValue
    }

    public func value(at time: TimeInterval) -> WESceneSettingValue? {
        guard time.isFinite, !channels.isEmpty else { return nil }
        let frame = max(0, time * fps)
        let sampled = channels.compactMap { Self.sample($0, at: frame) }
        guard sampled.count == channels.count else { return nil }
        let values: [Double]
        if relative {
            guard let base = Self.components(
                from: initialValue,
                count: sampled.count
            ) else {
                return nil
            }
            values = zip(base, sampled).map { $0.0 + $0.1 }
        } else {
            values = sampled
        }

        if values.count == 1 {
            switch initialValue {
            case .bool:
                return .bool(values[0] >= 0.5)
            case .int:
                return .int(Int(values[0].rounded()))
            default:
                return .double(values[0])
            }
        }

        // Runtime consumers resolve these channels numerically every frame.
        // Keep the sampled representation typed regardless of how the authored
        // fallback was encoded; rawEnvelope still preserves the original JSON
        // shape for round-tripping.
        return .array(values.map(WESceneSettingValue.double))
    }

    private static func components(
        from value: WESceneSettingValue,
        count: Int
    ) -> [Double]? {
        guard count > 0 else { return [] }
        switch value {
        case .array(let values):
            guard values.count >= count else { return nil }
            let components = values.prefix(count).compactMap(\.resolvedDoubleValue)
            return components.count == count ? components : nil
        case .string(let value):
            let components = WESceneSettingValue.parseFloatComponents(value)
                .map(Double.init)
            guard components.count >= count else { return nil }
            return Array(components.prefix(count))
        case .object:
            guard let fallback = value.wrappedFallbackValue else { return nil }
            return components(from: fallback, count: count)
        default:
            guard let scalar = value.resolvedDoubleValue else { return nil }
            return [Double](repeating: scalar, count: count)
        }
    }

    private static func sample(
        _ keyframes: [WEScenePropertyAnimationKeyframe],
        at frame: Double
    ) -> Double? {
        guard let first = keyframes.first, let last = keyframes.last else {
            return nil
        }
        if frame <= first.frame { return first.value }
        if frame >= last.frame { return last.value }

        for index in 1..<keyframes.count {
            let upper = keyframes[index]
            guard frame <= upper.frame else { continue }
            let lower = keyframes[index - 1]
            let span = upper.frame - lower.frame
            guard span > 0 else { return upper.value }
            let amount = (frame - lower.frame) / span
            return lower.value + (upper.value - lower.value) * amount
        }
        return last.value
    }
}

public struct WESceneObject: Equatable, Sendable {
    public var id: Int
    public var name: String?
    public var origin: SIMD3<Float>
    public var scale: SIMD3<Float>
    public var angles: SIMD3<Float>
    public var size: SIMD2<Float>
    public var visible: Bool
    public var alpha: Float
    public var image: String?
    public var particle: String?
    public var sound: [String]?
    /// Playback mode for sound objects: "loop" (default), "random", or "single".
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPSoundObject.h:18
    public var playbackmode: String?
    /// Whether the sound waits for an explicit script/event play request.
    public var startSilent: Bool
    /// Per-object volume for sound objects [0.0, 1.0], clamped on decode.
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPSoundObject.h:16
    public var soundVolume: Float?
    /// User property controlling the sound object's volume.
    public var soundVolumeUserPropertyName: String?
    public var effects: [WESceneEffect]?
    public var animationLayers: [WEPuppetAnimationLayer]?
    public var castshadow: Bool
    public var clampuvs: Bool
    public var disablepropagation: Bool
    public var locktransforms: Bool
    public var solid: Bool

    /// Optional id of another object in the same scene whose origin this
    /// object's origin is relative to. Recursive multi-layer accumulation
    /// applied at scene-load time by SceneObjectParentResolver.
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Model/Object.h:25-30
    /// (ObjectData::parent: std::optional<int>).
    public var parent: Int?

    // MARK: - Per-object color × alpha × blend mode (kde mirror)
    //
    // Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPImageObject.h:64-72
    //   std::array<float, 3>  color { 1.0f, 1.0f, 1.0f };
    //   int32_t               colorBlendMode { 0 };
    //   float                 alpha { 1.0f };           // already field above
    //   float                 brightness { 1.0f };
    //   bool                  fullscreen { false };
    //
    // Decoded from scene.json by `init(from:)` — fields silently dropped on
    // pre-spec HEAD (CodingKeys missing). Phase 1 of
    // scene-3219908811-multi-object-rendering-fix adds them here so Phase 2
    // (SceneRenderer per-object materialContext.color4 wiring) can plumb the
    // declared values into g_Color4. See
    // §"Pre-Pipeline Alignment Table" rows scene.json `color` / `colorBlendMode`
    // / `fullscreen` / `brightness` (🔴 broken → ✅ fixed by this commit).
    //
    // Defaults match kde NLOHMANN_DEFINE_TYPE_NON_INTRUSIVE auto-binding
    // defaults exactly so objects without these scene.json fields decode
    // byte-identical to today (Property 2 preservation).
    public var color: SIMD3<Float>
    public var colorBlendMode: Int
    public var fullscreen: Bool
    public var brightness: Float


    /// Property name when scene.json declares either
    /// `visible: {user: <name>, value: ...}` or a conditional
    /// `visible: {user: {name, condition}, value: ...}` envelope.
    /// `nil` for static and wrapper-only shapes.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    ///   UserSettingParser.cpp:33-49 — extracts the `user` key from the
    ///   {user, value} object shape as the property source name. We carry
    ///   only the name here; runtime resolution happens at the renderer's
    ///   per-frame visibility gate (commit 2 — see design.md §"Fix
    ///   Implementation").
    ///
    /// kde-wallpaper-plugin-ref is NOT canonical for this field:
    /// `WPImageObject.cpp:139` is bare-bool decode with NOWARN that
    /// silently fails on the object shape, so kde does not support
    /// user-bound visible at the parser level (design.md §"Pre-Pipeline
    /// Alignment Table" row "`visible` decode shape coverage").
    public var visibleUserPropertyName: String?

    /// Literal equality condition for nested bindings such as
    /// `visible.user = {name:"language", condition:"3"}`. `nil` means the
    /// referenced property is interpreted as a Bool.
    public var visibleUserPropertyCondition: WESceneSettingValue?

    /// Property source for `alpha: {user:<name>, value:<number>}`.
    public var alphaUserPropertyName: String?


    /// Property name when scene.json declares `color: {user: <name>, value: "<r g b>"}`.
    /// `nil` for static or wrapped-only shapes — preservation 2.x.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    ///   UserSettingParser.cpp:33-49 — extracts the `user` key from the
    ///   {user, value} object shape as the property source name. We carry
    ///   only the name here; runtime resolution happens at the renderer's
    ///   per-frame perObjectColor4 construction site (commit 2 — see
    ///   design.md §"Fix Implementation" Commit 2).
    ///
    /// kde-wallpaper-plugin-ref does NOT support user-bound color at the
    /// parser level (`WPImageObject.cpp:166-170` is a bare-`glm::vec3`
    /// decode with NOWARN that silently fails on the object shape and
    /// falls back to the kde default `glm::vec3(1, 1, 1)` declared at
    /// `WPImageObject.h:69`), so the canonical ref for this field is
    /// linux, not kde. This mirrors the field-shape established by the
    /// predecessor scene-user-property-visible-binding-fix Phase 1
    /// commit 1 `visibleUserPropertyName` field.
    public var colorUserPropertyName: String?

    /// Any extra keys not explicitly modeled.
    public var extras: [String: WESceneSettingValue]

    /// Scripts attached to standard object properties such as `origin`,
    /// `scale`, and `visible`.
    public var propertyScripts: [WESceneScriptedProperty: WEScenePropertyScript]

    /// Authored keyframe animations attached to standard object properties.
    public var propertyAnimations: [WESceneScriptedProperty: WEScenePropertyAnimation]

    /// Direct `{user, value}` envelopes attached to transform properties.
    /// Keeping the original value preserves both the property source and the
    /// authored fallback for live runtime resolution and lossless round-trips.
    public var propertyUserSettings: [WESceneScriptedProperty: WESceneSettingValue]

    public init(
        id: Int,
        name: String? = nil,
        origin: SIMD3<Float> = .zero,
        scale: SIMD3<Float> = .one,
        angles: SIMD3<Float> = .zero,
        size: SIMD2<Float> = .zero,
        visible: Bool = true,
        alpha: Float = 1.0,
        image: String? = nil,
        particle: String? = nil,
        sound: [String]? = nil,
        playbackmode: String? = nil,
        startSilent: Bool = false,
        soundVolume: Float? = nil,
        soundVolumeUserPropertyName: String? = nil,
        effects: [WESceneEffect]? = nil,
        animationLayers: [WEPuppetAnimationLayer]? = nil,
        castshadow: Bool = false,
        clampuvs: Bool = false,
        disablepropagation: Bool = false,
        locktransforms: Bool = false,
        solid: Bool = false,
        parent: Int? = nil,
        color: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        colorBlendMode: Int = 0,
        fullscreen: Bool = false,
        brightness: Float = 1.0,
        visibleUserPropertyName: String? = nil,
        visibleUserPropertyCondition: WESceneSettingValue? = nil,
        alphaUserPropertyName: String? = nil,
        colorUserPropertyName: String? = nil,
        extras: [String: WESceneSettingValue] = [:],
        propertyScripts: [WESceneScriptedProperty: WEScenePropertyScript] = [:],
        propertyAnimations: [WESceneScriptedProperty: WEScenePropertyAnimation] = [:],
        propertyUserSettings: [WESceneScriptedProperty: WESceneSettingValue] = [:]
    ) {
        self.id = id
        self.name = name
        self.origin = origin
        self.scale = scale
        self.angles = angles
        self.size = size
        self.visible = visible
        self.alpha = alpha
        self.image = image
        self.particle = particle
        self.sound = sound
        self.playbackmode = playbackmode
        self.startSilent = startSilent
        self.soundVolume = soundVolume
        self.soundVolumeUserPropertyName = soundVolumeUserPropertyName
        self.effects = effects
        self.animationLayers = animationLayers
        self.castshadow = castshadow
        self.clampuvs = clampuvs
        self.disablepropagation = disablepropagation
        self.locktransforms = locktransforms
        self.solid = solid
        self.parent = parent
        self.color = color
        self.colorBlendMode = colorBlendMode
        self.fullscreen = fullscreen
        self.brightness = brightness
        self.visibleUserPropertyName = visibleUserPropertyName
        self.visibleUserPropertyCondition = visibleUserPropertyCondition
        self.alphaUserPropertyName = alphaUserPropertyName
        self.colorUserPropertyName = colorUserPropertyName
        self.extras = extras
        self.propertyScripts = propertyScripts
        self.propertyAnimations = propertyAnimations
        self.propertyUserSettings = propertyUserSettings
    }
}

extension WESceneObject: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, origin, scale, angles, size, visible, alpha
        case image, particle, sound, effects
        case animationLayers = "animationlayers"
        case playbackmode
        case startSilent = "startsilent"
        case soundVolume = "volume"
        case castshadow, clampuvs, disablepropagation, locktransforms, solid
        case parent
        // scene-3219908811-multi-object-rendering-fix Phase 1 — kde mirror.
        // Mirrors catsout/wallpaper-scene-renderer/src/wpscene/
        //   WPImageObject.cpp:148-172 (WPImageObject::FromJson reads these
        //   fields from scene.json with NOWARN — defaults preserved when
        //   absent).
        // Note: kde reads `fullscreen` from the IMAGE FILE (line 146), not
        // scene.json. Phase 1 also accepts scene.json `fullscreen` for
        // forward-compat; if scene.json declares it, scene.json wins. The
        // scene we ship today (`场景/3219908811`) does not put `fullscreen`
        // at the scene-object level — its 526/622 「光」 objects DO have
        // `fullscreen=true` per the resolved `image` model file. Image-file
        // fullscreen propagation is Phase 1.5 / out-of-scope (design.md §10).
        case color, colorBlendMode, fullscreen, brightness
    }

    /// Helpers that handle both direct values and {user, value} wrapper objects
    /// produced by Wallpaper Engine's property-bound editor UI.
    /// Mirrors the convention seen in scene.json: scalar fields can be
    /// `"0 0 0"` OR `{"user": "propname", "value": "0 0 0"}`.
    private static func decodeStringOrWrapped<K: CodingKey>(
        from c: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> String? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return s
        }
        if let val = try? c.decodeIfPresent(WESceneSettingValue.self, forKey: key) {
            return Self.extractString(from: val)
        }
        return nil
    }

    private static func decodeFloatOrWrapped<K: CodingKey>(
        from c: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Float? {
        if let v = try? c.decodeIfPresent(Float.self, forKey: key) {
            return v
        }
        if let val = try? c.decodeIfPresent(WESceneSettingValue.self, forKey: key) {
            return Self.extractFloat(from: val)
        }
        return nil
    }

    private static func decodeBoolOrWrapped<K: CodingKey>(
        from c: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Bool? {
        if let b = try? c.decodeIfPresent(Bool.self, forKey: key) {
            return b
        }
        if let val = try? c.decodeIfPresent(WESceneSettingValue.self, forKey: key) {
            return Self.extractBool(from: val)
        }
        return nil
    }

    private static func extractString(from value: WESceneSettingValue) -> String? {
        switch value {
        case .string(let s): return s
        case .object(let dict):
            if let inner = dict["value"] {
                return extractString(from: inner)
            }
            return nil
        default: return nil
        }
    }

    private static func extractFloat(from value: WESceneSettingValue) -> Float? {
        switch value {
        case .double(let d): return Float(d)
        case .int(let i): return Float(i)
        case .string(let s): return Float(s)
        case .object(let dict):
            if let inner = dict["value"] {
                return extractFloat(from: inner)
            }
            return nil
        default: return nil
        }
    }

    private static func extractBool(from value: WESceneSettingValue) -> Bool? {
        switch value {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .object(let dict):
            if let inner = dict["value"] {
                return extractBool(from: inner)
            }
            return nil
        default: return nil
        }
    }

    private static func extractPropertyScript(
        from value: WESceneSettingValue?
    ) -> WEScenePropertyScript? {
        value?.scenePropertyScript
    }


    /// Classifies the raw `visible` field shape and the resolution path the
    /// existing decoder takes. Returns `(rawShape, path)` strings suitable for
    /// `[ObjVisibleDiag]` log emission. Caller already has the resolved value.
    fileprivate static func classifyVisibleShape(
        rawValue: WESceneSettingValue?,
        directDecodeSucceeded: Bool,
        wrappedExtractSucceeded: Bool
    ) -> (rawShape: String, path: String) {
        let rawShape: String
        switch rawValue {
        case nil:
            rawShape = "missing"
        case .some(.bool(let b)):
            rawShape = "directBool(\(b))"
        case .some(.int(let i)):
            rawShape = "directBool(\(i != 0))"
        case .some(.object(let dict)):
            if let userKey = dict["user"], case .string(let propname) = userKey,
               let valueKey = dict["value"] {
                let valDesc: String
                if case .bool(let b) = valueKey { valDesc = "\(b)" }
                else if case .int(let i) = valueKey { valDesc = "\(i != 0)" }
                else { valDesc = "(non-bool)" }
                rawShape = "userBinding(propname=\(propname), value=\(valDesc))"
            } else if let valueKey = dict["value"], dict.count == 1 {
                let valDesc: String
                if case .bool(let b) = valueKey { valDesc = "\(b)" }
                else if case .int(let i) = valueKey { valDesc = "\(i != 0)" }
                else { valDesc = "(non-bool)" }
                rawShape = "wrappedValue(\(valDesc))"
            } else {
                rawShape = "complex(keys=[\(dict.keys.sorted().joined(separator: ","))])"
            }
        case .some:
            rawShape = "complex(keys=[])"
        }

        let path: String
        if directDecodeSucceeded {
            path = "directBool"
        } else if wrappedExtractSucceeded {
            path = "wrappedExtract"
        } else {
            path = "fallbackTrue"
        }
        return (rawShape, path)
    }

    /// Classifies the raw `alpha` field shape and the resolution path.
    fileprivate static func classifyAlphaShape(
        rawValue: WESceneSettingValue?,
        directDecodeSucceeded: Bool,
        directDecodeKind: String,  // "directFloat" / "directInt" / "directString" / ""
        wrappedExtractSucceeded: Bool
    ) -> (rawShape: String, path: String) {
        let rawShape: String
        switch rawValue {
        case nil:
            rawShape = "missing"
        case .some(.double(let d)):
            rawShape = "directFloat(\(Float(d)))"
        case .some(.int(let i)):
            rawShape = "directInt(\(i))"
        case .some(.string(let s)):
            rawShape = "directString(\"\(s)\")"
        case .some(.object(let dict)):
            if let animationKey = dict["animation"] {
                let hasValue = dict["value"] != nil
                let valueField: String
                if let v = dict["value"], case .double(let d) = v {
                    valueField = "\(Float(d))"
                } else if let v = dict["value"], case .int(let i) = v {
                    valueField = "\(Float(i))"
                } else if let v = dict["value"], case .string(let s) = v {
                    valueField = "\"\(s)\""
                } else if dict["value"] == nil {
                    valueField = "nil"
                } else {
                    valueField = "(complex)"
                }
                let magic: String
                if let m = dict["magic"], case .bool(let b) = m {
                    magic = "\(b)"
                } else if dict["magic"] == nil {
                    magic = "nil"
                } else {
                    magic = "(non-bool)"
                }
                let knownKeys: Set<String> = ["animation", "value", "magic"]
                let otherKeys = dict.keys.filter { !knownKeys.contains($0) }.sorted()
                _ = animationKey  // silence unused warning
                rawShape = "animation(hasValue=\(hasValue), valueField=\(valueField), magic=\(magic), otherKeys=[\(otherKeys.joined(separator: ","))])"
            } else if let userKey = dict["user"], case .string(let propname) = userKey,
                      let valueKey = dict["value"] {
                let valDesc: String
                if case .double(let d) = valueKey { valDesc = "\(Float(d))" }
                else if case .int(let i) = valueKey { valDesc = "\(Float(i))" }
                else if case .string(let s) = valueKey { valDesc = "\"\(s)\"" }
                else { valDesc = "(complex)" }
                rawShape = "userBinding(propname=\(propname), value=\(valDesc))"
            } else if let valueKey = dict["value"], dict.count == 1 {
                let valDesc: String
                if case .double(let d) = valueKey { valDesc = "\(Float(d))" }
                else if case .int(let i) = valueKey { valDesc = "\(Float(i))" }
                else if case .string(let s) = valueKey { valDesc = "\"\(s)\"" }
                else { valDesc = "(complex)" }
                rawShape = "wrappedValue(\(valDesc))"
            } else {
                rawShape = "complex(keys=[\(dict.keys.sorted().joined(separator: ","))])"
            }
        case .some:
            rawShape = "complex(keys=[])"
        }

        let path: String
        if directDecodeSucceeded {
            path = directDecodeKind  // "directFloat" / "directInt" / "directString"
        } else if wrappedExtractSucceeded {
            path = "wrappedExtract"
        } else {
            path = "fallbackOne"
        }
        return (rawShape, path)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)

        let rawOriginValue = (try? c.decodeIfPresent(
            WESceneSettingValue.self,
            forKey: .origin
        )) ?? nil
        let rawScaleValue = (try? c.decodeIfPresent(
            WESceneSettingValue.self,
            forKey: .scale
        )) ?? nil
        let rawAnglesValue = (try? c.decodeIfPresent(
            WESceneSettingValue.self,
            forKey: .angles
        )) ?? nil

        if let s = try Self.decodeStringOrWrapped(from: c, forKey: .origin) {
            origin = (try? WEVectorParser.parseVec3(s)) ?? .zero
        } else { origin = .zero }

        if let s = try Self.decodeStringOrWrapped(from: c, forKey: .scale) {
            scale = (try? WEVectorParser.parseVec3(s)) ?? .one
        } else { scale = .one }

        if let s = try Self.decodeStringOrWrapped(from: c, forKey: .angles) {
            angles = (try? WEVectorParser.parseVec3(s)) ?? .zero
        } else { angles = .zero }

        if let s = try Self.decodeStringOrWrapped(from: c, forKey: .size) {
            size = (try? WEVectorParser.parseVec2(s)) ?? .zero
        } else { size = .zero }

        // `visible` can be a bool, a {user, value} wrapper, or a complex script object.
        // For property-bound bool: extract value. For script-driven: default to visible.
        //
        // Phase 0 diag (scene-3219908811-character-render-fix §3.2):
        // Capture rawValue + which decode path succeeds for `[ObjVisibleDiag]`.
        // The resolved value semantics are byte-identical to the previous
        // `decodeBoolOrWrapped` call (preservation 3.4 / Property 10).
        //
        // === scene-user-property-visible-binding-fix Phase 1 — Commit 1 ===
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
        //   UserSettingParser.cpp:33-49 — extract `user` key as the property
        //   source name when scene.json declares either the direct
        //   `{user:<propname>,value:...}` or conditional
        //   `{user:{name,condition},value:...}` shape. The authoring fallback
        //   is recursively decoded now; runtime resolution uses the retained
        //   reference and condition.
        let rawVisibleValue: WESceneSettingValue? = (try? c.decodeIfPresent(WESceneSettingValue.self, forKey: .visible)) ?? nil
        var visibleDirectSucceeded = false
        var visibleWrappedSucceeded = false
        let resolvedVisible: Bool
        var resolvedUserPropertyName: String?
        var resolvedUserPropertyCondition: WESceneSettingValue?
        if case .bool(let b) = rawVisibleValue {
            resolvedVisible = b
            visibleDirectSucceeded = true
        } else if let rawVisibleValue,
                  let reference = rawVisibleValue.userPropertyReference {
            // Supports both direct `user:"name"` and conditional
            // `user:{name,condition}` envelopes. Missing runtime values use
            // the recursively decoded authoring fallback.
            resolvedVisible = rawVisibleValue
                .resolvingUserProperties([:])
                .resolvedBoolValue ?? true
            resolvedUserPropertyName = reference.name
            resolvedUserPropertyCondition = reference.condition
            visibleWrappedSucceeded = true
        } else if let raw = rawVisibleValue, let extracted = Self.extractBool(from: raw) {
            // Includes int-as-bool (current `extractBool` handles `.int`) and
            // `{value: bool}` / `{user: ..., value: <non-bool>}` wrappers.
            resolvedVisible = extracted
            visibleWrappedSucceeded = true
        } else {
            resolvedVisible = true  // fallback (preservation: same as `?? true`)
        }
        visible = resolvedVisible
        visibleUserPropertyName = resolvedUserPropertyName
        visibleUserPropertyCondition = resolvedUserPropertyCondition
        // === END scene-user-property-visible-binding-fix Phase 1 — Commit 1 ===

        let rawAlphaValue: WESceneSettingValue? = (try? c.decodeIfPresent(WESceneSettingValue.self, forKey: .alpha)) ?? nil
        var alphaDirectSucceeded = false
        var alphaDirectKind = ""
        var alphaWrappedSucceeded = false
        let resolvedAlpha: Float
        var resolvedAlphaUserPropertyName: String?
        switch rawAlphaValue {
        case .some(.double(let d)):
            resolvedAlpha = Float(d)
            alphaDirectSucceeded = true
            alphaDirectKind = "directFloat"
        case .some(.int(let i)):
            resolvedAlpha = Float(i)
            alphaDirectSucceeded = true
            alphaDirectKind = "directInt"
        case .some(.string(let s)) where Float(s) != nil:
            resolvedAlpha = Float(s)!
            alphaDirectSucceeded = true
            alphaDirectKind = "directString"
        case .some(let raw):
            resolvedAlphaUserPropertyName = raw.userPropertyReference?.name
            if let extracted = Self.extractFloat(from: raw) {
                resolvedAlpha = extracted
                alphaWrappedSucceeded = true
            } else {
                resolvedAlpha = 1.0  // fallback
            }
        case .none:
            resolvedAlpha = 1.0  // fallback (preservation: same as `?? 1.0`)
        }
        alpha = resolvedAlpha
        alphaUserPropertyName = resolvedAlphaUserPropertyName
        image = try c.decodeIfPresent(String.self, forKey: .image)
        particle = try c.decodeIfPresent(String.self, forKey: .particle)
        sound = try c.decodeIfPresent([String].self, forKey: .sound)
        // scene-audio-playback: decode playbackmode and volume for sound objects.
        // Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPSoundObject.h:16-18
        playbackmode = try c.decodeIfPresent(String.self, forKey: .playbackmode)
        startSilent = try c.decodeIfPresent(Bool.self, forKey: .startSilent) ?? false
        let rawSoundVolumeValue = (try? c.decodeIfPresent(
            WESceneSettingValue.self,
            forKey: .soundVolume
        )) ?? nil
        soundVolumeUserPropertyName = rawSoundVolumeValue?.userPropertyReference?.name
        let rawSoundVolume = try Self.decodeFloatOrWrapped(from: c, forKey: .soundVolume)
        soundVolume = rawSoundVolume.map { min(max($0, 0.0), 1.0) }
        effects = try c.decodeIfPresent([WESceneEffect].self, forKey: .effects)
        animationLayers = try c.decodeIfPresent(
            [WEPuppetAnimationLayer].self,
            forKey: .animationLayers
        )
        castshadow = try c.decodeIfPresent(Bool.self, forKey: .castshadow) ?? false
        clampuvs = try c.decodeIfPresent(Bool.self, forKey: .clampuvs) ?? false
        disablepropagation = try c.decodeIfPresent(Bool.self, forKey: .disablepropagation) ?? false
        locktransforms = try c.decodeIfPresent(Bool.self, forKey: .locktransforms) ?? false
        solid = try c.decodeIfPresent(Bool.self, forKey: .solid) ?? false

        parent = (try? c.decodeIfPresent(Int.self, forKey: .parent)) ?? nil

        // === scene-3219908811-multi-object-rendering-fix Phase 1 — kde mirror ===
        //
        // Mirrors catsout/wallpaper-scene-renderer/src/wpscene/
        //   WPImageObject.cpp:166-170 (color, alpha, brightness from
        //   scene.json) + line 150 (colorBlendMode) + line 146 (fullscreen
        //   normally read from image file; we accept scene.json override
        //   for forward-compat).
        //
        // All four fields fall back to kde NLOHMANN_DEFINE_TYPE_NON_INTRUSIVE
        // defaults when absent from scene.json — preservation 4.x / Property 2.
        //
        // `color`: scene.json may serialize as "r g b" string (e.g.
        // "1.00000 0.75686 0.98824" for id=526) OR as a wrapped form
        // ({user, value: "..."}, {animation, value: "...", magic}, ...).
        // The existing `decodeStringOrWrapped` recurses into dict["value"]
        // regardless of sibling keys, so all WE-supported shapes resolve.
        // Mirrors kde WPImageObject.h:69 default `color { 1.0f, 1.0f, 1.0f }`.
        //
        // === scene-color-user-binding-fix Phase 1 — Commit 1 ===
        //
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
        //   UserSettingParser.cpp:33-49 — extract `user` key as the property
        //   source name when scene.json declares shape (3)
        //   `color: {user: <propname>, value: "<r g b>"}`. Carry the name on
        //   `colorUserPropertyName`; resolution against the runtime user-
        //   property store happens at the renderer's per-frame
        //   `perObjectColor4` construction site in commit 2.
        //
        // Structurally identical to predecessor scene-user-property-visible-
        // binding-fix Phase 1 commit 1 — same {user, value} pattern-match arm
        // ordering, same byte-additive guarantee. The new arm runs strictly
        // BEFORE the existing decodeStringOrWrapped arm so that shape (3) is
        // matched precisely; shape (2) (which has `value` but no `user`) and
        // shape (3) with non-string `value` (unusual; would be a malformed
        // scene.json) fall through to the existing wrapped-extract arm with
        // byte-identical `obj.color` and `colorUserPropertyName == nil`.
        //
        // kde-wallpaper-plugin-ref is NOT canonical here: WPImageObject.cpp:
        // 166-170 is a bare-`glm::vec3` NOWARN decode that silently fails on
        // the object shape and retains the kde default `glm::vec3(1, 1, 1)`
        // declared at WPImageObject.h:69.
        var resolvedColorUserPropertyName: String?
        let rawColorValue: WESceneSettingValue? = (try? c.decodeIfPresent(WESceneSettingValue.self, forKey: .color)) ?? nil
        if case .object(let dict) = rawColorValue,
           case .string(let propname)? = dict["user"],
           case .string? = dict["value"] {
            // Shape (3) — user-bound. Capture propname; the static
            // fallback string is read by the existing
            // decodeStringOrWrapped path below (which also recurses
            // into dict["value"] for the wrapped arm).
            resolvedColorUserPropertyName = propname
        }
        // Existing static / wrapped resolution (UNCHANGED):
        if let s = try Self.decodeStringOrWrapped(from: c, forKey: .color) {
            color = (try? WEVectorParser.parseVec3(s)) ?? SIMD3<Float>(1, 1, 1)
        } else { color = SIMD3<Float>(1, 1, 1) }
        colorUserPropertyName = resolvedColorUserPropertyName
        // === END scene-color-user-binding-fix Phase 1 — Commit 1 ===

        // `colorBlendMode`: integer; kde default 0. Phase 1 decodes but does
        // NOT consume — colorBlendMode != 0 effectpassthrough push is Phase 2
        // (design.md §"Single-Variable Plan + Commit Choreography" Step 4).
        // Mirrors kde WPImageObject.h:70 default `colorBlendMode { 0 }`.
        colorBlendMode = (try? c.decodeIfPresent(Int.self, forKey: .colorBlendMode)) ?? 0

        // `fullscreen`: bool; kde default false. Read here (scene.json) AS
        // WELL as future Phase 1.5 image-file path (out of scope — kde
        // WPImageObject.cpp:146 reads from `image` file's JSON, but our
        // scene-3219908811 526/622 objects don't surface fullscreen at the
        // scene-object level so this Phase 1 path is sufficient for the bug
        // condition). Mirrors kde WPImageObject.h:73 default
        // `fullscreen { false }`.
        fullscreen = (try? c.decodeIfPresent(Bool.self, forKey: .fullscreen)) ?? false

        // `brightness`: scalar; kde default 1.0. Phase 1 decodes but does
        // NOT consume (g_Brightness uniform plumbing is design.md §10
        // out-of-scope). Mirrors kde WPImageObject.h:72 default
        // `brightness { 1.0f }`.
        brightness = (try? Self.decodeFloatOrWrapped(from: c, forKey: .brightness)) ?? 1.0

        // Extras
        let allKeys = try decoder.container(keyedBy: DynamicCodingKey.self)
        let knownKeys: Set<String> = [
            "id", "name", "origin", "scale", "angles", "size", "visible",
            "alpha", "image", "particle", "sound", "effects", "animationlayers",
            "castshadow", "clampuvs", "disablepropagation", "locktransforms", "solid",
            "parent",
            // scene-audio-playback
            "playbackmode", "startsilent", "volume",
            "color", "colorBlendMode", "fullscreen", "brightness"
        ]
        var ext: [String: WESceneSettingValue] = [:]
        for key in allKeys.allKeys where !knownKeys.contains(key.stringValue) {
            ext[key.stringValue] = try allKeys.decode(WESceneSettingValue.self, forKey: key)
        }
        extras = ext

        var decodedPropertyScripts: [WESceneScriptedProperty: WEScenePropertyScript] = [:]
        let scriptCandidates: [(WESceneScriptedProperty, WESceneSettingValue?)] = [
            (.origin, rawOriginValue),
            (.scale, rawScaleValue),
            (.angles, rawAnglesValue),
            (.visible, rawVisibleValue),
            (.alpha, rawAlphaValue),
            (.color, rawColorValue),
        ]
        for (property, rawValue) in scriptCandidates {
            if let script = Self.extractPropertyScript(from: rawValue) {
                decodedPropertyScripts[property] = script
            }
        }
        propertyScripts = decodedPropertyScripts

        var decodedPropertyAnimations: [
            WESceneScriptedProperty: WEScenePropertyAnimation
        ] = [:]
        for (property, rawValue) in scriptCandidates {
            guard let rawValue,
                  let animation = WEScenePropertyAnimation(
                    envelope: rawValue
                  ) else {
                continue
            }
            decodedPropertyAnimations[property] = animation
        }
        propertyAnimations = decodedPropertyAnimations

        var decodedPropertyUserSettings: [
            WESceneScriptedProperty: WESceneSettingValue
        ] = [:]
        for (property, rawValue) in [
            (WESceneScriptedProperty.origin, rawOriginValue),
            (.scale, rawScaleValue),
            (.angles, rawAnglesValue),
        ] where rawValue?.userPropertyReference != nil {
            decodedPropertyUserSettings[property] = rawValue
        }
        propertyUserSettings = decodedPropertyUserSettings

        let logId = id
        let logName = name ?? ""
        let logVisible = visible
        let logAlpha = alpha
        let phase0Logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "WESceneObject")
        let visibleClassification = Self.classifyVisibleShape(
            rawValue: rawVisibleValue,
            directDecodeSucceeded: visibleDirectSucceeded,
            wrappedExtractSucceeded: visibleWrappedSucceeded
        )
        phase0Logger.info("[ObjVisibleDiag] id=\(logId, privacy: .public) name=\"\(logName, privacy: .private)\" rawShape=\(visibleClassification.rawShape, privacy: .public) resolved=\(logVisible, privacy: .public) path=\(visibleClassification.path, privacy: .private) propname=\"\(resolvedUserPropertyName ?? "", privacy: .private)\"")

        let alphaClassification = Self.classifyAlphaShape(
            rawValue: rawAlphaValue,
            directDecodeSucceeded: alphaDirectSucceeded,
            directDecodeKind: alphaDirectKind,
            wrappedExtractSucceeded: alphaWrappedSucceeded
        )
        phase0Logger.info("[ObjAlphaDiag] id=\(logId, privacy: .public) name=\"\(logName, privacy: .private)\" rawShape=\(alphaClassification.rawShape, privacy: .public) resolved=\(logAlpha, privacy: .public) path=\(alphaClassification.path, privacy: .private)")

        // === scene-3219908811-multi-object-rendering-fix Phase 1 — kde mirror ===
        //
        // [ObjColor4Diag] — load-boundary one-shot per object, surfaces the
        // four fields decoded above so Task 3.14 / Task 4.6 can verify scene
        // 3219908811 526/622 land `color=(1.0, 0.7568, 0.9882) alpha=0.25
        // colorBlendMode=31 fullscreen=false brightness=1.0` per Phase 0 R1
        // scene.pkg decode. Numeric fields default public; `name` is
        // explicitly `privacy: .public` project convention.
        //
        // Same load-boundary cadence as [ObjVisibleDiag] / [ObjAlphaDiag]
        // (one entry per parsed scene object, NOT per frame) — Property 3
        // hot-path zero-overhead preserved (design.md §"Correctness
        // Properties" Property 3, phase0-addon-preservation-baseline.md §2.3).
        //
        // scene-color-user-binding-fix Phase 1 — Commit 1: surface the
        // resolved user-property name on the existing [ObjColor4Diag]
        // line so Task 3.13 + Task 4.8 Tier 2 can cross-confirm the
        // decoder retains the propname for shape (3). Empty string for
        // non-user-bound shapes preserves single line shape, byte-
        // additive at field level. All string fields use
        // `privacy: .public` project convention. Mirrors predecessor
        // visible-binding spec's [ObjVisibleDiag] propname=... extension.
        let logColor = color
        let logColorBlendMode = colorBlendMode
        let logFullscreen = fullscreen
        let logBrightness = brightness
        phase0Logger.info("[ObjColor4Diag] id=\(logId, privacy: .public) name=\"\(logName, privacy: .private)\" color=(\(logColor.x, privacy: .public),\(logColor.y, privacy: .public),\(logColor.z, privacy: .public)) alpha=\(logAlpha, privacy: .public) colorBlendMode=\(logColorBlendMode, privacy: .public) fullscreen=\(logFullscreen, privacy: .public) brightness=\(logBrightness, privacy: .public) colorPropname=\"\(resolvedColorUserPropertyName ?? "", privacy: .private)\"")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        if let animation = propertyAnimations[.origin] {
            try c.encode(animation.rawEnvelope, forKey: .origin)
        } else if let script = propertyScripts[.origin] {
            try c.encode(script.encodedEnvelope, forKey: .origin)
        } else if let userSetting = propertyUserSettings[.origin] {
            try c.encode(userSetting, forKey: .origin)
        } else {
            try c.encode(WEVectorParser.formatVec3(origin), forKey: .origin)
        }
        if let animation = propertyAnimations[.scale] {
            try c.encode(animation.rawEnvelope, forKey: .scale)
        } else if let script = propertyScripts[.scale] {
            try c.encode(script.encodedEnvelope, forKey: .scale)
        } else if let userSetting = propertyUserSettings[.scale] {
            try c.encode(userSetting, forKey: .scale)
        } else if scale != .one {
            try c.encode(WEVectorParser.formatVec3(scale), forKey: .scale)
        }
        if let animation = propertyAnimations[.angles] {
            try c.encode(animation.rawEnvelope, forKey: .angles)
        } else if let script = propertyScripts[.angles] {
            try c.encode(script.encodedEnvelope, forKey: .angles)
        } else if let userSetting = propertyUserSettings[.angles] {
            try c.encode(userSetting, forKey: .angles)
        } else if angles != .zero {
            try c.encode(WEVectorParser.formatVec3(angles), forKey: .angles)
        }
        if size != .zero { try c.encode(WEVectorParser.formatVec2(size), forKey: .size) }
        if let animation = propertyAnimations[.visible] {
            try c.encode(animation.rawEnvelope, forKey: .visible)
        } else if let script = propertyScripts[.visible] {
            try c.encode(script.encodedEnvelope, forKey: .visible)
        } else if let visibleUserPropertyName {
            let userValue: WESceneSettingValue
            if let visibleUserPropertyCondition {
                userValue = .object([
                    "name": .string(visibleUserPropertyName),
                    "condition": visibleUserPropertyCondition,
                ])
            } else {
                userValue = .string(visibleUserPropertyName)
            }
            try c.encode(WESceneSettingValue.object([
                "user": userValue,
                "value": .bool(visible),
            ]), forKey: .visible)
        } else {
            try c.encode(visible, forKey: .visible)
        }
        if let animation = propertyAnimations[.alpha] {
            try c.encode(animation.rawEnvelope, forKey: .alpha)
        } else if let script = propertyScripts[.alpha] {
            try c.encode(script.encodedEnvelope, forKey: .alpha)
        } else if let alphaUserPropertyName {
            try c.encode(WESceneSettingValue.object([
                "user": .string(alphaUserPropertyName),
                "value": .double(Double(alpha)),
            ]), forKey: .alpha)
        } else if alpha != 1.0 {
            try c.encode(alpha, forKey: .alpha)
        }
        try c.encodeIfPresent(image, forKey: .image)
        try c.encodeIfPresent(particle, forKey: .particle)
        try c.encodeIfPresent(sound, forKey: .sound)
        try c.encodeIfPresent(playbackmode, forKey: .playbackmode)
        if let soundVolumeUserPropertyName {
            try c.encode(WESceneSettingValue.object([
                "user": .string(soundVolumeUserPropertyName),
                "value": .double(Double(soundVolume ?? 1)),
            ]), forKey: .soundVolume)
        } else {
            try c.encodeIfPresent(soundVolume, forKey: .soundVolume)
        }
        if startSilent { try c.encode(true, forKey: .startSilent) }
        try c.encodeIfPresent(effects, forKey: .effects)
        try c.encodeIfPresent(animationLayers, forKey: .animationLayers)
        if castshadow { try c.encode(castshadow, forKey: .castshadow) }
        if clampuvs { try c.encode(clampuvs, forKey: .clampuvs) }
        if disablepropagation { try c.encode(disablepropagation, forKey: .disablepropagation) }
        if locktransforms { try c.encode(locktransforms, forKey: .locktransforms) }
        if solid { try c.encode(solid, forKey: .solid) }
        try c.encodeIfPresent(parent, forKey: .parent)

        // === scene-3219908811-multi-object-rendering-fix Phase 1 — kde mirror ===
        // Encode roundtrip preserves declared values when present and stays
        // silent at kde defaults. Mirrors decode-side Phase 1 block above.
        if let animation = propertyAnimations[.color] {
            try c.encode(animation.rawEnvelope, forKey: .color)
        } else if let script = propertyScripts[.color] {
            try c.encode(script.encodedEnvelope, forKey: .color)
        } else if color != SIMD3<Float>(1, 1, 1) {
            try c.encode(WEVectorParser.formatVec3(color), forKey: .color)
        }
        if colorBlendMode != 0 {
            try c.encode(colorBlendMode, forKey: .colorBlendMode)
        }
        if fullscreen {
            try c.encode(fullscreen, forKey: .fullscreen)
        }
        if brightness != 1.0 {
            try c.encode(brightness, forKey: .brightness)
        }

        var ext = encoder.container(keyedBy: DynamicCodingKey.self)
        for (k, v) in extras {
            try ext.encode(v, forKey: DynamicCodingKey(stringValue: k))
        }
    }
}

// MARK: - Effective visibility

/// One object's authoring-time visibility rule.
///
/// A rule without a user-property name is static. A named rule is dynamic even
/// when its authoring fallback is `false`, so loaders must not permanently
/// discard it: a later property snapshot may make it visible.
public struct WEVisibilityRule: Equatable, Sendable {
    public let fallback: Bool
    public let userPropertyName: String?
    public let userPropertyCondition: WESceneSettingValue?
    public let isRuntimeDynamic: Bool

    public init(
        fallback: Bool,
        userPropertyName: String? = nil,
        userPropertyCondition: WESceneSettingValue? = nil,
        isRuntimeDynamic: Bool = false
    ) {
        self.fallback = fallback
        self.userPropertyName = userPropertyName
        self.userPropertyCondition = userPropertyCondition
        self.isRuntimeDynamic = isRuntimeDynamic
    }

    /// `true` only for a literal static `false`. Dynamic rules are always
    /// loadable, regardless of their current fallback value.
    public var isPermanentlyHidden: Bool {
        !isRuntimeDynamic && userPropertyName == nil && !fallback
    }

    /// Resolves this rule from one immutable user-property snapshot. Missing
    /// or malformed dynamic values use the authoring fallback.
    public func resolve(
        overrides: [String: WESceneSettingValue]
    ) -> Bool {
        guard let userPropertyName else { return fallback }
        guard let runtimeValue = overrides[userPropertyName] else {
            return fallback
        }

        let resolvedRuntime = runtimeValue.resolvingUserProperties(overrides)
        if let userPropertyCondition {
            let resolvedCondition = userPropertyCondition
                .resolvingUserProperties(overrides)
            return WESceneSettingValue.userPropertyValuesEqual(
                resolvedRuntime,
                resolvedCondition
            )
        }

        return resolvedRuntime.resolvedBoolValue ?? fallback
    }
}

/// A flattened root-to-object visibility chain. Keeping the rules flattened
/// makes the per-frame gate independent of scene hierarchy traversal.
public struct WEEffectiveVisibility: Equatable, Sendable {
    public let rules: [WEVisibilityRule]

    public init(rules: [WEVisibilityRule]) {
        self.rules = rules
    }

    /// A static `false` anywhere in a valid ancestor chain can never become
    /// visible at runtime and is therefore safe for load-time pruning.
    public var isPermanentlyHidden: Bool {
        rules.contains(where: \.isPermanentlyHidden)
    }

    public func resolve(
        overrides: [String: WESceneSettingValue]
    ) -> Bool {
        rules.allSatisfy { $0.resolve(overrides: overrides) }
    }
}

extension WESceneObject {
    public var visibilityRule: WEVisibilityRule {
        WEVisibilityRule(
            fallback: visible,
            userPropertyName: visibleUserPropertyName,
            userPropertyCondition: visibleUserPropertyCondition,
            isRuntimeDynamic: propertyScripts[.visible] != nil
                || propertyAnimations[.visible] != nil
        )
    }
}

/// Builds effective visibility without mutating scene objects. Missing parents
/// end the known chain. Any reachable cycle falls back to the object's own rule
/// so malformed ancestry can never incorrectly hide otherwise loadable content.
public enum WEEffectiveVisibilityResolver {
    public static func resolve(
        objects: [WESceneObject]
    ) -> [Int: WEEffectiveVisibility] {
        let objectsByID = Dictionary(
            objects.map { ($0.id, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
        var result: [Int: WEEffectiveVisibility] = [:]
        result.reserveCapacity(objects.count)

        for object in objects {
            var rules = [object.visibilityRule]
            var visited = Set([object.id])
            var cursor = object
            var encounteredCycle = false

            while let parentID = cursor.parent {
                guard visited.insert(parentID).inserted else {
                    encounteredCycle = true
                    break
                }
                guard let parent = objectsByID[parentID] else {
                    // Unknown ancestry is ignored (fail-open), while every
                    // already verified rule remains valid.
                    break
                }
                rules.append(parent.visibilityRule)
                cursor = parent
            }

            result[object.id] = WEEffectiveVisibility(
                rules: encounteredCycle
                    ? [object.visibilityRule]
                    : Array(rules.reversed())
            )
        }

        return result
    }
}

// MARK: - WESceneEffect

public struct WESceneEffect: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String?
    public var file: String?
    public var visible: Bool
    public var passes: [WESceneEffectPass]?
    public var visibleScript: WEScenePropertyScript?

    /// Property name when scene.json declares either a direct or conditional
    /// `effects[i].visible` user-setting envelope. `nil` for static and
    /// wrapper-only shapes.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    ///   ObjectParser.cpp:283 (`it.user("visible", project.properties,
    ///   true)`) — same UserSetting mechanism the parser uses uniformly
    ///   across `Image`, `Sound`, `Particle`, `AnimationLayer`,
    ///   `ImageEffect`, `Text` per design.md §"Phase 0 Sub-tasks" Step
    ///   0.1.
    ///
    /// scene-user-property-visible-binding-fix Phase 1 — Commit 1
    /// HONEST FLAG paired with `WESceneObject.visibleUserPropertyName`
    /// visible-binding-fix/phase0-audit.md`): WESceneEffect.visible
    /// user-bound shape has 37 hits across 3219908811 + 3233141951.
    /// Splitting commits would leave the codebase in middle state where
    /// image-object visible is user-bindable but effect-level silently
    /// flattens to static fallback. Pairing keeps decoder semantics
    /// uniform.
    public var visibleUserPropertyName: String?

    /// Literal equality condition for nested `user:{name,condition}` effect
    /// visibility bindings. `nil` means a direct Bool binding.
    public var visibleUserPropertyCondition: WESceneSettingValue?

    public init(
        id: Int, name: String? = nil, file: String? = nil,
        visible: Bool = true, passes: [WESceneEffectPass]? = nil,
        visibleUserPropertyName: String? = nil,
        visibleUserPropertyCondition: WESceneSettingValue? = nil,
        visibleScript: WEScenePropertyScript? = nil
    ) {
        self.id = id
        self.name = name
        self.file = file
        self.visible = visible
        self.passes = passes
        self.visibleUserPropertyName = visibleUserPropertyName
        self.visibleUserPropertyCondition = visibleUserPropertyCondition
        self.visibleScript = visibleScript
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, file, visible, passes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        // visible: bool | {user, value: bool} | {script, value: bool} | {value: bool}
        //
        // === scene-user-property-visible-binding-fix Phase 1 — Commit 1 ===
        // HONEST FLAG paired with WESceneObject.visible decoder. Mirrors
        // Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
        //   UserSettingParser.cpp:33-49 — extract `user` key as the
        //   property source name when shape (3) is declared.
        //
        // Match-arm ordering mirrors WESceneObject.init(from:) above: direct
        // bool, direct/conditional user envelope, wrapper-only fallback, then
        // conservative `true` for unsupported shapes.
        let rawVisibleValue = (try? c.decodeIfPresent(
            WESceneSettingValue.self,
            forKey: .visible
        )) ?? nil
        var resolvedVisible = true
        var resolvedUserPropertyName: String?
        var resolvedUserPropertyCondition: WESceneSettingValue?
        if case .bool(let value) = rawVisibleValue {
            resolvedVisible = value
        } else if let rawVisibleValue,
                  let reference = rawVisibleValue.userPropertyReference {
            resolvedVisible = rawVisibleValue
                .resolvingUserProperties([:])
                .resolvedBoolValue ?? true
            resolvedUserPropertyName = reference.name
            resolvedUserPropertyCondition = reference.condition
        } else if let rawVisibleValue {
            resolvedVisible = rawVisibleValue.resolvedBoolValue ?? true
        }
        visible = resolvedVisible
        visibleUserPropertyName = resolvedUserPropertyName
        visibleUserPropertyCondition = resolvedUserPropertyCondition
        visibleScript = rawVisibleValue?.scenePropertyScript
        // === END scene-user-property-visible-binding-fix Phase 1 — Commit 1 ===
        passes = try c.decodeIfPresent([WESceneEffectPass].self, forKey: .passes)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(file, forKey: .file)
        if let visibleScript {
            try c.encode(visibleScript.encodedEnvelope, forKey: .visible)
        } else if let visibleUserPropertyName {
            let userValue: WESceneSettingValue
            if let visibleUserPropertyCondition {
                userValue = .object([
                    "name": .string(visibleUserPropertyName),
                    "condition": visibleUserPropertyCondition,
                ])
            } else {
                userValue = .string(visibleUserPropertyName)
            }
            try c.encode(WESceneSettingValue.object([
                "user": userValue,
                "value": .bool(visible),
            ]), forKey: .visible)
        } else {
            try c.encode(visible, forKey: .visible)
        }
        try c.encodeIfPresent(passes, forKey: .passes)
    }
}

extension WESceneEffect {
    public var visibilityRule: WEVisibilityRule {
        WEVisibilityRule(
            fallback: visible,
            userPropertyName: visibleUserPropertyName,
            userPropertyCondition: visibleUserPropertyCondition
        )
    }
}

// MARK: - WESceneEffectPass

public struct WESceneEffectPass: Codable, Equatable, Sendable {
    public var id: Int?
    public var textures: [String?]?
    public var usertextures: [WESceneSettingValue?]?
    public var constantshadervalues: [String: WESceneSettingValue]?
    /// Scene-level combo overrides (e.g. "DIRECTION": 1, "PERSPECTIVE": 0).
    /// Mirrors kde-wallpaper-plugin-ref WPImageObject.cpp:67-73 — scene passes
    /// merge combos into effect material passes via WPMaterialPass::Update/MergePass.
    public var combos: [String: Int]?

    public init(
        id: Int? = nil,
        textures: [String?]? = nil,
        usertextures: [WESceneSettingValue?]? = nil,
        constantshadervalues: [String: WESceneSettingValue]? = nil,
        combos: [String: Int]? = nil
    ) {
        self.id = id
        self.textures = textures
        self.usertextures = usertextures
        self.constantshadervalues = constantshadervalues
        self.combos = combos
    }
}
