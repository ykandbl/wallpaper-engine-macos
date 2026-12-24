//
//  WEParticleDocument.swift
//  Wallpaper Engine for macOS
//
//  Represents a Wallpaper Engine particle system JSON file (e.g.
//  "particles/leaves5.json"). Contains emitters, initializers,
//  operators, renderers, and a material reference.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 1.1, 1.2, 1.4, 1.5, 1.7, 1.8
//

import Foundation
import simd

// MARK: - WEParticleDocument

public struct WEParticleDocument: Codable, Equatable, Sendable {
    public var material: String
    public var maxcount: Int
    public var starttime: Float
    /// Particle root flags. Bit 2 (value 4) means perspective/3D mode.
    public var flags: UInt32
    /// Animation mode: "sequence" (default), "randomframe", "once".
    public var animationmode: String
    /// Animation speed multiplier.
    public var sequencemultiplier: Float
    public var emitters: [WEParticleEmitter]
    public var initializers: [WEParticleInitializer]
    public var operators: [WEParticleOperator]
    public var renderers: [WEParticleRenderer]?
    public var controlpoints: [WEParticleControlPoint]?
    /// Top-level `children` array referencing other particle JSON files.
    /// `nil` (field absent) and `[]` (field present but empty) are
    /// behaviour-equivalent at the loader level — both produce zero
    /// child particle systems (Property 2 / Requirements 1.3, 1.4).
    /// `null` JSON value also decodes to `nil` here.
    /// _Validates: Requirements 1.1, 1.3, 1.4, 1.7
    ///  (particle-children-and-spritetrail)._
    public var children: [WEParticleChildDocument]?

    public init(
        material: String,
        maxcount: Int = 1000,
        starttime: Float = 0,
        flags: UInt32 = 0,
        animationmode: String = "sequence",
        sequencemultiplier: Float = 1.0,
        emitters: [WEParticleEmitter] = [],
        initializers: [WEParticleInitializer] = [],
        operators: [WEParticleOperator] = [],
        renderers: [WEParticleRenderer]? = nil,
        controlpoints: [WEParticleControlPoint]? = nil,
        children: [WEParticleChildDocument]? = nil
    ) {
        self.material = material
        self.maxcount = maxcount
        self.starttime = starttime
        self.flags = flags
        self.animationmode = animationmode
        self.sequencemultiplier = sequencemultiplier
        self.emitters = emitters
        self.initializers = initializers
        self.operators = operators
        self.renderers = renderers
        self.controlpoints = controlpoints
        self.children = children
    }

    private enum CodingKeys: String, CodingKey {
        case material, maxcount, starttime, flags, animationmode, sequencemultiplier
        case emitters = "emitter"
        case initializers = "initializer"
        case operators = "operator"
        case renderers = "renderer"
        case controlpoints = "controlpoint"
        case children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        material = try c.decode(String.self, forKey: .material)
        maxcount = try WEParticleNumberDecoding.decodeInt(from: c, forKey: .maxcount) ?? 1000
        starttime = try WEParticleNumberDecoding.decodeFloat(from: c, forKey: .starttime) ?? 0
        flags = UInt32(try WEParticleNumberDecoding.decodeInt(from: c, forKey: .flags) ?? 0)
        animationmode = try c.decodeIfPresent(String.self, forKey: .animationmode) ?? "sequence"
        sequencemultiplier = try WEParticleNumberDecoding.decodeFloat(from: c, forKey: .sequencemultiplier) ?? 1.0
        emitters = try c.decodeIfPresent([WEParticleEmitter].self, forKey: .emitters) ?? []
        initializers = try c.decodeIfPresent([WEParticleInitializer].self, forKey: .initializers) ?? []
        operators = try c.decodeIfPresent([WEParticleOperator].self, forKey: .operators) ?? []
        renderers = try c.decodeIfPresent([WEParticleRenderer].self, forKey: .renderers)
        controlpoints = try c.decodeIfPresent([WEParticleControlPoint].self, forKey: .controlpoints)
        // Children: decodeIfPresent handles both missing key and explicit
        // JSON `null` (decodes as nil). Empty array decodes to []. Both
        // behave identically downstream (Property 2 / R1.3 / R1.4).
        children = try c.decodeIfPresent([WEParticleChildDocument].self, forKey: .children)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(material, forKey: .material)
        try c.encode(maxcount, forKey: .maxcount)
        try c.encode(starttime, forKey: .starttime)
        if flags != 0 { try c.encode(flags, forKey: .flags) }
        if animationmode != "sequence" { try c.encode(animationmode, forKey: .animationmode) }
        if sequencemultiplier != 1.0 { try c.encode(sequencemultiplier, forKey: .sequencemultiplier) }
        try c.encode(emitters, forKey: .emitters)
        try c.encode(initializers, forKey: .initializers)
        try c.encode(operators, forKey: .operators)
        try c.encodeIfPresent(renderers, forKey: .renderers)
        try c.encodeIfPresent(controlpoints, forKey: .controlpoints)
        // Children: encodeIfPresent emits the key only when non-nil so a
        // round-tripped `nil` stays absent in the output JSON
        // (Property 1 / R1.7).
        try c.encodeIfPresent(children, forKey: .children)
    }

