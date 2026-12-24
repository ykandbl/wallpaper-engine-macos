//
//  WEEffectDocument.swift
//  Wallpaper Engine for macOS
//
//  Represents a Wallpaper Engine effect JSON file (e.g.
//  "effects/foliagesway/effect.json"). M1 parses but does not
//  render effects — they are deferred to M2.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.7
//

import Foundation

public struct WEEffectDocument: Codable, Equatable, Sendable {
    public var version: Int?
    public var name: String?
    public var description: String?
    public var group: String?
    public var replacementkey: String?
    public var preview: String?
    public var passes: [WEEffectPass]?
    public var dependencies: [String]?
    /// Named FBO declarations consumed by multi-pass effects.
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPImageObject.h:39-40
    /// (`std::vector<WPEffectFbo> fbos`) and is populated from the optional
    /// top-level `"fbos"` array in effect.json — e.g. shine declares
    /// `_rt_HalfCompoBuffer1` / `_rt_HalfCompoBuffer2` at scale=2 (half res).
    /// Single-pass effects (shake / waterwaves) leave this nil → renderer
    /// falls back to the existing ping-pong A↔B path.
    public var fbos: [WEEffectFbo]?

    public init(
        version: Int? = nil,
        name: String? = nil,
        description: String? = nil,
        group: String? = nil,
        replacementkey: String? = nil,
        preview: String? = nil,
        passes: [WEEffectPass]? = nil,
        dependencies: [String]? = nil,
        fbos: [WEEffectFbo]? = nil
    ) {
        self.version = version
        self.name = name
        self.description = description
        self.group = group
        self.replacementkey = replacementkey
        self.preview = preview
        self.passes = passes
        self.dependencies = dependencies
        self.fbos = fbos
    }
}

/// Effect pass declaration, parsed from `passes[i]` of effect.json.
///
/// `target` and `bind` drive multi-pass effect FBO topology — the renderer
/// resolves them against a per-effect `fboMap: [String: MTLTexture]` to
/// determine pass output (target) and inputs (bind, by g_TextureN slot).
///
/// Single-pass effects (shake / waterwaves) leave `target` nil and `bind`
/// nil/empty → renderer falls back to the existing A→B ping-pong path,
/// preserving regression-safe behaviour.
public struct WEEffectPass: Codable, Equatable, Sendable {
    public var material: String?
    /// Output FBO name. Empty / nil = default (= renderer's ping-pong B).
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPMaterial.h:27
    /// (`std::string target` on `WPMaterialPass`) and parsing at
    /// catsout/wallpaper-scene-renderer/src/wpscene/WPMaterial.cpp:75.
    public var target: String?
    /// Input FBO bindings. Each item: shader's `g_Texture<index>` slot is
    /// bound to FBO named `name` (resolved via fboMap; supports `previous`
    /// alias and any name listed in `WEEffectDocument.fbos`).
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPMaterial.h:28
    /// (`std::vector<WPMaterialPassBindItem> bind`) + WPMaterial.cpp:76-83 parser.
    public var bind: [WEMaterialPassBindItem]?

    public init(
        material: String? = nil,
        target: String? = nil,
        bind: [WEMaterialPassBindItem]? = nil
    ) {
        self.material = material
        self.target = target
        self.bind = bind
    }
}

/// Per-effect named FBO declaration.
///
/// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPImageObject.h:32-37
/// (`class WPEffectFbo { name; format; scale {1}; }`).
///
/// `scale` is a divisor: 1 = object.size, 2 = half resolution,
/// 4 = quarter resolution. shine / godrays declare `scale: 2` so their
/// gaussian blur passes run on a half-resolution intermediate buffer.
public struct WEEffectFbo: Codable, Equatable, Sendable {
    public var name: String
    public var scale: Int
    /// Pixel format hint (e.g. "rgba_backbuffer"). Currently unused by the
    /// renderer — all named FBOs are allocated as bgra8Unorm. Reserved for
    /// future format-aware allocation.
    public var format: String?

    public init(name: String, scale: Int = 1, format: String? = nil) {
        self.name = name
        self.scale = scale
        self.format = format
    }

    private enum CodingKeys: String, CodingKey {
        case name, scale, format
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        scale = try container.decodeIfPresent(Int.self, forKey: .scale) ?? 1
        format = try container.decodeIfPresent(String.self, forKey: .format)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(scale, forKey: .scale)
        try container.encodeIfPresent(format, forKey: .format)
    }
}

/// Single bind entry within `WEEffectPass.bind`.
///
/// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPMaterial.h:13-19
/// (`class WPMaterialPassBindItem { name; index; }`).
///
/// `name` references either:
///   - `"previous"` — the most recent pass output (or material pass output
///     at effect entry), maintained by the renderer
///   - one of the names declared in `WEEffectDocument.fbos`
/// `index` is the fragment-shader sampler slot (`g_TextureN`).
public struct WEMaterialPassBindItem: Codable, Equatable, Sendable {
    public var name: String
    public var index: Int

    public init(name: String, index: Int) {
        self.name = name
        self.index = index
    }
}
