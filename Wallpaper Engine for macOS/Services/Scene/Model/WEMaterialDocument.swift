//
//  WEMaterialDocument.swift
//  Wallpaper Engine for macOS
//
//  Represents a Wallpaper Engine material JSON file (e.g.
//  "materials/Splash.json"). Contains one or more render passes,
//  each specifying a shader, textures, blend mode, and combos.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.6
//

import Foundation

public struct WEMaterialDocument: Codable, Equatable, Sendable {
    public var passes: [WEMaterialPass]

    public init(passes: [WEMaterialPass]) {
        self.passes = passes
    }
}

public struct WEMaterialPass: Codable, Equatable, Sendable {
    public var shader: String
    public var textures: [String?]
    public var blending: String?
    public var cullmode: String?
    public var depthtest: String?
    public var depthwrite: String?
    public var combos: [String: Int]?
    public var constantshadervalues: [String: WESceneSettingValue]?

    public init(
        shader: String,
        textures: [String?] = [],
        blending: String? = nil,
        cullmode: String? = nil,
        depthtest: String? = nil,
        depthwrite: String? = nil,
        combos: [String: Int]? = nil,
        constantshadervalues: [String: WESceneSettingValue]? = nil
    ) {
        self.shader = shader
        self.textures = textures
        self.blending = blending
        self.cullmode = cullmode
        self.depthtest = depthtest
        self.depthwrite = depthwrite
        self.combos = combos
        self.constantshadervalues = constantshadervalues
    }

    private enum CodingKeys: String, CodingKey {
        case shader, textures, blending, cullmode, depthtest, depthwrite, combos, constantshadervalues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shader = try c.decode(String.self, forKey: .shader)
        textures = try c.decodeIfPresent([String?].self, forKey: .textures) ?? []
        blending = try c.decodeIfPresent(String.self, forKey: .blending)
        cullmode = try c.decodeIfPresent(String.self, forKey: .cullmode)
        depthtest = try c.decodeIfPresent(String.self, forKey: .depthtest)
        depthwrite = try c.decodeIfPresent(String.self, forKey: .depthwrite)
        combos = try c.decodeIfPresent([String: Int].self, forKey: .combos)
        constantshadervalues = try c.decodeIfPresent([String: WESceneSettingValue].self, forKey: .constantshadervalues)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shader, forKey: .shader)
        if !textures.isEmpty { try c.encode(textures, forKey: .textures) }
        try c.encodeIfPresent(blending, forKey: .blending)
        try c.encodeIfPresent(cullmode, forKey: .cullmode)
        try c.encodeIfPresent(depthtest, forKey: .depthtest)
        try c.encodeIfPresent(depthwrite, forKey: .depthwrite)
        try c.encodeIfPresent(combos, forKey: .combos)
        try c.encodeIfPresent(constantshadervalues, forKey: .constantshadervalues)
    }
}
