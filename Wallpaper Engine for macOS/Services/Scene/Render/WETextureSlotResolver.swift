//
//  WETextureSlotResolver.swift
//  Wallpaper Engine for macOS
//
//  Resolves texture arrays from material/effect pass JSON into
//  ordered slot bindings (0..7) for fragment shader texture arguments.
//
//  For material passes: textures array maps directly to slots 0..N.
//  For effect passes: slot 0 = ping-pong input, slots 1+ = extra textures.
//  WESceneEffectPass.textures can override specific slots.
//  Nil/missing slots get a 1×1 transparent black fallback texture.
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//
//  Validates: Requirements 11.1, 11.3, 11.4, 6.3, 6.8
//

import Foundation
import Metal

public enum WETextureSlotResolver {

    /// Maximum texture slots supported per pass.
    public static let maxSlots = 8

    // MARK: - Material Pass Resolution

    /// Resolves texture slots for a material pass.
    /// - Parameters:
    ///   - passTextures: Loaded textures from the material pass (ordered by slot index).
    ///   - fallback: 1×1 transparent black fallback texture for nil slots.
    /// - Returns: Array of exactly `maxSlots` textures (nil slots filled with fallback).
    public static func resolveMaterialPass(
        passTextures: [MTLTexture?],
        fallback: MTLTexture
    ) -> [MTLTexture] {
        var result = [MTLTexture](repeating: fallback, count: maxSlots)
        for (i, tex) in passTextures.prefix(maxSlots).enumerated() {
            if let tex = tex {
                result[i] = tex
            }
        }
        return result
    }

    // MARK: - Effect Pass Resolution

    /// Resolves texture slots for an effect pass.
    /// - Parameters:
    ///   - pingPongInput: The current ping-pong buffer to read from (bound to slot 0).
    ///   - effectPassTextures: Extra textures defined in the effect material (slots 1+).
    ///   - sceneOverrides: Optional texture overrides from WESceneEffectPass.textures.
    ///   - overrideTextures: Pre-loaded textures corresponding to sceneOverrides indices.
    ///   - fallback: 1×1 transparent black fallback texture for nil slots.
    /// - Returns: Array of exactly `maxSlots` textures.
    public static func resolveEffectPass(
        pingPongInput: MTLTexture,
        effectPassTextures: [MTLTexture?],
        sceneOverrides: [String?]?,
        overrideTextures: [MTLTexture?]?,
        fallback: MTLTexture
    ) -> [MTLTexture] {
        var result = [MTLTexture](repeating: fallback, count: maxSlots)

        // Slot 0 is always the ping-pong input
        result[0] = pingPongInput

        // Slots 1+ from effect material textures
        for (i, tex) in effectPassTextures.prefix(maxSlots - 1).enumerated() {
            if let tex = tex {
                result[i + 1] = tex
            }
        }

        // Apply scene-level overrides (WESceneEffectPass.textures)
        if let overrides = sceneOverrides, let overrideTex = overrideTextures {
            for (i, override_) in overrides.prefix(maxSlots).enumerated() {
                // Only override if the scene specifies a non-nil, non-empty texture name
                if let name = override_, !name.isEmpty, i < overrideTex.count {
                    if let tex = overrideTex[i] {
                        result[i] = tex
                    }
                }
            }
        }

        return result
    }

    // MARK: - Fallback Texture

    /// Creates a 1×1 transparent black texture for unbound slots.
    public static func makeFallbackTexture(device: MTLDevice) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = .shaderRead
        desc.storageMode = .managed
        guard let texture = device.makeTexture(descriptor: desc) else {
            return nil
        }
        // Fill with transparent black (0, 0, 0, 0)
        var pixel: UInt32 = 0
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &pixel,
            bytesPerRow: 4
        )
        return texture
    }
}