    // MARK: - Renderer parsing helpers

    public struct RendererTrailInfo: Equatable, Sendable {
        public let isSpriteTrail: Bool
        public let trailLength: Float
        public let trailMaxLength: Float
        public let trailMinLength: Float

        public static let none = RendererTrailInfo(
            isSpriteTrail: false, trailLength: 0, trailMaxLength: 0, trailMinLength: 0
        )
    }

    /// Pure-function interpretation of `renderers[0]`:
    /// - `name == "spritetrail"` → `(true, length ?? 0.05, maxlength ?? 10.0,
    ///                              minlength ?? 0.0)`
    ///   defaults match Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/
    ///     Parsers/ObjectParser.cpp:917-921 (length=lengthDefault=0.05,
    ///     maxlength=10, minlength=0).
    /// - any other case (sprite / nil / [] / unknown) → `RendererTrailInfo.none`
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/
    ///     Objects/CParticle.cpp:74-80 (`renderer.name == "spritetrail"`
    ///     → `m_useTrailRenderer = true`, store length / maxlength / minlength).
    /// Caller-side warning for unknown names is the loader's
    /// responsibility — this helper stays pure (Property 9).
    public func parseRendererTrail() -> RendererTrailInfo {
        guard let renderers = self.renderers,
              let r0 = renderers.first else {
            return .none
        }
        guard r0.name == "spritetrail" else {
            return .none
        }
        let length = r0.properties["length"].flatMap(WEParticleValueExtractor.floatValue(from:)) ?? 0.05
        let maxLength = r0.properties["maxlength"].flatMap(WEParticleValueExtractor.floatValue(from:)) ?? 10.0
        let minLength = r0.properties["minlength"].flatMap(WEParticleValueExtractor.floatValue(from:)) ?? 0.0
        return RendererTrailInfo(
            isSpriteTrail: true,
            trailLength: length,
            trailMaxLength: maxLength,
            trailMinLength: minLength
        )
    }

    /// CPU rope-renderer settings parsed from `renderers[0]`.
    ///
    /// Wallpaper Engine's `rope` renderer connects adjacent live particles
    /// into one continuous ribbon. KDE's runtime defaults `subdivision` to 3;
    /// `uvscale` defaults to 1 in the reference parser.
    public struct RendererRopeInfo: Equatable, Sendable {
        public let isRope: Bool
        public let subdivision: Int
        public let uvScale: Float

        public static let none = RendererRopeInfo(
            isRope: false,
            subdivision: 1,
            uvScale: 1
        )
    }

    /// Pure-function interpretation of the first renderer as a rope ribbon.
    /// Unknown renderers remain on the regular sprite path.
    public func parseRendererRope() -> RendererRopeInfo {
        guard let renderer = renderers?.first,
              renderer.name == "rope" else {
            return .none
        }
        let subdivision = renderer.properties["subdivision"]
            .flatMap(WEParticleValueExtractor.intValue(from:)) ?? 3
        let uvScale = renderer.properties["uvscale"]
            .flatMap(WEParticleValueExtractor.floatValue(from:)) ?? 1
        return RendererRopeInfo(
            isRope: true,
            subdivision: max(1, subdivision),
            uvScale: uvScale > 0 ? uvScale : 1
        )
    }
}

