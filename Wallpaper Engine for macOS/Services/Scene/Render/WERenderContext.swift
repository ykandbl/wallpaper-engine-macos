//
//  WERenderContext.swift
//  Wallpaper Engine for macOS
//
//  Aggregates per-frame global uniform values for standard WE uniforms.
//  Created once per frame and passed to each WEUniformBufferBuilder
//  to fill g_Time, g_ModelViewProjectionMatrix, etc.
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//
//  Validates: Requirements 7.1, 7.2, 7.3
//

import Foundation
import simd

public struct WERenderContext {
    /// Accumulated scene time (seconds since scene start, pauses excluded).
    public var time: Float

    /// Time of day [0, 1) from wall clock.
    public var daytime: Float

    /// View-projection matrix (camera).
    public var viewProjectionMatrix: simd_float4x4

    /// Per-object model matrix (set per draw call).
    public var modelMatrix: simd_float4x4

    /// Combined MVP = viewProjection * model.
    public var modelViewProjectionMatrix: simd_float4x4

    /// Inverse of MVP.
    public var modelViewProjectionMatrixInverse: simd_float4x4

    /// Pointer/mouse position in normalized [0,1] space.
    /// M2 uses fixed (0.5, 0.5) — mouse interaction deferred to later milestone.
    public var pointerPosition: SIMD2<Float>

    /// Object color tint (typically white with alpha).
    public var color4: SIMD4<Float>

    /// Resolution of texture bound to slot 0 (vec4: w, h, 1/w, 1/h).
    public var texture0Resolution: SIMD4<Float>

    /// Audio spectrum data for the current frame (nil when no audio provider active).
    /// Used by WEUniformBinder to fill g_AudioSpectrum{16,32,64}{Left,Right} uniforms.
    public var audioSpectrum: WEAudioSpectrumData?

