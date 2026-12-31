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
    /// One direct framebuffer pass, with no intermediate targets or named inputs.
    var isDirectFilter: Bool {
        guard (fbos ?? []).isEmpty, let passes, passes.count == 1, let pass = passes.first else { return false }
        return pass.material?.isEmpty == false && pass.target?.isEmpty != false && (pass.bind ?? []).isEmpty
    }

    /// Frame-local light shafts, depth-of-field and glow. Validate the full
    /// write/read sequence, independent of file paths and authored names.
    var supportsLocalBlur: Bool { supportsLocalBlur(fullscreenInput: false) }

    func supportsLocalBlur(fullscreenInput: Bool) -> Bool {
        guard let fbos, let passes, let final = passes.last,
              final.target?.isEmpty != false,
              fbos.count == 2 || fbos.count == 5 || fbos.count == 8,
              Set(fbos.map(\.name)).count == fbos.count,
              fbos.allSatisfy({ !$0.name.isEmpty && $0.name != "previous" && $0.fit == nil }),
              passes.allSatisfy({ $0.material?.isEmpty == false }) else { return false }
        func samples(_ pass: WEEffectPass, _ slots: [Int: String]) -> Bool {
            guard let inputs = pass.bind, inputs.count == slots.count else { return false }
            return slots.allSatisfy { slot, name in
                inputs.contains { $0.index == slot && $0.name == name }
            }
        }
        func field(_ i: Int, _ scale: Int, _ format: String = "rgba_backbuffer") -> String? {
            fbos.first { $0.name == passes[i].target && $0.scale == scale && $0.format == format }?.name
        }
        // Downsample → cast → horizontal/vertical blur → combine with
        // the original image. No feedback across frames, no read/write alias.
        // A cropped image has a different coordinate space. Its light
        // shafts are not interchangeable with a full-frame postprocess.
        if fullscreenInput, fbos.count == 2, passes.count == 5,
           let a = field(0, 2), let b = field(1, 2) {
            return a != b && passes[2].target == a && passes[3].target == b
                && samples(passes[0], [0: "previous"]) && samples(passes[1], [0: a])
                && samples(passes[2], [0: b]) && samples(passes[3], [0: a])
                && samples(final, [0: b, 1: "previous"])
        }
        if fbos.count == 5, passes.count == 7,
           let low = field(0, 4), let depth = field(1, 4, "rg88"),
           let x = field(2, 1), let y = field(3, 1), let blurred = field(4, 4) {
            return low != blurred && x != y && passes[5].target == low
                && samples(passes[0], [0: "previous"]) && samples(passes[1], [0: low])
                && samples(passes[2], [0: "previous", 2: depth])
                && samples(passes[3], [0: x, 1: "previous", 2: depth])
                && samples(passes[4], [0: low, 1: depth])
                && samples(passes[5], [0: blurred, 2: depth])
                && samples(final, [0: low, 1: y, 2: depth])
        }
        guard fbos.count == 8, passes.count == 16 else { return false }
        var levels = ["previous"]
        for level in 0..<4 {
            let i = level * 3, scale = 2 << level
            guard let a = field(i, scale), let b = field(i + 1, scale), a != b,
                  passes[i + 2].target == a,
                  samples(passes[i], [0: levels[level]]), samples(passes[i + 1], [0: a]),
                  samples(passes[i + 2], [0: b]) else { return false }
            levels.append(a)
        }
        for i in 0..<3 {
            guard passes[12 + i].target == levels[3 - i],
                  samples(passes[12 + i], [0: levels[4 - i]]) else { return false }
        }
        return samples(final, [0: levels[1], 2: "previous"])
    }

    /// Fullscreen image filters can keep a snapshot, or update a mask in
    /// two alternating fields before compositing onto a cached snapshot.
    /// Do not admit arbitrary graphs, self-sampling or unknown pixel formats.
    var supportsScreenCache: Bool {
        guard let fbos, let passes, let final = passes.last,
              final.target?.isEmpty != false,
              passes.allSatisfy({ $0.material?.isEmpty == false }),
              Set(fbos.map(\.name)).count == fbos.count,
              fbos.allSatisfy({ !$0.name.isEmpty && $0.name != "previous" && $0.scale == 1 }) else {
            return false
        }
        func mask(_ field: WEEffectFbo) -> Bool {
            field.format == "rgba8888" && (1...4096).contains(field.fit ?? 0)
        }
        func snapshot(_ field: WEEffectFbo) -> Bool {
            field.format == "rgba_backbuffer" && field.unique && field.fit == nil
        }
        func samples(_ pass: WEEffectPass, _ names: String...) -> Bool {
            guard let inputs = pass.bind, inputs.count == names.count else { return false }
            return names.enumerated().allSatisfy { slot, name in
                inputs.contains { $0.index == slot && $0.name == name }
            }
        }
        if fbos.count == 1, passes.count == 2 {
            let field = fbos[0]
            return (mask(field) || snapshot(field)) && passes[0].target == field.name
                && samples(passes[0], "previous")
                && (samples(final, field.name) || samples(final, field.name, "previous"))
        }
        guard fbos.count == 3, passes.count == 4,
              let a = fbos.first(where: { $0.name == passes[0].target }), mask(a),
              let b = fbos.first(where: { $0.name == passes[1].target }), mask(b),
              a.name != b.name, a.fit == b.fit,
              let cache = fbos.first(where: { $0.name == passes[2].target }), snapshot(cache)
        else { return false }
        return samples(passes[0], b.name) && samples(passes[1], a.name)
            && samples(passes[2], b.name, "previous") && samples(final, cache.name)
    }

    // Hidden dependencies are still texture producers. Only retain explicitly
    // linked layers whose composite is actually sampled by the referring effect.
    static func compositeSourceIDs(
        in images: [WESceneObject], accepts: (String) -> Bool
    ) -> Set<Int> {
        var result = Set<Int>()
        for image in images {
            guard case .array(let refs) = image.extras["dependencies"] else { continue }
            let textures = Set((image.effects ?? []).flatMap { effect in
                (effect.passes ?? []).flatMap { pass in (pass.textures ?? []).compactMap { $0 } }
            })
            for ref in refs {
                guard case .int(let id) = ref, id != image.id,
                      textures.contains("_rt_imageLayerComposite_\(id)_a") else { continue }
                result.insert(id)
            }
        }
        guard !result.isEmpty else { return [] }
        return Set(images.compactMap { source -> Int? in
            guard result.contains(source.id), source.visibilityRule.isPermanentlyHidden,
                  source.image != nil, !source.fullscreen, source.colorBlendMode == 0,
                  source.size.x >= 1, source.size.y >= 1, source.size.x <= 4096, source.size.y <= 4096,
                  let effects = source.effects, effects.count == 1, let file = effects[0].file,
                  !file.isEmpty, accepts(file) else { return nil }
            return source.id
        })
    }

    /// A private half-resolution float field feeds a full-resolution sheet.
    /// A final copy exposes the sheet. Each pass samples only an earlier write.
    var supportsRetainedComposite: Bool {
        guard let fbos, fbos.count == 2,
              let passes, passes.count == 3, passes.allSatisfy({ $0.material?.isEmpty == false }),
              let first = passes[0].target, let second = passes[1].target, first != second,
              fbos.allSatisfy({ $0.unique && !$0.name.isEmpty && $0.name != "previous" && $0.fit == nil }),
              let field = fbos.first(where: { $0.name == first }),
              let sheet = fbos.first(where: { $0.name == second }),
              field.format == "rgba16161616f", field.scale == 2,
              sheet.format == "rgba8888", sheet.scale == 1,
              passes[0].bind?.isEmpty != false, passes[2].target?.isEmpty != false else { return false }
        func reads(_ pass: WEEffectPass, _ name: String) -> Bool {
            guard let bindings = pass.bind, bindings.count == 1 else { return false }
            return bindings[0].index == 0 && bindings[0].name == name
        }
        return reads(passes[1], first) && reads(passes[2], second)
    }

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
        guard isSignedRG || format == "rgba8888", let fit, (1...8192).contains(fit), width > 0, height > 0 else { return nil }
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
