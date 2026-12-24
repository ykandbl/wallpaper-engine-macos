//
//  WETextureResolution.swift
//  Wallpaper Engine for macOS
//
//  Computes the g_TextureNResolution uniform value for WE shaders.
//  Format: vec4(textureWidth, textureHeight, containerWidth, containerHeight)
//
//  This matches the WE engine convention where:
//    - .x .y = the GPU texture dimensions (typically power-of-two, padded)
//    - .z .w = the actual content dimensions (the visible area)
//  For non-padded textures, container dimensions equal texture dimensions.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 11.2
//

import Foundation
import simd

public enum WETextureResolution {
    /// Computes the resolution uniform for a texture.
    /// Returns vec4(textureWidth, textureHeight, containerWidth, containerHeight).
    /// For non-padded textures, container dimensions equal texture dimensions.
    public static func resolution(
        textureWidth: Int, textureHeight: Int,
        containerWidth: Int, containerHeight: Int
    ) -> SIMD4<Float> {
        let tw = Float(max(textureWidth, 1))
        let th = Float(max(textureHeight, 1))
        let cw = Float(max(containerWidth, 1))
        let ch = Float(max(containerHeight, 1))
        return SIMD4<Float>(tw, th, cw, ch)
    }

    /// Convenience: when the texture has no POT padding (container == texture).
    public static func resolution(width: Int, height: Int) -> SIMD4<Float> {
        return resolution(
            textureWidth: width, textureHeight: height,
            containerWidth: width, containerHeight: height
        )
    }
}