// MARK: - WEParticleEmitter

public struct WEParticleEmitter: Codable, Equatable, Sendable {
    public var name: String
    public var properties: [String: WESceneSettingValue]

    public init(name: String, properties: [String: WESceneSettingValue] = [:]) {
        self.name = name
        self.properties = properties
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        name = try container.decode(String.self, forKey: DynamicCodingKey(stringValue: "name"))
        var props: [String: WESceneSettingValue] = [:]
        for key in container.allKeys where key.stringValue != "name" {
            props[key.stringValue] = try container.decode(WESceneSettingValue.self, forKey: key)
        }
        properties = props
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        try container.encode(name, forKey: DynamicCodingKey(stringValue: "name"))
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            try container.encode(value, forKey: DynamicCodingKey(stringValue: key))
        }
    }
}

// MARK: - WEParticleInitializer

public struct WEParticleInitializer: Codable, Equatable, Sendable {
    public var name: String
    public var properties: [String: WESceneSettingValue]

    public init(name: String, properties: [String: WESceneSettingValue] = [:]) {
        self.name = name
        self.properties = properties
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        name = try container.decode(String.self, forKey: DynamicCodingKey(stringValue: "name"))
        var props: [String: WESceneSettingValue] = [:]
        for key in container.allKeys where key.stringValue != "name" {
            props[key.stringValue] = try container.decode(WESceneSettingValue.self, forKey: key)
        }
        properties = props
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        try container.encode(name, forKey: DynamicCodingKey(stringValue: "name"))
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            try container.encode(value, forKey: DynamicCodingKey(stringValue: key))
        }
    }
}

// MARK: - WEParticleOperator

public struct WEParticleOperator: Codable, Equatable, Sendable {
    public var name: String
    public var properties: [String: WESceneSettingValue]

    public init(name: String, properties: [String: WESceneSettingValue] = [:]) {
        self.name = name
        self.properties = properties
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        name = try container.decode(String.self, forKey: DynamicCodingKey(stringValue: "name"))
        var props: [String: WESceneSettingValue] = [:]
        for key in container.allKeys where key.stringValue != "name" {
            props[key.stringValue] = try container.decode(WESceneSettingValue.self, forKey: key)
        }
        properties = props
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        try container.encode(name, forKey: DynamicCodingKey(stringValue: "name"))
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            try container.encode(value, forKey: DynamicCodingKey(stringValue: key))
        }
    }
}

// MARK: - WEParticleRenderer

public struct WEParticleRenderer: Codable, Equatable, Sendable {
    public var name: String
    public var properties: [String: WESceneSettingValue]

    public init(name: String, properties: [String: WESceneSettingValue] = [:]) {
        self.name = name
        self.properties = properties
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        name = try container.decode(String.self, forKey: DynamicCodingKey(stringValue: "name"))
        var props: [String: WESceneSettingValue] = [:]
        for key in container.allKeys where key.stringValue != "name" {
            props[key.stringValue] = try container.decode(WESceneSettingValue.self, forKey: key)
        }
        properties = props
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        try container.encode(name, forKey: DynamicCodingKey(stringValue: "name"))
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            try container.encode(value, forKey: DynamicCodingKey(stringValue: key))
        }
    }
}

// MARK: - WEParticleControlPoint

public struct WEParticleControlPoint: Codable, Equatable, Sendable {
    public var index: Int
    public var flags: UInt32
    public var offset: SIMD3<Float>?

    public init(index: Int, flags: UInt32 = 0, offset: SIMD3<Float>? = nil) {
        self.index = index
        self.flags = flags
        self.offset = offset
    }

    private enum CodingKeys: String, CodingKey {
        case index = "id"
        case flags, offset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try WEParticleNumberDecoding.decodeInt(from: c, forKey: .index) ?? 0
        flags = UInt32(try WEParticleNumberDecoding.decodeInt(from: c, forKey: .flags) ?? 0)
        if let s = try c.decodeIfPresent(String.self, forKey: .offset) {
            offset = try WEVectorParser.parseVec3(s)
        } else {
            offset = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(index, forKey: .index)
        if flags != 0 { try c.encode(flags, forKey: .flags) }
        if let o = offset {
            try c.encode(WEVectorParser.formatVec3(o), forKey: .offset)
        }
    }
}

// MARK: - Number Decoding Helpers

/// Helpers for decoding numeric fields that may appear as JSON numbers or quoted strings.
/// Wallpaper Engine particle JSON frequently encodes numbers as strings (e.g. "1.5").
public enum WEParticleNumberDecoding {

