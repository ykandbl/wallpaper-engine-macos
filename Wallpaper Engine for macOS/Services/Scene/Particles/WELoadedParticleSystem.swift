//
//  WELoadedParticleSystem.swift
//  Wallpaper Engine for macOS
//
//  GPU-ready particle system. Holds the simulator, dedicated particle pipeline state,
//  texture, triple-buffered vertex buffers, and pre-built index buffer.
//
//  Uses a self-contained Metal shader (see WEParticlePipeline) instead of the WE
//  shader transpilation pipeline — M4 doesn't need WE's lighting/refract/fog/cutout
//  features, so the simpler dedicated pipeline avoids spirv-cross translation issues.
//
//  Metal-dependent — NOT included in SPM test harness.
//
//  Validates: Requirements 2.2, 2.3, 2.6, 14.5
//

import Foundation
import Metal
import simd

public final class WELoadedParticleSystem {
    /// Scene object ID (for render order sorting).
    public let objectId: Int
    /// Object name (for debugging).
    public let name: String?
    /// CPU-side particle simulator.
    public let simulator: WEParticleSimulator
    /// Particle render pipeline state (self-contained, see WEParticlePipeline).
    public let pipelineState: MTLRenderPipelineState
    /// Albedo texture (the spritesheet atlas, or single image).
    public let texture: MTLTexture?
    /// Texture aspect ratio per frame (height/width). Used to keep frames non-stretched.
    /// = 1.0 for square frames.
    public let textureAspect: Float
    /// Triple-buffered vertex buffers for CPU→GPU data transfer.
    public let vertexBuffers: [MTLBuffer]
    /// Pre-built index buffer (6 indices per particle, never changes).
    public let indexBuffer: MTLBuffer
    /// Spritesheet animation metadata (nil if no animation).
    public let spritesheet: WESpritesheetMetadata?
    /// System start time delay (seconds before particles become visible).
    public let starttime: Float
    /// Blend mode from particle material.
    public let blendMode: WEBlendMode
    /// User property name that controls visibility (nil = always visible per static `visible` flag).
    /// Mirrors the same mechanism as WELoadedObject.visibleUserPropertyName.
    public let visibleUserPropertyName: String?
    /// Literal equality condition for nested combo-controlled visibility.
    public let visibleUserPropertyCondition: WESceneSettingValue?
    /// Static visibility flag from scene.json (fallback when no user property override exists).
    public let visible: Bool
    /// Self + ancestor visibility rules flattened during scene loading.
    public let effectiveVisibility: WEEffectiveVisibility
    /// Object-level scale for rendering (stretches particle quads).
    /// Mirrors linux ref model matrix scale applied during particle rendering.
    public let objectScale: SIMD3<Float>
    /// Raw per-system `instanceoverride` values retained for live user-property
    /// resolution. These are composed with app-level particle controls.
    public let instanceOverrideSettings: [String: WESceneSettingValue]
    /// Whether this particle system uses the REFRACT shader variant
    /// (material `combos.REFRACT == 1`). Controls pipeline selection and
    /// whether `normalMapTexture` / `refractAmount` are bound at render
    /// time. Default `false` keeps existing call sites byte-identical.
    /// _Validates: Requirements 1.3, 7.1_
    public let refractEnabled: Bool
    /// Normal map texture bound to `[[texture(1)]]` for REFRACT particles.
    /// Loaded from `pass.textures[1]` only when `refractEnabled == true`.
    /// nil for non-REFRACT particles (zero allocation per R7.2 / Property 9).
    /// _Validates: Requirements 2.2, 7.1_
    public let normalMapTexture: MTLTexture?
    /// Refraction strength uniform `g_RefractAmount`, parsed from material
    /// `constantshadervalues.ui_editor_properties_refract_amount`.
    /// 0.0 default for non-REFRACT particles (never bound to GPU when
    /// `refractEnabled == false` per R5.3).
    /// _Validates: Requirements 1.2, 5.1_
    public let refractAmount: Float
    /// Whether this particle system uses the spritetrail renderer
    /// (`renderer.name == "spritetrail"`). When true, the simulator
    /// allocates a per-particle history buffer of `trailHistorySegments`
    /// slots and the renderer routes vertices through `encodeTrail`.
    /// Default false keeps non-spritetrail call sites byte-identical.
    /// _Validates: Requirements 4.2, 4.3, 7.2
    ///  (particle-children-and-spritetrail)._
    public let isSpriteTrail: Bool
    /// Ref shader-side `m_trailLength` / `g_RenderVar0.x` value, recorded
    /// for diagnostics + future GPU-shader fidelity. Phase 1 CPU geometry
    /// does not consume this value (history slot count is independent —
    /// see `trailHistorySegments`). Float to match ref data type.
    /// _Validates: Requirements 4.10
    ///  (particle-children-and-spritetrail)._
    public let trailLength: Float
    /// Ref shader-side `m_trailMaxLength` / `g_RenderVar0.y` value.
    /// Mirror only — see `trailHistorySegments` for the actual CPU slot
    /// count used by `encodeTrail`.
    /// _Validates: Requirements 4.10
    ///  (particle-children-and-spritetrail)._
    public let trailMaxLength: Float
    /// Ref shader-side `m_trailMinLength` / `g_RenderVar0.z` value.
    /// Quad up-axis stretch is clamped to `[trailMinLength, trailMaxLength]`
    /// in `WEParticleVertexEncoder.encode` per common_particles.h:42-52
    /// ComputeParticleTrailTangents. Default 0 (ref CParticle.cpp:80
    /// uses 0 when JSON omits `minlength`; behaviour matches sprite for
    /// stationary particles).
    /// _Validates: Requirements 4.10
    ///  (particle-children-and-spritetrail)._
    public let trailMinLength: Float
    public let trailHistorySegments: Int
    /// Whether adjacent particles are rendered as a connected rope ribbon.
    public let isRope: Bool
    /// Catmull-Rom sub-segments generated between adjacent rope particles.
    public let ropeSubdivision: Int
    /// Longitudinal texture scale for rope UVs.
    public let ropeUVScale: Float
    /// EventFollow link handle when this particle system is the
    /// `type == "eventfollow"` child of another particle system.
    /// `nil` for parents, `static` / `nil` children, and any system
    /// where the L4 link establishment failed (`Particle_EventFollow_Linker`
    /// L4 fallback). Phase 2 of the children spec adds this field;
    /// `var` (not `let`) because the linker assigns post-construction
    /// and the runtime L4 fallback may reset it to nil.
    /// _Validates: Requirements 1.1, 1.5, 7.1, 9.1, 11.4
    ///  (particle-eventfollow-children)._
    public var eventFollow: EventFollowLink?
    /// Scene FOV (degrees) for perspective particle projection.
    public var sceneFOV: Float = 50
    /// Scene near plane.
    public var sceneNearZ: Float = 0.01
    /// Scene far plane.
    public var sceneFarZ: Float = 10000

