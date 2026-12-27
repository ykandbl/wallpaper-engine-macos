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

extension WEEffectDocument {
    /// A closed pair of persistent signed fields, followed by a composite
    /// which samples the unmodified image and the last field. Never opt an
    /// arbitrary multi-pass graph into this path or sample the current target.
    var supportsSignedFeedback: Bool {
        guard let fbos, fbos.count == 2, let passes, passes.count >= 3,
              let final = passes.last, final.target?.isEmpty != false,
              let bindings = final.bind, bindings.count == 2,
              fbos.allSatisfy({ $0.isSignedRG && $0.unique && (1...8192).contains($0.fit ?? 0) }),
              fbos[0].fit == fbos[1].fit,
              passes.allSatisfy({ $0.material?.isEmpty == false }) else { return false }
        let names = Set(fbos.map(\.name))
        guard names.count == 2, !names.contains("previous"), !names.contains("") else { return false }
        var last: String?
        var firstInput: String?
        for pass in passes.dropLast() {
            guard let target = pass.target, names.contains(target),
                  let inputs = pass.bind, inputs.count == 1, let input = inputs.first,
                  input.index == 0, input.name != target, names.contains(input.name),
                  last == nil || input.name == last else { return false }
            if firstInput == nil { firstInput = input.name }
            last = target
        }
        return last == firstInput
            && bindings.contains { $0.name == "previous" && $0.index == 0 }
            && bindings.contains { $0.name == last && (1..<16).contains($0.index) }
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
    public var format: String?
    /// Long edge in texels for fixed-resolution simulation buffers.
    public var fit: Int?
    public var unique: Bool

    public var isSignedRG: Bool { format?.lowercased() == "rg1616f" }

    public func fittedSize(width: Int, height: Int) -> (width: Int, height: Int)? {
        guard isSignedRG, let fit, (1...8192).contains(fit), width > 0, height > 0 else { return nil }
        let factor = Double(fit) / Double(max(width, height))
        return (max(1, Int((Double(width) * factor).rounded())),
                max(1, Int((Double(height) * factor).rounded())))
    }

    public init(name: String, scale: Int = 1, format: String? = nil, fit: Int? = nil, unique: Bool = false) {
        self.name = name
        self.scale = scale
        self.format = format
        self.fit = fit
        self.unique = unique
    }

    private enum CodingKeys: String, CodingKey {
        case name, scale, format, fit, unique
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        scale = try container.decodeIfPresent(Int.self, forKey: .scale) ?? 1
        format = try container.decodeIfPresent(String.self, forKey: .format)
        fit = try? container.decode(Int.self, forKey: .fit)
        unique = (try? container.decode(Bool.self, forKey: .unique)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(scale, forKey: .scale)
        try container.encodeIfPresent(format, forKey: .format)
        try container.encodeIfPresent(fit, forKey: .fit)
        if unique { try container.encode(true, forKey: .unique) }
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