    /// Decode a Float from a keyed container, accepting both number and string encodings.
    public static func decodeFloat<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Float? {
        if let f = try? container.decode(Float.self, forKey: key) {
            return f
        }
        if let s = try? container.decode(String.self, forKey: key),
           let f = Float(s) {
            return f
        }
        // Try decoding as WESceneSettingValue (handles {"value": "..."} form)
        if let val = try? container.decode(WESceneSettingValue.self, forKey: key) {
            return WEParticleValueExtractor.floatValue(from: val)
        }
        return nil
    }

    /// Decode an Int from a keyed container, accepting both number and string encodings.
    public static func decodeInt<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Int? {
        if let i = try? container.decode(Int.self, forKey: key) {
            return i
        }
        if let s = try? container.decode(String.self, forKey: key),
           let i = Int(s) {
            return i
        }
        if let val = try? container.decode(WESceneSettingValue.self, forKey: key) {
            return WEParticleValueExtractor.intValue(from: val)
        }
        return nil
    }
}

// MARK: - Value Extraction from WESceneSettingValue

/// Extracts typed values from WESceneSettingValue, handling the various
/// encoding forms used in Wallpaper Engine particle JSON.
public enum WEParticleValueExtractor {

    /// Extract a Float from a WESceneSettingValue.
    /// Handles: .double, .int, .string("1.5"), .object({"value": "1.5"})
    public static func floatValue(from value: WESceneSettingValue) -> Float? {
        switch value {
        case .double(let d): return Float(d)
        case .int(let i): return Float(i)
        case .string(let s): return Float(s)
        case .object(let dict):
            if let inner = dict["value"] {
                return floatValue(from: inner)
            }
            return nil
        default: return nil
        }
    }

    /// Extract an Int from a WESceneSettingValue.
    public static func intValue(from value: WESceneSettingValue) -> Int? {
        switch value {
        case .int(let i): return i
        case .double(let d): return Int(d)
        case .string(let s): return Int(s)
        case .object(let dict):
            if let inner = dict["value"] {
                return intValue(from: inner)
            }
            return nil
        default: return nil
        }
    }

    /// Extract a SIMD3<Float> from a WESceneSettingValue.
    /// Handles: .string("0.5 1.0 0.0"), .array([0.5, 1.0, 0.0]), .object({"value": "0.5 1.0 0.0"}),
    /// .double(N) / .int(N) → vec3(N, N, N) (common for distancemin/distancemax).
    public static func vec3Value(from value: WESceneSettingValue) -> SIMD3<Float>? {
        switch value {
        case .string(let s):
            return try? WEVectorParser.parseVec3(s)
        case .array(let arr):
            guard arr.count == 3 else { return nil }
            guard let x = floatValue(from: arr[0]),
                  let y = floatValue(from: arr[1]),
                  let z = floatValue(from: arr[2]) else { return nil }
            return SIMD3<Float>(x, y, z)
        case .double(let d):
            // Single number broadcast to all components (linux ref parseVec3 behavior)
            let v = Float(d)
            return SIMD3<Float>(v, v, v)
        case .int(let i):
            let v = Float(i)
            return SIMD3<Float>(v, v, v)
        case .object(let dict):
            if let inner = dict["value"] {
                return vec3Value(from: inner)
            }
            return nil
        default: return nil
        }
    }

    /// Extract a Bool from a WESceneSettingValue.
    public static func boolValue(from value: WESceneSettingValue) -> Bool? {
        switch value {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .string(let s):
            switch s.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    /// Extract a String from a WESceneSettingValue.
    /// Handles: .string, .object({"value": "..."}).
    public static func stringValue(from value: WESceneSettingValue) -> String? {
        switch value {
        case .string(let s): return s
        case .object(let obj):
            if let v = obj["value"], case .string(let s) = v {
                return s
            }
            return nil
        default: return nil
        }
    }
}
