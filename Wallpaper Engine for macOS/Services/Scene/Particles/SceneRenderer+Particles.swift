//
//  SceneRenderer+Particles.swift
//  Wallpaper Engine for macOS
//
//  Per-frame particle rendering using the self-contained Metal pipeline.
//  CPU encodes fully-expanded quad vertices (with size, rotation, UV bounds
//  pre-applied), then a trivial vertex+fragment shader transforms by MVP
//  and samples texture × color.
//
//  Metal-dependent — NOT included in SPM test harness.
//

import Foundation
import Metal
import simd
import os.log

@MainActor
extension SceneRenderer {

    /// Render a particle system into the full frame buffer.
    ///
    /// `refractSnapshot` is the pre-particle fullFrameBuffer copy used as
    /// `g_Texture3` by REFRACT particles only. Pass `nil` for non-REFRACT
    /// scenes (existing behaviour, byte-identical execution path).
    /// _Validates: Requirements 5.1, 5.4, 7.1 (particle-refract-shader-support)._
    func renderParticleSystem(
        _ ps: WELoadedParticleSystem,
        dt: Float,
        context: WERenderContext,
        cmd: MTLCommandBuffer,
        fullFrameBuffer: MTLTexture,
        projectionWidth: Int,
        projectionHeight: Int,
        cameraCenter: SIMD2<Float>? = nil,
        cameraZoom: Float = 1,
        refractSnapshot: MTLTexture? = nil
    ) {
        // R4.9: Don't render before starttime (but still simulate)
        let shouldRender = ps.simulator.systemAge >= ps.starttime

        // Update control points with current mouse position before simulation.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:261-279.
        ps.simulator.updateControlPoints(
            mousePositionNormalized: context.pointerPosition,
            screenWidth: Float(max(projectionWidth, 1)),
            screenHeight: Float(max(projectionHeight, 1))
        )

        // Simulate
        ps.simulator.update(dt: dt)

        // R8.9: Skip draw when no active particles or before starttime
        guard ps.simulator.activeCount > 0 && shouldRender else { return }

        if ps.refractEnabled && refractSnapshot == nil {
            return
        }

        // Encode vertices into triple-buffered vertex buffer
        let bufIdx = ringBufferIndex % 3
        let vb = ps.vertexBuffers[bufIdx]

        // Decide projection mode: flags & 4 == perspective (3D), else orthographic.
        let usePerspective = (ps.simulator.particleFlags & 4) != 0

        // Spritetrail: pass velocity-aligned stretch params to the encoder
        // (single 4-vertex quad stretched along velocity by the ref clamp
        // formula). Sprite particles pass nil — byte-identical to existing
        // sprite path (Property 7.1).
        // _Validates: Requirements 4.5, 5.2, 5.6, 7.2
        //  (particle-children-and-spritetrail)._
        let trailStretch: WEParticleVertexEncoder.TrailStretchParams? =
            ps.isSpriteTrail
            ? WEParticleVertexEncoder.TrailStretchParams(
                length: ps.trailLength,
                minLength: ps.trailMinLength,
                maxLength: ps.trailMaxLength
              )
            : nil

        let written = ps.simulator.particles.withUnsafeBufferPointer { fullBuf in
            let activeSlice = UnsafeBufferPointer(
                start: fullBuf.baseAddress,
                count: ps.simulator.activeCount
            )
            if ps.isRope {
                return WEParticleVertexEncoder.encodeRope(
                    particles: activeSlice,
                    spritesheet: ps.spritesheet,
                    subdivision: ps.ropeSubdivision,
                    uvScale: ps.ropeUVScale,
                    objectScaleXY: SIMD2<Float>(ps.objectScale.x, ps.objectScale.y),
                    emitPerspectiveZ: usePerspective,
                    into: vb.contents(),
                    maxBytes: vb.length
                )
            }
            return WEParticleVertexEncoder.encode(
                particles: activeSlice,
                spritesheet: ps.spritesheet,
                textureAspect: ps.textureAspect,
                objectScaleXY: SIMD2<Float>(ps.objectScale.x, ps.objectScale.y),
                emitPerspectiveZ: usePerspective,
                trailStretch: trailStretch,
                into: vb.contents(),
                maxBytes: vb.length
            )
        }

        guard written > 0 else { return }

        // Draw into the full-frame target. If this is the frame's first writer,
        // the renderer folds the scene clear into this pass.
        guard let enc = makeFullFrameRenderCommandEncoder(
            cmd: cmd,
            target: fullFrameBuffer,
            label: "particle=\(ps.objectId)"
        ) else { return }

        enc.setRenderPipelineState(ps.pipelineState)

        // Bind vertex buffer at index 0 (matches our pipeline descriptor)
        enc.setVertexBuffer(vb, offset: 0, index: 0)

        // Compute and bind MVP uniform.
        // Geometry lives in authored scene units, independent of the quality
        // scale used to allocate the FBO. Using FBO dimensions here makes all
        // particles change apparent size when Render Quality changes.
        let w = Float(max(projectionWidth, 1))
        let h = Float(max(projectionHeight, 1))
        let mvp: simd_float4x4
        if usePerspective {
            mvp = perspectiveMVP(
                width: w, height: h,
                fovDeg: ps.sceneFOV, near: ps.sceneNearZ, far: ps.sceneFarZ
            )
        } else {
            mvp = orthographicMVP(
                width: w,
                height: h,
                cameraCenter: cameraCenter,
                zoom: cameraZoom
            )
        }

        // Bind the uniform struct + textures depending on REFRACT mode.
        // _Validates: Requirements 5.1, 5.2, 5.3, 5.4, 7.1, 11.16._
        if ps.refractEnabled {
            var uniformsRefract = WEParticlePipeline.UniformsRefract(
                mvp: mvp,
                refractAmount: ps.refractAmount
            )
            let urSize = MemoryLayout<WEParticlePipeline.UniformsRefract>.size
            enc.setVertexBytes(&uniformsRefract, length: urSize, index: 1)

            // texture(0) = albedo (alpha mask in .a after CPU RG88 expand)
            if let texture = ps.texture {
                enc.setFragmentTexture(texture, index: 0)
            }
            // texture(1) = normal map (argb8888 spritesheet)
            if let normalMap = ps.normalMapTexture {
                enc.setFragmentTexture(normalMap, index: 1)
            }
            // texture(3) = pre-particle fullFrameBuffer snapshot
            // Guard above ensures refractSnapshot is non-nil here.
            if let snap = refractSnapshot {
                enc.setFragmentTexture(snap, index: 3)
            }

            let albedoSampler = samplerPool.sampler(address: .clampToEdge, filter: .linear)
            enc.setFragmentSamplerState(albedoSampler, index: 0)
            // normal map sampler — same filtering rules as albedo (spritesheet
            // frame-aligned UV needs linear; clampToEdge prevents bleed across
            // frames when UV slightly overshoots due to FP rounding).
            enc.setFragmentSamplerState(albedoSampler, index: 1)
            // R5.4: snapshot sampler must use clampToEdge + linear so that
            // refraction offsets pushing UV outside [0,1] degrade gracefully
            // to the screen-edge pixel rather than wrapping or producing
            // black borders.
            enc.setFragmentSamplerState(albedoSampler, index: 3)
        } else {
            var uniforms = WEParticlePipeline.Uniforms(mvp: mvp)
            let uniformSize = MemoryLayout<WEParticlePipeline.Uniforms>.size
            enc.setVertexBytes(&uniforms, length: uniformSize, index: 1)

            if let texture = ps.texture {
                enc.setFragmentTexture(texture, index: 0)
            }
            let sampler = samplerPool.sampler(address: .clampToEdge, filter: .linear)
            enc.setFragmentSamplerState(sampler, index: 0)
        }

        // Draw indexed primitives
        let encodedQuadCount = written / (
            WEParticleVertexEncoder.verticesPerParticle
                * WEParticleVertexEncoder.bytesPerVertex
        )
        let indexCount = encodedQuadCount * 6
        enc.drawIndexedPrimitives(
            type: .triangle,
            indexCount: indexCount,
            indexType: .uint32,
            indexBuffer: ps.indexBuffer,
            indexBufferOffset: 0
        )

        enc.endEncoding()
    }

