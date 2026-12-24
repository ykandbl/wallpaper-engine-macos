
import XCTest
import Foundation
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class SpriteTrailEncoderTests: XCTestCase {

    // MARK: - P9: RendererTrailInfo parsing is a pure function

    /// `parseRendererTrail` returns `.none` for sprite renderers and any
    /// unknown name. spritetrail returns the JSON length / minlength /
    /// maxlength values verbatim.
    /// _Mirrors linux-wallpaperengine-ref ObjectParser.cpp:917-921 defaults._
    func test_P9_parseRendererTrail_pureFunction() throws {
        // Test matrix — each tuple: (rendererJSON, expectedIsTrail, expectedLen, expectedMin, expectedMax)
        let cases: [(String, Bool, Float, Float, Float)] = [
            // sprite renderer → none
            (#"{"id": 1, "name": "sprite"}"#, false, 0, 0, 0),
            // spritetrail with all values
            (#"{"id": 1, "name": "spritetrail", "length": 0.002, "maxlength": 2, "minlength": 1}"#,
                true, 0.002, 1, 2),
            // spritetrail with defaults (no length/min/max keys)
            (#"{"id": 1, "name": "spritetrail"}"#, true, 0.05, 0, 10),
            // spritetrail partial
            (#"{"id": 1, "name": "spritetrail", "length": 0.5}"#, true, 0.5, 0, 10),
            // unknown renderer → none
            (#"{"id": 1, "name": "unknownrenderer"}"#, false, 0, 0, 0),
        ]

        for (rendererJSON, expectIsTrail, expectLen, expectMin, expectMax) in cases {
            let docJSON = """
            {
              "material": "x.json",
              "maxcount": 100,
              "renderer": [\(rendererJSON)],
              "starttime": 0,
              "emitter": [],
              "initializer": [],
              "operator": []
            }
            """
            let doc = try JSONDecoder().decode(WEParticleDocument.self, from: docJSON.data(using: .utf8)!)
            let info = doc.parseRendererTrail()
            XCTAssertEqual(info.isSpriteTrail, expectIsTrail, "renderer=\(rendererJSON) → isSpriteTrail")
            XCTAssertEqual(info.trailLength, expectLen, accuracy: 1e-6, "renderer=\(rendererJSON) → trailLength")
            XCTAssertEqual(info.trailMinLength, expectMin, accuracy: 1e-6, "renderer=\(rendererJSON) → trailMinLength")
            XCTAssertEqual(info.trailMaxLength, expectMax, accuracy: 1e-6, "renderer=\(rendererJSON) → trailMaxLength")
            // Determinism — second parse byte-identical
            XCTAssertEqual(doc.parseRendererTrail(), info, "parseRendererTrail not deterministic")
        }
    }

    /// nil / empty renderers → none.
    func test_P9_parseRendererTrail_nilOrEmpty() throws {
        // No "renderer" key
        let json1 = #"{"material": "x.json", "maxcount": 100, "starttime": 0, "emitter": [], "initializer": [], "operator": []}"#
        let doc1 = try JSONDecoder().decode(WEParticleDocument.self, from: json1.data(using: .utf8)!)
        XCTAssertEqual(doc1.parseRendererTrail(), .none)

        // Empty renderer array
        let json2 = #"{"material": "x.json", "maxcount": 100, "renderer": [], "starttime": 0, "emitter": [], "initializer": [], "operator": []}"#
        let doc2 = try JSONDecoder().decode(WEParticleDocument.self, from: json2.data(using: .utf8)!)
        XCTAssertEqual(doc2.parseRendererTrail(), .none)
    }

    // MARK: - Helpers for P11/P12/P15

    private func makeParticle(
        position: SIMD3<Float> = .zero,
        velocity: SIMD3<Float> = .zero,
        size: Float = 100
    ) -> Particle {
        var p = Particle()
        p.position = position
        p.velocity = velocity
        p.size = size
        return p
    }

    private func encodeOne(
        particle: Particle,
        trailStretch: WEParticleVertexEncoder.TrailStretchParams? = nil,
        textureAspect: Float = 1.0,
        objectScaleXY: SIMD2<Float> = SIMD2<Float>(1, 1)
    ) -> [Float] {
        let bytes = WEParticleVertexEncoder.verticesPerParticle * WEParticleVertexEncoder.bytesPerVertex
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4)
        defer { buffer.deallocate() }
        memset(buffer, 0, bytes)
        let particles = [particle]
        let written = particles.withUnsafeBufferPointer { buf in
            WEParticleVertexEncoder.encode(
                particles: buf,
                spritesheet: nil,
                textureAspect: textureAspect,
                objectScaleXY: objectScaleXY,
                emitPerspectiveZ: false,
                trailStretch: trailStretch,
                into: buffer,
                maxBytes: bytes
            )
        }
        XCTAssertEqual(written, bytes, "encode wrote unexpected byte count")
        let floats = buffer.bindMemory(to: Float.self, capacity: 4 * WEParticleVertexEncoder.floatsPerVertex)
        return Array(UnsafeBufferPointer(start: floats, count: 4 * WEParticleVertexEncoder.floatsPerVertex))
    }

    // MARK: - P11': Vertex byte count formula

    /// Trail-stretch path writes the same byte count as the sprite path —
    /// `aliveCount × verticesPerParticle × bytesPerVertex`. Independent of
    /// trail length / min / max. The historical P11 (history-buffer
    /// 2(N+1) verts) is replaced by this single-quad form per
    /// commit 0362cea.
    func test_P11_trailStretch_byteCountMatchesSpritePath() {
        let aliveCounts = [0, 1, 8, 64, 1200]
        for n in aliveCounts {
            var particles: [Particle] = []
            for i in 0..<n {
                let v = SIMD3<Float>(Float(i) * 10, -1000, 0)
                particles.append(makeParticle(velocity: v))
            }
            let bytes = n * WEParticleVertexEncoder.verticesPerParticle * WEParticleVertexEncoder.bytesPerVertex
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 4), alignment: 4)
            defer { buffer.deallocate() }
            let stretch = WEParticleVertexEncoder.TrailStretchParams(length: 0.002, minLength: 1, maxLength: 2)
            let written = particles.withUnsafeBufferPointer { buf in
                WEParticleVertexEncoder.encode(
                    particles: buf,
                    spritesheet: nil,
                    textureAspect: 1.0,
                    objectScaleXY: SIMD2<Float>(1, 1),
                    emitPerspectiveZ: false,
                    trailStretch: stretch,
                    into: buffer,
                    maxBytes: max(bytes, 4)
                )
            }
            XCTAssertEqual(written, bytes, "trail-stretch wrote wrong byte count for aliveCount=\(n)")
        }
    }

    // MARK: - P12': Velocity-aligned right/up basis

    /// Particle moving in +Y direction (gravity-driven raindrop): the
    /// trail quad's up axis should be parallel to +Y, stretched to
    /// `clamp(speed × length, minLength, maxLength)`. The right axis
    /// should be the orthogonal in-plane vector — in ortho-2D this is
    /// `(vel.y, -vel.x, 0) / |vel| = (1, 0, 0)` for v=(0, V, 0).
    /// Quad corner offsets:
    ///   half-width  = size × 0.5            on right axis
    ///   half-height = size × stretch × 0.5  on up axis
    /// _Mirrors common_particles.h:42-52._
    func test_P12_trailStretch_alongPositiveY() {
        // Particle falling along +Y at V=2400 (matches rain_screen_fast end speed)
        let v: Float = 2400
        let p = makeParticle(velocity: SIMD3<Float>(0, v, 0), size: 100)
        let stretch = WEParticleVertexEncoder.TrailStretchParams(
            length: 0.002, minLength: 1, maxLength: 2
        )
        let floats = encodeOne(particle: p, trailStretch: stretch)

        // speed × length = 4.8 → clamp(4.8, 1, 2) = 2
        // halfWidth  = 100 × 0.5 = 50
        // halfHeight = 100 × 2 × 0.5 = 100  (textureAspect=1.0 forced inside)
        // Corner UV order in encoder: BL=(0,1), BR=(1,1), TR=(1,0), TL=(0,0)
        // Layout: ru = u-0.5, rv = v-0.5, then offset = size × (right × ru − up × rv × ratio)
        // For v=(0,V,0): right_unit = (1,0,0), up = (0,1,0) × stretch = (0, 2, 0)
        //   BL: ru=-0.5, rv=+0.5 → offset = 100 × ((1,0,0)×−0.5 − (0,2,0)×0.5) = (−50, −100, 0)
        //   BR: ru=+0.5, rv=+0.5 → (+50, −100, 0)
        //   TR: ru=+0.5, rv=−0.5 → (+50, +100, 0)
        //   TL: ru=−0.5, rv=−0.5 → (−50, +100, 0)
        // (Y is negative on the "back" side of velocity-pointing direction; encoder
        //  produces both halves of the strip because rv flips sign at v=0 vs v=1.)
        let expected: [(Float, Float)] = [(-50, -100), (+50, -100), (+50, +100), (-50, +100)]
        for (i, (ex, ey)) in expected.enumerated() {
            let off = i * WEParticleVertexEncoder.floatsPerVertex
            XCTAssertEqual(floats[off], ex, accuracy: 1e-3,
                "vertex \(i).x mismatch (expected \(ex))")
            XCTAssertEqual(floats[off + 1], ey, accuracy: 1e-3,
                "vertex \(i).y mismatch (expected \(ey))")
        }
    }

    /// Non-square trail textures retain their authored aspect ratio. The
    /// built-in rain drop is 32x128 (aspect 4), so its 15x velocity stretch
    /// must produce a 150-unit trail rather than the 37.5-unit square-texture
    /// fallback that made subtle rain nearly invisible.
    /// _Mirrors official common_particles.h:54-58._
    func test_P12_rainTrail_preservesTextureAspect() {
        let particle = makeParticle(
            velocity: SIMD3<Float>(0, 3000, 0),
            size: 2.5
        )
        let stretch = WEParticleVertexEncoder.TrailStretchParams(
            length: 0.005,
            minLength: 0,
            maxLength: 100
        )

        let floats = encodeOne(
            particle: particle,
            trailStretch: stretch,
            textureAspect: 4
        )
        let bottomY = floats[0 * WEParticleVertexEncoder.floatsPerVertex + 1]
        let topY = floats[2 * WEParticleVertexEncoder.floatsPerVertex + 1]

        // size * clamp(speed * length, min, max) * textureAspect
        // = 2.5 * 15 * 4 = 150.
        XCTAssertEqual(topY - bottomY, 150, accuracy: 1e-3)
    }

    /// Particle moving in +X direction: right_unit should be (vel.y, -vel.x) / |v| = (0, -1, 0).
    /// The quad rotates 90° to align its long axis with +X.
    func test_P12_trailStretch_alongPositiveX() {
        let v: Float = 2000
        let p = makeParticle(velocity: SIMD3<Float>(v, 0, 0), size: 100)
        let stretch = WEParticleVertexEncoder.TrailStretchParams(
            length: 0.002, minLength: 1, maxLength: 2
        )
        let floats = encodeOne(particle: p, trailStretch: stretch)
        // right_unit = (0, -1, 0); up_unit = (1, 0, 0); stretch=2 → up = (2, 0, 0)
        // halfRight = 50  (along right, in -Y direction)
        // halfUp    = 100 (along up,    in +X direction)
        //   BL: ru=-0.5, rv=+0.5 → offset = 100*((0,-1,0)*-0.5 − (2,0,0)*0.5) = (−100, +50, 0)
        //   BR: ru=+0.5, rv=+0.5 → (−100, −50, 0)
        //   TR: ru=+0.5, rv=−0.5 → (+100, −50, 0)
        //   TL: ru=−0.5, rv=−0.5 → (+100, +50, 0)
        let expected: [(Float, Float)] = [(-100, +50), (-100, -50), (+100, -50), (+100, +50)]
        for (i, (ex, ey)) in expected.enumerated() {
            let off = i * WEParticleVertexEncoder.floatsPerVertex
            XCTAssertEqual(floats[off], ex, accuracy: 1e-3, "vertex \(i).x mismatch")
            XCTAssertEqual(floats[off + 1], ey, accuracy: 1e-3, "vertex \(i).y mismatch")
        }
    }

    /// stretch clamping: speed × length below trailMinLength should clamp UP.
    /// e.g. speed=10, length=0.002 → 0.02, clamped to minLength=1 → up magnitude = 1.
    func test_P12_trailStretch_clampToMinLength() {
        let p = makeParticle(velocity: SIMD3<Float>(0, 10, 0), size: 100)
        let stretch = WEParticleVertexEncoder.TrailStretchParams(
            length: 0.002, minLength: 1, maxLength: 2
        )
        let floats = encodeOne(particle: p, trailStretch: stretch)
        // up = clamp(0.02, 1, 2) = 1; halfHeight = 100 × 1 × 0.5 = 50
        let bottomY = floats[0 * WEParticleVertexEncoder.floatsPerVertex + 1]
        let topY    = floats[2 * WEParticleVertexEncoder.floatsPerVertex + 1]
        XCTAssertEqual(topY - bottomY, 100, accuracy: 1e-3, "up clamped to minLength=1 should give height 100")
    }

    /// Zero velocity → fallback to identity basis (sprite-like quad), so a
    /// stationary trail particle still renders rather than collapsing to a
    /// degenerate triangle.
    func test_P12_trailStretch_zeroVelocity_fallbackToIdentity() {
        let p = makeParticle(velocity: .zero, size: 100)
        let stretch = WEParticleVertexEncoder.TrailStretchParams(
            length: 0.002, minLength: 1, maxLength: 2
        )
        let trailFloats = encodeOne(particle: p, trailStretch: stretch)
        // Same particle without trailStretch (sprite path) — identity rotation,
        // so right=(1,0,0) up=(0,1,0). The trail's zero-velocity fallback uses
        // the same identity basis, so output positions should match the sprite
        // path byte-for-byte.
        let spriteFloats = encodeOne(particle: p, trailStretch: nil)
        for (i, (a, b)) in zip(trailFloats, spriteFloats).enumerated() {
            XCTAssertEqual(a, b, accuracy: 1e-5,
                "float \(i) mismatch: trail-stretch zero-velocity should equal sprite path")
        }
    }

    // MARK: - P15: Sprite path byte-level preservation when trailStretch == nil

    /// trailStretch == nil produces byte-identical output to a sprite-path
    /// encode call, even with non-zero particle velocity. This is the
    /// regression guard for non-spritetrail wallpapers.
    /// _Validates: Requirements 7.1, 11.3, 11.4_
    func test_P15_spritePathPreservation_velocityIgnoredWhenNoTrailStretch() {
        var particles: [Particle] = []
        for i in 0..<8 {
            let pi = Float(i)
            particles.append(makeParticle(
                position: SIMD3<Float>(pi * 50, pi * 30, 0),
                velocity: SIMD3<Float>(pi * 7, -1000 + pi, 0),
                size: 50 + pi * 10
            ))
        }
        let bytes = particles.count * WEParticleVertexEncoder.verticesPerParticle * WEParticleVertexEncoder.bytesPerVertex
        let bufA = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4)
        let bufB = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4)
        defer { bufA.deallocate(); bufB.deallocate() }
        memset(bufA, 0, bytes); memset(bufB, 0, bytes)

        // A: explicit nil trailStretch
        let writtenA = particles.withUnsafeBufferPointer { buf in
            WEParticleVertexEncoder.encode(
                particles: buf,
                spritesheet: nil,
                textureAspect: 1.0,
                objectScaleXY: SIMD2<Float>(1, 1),
                emitPerspectiveZ: false,
                trailStretch: nil,
                into: bufA,
                maxBytes: bytes
            )
        }

        // B: omit trailStretch (default nil)
        let writtenB = particles.withUnsafeBufferPointer { buf in
            WEParticleVertexEncoder.encode(
                particles: buf,
                spritesheet: nil,
                textureAspect: 1.0,
                objectScaleXY: SIMD2<Float>(1, 1),
                emitPerspectiveZ: false,
                into: bufB,
                maxBytes: bytes
            )
        }
        XCTAssertEqual(writtenA, writtenB, "sprite-path byte counts diverged")
        XCTAssertEqual(writtenA, bytes)
        XCTAssertEqual(memcmp(bufA, bufB, bytes), 0,
            "sprite-path output diverged when trailStretch=nil vs omitted (regression on non-trail wallpapers)")
    }

    // MARK: - Rope renderer

    func test_parseRendererRope_defaultsAndAuthoredValues() throws {
        let defaultJSON = #"{"material":"x.json","renderer":[{"id":1,"name":"rope"}]}"#
        let authoredJSON = #"{"material":"x.json","renderer":[{"id":1,"name":"rope","subdivision":5,"uvscale":2}]}"#
        let spriteJSON = #"{"material":"x.json","renderer":[{"id":1,"name":"sprite"}]}"#

        let decoder = JSONDecoder()
        let defaultDoc = try decoder.decode(
            WEParticleDocument.self,
            from: Data(defaultJSON.utf8)
        )
        XCTAssertEqual(
            defaultDoc.parseRendererRope(),
            .init(isRope: true, subdivision: 3, uvScale: 1)
        )

        let authoredDoc = try decoder.decode(
            WEParticleDocument.self,
            from: Data(authoredJSON.utf8)
        )
        XCTAssertEqual(
            authoredDoc.parseRendererRope(),
            .init(isRope: true, subdivision: 5, uvScale: 2)
        )

        let spriteDoc = try decoder.decode(
            WEParticleDocument.self,
            from: Data(spriteJSON.utf8)
        )
        XCTAssertEqual(spriteDoc.parseRendererRope(), .none)
    }

    func test_ropeEncoder_connectsSubdividedQuadsWithoutCracks() {
        let particles = [
            makeParticle(position: SIMD3<Float>(0, 0, 0), size: 10),
            makeParticle(position: SIMD3<Float>(10, 10, 0), size: 12),
            makeParticle(position: SIMD3<Float>(20, 0, 0), size: 14)
        ]
        let subdivision = 3
        let quadCount = (particles.count - 1) * subdivision
        let bytes = quadCount
            * WEParticleVertexEncoder.verticesPerParticle
            * WEParticleVertexEncoder.bytesPerVertex
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: bytes,
            alignment: 4
        )
        defer { buffer.deallocate() }

        let written = particles.withUnsafeBufferPointer { particleBuffer in
            WEParticleVertexEncoder.encodeRope(
                particles: particleBuffer,
                spritesheet: nil,
                subdivision: subdivision,
                uvScale: 1,
                into: buffer,
                maxBytes: bytes
            )
        }
        XCTAssertEqual(written, bytes)

        let floats = buffer.bindMemory(
            to: Float.self,
            capacity: bytes / MemoryLayout<Float>.size
        )
        func value(_ quad: Int, _ vertex: Int, _ component: Int) -> Float {
            floats[
                (quad * WEParticleVertexEncoder.verticesPerParticle + vertex)
                    * WEParticleVertexEncoder.floatsPerVertex
                    + component
            ]
        }

        for quad in 0..<quadCount {
            for vertex in 0..<WEParticleVertexEncoder.verticesPerParticle {
                for component in 0..<WEParticleVertexEncoder.floatsPerVertex {
                    XCTAssertTrue(value(quad, vertex, component).isFinite)
                }
            }
        }
        for quad in 0..<(quadCount - 1) {
            for component in 0...2 {
                XCTAssertEqual(
                    value(quad, 2, component),
                    value(quad + 1, 1, component),
                    accuracy: 1e-5
                )
                XCTAssertEqual(
                    value(quad, 3, component),
                    value(quad + 1, 0, component),
                    accuracy: 1e-5
                )
            }
        }

        let firstCenterX = (value(0, 0, 0) + value(0, 1, 0)) * 0.5
        let firstCenterY = (value(0, 0, 1) + value(0, 1, 1)) * 0.5
        let lastCenterX = (
            value(quadCount - 1, 2, 0) + value(quadCount - 1, 3, 0)
        ) * 0.5
        let lastCenterY = (
            value(quadCount - 1, 2, 1) + value(quadCount - 1, 3, 1)
        ) * 0.5
        XCTAssertEqual(firstCenterX, 0, accuracy: 1e-5)
        XCTAssertEqual(firstCenterY, 0, accuracy: 1e-5)
        XCTAssertEqual(lastCenterX, 20, accuracy: 1e-5)
        XCTAssertEqual(lastCenterY, 0, accuracy: 1e-5)
        XCTAssertEqual(value(0, 0, 4), 1, accuracy: 1e-5)
        XCTAssertEqual(value(quadCount - 1, 2, 4), 0, accuracy: 1e-5)
    }

    func test_ropeSimulator_compactionPreservesSpawnOrder() {
        let simulator = WEParticleSimulator(
            maxCount: 4,
            emitters: [],
            initializers: [],
            operators: [],
            origin: .zero,
            spritesheet: nil,
            seed: 1,
            preservesParticleOrder: true
        )
        simulator._testInjectParticles(at: [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(10, 0, 0),
            SIMD3<Float>(20, 0, 0)
        ])

        simulator._testKillSlot(1)

        XCTAssertEqual(simulator.activeCount, 2)
        XCTAssertEqual(simulator.particles[0].position.x, 0)
        XCTAssertEqual(simulator.particles[1].position.x, 20)
    }
}
