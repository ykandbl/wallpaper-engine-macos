//
//  WEParticleVertexEncoder.swift
//  Wallpaper Engine for macOS
//
//  Encodes particles into a CPU-expanded vertex buffer for direct rendering
//  by a self-contained Metal shader (see SceneRenderer+Particles.swift).
//
//  Each particle becomes 4 vertices forming a billboard quad. All transformations
//  (size scaling, rotation, per-frame UV mapping for spritesheets) are applied
//  on the CPU here, so the GPU shader is trivial: MVP × position, sample texture × color.
//
//  Pure Foundation (math only) — safe to compile into the SPM test harness.
//
//  Vertex layout: 9 floats (36 bytes) per vertex
//    [0..3)  position.xyz — world-space (centered Y-down, units = pixels). z is 0 for ortho, set for perspective.
//    [3..5)  texCoord.xy  — UV within atlas (already mapped to spritesheet frame)
//    [5..9)  color.rgba   — modulation color (not premultiplied)
//

import Foundation
import simd

public enum WEParticleProjectionMath {
    public static func cameraDistance(
        orthographicHeight: Float,
        fovDegrees: Float
    ) -> Float {
        let safeHeight = orthographicHeight.isFinite
            ? max(abs(orthographicHeight), 1)
            : 1
        let finiteFOV = fovDegrees.isFinite ? fovDegrees : 50
        let safeFOV = min(max(finiteFOV, 1), 179)
        let halfFOVRadians = safeFOV * .pi / 360
        return safeHeight / (2 * tan(halfFOVRadians))
    }
}

public enum WEParticleVertexEncoder {

    public static let floatsPerVertex: Int = 9
    public static let bytesPerVertex: Int = 36     // 9 floats × 4 bytes
    public static let verticesPerParticle: Int = 4

    private struct RopeSample {
        let position: SIMD3<Float>
        let size: Float
        let color: SIMD4<Float>
    }

    /// Trail-stretch parameters for spritetrail particles. When non-nil,
    /// `encodeParticle` overrides the rotation-based right/up basis with
    /// velocity-aligned axes and stretches the quad height by a clamped
    /// speed factor. Mirrors `catsout/wallpaper-engine-kde-plugin/assets/shaders/
    /// common_particles.h:42-52` ComputeParticleTrailTangents under
    /// ortho-2D + identity model matrix simplifications (design.md
    /// §2.4.2 of particle-children-and-spritetrail).
    /// _Validates: Requirements 4.5, 5.2, 5.6
    ///  (particle-children-and-spritetrail)._
    public struct TrailStretchParams {
        /// `m_trailLength` (`g_RenderVar0.x`) — speed → stretch multiplier.
        public let length: Float
        /// `m_trailMinLength` (`g_RenderVar0.z`) — clamp lower bound on quad up-axis.
        public let minLength: Float
        /// `m_trailMaxLength` (`g_RenderVar0.y`) — clamp upper bound on quad up-axis.
        public let maxLength: Float

        public init(length: Float, minLength: Float, maxLength: Float) {
            self.length = length
            self.minLength = minLength
            self.maxLength = maxLength
        }
    }

    /// Encode active particles into a raw buffer.
    /// Returns the number of bytes written.
    /// - Parameter emitPerspectiveZ: When true, particle's z-coord is written;
    ///   the perspective projection uses it to scale near/far particles.
    /// - Parameter trailStretch: When non-nil, switches to the velocity-aligned
    ///   stretch basis used by the WE TRAILRENDERER combo (single 4-vertex quad
    ///   stretched along velocity by `clamp(speed × length, minLength, maxLength)`).
    public static func encode(
        particles: UnsafeBufferPointer<Particle>,
        spritesheet: WESpritesheetMetadata?,
        textureAspect: Float = 1.0,
        objectScaleXY: SIMD2<Float> = SIMD2<Float>(1, 1),
        emitPerspectiveZ: Bool = false,
        trailStretch: TrailStretchParams? = nil,
        into buffer: UnsafeMutableRawPointer,
        maxBytes: Int
    ) -> Int {
        let count = particles.count
        let requiredBytes = count * verticesPerParticle * bytesPerVertex
        guard requiredBytes <= maxBytes else { return 0 }

        let floatBuffer = buffer.bindMemory(
            to: Float.self,
            capacity: count * verticesPerParticle * floatsPerVertex
        )

        for i in 0..<count {
            let p = particles[i]
            encodeParticle(p, spritesheet: spritesheet, textureAspect: textureAspect,
                           objectScaleXY: objectScaleXY,
                           emitPerspectiveZ: emitPerspectiveZ,
                           trailStretch: trailStretch,
                           into: floatBuffer, baseIndex: i * verticesPerParticle * floatsPerVertex)
        }

        return requiredBytes
    }

