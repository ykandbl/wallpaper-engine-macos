//
//  WEScene.swift
//  Wallpaper Engine for macOS
//
//  Top-level scene.json data model. Decodes camera, general settings,
//  and the objects array. Unknown fields are preserved in `extras`
//  for round-trip fidelity.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.3
//

import Foundation
import simd

// MARK: - WEScene

public struct WEScene: Equatable, Sendable {
    public var camera: WESceneCamera
    public var general: WESceneGeneral
    public var objects: [WESceneObject]
    public var version: Int?
    /// Any top-level keys not explicitly modeled.
    public var extras: [String: WESceneSettingValue]

    public init(
        camera: WESceneCamera,
        general: WESceneGeneral,
        objects: [WESceneObject],
        version: Int? = nil,
        extras: [String: WESceneSettingValue] = [:]
    ) {
        self.camera = camera
        self.general = general
        self.objects = objects
        self.version = version
        self.extras = extras
    }
}

extension WEScene: Codable {
    private enum CodingKeys: String, CodingKey {
        case camera, general, objects, version
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        camera = try c.decode(WESceneCamera.self, forKey: .camera)
        general = try c.decode(WESceneGeneral.self, forKey: .general)
        objects = try c.decodeIfPresent([WESceneObject].self, forKey: .objects) ?? []
        version = try c.decodeIfPresent(Int.self, forKey: .version)

        // Collect extras
        let allKeys = try decoder.container(keyedBy: DynamicCodingKey.self)
        let knownKeys: Set<String> = ["camera", "general", "objects", "version"]
        var ext: [String: WESceneSettingValue] = [:]
        for key in allKeys.allKeys where !knownKeys.contains(key.stringValue) {
            ext[key.stringValue] = try allKeys.decode(WESceneSettingValue.self, forKey: key)
        }
        extras = ext
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(camera, forKey: .camera)
        try c.encode(general, forKey: .general)
        try c.encode(objects, forKey: .objects)
        try c.encodeIfPresent(version, forKey: .version)

        var ext = encoder.container(keyedBy: DynamicCodingKey.self)
        for (k, v) in extras {
            try ext.encode(v, forKey: DynamicCodingKey(stringValue: k))
        }
    }
}

// MARK: - WESceneCamera

public struct WESceneCamera: Codable, Equatable, Sendable {
    public var eye: SIMD3<Float>
    public var center: SIMD3<Float>
    public var up: SIMD3<Float>

    public init(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) {
        self.eye = eye
        self.center = center
        self.up = up
    }

    private enum CodingKeys: String, CodingKey { case eye, center, up }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eye = try WEVectorParser.parseVec3(c.decode(String.self, forKey: .eye))
        center = try WEVectorParser.parseVec3(c.decode(String.self, forKey: .center))
        up = try WEVectorParser.parseVec3(c.decode(String.self, forKey: .up))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(WEVectorParser.formatVec3(eye), forKey: .eye)
        try c.encode(WEVectorParser.formatVec3(center), forKey: .center)
        try c.encode(WEVectorParser.formatVec3(up), forKey: .up)
    }
}

// MARK: - WESceneGeneral

public struct WESceneGeneral: Equatable, Sendable {
    public var orthogonalprojection: WEOrthoProjection?
    public var clearcolor: SIMD3<Float>
    public var clearenabled: Bool
    public var ambientcolor: SIMD3<Float>
    public var bloom: Bool
    public var nearz: Float
    public var farz: Float
    public var fov: Float
    /// All other general fields preserved for round-trip.
    public var extras: [String: WESceneSettingValue]

    public init(
        orthogonalprojection: WEOrthoProjection? = nil,
        clearcolor: SIMD3<Float> = SIMD3<Float>(0.7, 0.7, 0.7),
        clearenabled: Bool = true,
        ambientcolor: SIMD3<Float> = SIMD3<Float>(0.3, 0.3, 0.3),
        bloom: Bool = false,
        nearz: Float = 0.01,
        farz: Float = 10000,
        fov: Float = 50,
        extras: [String: WESceneSettingValue] = [:]
    ) {
        self.orthogonalprojection = orthogonalprojection
        self.clearcolor = clearcolor
        self.clearenabled = clearenabled
        self.ambientcolor = ambientcolor
        self.bloom = bloom
        self.nearz = nearz
        self.farz = farz
        self.fov = fov
        self.extras = extras
    }
}

extension WESceneGeneral: Codable {
    private enum CodingKeys: String, CodingKey {
        case orthogonalprojection, clearcolor, clearenabled
        case ambientcolor, bloom, nearz, farz, fov
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orthogonalprojection = try c.decodeIfPresent(WEOrthoProjection.self, forKey: .orthogonalprojection)

        if let s = try c.decodeIfPresent(String.self, forKey: .clearcolor) {
            clearcolor = try WEVectorParser.parseVec3(s)
        } else { clearcolor = SIMD3<Float>(0.7, 0.7, 0.7) }

        clearenabled = try c.decodeIfPresent(Bool.self, forKey: .clearenabled) ?? true

        if let s = try c.decodeIfPresent(String.self, forKey: .ambientcolor) {
            ambientcolor = try WEVectorParser.parseVec3(s)
        } else { ambientcolor = SIMD3<Float>(0.3, 0.3, 0.3) }

        bloom = (try? Self.decodeBoolOrWrapped(from: c, forKey: .bloom)) ?? false
        nearz = try c.decodeIfPresent(Float.self, forKey: .nearz) ?? 0.01
        farz = try c.decodeIfPresent(Float.self, forKey: .farz) ?? 10000
        fov = try c.decodeIfPresent(Float.self, forKey: .fov) ?? 50
        let allKeys = try decoder.container(keyedBy: DynamicCodingKey.self)
        let knownKeys: Set<String> = [
            "orthogonalprojection", "clearcolor", "clearenabled",
            "ambientcolor", "bloom", "nearz", "farz", "fov"
        ]
        var ext: [String: WESceneSettingValue] = [:]
        for key in allKeys.allKeys where !knownKeys.contains(key.stringValue) {
            ext[key.stringValue] = try allKeys.decode(WESceneSettingValue.self, forKey: key)
        }
        extras = ext
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(orthogonalprojection, forKey: .orthogonalprojection)
        try c.encode(WEVectorParser.formatVec3(clearcolor), forKey: .clearcolor)
        try c.encode(clearenabled, forKey: .clearenabled)
        try c.encode(WEVectorParser.formatVec3(ambientcolor), forKey: .ambientcolor)
        try c.encode(bloom, forKey: .bloom)
        try c.encode(nearz, forKey: .nearz)
        try c.encode(farz, forKey: .farz)
        try c.encode(fov, forKey: .fov)

        var ext = encoder.container(keyedBy: DynamicCodingKey.self)
        for (k, v) in extras {
            try ext.encode(v, forKey: DynamicCodingKey(stringValue: k))
        }
    }

    fileprivate static func decodeBoolOrWrapped<K: CodingKey>(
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

    fileprivate static func extractBool(from value: WESceneSettingValue) -> Bool? {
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
}

// MARK: - WEOrthoProjection

public struct WEOrthoProjection: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

// MARK: - DynamicCodingKey

struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
