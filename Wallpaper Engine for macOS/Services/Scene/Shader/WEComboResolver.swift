//
//  WEComboResolver.swift
//  Wallpaper Engine for macOS
//
//  Resolves shader combo defines from multiple priority sources.
//  Priority (highest to lowest):
//    1. Material/Effect pass `combos` field
//    2. Effect-level combo overrides
//    3. Shader metadata `[COMBO]` annotation defaults
//    4. Default value: 0
//
//  Also provides deterministic cache key generation for combo-aware
//  shader compilation.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 3.1, 3.2, 3.3
//

import Foundation
import CryptoKit

public enum WEComboResolver {

    /// Resolves combo defines from multiple sources with priority.
    ///
    /// - Parameters:
    ///   - passCombos: Combos from the material/effect pass JSON (highest priority)
    ///   - effectCombos: Combos from the effect-level override
    ///   - metadataDefaults: Combos from shader `[COMBO]` annotations
    /// - Returns: Merged combo dictionary with all names resolved to values.
    public static func resolve(
        passCombos: [String: Int]?,
        effectCombos: [String: Int]? = nil,
        metadataDefaults: [WEShaderMetadataParser.WEComboDescriptor]? = nil
    ) -> [String: Int] {
        var result: [String: Int] = [:]

        // Start with metadata defaults (lowest priority)
        if let defaults = metadataDefaults {
            for combo in defaults {
                result[combo.name] = combo.defaultValue
            }
        }

        // Override with effect-level combos
        if let effectCombos = effectCombos {
            for (k, v) in effectCombos {
                result[k] = v
            }
        }

        // Override with pass-level combos (highest priority)
        if let passCombos = passCombos {
            for (k, v) in passCombos {
                result[k] = v
            }
        }

        return result
    }

    /// Generates a deterministic cache key component from a combo dictionary.
    /// The output is a sorted JSON string suitable for inclusion in a SHA-256 hash.
    ///
    /// Two identical combo dictionaries always produce the same string.
    /// Two different combo dictionaries always produce different strings.
    public static func cacheKeyComponent(combos: [String: Int]) -> String {
        guard !combos.isEmpty else { return "{}" }
        let sorted = combos.sorted { $0.key < $1.key }
        let pairs = sorted.map { "\"\($0.key)\":\($0.value)" }
        return "{\(pairs.joined(separator: ","))}"
    }

    /// Generates a full SHA-256 cache key from preprocessed GLSL source + combo dict.
    public static func cacheKey(glslSource: String, combos: [String: Int]) -> String {
        let input = glslSource + "|" + cacheKeyComponent(combos: combos)
        let data = Data(input.utf8)
        let hash = SHA256.hash(data: data)
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