    /// Compute the UV bounds (uMin, vMin, uMax, vMax) for a given particle's spritesheet frame.
    /// Returns the full atlas (0,0)-(1,1) when no spritesheet or frame index < 0.
    public static func computeUVBounds(
        spritesheet: WESpritesheetMetadata?,
        frame: Float
    ) -> (uMin: Float, vMin: Float, uMax: Float, vMax: Float) {
        guard let ss = spritesheet, ss.framecount > 1, frame >= 0 else {
            return (0, 0, 1, 1)
        }
        let framecount = max(ss.framecount, 1)
        let gridx = max(ss.gridx, 1)
        let gridy = max(ss.gridy, 1)

        let frameIdx = max(0, min(Int(floor(frame)), framecount - 1))
        let col = frameIdx % gridx
        let row = frameIdx / gridx

        let uMin = Float(col) / Float(gridx)
        let uMax = Float(col + 1) / Float(gridx)
        let vMin = Float(row) / Float(gridy)
        let vMax = Float(row + 1) / Float(gridy)

        return (uMin, vMin, uMax, vMax)
    }

    /// Encode a single particle as 4 vertices into the float buffer.
    /// Mirrors common_particles.h ComputeParticleTangents + ComputeParticlePosition.
    /// Rotation order: Z * X * Y (same as ref shader).
    ///
    /// When `trailStretch != nil`, swaps the rotation-based basis for a
    /// velocity-aligned stretch basis (TRAILRENDERER combo). Mirrors
    /// `catsout/wallpaper-engine-kde-plugin/assets/shaders/common_particles.h:42-52`
    /// ComputeParticleTrailTangents:
    ///   right_unit = normalize(cross(eyeDir, vel))
    ///   up = vel_unit × clamp(|vel| × length, minLength, maxLength)
    /// under ortho-2D + identity model (eye=(0,0,1)) the cross collapses
    /// to right = (vel.y, -vel.x, 0) / |vel|. Quad still uses the same
    /// `position + size × right × (u-0.5) − size × up × (v-0.5) × textureRatio`
    /// formula — only the basis vectors change.
    private static func encodeParticle(
        _ p: Particle,
        spritesheet: WESpritesheetMetadata?,
        textureAspect: Float,
        objectScaleXY: SIMD2<Float>,
        emitPerspectiveZ: Bool,
        trailStretch: TrailStretchParams?,
        into buf: UnsafeMutablePointer<Float>,
        baseIndex: Int
    ) {
        // Compute per-frame UV bounds
        let uv = computeUVBounds(spritesheet: spritesheet, frame: p.frame)

        // Compute quad half-extents in world space.
        // Ref: positionAndSize.w * right * (u - 0.5) - positionAndSize.w * up * (v - 0.5) * textureRatio
        // At corners u=0/1, v=0/1: offsets are ±0.5 * size for right, ±0.5 * size * textureRatio for up.
        let size = p.size

        // ComputeParticleTangents: mRotation = Rz * Rx * Ry (ref common_particles.h)
        // With identity orientation (g_OrientationRight/Up/Forward = standard basis),
        // right = vec3(1,0,0) * mRotation, up = vec3(0,1,0) * mRotation.
        let cx = cos(p.rotation.x)
        let sx = sin(p.rotation.x)
        let cy = cos(p.rotation.y)
        let sy = sin(p.rotation.y)
        let cz = cos(p.rotation.z)
        let sz = sin(p.rotation.z)

        // Rz * Rx * Ry combined matrix (row-major for extracting right/up as row 0/1):
        // Row 0 (right): (cz*cy + sz*sx*sy,  sz*cx,  -cz*sy + sz*sx*cy)
        // Row 1 (up):    (-sz*cy + cz*sx*sy, cz*cx,  sz*sy + cz*sx*cy)
        // Row 2 (fwd):   (cx*sy,             -sx,    cx*cy)
        let rightX = cz * cy + sz * sx * sy
        let rightY = sz * cx
        // rightZ not needed for 2D billboard (we only use x,y for ortho)
        let rightZ = -cz * sy + sz * sx * cy

        let upX = -sz * cy + cz * sx * sy
        let upY = cz * cx
        let upZ = sz * sy + cz * sx * cy

        // Local corners + UV pairing
        // Ref: position = center + size * right * (u - 0.5) - size * up * (v - 0.5) * textureRatio
        // Corner UVs: (0,1)=BL, (1,1)=BR, (1,0)=TR, (0,0)=TL
        let corners: [(u: Float, v: Float, uvU: Float, uvV: Float)] = [
            (0, 1, uv.uMin, uv.vMax),  // bottom-left
            (1, 1, uv.uMax, uv.vMax),  // bottom-right
            (1, 0, uv.uMax, uv.vMin),  // top-right
            (0, 0, uv.uMin, uv.vMin)   // top-left
        ]

        // Z is only meaningful for perspective particles (flags & 4).
        let pz = emitPerspectiveZ ? p.position.z : Float(0)

        // TRAILRENDERER override — replaces rotation-based right/up with
        // velocity-aligned stretch basis. Mirrors common_particles.h:42-52
        // ComputeParticleTrailTangents under ortho-2D + identity model:
        //   speed     = |velocity|
        //   right_unit= (vy, -vx, 0) / speed     // ortho-2D cross collapse
        //   up_unit   = velocity / speed
        //   stretch   = clamp(speed × length, minLength, maxLength)
        //   up        = up_unit × stretch
        // Quad is then position + size×right×(u-0.5) − size×up×(v-0.5)×ratio
        // exactly as sprite path. The `up` vector is **not** unit-length —
        // its magnitude IS the stretch factor (matches ref where ref also
        // returns a non-unit `up` from ComputeParticleTrailTangents).
        var finalRightX = rightX
        var finalRightY = rightY
        var finalRightZ = rightZ
        var finalUpX = upX
        var finalUpY = upY
        var finalUpZ = upZ
        // Texture ratio applies to both sprite and spritetrail geometry.
        // Mirrors official common_particles.h:54-58: ComputeParticlePosition
        // always multiplies the up axis by `textureRatio`, including when
        // TRAILRENDERER supplied the velocity-aligned tangent basis.
        let finalTextureAspectV = textureAspect
        if let ts = trailStretch {
            let vx = p.velocity.x
            let vy = p.velocity.y
            let speed = sqrt(vx * vx + vy * vy + p.velocity.z * p.velocity.z)
            // Degenerate case: zero velocity → fall back to identity basis
            // so a stationary trail particle still renders as a normal quad
            // (not a zero-area degenerate triangle).
            if speed > 1e-4 {
                let inv = 1.0 / speed
                // ortho-2D cross(eyeDir=(0,0,1), vel) = (vy, -vx, 0)
                finalRightX = vy * inv
                finalRightY = -vx * inv
                finalRightZ = 0
                let stretch = max(ts.minLength, min(speed * ts.length, ts.maxLength))
                finalUpX = vx * inv * stretch
                finalUpY = vy * inv * stretch
                finalUpZ = 0
            }
        }

        for (i, c) in corners.enumerated() {
            let ru = c.u - 0.5  // -0.5 or +0.5
            let rv = c.v - 0.5  // -0.5 or +0.5

            // world offset = size * right * ru - size * up * rv * textureRatio
            // Apply objectScale to stretch the quad (mirrors ref model matrix scale).
            // abs() because negative scale = horizontal flip, meaningless for symmetric quads.
            let scaleX = abs(objectScaleXY.x)
            let scaleY = abs(objectScaleXY.y)
            let ox = size * (finalRightX * ru * scaleX - finalUpX * rv * finalTextureAspectV * scaleY)
            let oy = size * (finalRightY * ru * scaleX - finalUpY * rv * finalTextureAspectV * scaleY)
            let oz = size * finalRightZ * ru - size * finalUpZ * rv * finalTextureAspectV

            let wx = p.position.x + ox
            let wy = p.position.y + oy
            let wz = pz + oz

            let off = baseIndex + i * floatsPerVertex
            buf[off + 0] = wx
            buf[off + 1] = wy
            buf[off + 2] = wz
            buf[off + 3] = c.uvU
            buf[off + 4] = c.uvV
            buf[off + 5] = p.color.x
            buf[off + 6] = p.color.y
            buf[off + 7] = p.color.z
            buf[off + 8] = p.alpha
        }
    }

