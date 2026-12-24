//
//  WEMouseTracker.swift
//  Wallpaper Engine for macOS
//
//  Lightweight struct that converts NSEvent.mouseLocation into
//  WE-normalized coordinates for parallax and shader uniforms.
//  Called once per frame in the render loop — no timer, no thread.
//
//  Mirrors CScene.cpp:366-394 updateMouse logic.
//
//  Pure Foundation type (no Metal dependency, SPM-testable).
//
//  Validates: Requirements 1.1, 1.3, 1.4, 1.5, 1.6, 2.4, 2.5
//

import Foundation
import AppKit
import simd

public struct WEMouseTracker {

    /// The display bounds this tracker is relative to (screen coordinates).
    public var displayBounds: CGRect

    /// UV crop range for aspect-fill mapping (from blit step).
    /// uvStart = (uvOffset.x, uvOffset.y), uvEnd = (uvOffset.x + uvScale.x, uvOffset.y + uvScale.y)
    public var uvStart: SIMD2<Float> = SIMD2<Float>(0, 0)
    public var uvEnd: SIMD2<Float> = SIMD2<Float>(1, 1)

    public init(displayBounds: CGRect = .zero) {
        self.displayBounds = displayBounds
    }

    /// Sample current mouse position. Returns (normalized, parallax).
    ///
    /// - `normalized`: for shaders (g_PointerPosition) and particle ControlPoints.
    ///   Maps mouse through UV crop range. Y=0 at bottom of viewport (OpenGL convention).
    /// - `parallax`: for parallax displacement calculation.
    ///   Same X as normalized, but Y is flipped (1 - normalizedY) then UV-mapped.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Wallpapers/CScene.cpp:366-394.
    public func sample() -> (normalized: SIMD2<Float>, parallax: SIMD2<Float>) {
        // Fallback: if display bounds are zero-size, return center
        guard displayBounds.width > 0 && displayBounds.height > 0 else {
            let center = SIMD2<Float>(0.5, 0.5)
            return (center, center)
        }

        // Get global mouse position (macOS: origin = bottom-left of primary screen)
        let mouseLocation = Self.currentMouseLocation()

        // Normalize to [0,1] relative to display bounds
        // macOS mouseLocation.y: 0 = bottom of screen (same as OpenGL/ref convention)
        let mouseX = Float((mouseLocation.x - displayBounds.origin.x) / displayBounds.width)
        let normalizedMouseY = Float((mouseLocation.y - displayBounds.origin.y) / displayBounds.height)

        // Clamp to [0,1]
        let clampedX = min(max(mouseX, 0), 1)
        let clampedNormY = min(max(normalizedMouseY, 0), 1)

        // Map through UV crop range (aspect-fill cropping)
        // Mirrors: m_mousePositionNormalized.x = uvs.ustart + mouseX * (uvs.uend - uvs.ustart)
        // Mirrors: m_mousePositionNormalized.y = uvs.vstart + normalizedMouseY * (uvs.vend - uvs.vstart)
        let normalizedX = uvStart.x + clampedX * (uvEnd.x - uvStart.x)
        let normalizedY = uvStart.y + clampedNormY * (uvEnd.y - uvStart.y)

        // Parallax uses flipped Y: mouseY = 1.0 - normalizedMouseY
        // Mirrors: this->m_mousePosition.x = this->m_mousePositionNormalized.x
        // Mirrors: this->m_mousePosition.y = uvs.vstart + mouseY * (uvs.vend - uvs.vstart)
        let mouseYFlipped = 1.0 - clampedNormY
        let parallaxX = normalizedX
        let parallaxY = uvStart.y + mouseYFlipped * (uvEnd.y - uvStart.y)

        return (
            normalized: SIMD2<Float>(normalizedX, normalizedY),
            parallax: SIMD2<Float>(parallaxX, parallaxY)
        )
    }

    /// Get current mouse location. Isolated for testability.
    /// In production this calls NSEvent.mouseLocation (safe from any thread).
    private static func currentMouseLocation() -> CGPoint {
        // NSEvent.mouseLocation returns the current mouse position in screen coordinates
        // (origin = bottom-left of primary screen). Safe to call from any thread.
        return NSEvent.mouseLocation
    }
}