    public init(
        time: Float = 0,
        daytime: Float = 0,
        viewProjectionMatrix: simd_float4x4 = simd_float4x4(diagonal: SIMD4<Float>(1, 1, 1, 1)),
        modelMatrix: simd_float4x4 = simd_float4x4(diagonal: SIMD4<Float>(1, 1, 1, 1)),
        pointerPosition: SIMD2<Float> = SIMD2<Float>(0.5, 0.5),
        color4: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1),
        texture0Resolution: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    ) {
        self.time = time
        self.daytime = daytime
        self.viewProjectionMatrix = viewProjectionMatrix
        self.modelMatrix = modelMatrix
        self.modelViewProjectionMatrix = viewProjectionMatrix * modelMatrix
        self.modelViewProjectionMatrixInverse = (viewProjectionMatrix * modelMatrix).inverse
        self.pointerPosition = pointerPosition
        self.color4 = color4
        self.texture0Resolution = texture0Resolution
    }

    /// Updates the model matrix and recomputes derived MVP matrices.
    public mutating func setModelMatrix(_ model: simd_float4x4) {
        self.modelMatrix = model
        self.modelViewProjectionMatrix = viewProjectionMatrix * model
        self.modelViewProjectionMatrixInverse = modelViewProjectionMatrix.inverse
    }

    /// Converts the scene-normalized pointer into the local UV space used by
    /// an object's effect ping-pong textures.
    ///
    /// `pointerPosition` is expressed in the scene framebuffer's [0, 1]
    /// coordinates, while effect passes render into an object-sized FBO whose
    /// [0, 1] range covers the object's local `[-size/2, +size/2]` quad. Feeding
    /// the former directly to the latter makes pointer effects respond across
    /// the entire scene. Values are intentionally not clamped: a pointer
    /// outside the object must remain outside its effect texture so the effect
    /// can fully disappear.
    public func pointerPositionInObjectTexture(objectSize: SIMD2<Float>) -> SIMD2<Float> {
        guard objectSize.x > 0, objectSize.y > 0 else { return pointerPosition }

        // The scene pointer is bottom-origin (NSEvent/OpenGL convention), but
        // the object effect texture is presented in Metal's top-origin row
        // order. Flip once before applying the scene MVP inverse; shaders such
        // as xray then perform their own documented screen-to-texture flip.
        let sceneNDC = SIMD4<Float>(
            pointerPosition.x * 2 - 1,
            (1 - pointerPosition.y) * 2 - 1,
            0,
            1
        )
        let localH = modelViewProjectionMatrixInverse * sceneNDC
        guard localH.w.isFinite, abs(localH.w) > Float.ulpOfOne else {
            return pointerPosition
        }

        let local = SIMD2<Float>(localH.x, localH.y) / localH.w
        return SIMD2<Float>(
            local.x / objectSize.x + 0.5,
            local.y / objectSize.y + 0.5
        )
    }

    // MARK: - kde-style camera matrix helpers
    //
    // Mirrors `catsout/wallpaper-scene-renderer/src/Utils/include/Utils/Eigen.h`
    // `LookAt` and `Ortho`, plus `WPSceneParser.cpp:481-487 ParseCamera` global camera.
    //
    // No additional Y-flip is applied — Metal NDC math matches GL NDC math
    // (y=+1 = top, y=−1 = bottom). Framebuffer row 0 difference between Metal
    // and GL is handled by texture loaders, not the vertex→NDC pipeline.

    /// Mirrors catsout/wallpaper-scene-renderer/src/Utils/include/Utils/Eigen.h:10-26 LookAt.
    public static func makeKdeLookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let back = simd_normalize(eye - center)
        let right = simd_normalize(simd_cross(up, back))
        let vertical = simd_normalize(simd_cross(back, right))
        // Each coordinate in camera space is dot(axis, point - eye).
        func coordinate(_ axis: SIMD3<Float>) -> SIMD4<Float> {
            SIMD4(axis, -simd_dot(axis, eye))
        }
        return simd_float4x4(rows: [
            coordinate(right), coordinate(vertical), coordinate(back), SIMD4(0, 0, 0, 1)
        ])
    }

    /// Same depth convention as catsout/wallpaper-scene-renderer.
    /// Map x and y to [-1, 1]; camera depths -nearZ and -farZ become 0 and 1.
    public static func makeKdeOrtho(left: Float, right: Float, bottom: Float, top: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let width = right - left, height = top - bottom, depth = farZ - nearZ
        var projection = simd_float4x4(diagonal: SIMD4(2 / width, 2 / height, -1 / depth, 1))
        projection.columns.3 = SIMD4(-(left + right) / width, -(bottom + top) / height, -nearZ / depth, 1)
        return projection
    }

    /// Mirrors kde global camera at `(orthoW/2, orthoH/2, 0)` looking at `-Z`, up `+Y`,
    /// with ortho `(-W/2, W/2, -H/2, H/2, -5000, 5000)`.
    /// See WPSceneParser.cpp:481-487 ParseCamera and Scene/SceneCamera.cpp:32-54.
    public static func makeKdeViewProjection(
        orthoW: Float,
        orthoH: Float,
        nearZ: Float = -5000,
        farZ: Float = 5000,
        cameraCenter: SIMD2<Float>? = nil,
        zoom: Float = 1
    ) -> simd_float4x4 {
        let resolvedCenter = cameraCenter ?? SIMD2<Float>(orthoW / 2, orthoH / 2)
        let safeZoom = max(zoom, 0.001)
        let eye    = SIMD3<Float>(resolvedCenter.x, resolvedCenter.y, 0)
        let center = SIMD3<Float>(resolvedCenter.x, resolvedCenter.y, -1)
        let up     = SIMD3<Float>(0, 1, 0)
        let view = makeKdeLookAt(eye: eye, center: center, up: up)
        let halfWidth = orthoW / (2 * safeZoom)
        let halfHeight = orthoH / (2 * safeZoom)
        let proj = makeKdeOrtho(left: -halfWidth, right: halfWidth,
                                bottom: -halfHeight, top: halfHeight,
                                nearZ: nearZ, farZ: farZ)
        return proj * view
    }

    /// Per-object ortho camera for effect-bearing image objects' material pass.
    /// Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:720-724
    /// (non-compose effect path):
    ///
    ///   scene.cameras[nodeAddr] = SceneCamera(width=object.w, height=object.h, near=-1, far=1)
    ///   scene.cameras.at(nodeAddr)->AttatchNode(context.effect_camera_node)  // node at (0, 0, 0)
    ///
    /// And `spImgNode->CopyTrans(SceneNode())` (WPSceneParser.cpp:739) clears the
    /// image node's transform to identity. Together this maps local vertex
    /// `[-size/2, +size/2]` to NDC `[-1, 1]²`, filling the per-object ping-pong
    /// FBO completely (which is what makes effect-pass UV offsets local rather
    /// than scaled to the screen).
    public static func makePerObjectViewProjection(objectWidth: Float, objectHeight: Float) -> simd_float4x4 {
        let eye    = SIMD3<Float>(0, 0, 0)
        let center = SIMD3<Float>(0, 0, -1)
        let up     = SIMD3<Float>(0, 1, 0)
        let view = makeKdeLookAt(eye: eye, center: center, up: up)
        let proj = makeKdeOrtho(left: -objectWidth / 2, right: objectWidth / 2,
                                bottom: -objectHeight / 2, top: objectHeight / 2,
                                nearZ: -1, farZ: 1)
        return proj * view
    }
}