    /// Encodes adjacent live particles as one continuous rope ribbon.
    /// Particles must be supplied oldest-to-newest; the simulator enables
    /// order-preserving compaction for systems using this renderer.
    ///
    /// The center line is Catmull-Rom subdivided (KDE defaults to three
    /// subdivisions), while width and color interpolate linearly between
    /// authored particle samples. Neighbor-derived normals share the exact
    /// same edge at each sub-segment boundary, avoiding visible cracks.
    public static func encodeRope(
        particles: UnsafeBufferPointer<Particle>,
        spritesheet: WESpritesheetMetadata?,
        subdivision rawSubdivision: Int,
        uvScale rawUVScale: Float,
        objectScaleXY: SIMD2<Float> = SIMD2<Float>(1, 1),
        emitPerspectiveZ: Bool = false,
        into buffer: UnsafeMutableRawPointer,
        maxBytes: Int
    ) -> Int {
        guard particles.count >= 2 else { return 0 }

        let subdivision = max(1, rawSubdivision)
        let quadCount = (particles.count - 1) * subdivision
        let requiredBytes = quadCount * verticesPerParticle * bytesPerVertex
        guard requiredBytes <= maxBytes else { return 0 }

        let floatBuffer = buffer.bindMemory(
            to: Float.self,
            capacity: quadCount * verticesPerParticle * floatsPerVertex
        )
        let pointCount = quadCount + 1
        let uv = computeUVBounds(
            spritesheet: spritesheet,
            frame: particles[particles.count - 1].frame
        )
        let uvScale = rawUVScale > 0 ? rawUVScale : 1
        let scaleX = abs(objectScaleXY.x)
        let scaleY = abs(objectScaleXY.y)

        for segment in 0..<quadCount {
            let previous = ropeSample(
                at: max(segment - 1, 0),
                pointCount: pointCount,
                subdivision: subdivision,
                particles: particles
            )
            let start = ropeSample(
                at: segment,
                pointCount: pointCount,
                subdivision: subdivision,
                particles: particles
            )
            let end = ropeSample(
                at: segment + 1,
                pointCount: pointCount,
                subdivision: subdivision,
                particles: particles
            )
            let following = ropeSample(
                at: min(segment + 2, pointCount - 1),
                pointCount: pointCount,
                subdivision: subdivision,
                particles: particles
            )

            let startNormal = ropeNormal(
                tangent: end.position - previous.position,
                fallback: end.position - start.position
            )
            let endNormal = ropeNormal(
                tangent: following.position - start.position,
                fallback: end.position - start.position
            )
            let startOffset = SIMD3<Float>(
                startNormal.x * start.size * 0.5 * scaleX,
                startNormal.y * start.size * 0.5 * scaleY,
                0
            )
            let endOffset = SIMD3<Float>(
                endNormal.x * end.size * 0.5 * scaleX,
                endNormal.y * end.size * 0.5 * scaleY,
                0
            )

            let startProgress = Float(segment) / Float(quadCount)
            let endProgress = Float(segment + 1) / Float(quadCount)
            let startV = uv.vMin + (uv.vMax - uv.vMin) * (1 - startProgress * uvScale)
            let endV = uv.vMin + (uv.vMax - uv.vMin) * (1 - endProgress * uvScale)

            let startPosition = SIMD3<Float>(
                start.position.x,
                start.position.y,
                emitPerspectiveZ ? start.position.z : 0
            )
            let endPosition = SIMD3<Float>(
                end.position.x,
                end.position.y,
                emitPerspectiveZ ? end.position.z : 0
            )
            let segmentBase = segment * verticesPerParticle * floatsPerVertex
            writeRopeVertex(
                position: startPosition - startOffset,
                u: uv.uMin,
                v: startV,
                color: start.color,
                into: floatBuffer,
                offset: segmentBase
            )
            writeRopeVertex(
                position: startPosition + startOffset,
                u: uv.uMax,
                v: startV,
                color: start.color,
                into: floatBuffer,
                offset: segmentBase + floatsPerVertex
            )
            writeRopeVertex(
                position: endPosition + endOffset,
                u: uv.uMax,
                v: endV,
                color: end.color,
                into: floatBuffer,
                offset: segmentBase + 2 * floatsPerVertex
            )
            writeRopeVertex(
                position: endPosition - endOffset,
                u: uv.uMin,
                v: endV,
                color: end.color,
                into: floatBuffer,
                offset: segmentBase + 3 * floatsPerVertex
            )
        }

        return requiredBytes
    }