    /// Build an orthographic projection matrix for the particle world space.
    /// Particle world: X centered (left=-w/2, right=+w/2), Y CENTERED + Y-DOWN
    /// (top=-h/2, bottom=+h/2 — matches WE scene object origin convention).
    /// Metal NDC has Y-up (+Y = top of screen), so we negate Y in the projection
    /// to flip the world's Y-down to NDC's Y-up.
    private func orthographicMVP(
        width w: Float,
        height h: Float,
        cameraCenter: SIMD2<Float>?,
        zoom: Float
    ) -> simd_float4x4 {
        let safeZoom = max(zoom, 0.001)
        let center = cameraCenter ?? SIMD2<Float>(w / 2, h / 2)
        let offset = center - SIMD2<Float>(w / 2, h / 2)
        // Y axis: y_clip = -(2/h) * y_world (negation flips Y-down → Y-up NDC)
        return simd_float4x4(columns: (
            SIMD4<Float>(2.0 * safeZoom / w, 0, 0, 0),
            SIMD4<Float>(0, -2.0 * safeZoom / h, 0, 0),
            SIMD4<Float>(0, 0, 1.0 / 2000.0, 0),
            SIMD4<Float>(
                -2.0 * safeZoom * offset.x / w,
                2.0 * safeZoom * offset.y / h,
                0.5,
                1
            )
        ))
    }

    private func perspectiveMVP(
        width w: Float, height h: Float,
        fovDeg: Float, near: Float, far: Float
    ) -> simd_float4x4 {
        let aspect = w / max(h, 1)
        let cameraDistance = WEParticleProjectionMath.cameraDistance(
            orthographicHeight: h,
            fovDegrees: fovDeg
        )
        // Algebraically equivalent to 1 / tan(fov / 2), but deriving it
        // from the sanitized distance also keeps malformed scene values from
        // producing a NaN projection matrix.
        let f = 2 * cameraDistance / max(h, 1)
        let nf = 1.0 / (near - far)

        // Standard right-handed perspective looking down -Z, but Y negated for Y-DOWN world.
        // NOTE: Metal's depth convention is [0, 1], not [-1, 1] like OpenGL.
        let proj = simd_float4x4(columns: (
            SIMD4<Float>(f / aspect, 0, 0, 0),
            SIMD4<Float>(0, -f, 0, 0),  // negated for Y-DOWN → Y-UP NDC
            SIMD4<Float>(0, 0, far * nf, -1),
            SIMD4<Float>(0, 0, near * far * nf, 0)
        ))

        // View: camera looks down -Z at the scene plane. This distance makes
        // one scene unit cover one scene pixel at z=0.
        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4<Float>(0, 0, -cameraDistance, 1)

        return proj * view
    }
}