    public init(
        objectId: Int,
        name: String?,
        simulator: WEParticleSimulator,
        pipelineState: MTLRenderPipelineState,
        texture: MTLTexture?,
        textureAspect: Float,
        vertexBuffers: [MTLBuffer],
        indexBuffer: MTLBuffer,
        spritesheet: WESpritesheetMetadata?,
        starttime: Float,
        blendMode: WEBlendMode,
        visibleUserPropertyName: String? = nil,
        visibleUserPropertyCondition: WESceneSettingValue? = nil,
        visible: Bool = true,
        effectiveVisibility: WEEffectiveVisibility? = nil,
        objectScale: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        instanceOverrideSettings: [String: WESceneSettingValue] = [:],
        refractEnabled: Bool = false,
        normalMapTexture: MTLTexture? = nil,
        refractAmount: Float = 0.0,
        isSpriteTrail: Bool = false,
        trailLength: Float = 0,
        trailMaxLength: Float = 0,
        trailMinLength: Float = 0,
        trailHistorySegments: Int = 0,
        isRope: Bool = false,
        ropeSubdivision: Int = 1,
        ropeUVScale: Float = 1,
        eventFollow: EventFollowLink? = nil
    ) {
        self.objectId = objectId
        self.name = name
        self.simulator = simulator
        self.pipelineState = pipelineState
        self.texture = texture
        self.textureAspect = textureAspect
        self.vertexBuffers = vertexBuffers
        self.indexBuffer = indexBuffer
        self.spritesheet = spritesheet
        self.starttime = starttime
        self.blendMode = blendMode
        self.visibleUserPropertyName = visibleUserPropertyName
        self.visibleUserPropertyCondition = visibleUserPropertyCondition
        self.visible = visible
        self.effectiveVisibility = effectiveVisibility ?? WEEffectiveVisibility(rules: [
            WEVisibilityRule(
                fallback: visible,
                userPropertyName: visibleUserPropertyName,
                userPropertyCondition: visibleUserPropertyCondition
            )
        ])
        self.objectScale = objectScale
        self.instanceOverrideSettings = instanceOverrideSettings
        self.refractEnabled = refractEnabled
        self.normalMapTexture = normalMapTexture
        self.refractAmount = refractAmount
        self.isSpriteTrail = isSpriteTrail
        self.trailLength = trailLength
        self.trailMaxLength = trailMaxLength
        self.trailMinLength = trailMinLength
        self.trailHistorySegments = trailHistorySegments
        self.isRope = isRope
        self.ropeSubdivision = max(1, ropeSubdivision)
        self.ropeUVScale = ropeUVScale > 0 ? ropeUVScale : 1
        self.eventFollow = eventFollow
    }