    private static func writeRopeVertex(
        position: SIMD3<Float>,
        u: Float,
        v: Float,
        color: SIMD4<Float>,
        into buffer: UnsafeMutablePointer<Float>,
        offset: Int
    ) {
        buffer[offset + 0] = position.x
        buffer[offset + 1] = position.y
        buffer[offset + 2] = position.z
        buffer[offset + 3] = u
        buffer[offset + 4] = v
        buffer[offset + 5] = color.x
        buffer[offset + 6] = color.y
        buffer[offset + 7] = color.z
        buffer[offset + 8] = color.w
    }

    private static func ropeSample(
        at pointIndex: Int,
        pointCount: Int,
        subdivision: Int,
        particles: UnsafeBufferPointer<Particle>
    ) -> RopeSample {
        if pointIndex >= pointCount - 1 {
            let particle = particles[particles.count - 1]
            return RopeSample(
                position: particle.position,
                size: particle.size,
                color: SIMD4<Float>(particle.color, particle.alpha)
            )
        }

        let segment = min(pointIndex / subdivision, particles.count - 2)
        let t = Float(pointIndex % subdivision) / Float(subdivision)
        let p1 = particles[segment]
        let p2 = particles[segment + 1]
        let p0 = segment > 0 ? particles[segment - 1] : p1
        let p3 = segment + 2 < particles.count ? particles[segment + 2] : p2
        let position = catmullRom(
            p0.position,
            p1.position,
            p2.position,
            p3.position,
            t: t
        )
        let color1 = SIMD4<Float>(p1.color, p1.alpha)
        let color2 = SIMD4<Float>(p2.color, p2.alpha)
        return RopeSample(
            position: position,
            size: p1.size + (p2.size - p1.size) * t,
            color: color1 + (color2 - color1) * t
        )
    }

