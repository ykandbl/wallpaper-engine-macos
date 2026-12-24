//
//  SceneQualityConfig.swift
//  Wallpaper Engine for macOS
//
//  Quality settings consumed at scene load time. Constructed by
//  SceneWallpaperViewModel from EffectivePerformanceConfig + GlobalSettings.
//
//  This file MUST stay Foundation-only so it can be linked into the
//  SPM test harness via a symbolic link under
//  `WallpaperEngineMacTests/Sources/WallpaperEngineMacSourcesUnderTest/`.
//  Do NOT add `import Cocoa` / `import SwiftUI` / `import Metal` here.
//
//  Validates: Requirements 2.1–2.4, 4.1–4.3, 5.1–5.4, 7.3–7.5
//  Feature: rendering-quality-settings
//

import Foundation

// MARK: - SceneQualityConfig

/// Encapsulates all quality settings needed at scene load time.
/// Constructed by SceneWallpaperViewModel from EffectivePerformanceConfig + GlobalSettings.
struct SceneQualityConfig: Equatable {
    let renderQuality: RenderQuality
    let sceneOptimizationMode: SceneOptimizationMode
    let particleQuality: ParticleQuality
    let textureResolution: GSTextureResolutionQuality
    let antiAliasing: GSAntiAliasingQuality

    init(
        renderQuality: RenderQuality = .high,
        sceneOptimizationMode: SceneOptimizationMode = .energySaving,
        particleQuality: ParticleQuality = .high,
        textureResolution: GSTextureResolutionQuality = .automatic,
        antiAliasing: GSAntiAliasingQuality = .none
    ) {
        self.renderQuality = renderQuality
        self.sceneOptimizationMode = sceneOptimizationMode
        self.particleQuality = particleQuality
        self.textureResolution = textureResolution
        self.antiAliasing = antiAliasing
    }
}

// MARK: - RenderQuality + resolutionScale

extension RenderQuality {
    /// FBO resolution scale factor. Applied to drawable dimensions when
    /// creating offscreen render targets.
    /// Validates: Requirements 2.1 (low→0.5), 2.2 (medium→0.75), 2.3 (high→1.0), 2.4 (ultra→1.0)
    var resolutionScale: Float {
        switch self {
        case .low:    return 0.5
        case .medium: return 0.75
        case .high:   return 1.0
        case .ultra:  return 1.0
        }
    }
}

// MARK: - GSTextureResolutionQuality + downsampleFactor

extension GSTextureResolutionQuality {
    /// Texture downsample factor. Applied to texture dimensions at upload time.
    /// Validates: Requirements 4.1 (highPerformance→0.5), 4.2 (highQuality→1.0), 4.3 (automatic→1.0)
    var downsampleFactor: Float {
        switch self {
        case .highPerformance: return 0.5
        case .highQuality:     return 1.0
        case .automatic:       return 1.0
        }
    }
}

// MARK: - GSAntiAliasingQuality + sampleCount

extension GSAntiAliasingQuality {
    /// MSAA sample count for Metal render pass configuration.
    /// Validates: Requirements 5.1 (none→1), 5.2 (msaa_x2→2), 5.3 (msaa_x4→4), 5.4 (msaa_x8→8)
    var sampleCount: Int {
        switch self {
        case .none:    return 1
        case .msaa_x2: return 2
        case .msaa_x4: return 4
        case .msaa_x8: return 8
        }
    }
}