    public func resolvedInstanceOverrides(
        userProperties: [String: WESceneSettingValue]
    ) -> WEParticleInstanceOverrides {
        func value(_ key: String) -> WESceneSettingValue? {
            instanceOverrideSettings[key]?.resolvingUserProperties(userProperties)
        }
        func scalar(_ key: String, fallback: Float = 1) -> Float {
            value(key)?.resolvedDoubleValue.map(Float.init) ?? fallback
        }

        let normalizedColor = value("colorn")?.resolvedVector3Value
        let byteColor = value("color")?.resolvedVector3Value.map { $0 / 255 }
        return WEParticleInstanceOverrides(
            count: scalar("count"),
            size: scalar("size"),
            lifetime: scalar("lifetime"),
            speed: scalar("speed"),
            alpha: scalar("alpha"),
            rate: scalar("rate"),
            brightness: scalar("brightness"),
            color: normalizedColor ?? byteColor
        )
    }

    // MARK: - Factory

    /// Allocate GPU buffers for a particle system.
    /// Returns nil if allocation fails after retry with halved maxCount.
    public static func allocateBuffers(
        device: MTLDevice,
        maxCount: Int,
        geometryMultiplier: Int = 1
    ) -> (vertexBuffers: [MTLBuffer], indexBuffer: MTLBuffer, effectiveMaxCount: Int)? {
        var count = maxCount
        let multiplier = max(1, geometryMultiplier)

        for attempt in 0..<2 {
            let geometryCount = count * multiplier
            let vertexSize = geometryCount * WEParticleVertexEncoder.verticesPerParticle * WEParticleVertexEncoder.bytesPerVertex
            let indexSize = geometryCount * 6 * MemoryLayout<UInt32>.size

            // Allocate 3 vertex buffers (triple buffering)
            var vbs: [MTLBuffer] = []
            for _ in 0..<3 {
                guard let vb = device.makeBuffer(length: vertexSize, options: .storageModeShared) else {
                    break
                }
                vbs.append(vb)
            }

            guard vbs.count == 3 else {
                // R14.5: Halve maxCount and retry once
                if attempt == 0 {
                    count = max(1, count / 2)
                    continue
                }
                return nil
            }

            // Build index buffer
            let indices = WEParticleVertexEncoder.buildIndexBuffer(maxCount: geometryCount)
            guard let ib = device.makeBuffer(
                bytes: indices,
                length: indexSize,
                options: .storageModeShared
            ) else {
                if attempt == 0 {
                    count = max(1, count / 2)
                    continue
                }
                return nil
            }

            return (vbs, ib, count)
        }

        return nil
    }
}