    private static func catmullRom(
        _ p0: SIMD3<Float>,
        _ p1: SIMD3<Float>,
        _ p2: SIMD3<Float>,
        _ p3: SIMD3<Float>,
        t: Float
    ) -> SIMD3<Float> {
        let t2 = t * t
        let t3 = t2 * t
        let linear = (-p0 + p2) * t
        var quadraticBase = p0 * Float(2)
        quadraticBase -= p1 * Float(5)
        quadraticBase += p2 * Float(4)
        quadraticBase -= p3
        let quadratic = quadraticBase * t2
        var cubicBase = -p0
        cubicBase += p1 * Float(3)
        cubicBase -= p2 * Float(3)
        cubicBase += p3
        let cubic = cubicBase * t3
        var result = p1 * Float(2)
        result += linear
        result += quadratic
        result += cubic
        return result * 0.5
    }

    private static func ropeNormal(
        tangent: SIMD3<Float>,
        fallback: SIMD3<Float>
    ) -> SIMD2<Float> {
        var direction = SIMD2<Float>(tangent.x, tangent.y)
        var length = simd_length(direction)
        if length <= 1e-5 {
            direction = SIMD2<Float>(fallback.x, fallback.y)
            length = simd_length(direction)
        }
        guard length > 1e-5 else { return SIMD2<Float>(0, 1) }
        direction /= length
        return SIMD2<Float>(-direction.y, direction.x)
    }

    /// Build the index buffer for maxCount particles.
    /// Each particle uses 6 indices forming 2 triangles (counter-clockwise).
    /// Pattern: [i*4, i*4+1, i*4+2, i*4, i*4+2, i*4+3]
    public static func buildIndexBuffer(maxCount: Int) -> [UInt32] {
        var indices = [UInt32](repeating: 0, count: maxCount * 6)
        for i in 0..<maxCount {
            let base = UInt32(i * 4)
            let offset = i * 6
            indices[offset + 0] = base
            indices[offset + 1] = base + 1
            indices[offset + 2] = base + 2
            indices[offset + 3] = base
            indices[offset + 4] = base + 2
            indices[offset + 5] = base + 3
        }
        return indices
    }
}
