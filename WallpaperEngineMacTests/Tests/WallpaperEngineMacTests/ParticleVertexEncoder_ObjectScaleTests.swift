//
//  ParticleVertexEncoder_ObjectScaleTests.swift
//  WallpaperEngineMacTests
//
//  Verifies that WEParticleVertexEncoder correctly applies objectScaleXY
//  to particle quad vertices. This ensures particle systems with non-unit
//  scale (e.g. Light shafts scale=(-3,4,1)) render stretched quads.
//

import XCTest
import Foundation
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticleVertexEncoder_ObjectScaleTests: XCTestCase {

    // MARK: - Helpers

    private func makeParticle(position: SIMD3<Float> = .zero, size: Float = 100, rotation: SIMD3<Float> = .zero) -> Particle {
        var p = Particle()
        p.position = position
        p.size = size
        p.rotation = rotation
        return p
    }

    /// Encode a single particle and return the 4 vertex positions as (x, y) tuples.
    private func encodeAndReadPositions(
        particle: Particle,
        objectScaleXY: SIMD2<Float> = SIMD2<Float>(1, 1),
        textureAspect: Float = 1.0
    ) -> [(x: Float, y: Float)] {
        let bufferSize = WEParticleVertexEncoder.verticesPerParticle * WEParticleVertexEncoder.bytesPerVertex
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 4)
        defer { buffer.deallocate() }

        // Zero the buffer first
        memset(buffer, 0, bufferSize)

        let particles = [particle]
        let written = particles.withUnsafeBufferPointer { buf in
            WEParticleVertexEncoder.encode(
                particles: buf,
                spritesheet: nil,
                textureAspect: textureAspect,
                objectScaleXY: objectScaleXY,
                emitPerspectiveZ: false,
                into: buffer,
                maxBytes: bufferSize
            )
        }

        guard written > 0 else { return [] }

        let floats = buffer.bindMemory(to: Float.self, capacity: 4 * WEParticleVertexEncoder.floatsPerVertex)
        var positions: [(x: Float, y: Float)] = []
        for i in 0..<4 {
            let off = i * WEParticleVertexEncoder.floatsPerVertex
            positions.append((x: floats[off], y: floats[off + 1]))
        }
        return positions
    }

    // MARK: - Tests

    /// With scale=(1,1), a non-rotated particle at origin with size=100 should produce
    /// a quad with half-extent 50 in each direction (corners at ±50).
    func test_unitScale_producesCorrectQuadSize() {
        let p = makeParticle(size: 100)
        let verts = encodeAndReadPositions(particle: p, objectScaleXY: SIMD2<Float>(1, 1))

        XCTAssertEqual(verts.count, 4)
        // For non-rotated particle: BL=(-50,-50), BR=(50,-50), TR=(50,50), TL=(-50,50)
        // (size=100 means half-extent=50 in each direction)
        let quadWidth = abs(verts[1].x - verts[0].x)  // BR.x - BL.x
        let quadHeight = abs(verts[2].y - verts[1].y)  // TR.y - BR.y
        XCTAssertEqual(quadWidth, 100, accuracy: 0.1, "Unit scale: quad width = size = 100")
        XCTAssertEqual(quadHeight, 100, accuracy: 0.1, "Unit scale: quad height = size = 100")
    }

    /// With scale=(3,4), the quad should be 3× wider and 4× taller.
    func test_nonUnitScale_stretchesQuad() {
        let p = makeParticle(size: 100)
        let verts = encodeAndReadPositions(particle: p, objectScaleXY: SIMD2<Float>(3, 4))

        XCTAssertEqual(verts.count, 4)
        let quadWidth = abs(verts[1].x - verts[0].x)
        let quadHeight = abs(verts[2].y - verts[1].y)
        XCTAssertEqual(quadWidth, 300, accuracy: 0.1, "Scale 3x: quad width = 100 * 3 = 300")
        XCTAssertEqual(quadHeight, 400, accuracy: 0.1, "Scale 4x: quad height = 100 * 4 = 400")
    }

    /// Negative scale should be treated as abs (flip is meaningless for symmetric quads).
    func test_negativeScale_usesAbsValue() {
        let p = makeParticle(size: 100)
        let verts = encodeAndReadPositions(particle: p, objectScaleXY: SIMD2<Float>(-3, 4))

        XCTAssertEqual(verts.count, 4)
        let quadWidth = abs(verts[1].x - verts[0].x)
        let quadHeight = abs(verts[2].y - verts[1].y)
        XCTAssertEqual(quadWidth, 300, accuracy: 0.1, "Negative scale uses abs: width = 100 * 3 = 300")
        XCTAssertEqual(quadHeight, 400, accuracy: 0.1, "Scale 4x: height = 100 * 4 = 400")
    }

    /// Scale should not affect particle position (only quad extent).
    func test_scale_doesNotAffectPosition() {
        let p = makeParticle(position: SIMD3<Float>(500, -200, 0), size: 100)
        let verts = encodeAndReadPositions(particle: p, objectScaleXY: SIMD2<Float>(3, 4))

        XCTAssertEqual(verts.count, 4)
        // Center of quad should still be at (500, -200)
        let centerX = (verts[0].x + verts[2].x) / 2
        let centerY = (verts[0].y + verts[2].y) / 2
        XCTAssertEqual(centerX, 500, accuracy: 0.1, "Scale doesn't move center X")
        XCTAssertEqual(centerY, -200, accuracy: 0.1, "Scale doesn't move center Y")
    }

    /// Real Light shafts values: size=197.83, scale=(-3, 4).
    func test_lightShaftsRealValues() {
        let p = makeParticle(position: SIMD3<Float>(1284.8, -146.7, 0), size: 197.83)
        let verts = encodeAndReadPositions(particle: p, objectScaleXY: SIMD2<Float>(-3, 4))

        XCTAssertEqual(verts.count, 4)
        let quadWidth = abs(verts[1].x - verts[0].x)
        let quadHeight = abs(verts[2].y - verts[1].y)
        // Expected: 197.83 * 3 = 593.5 wide, 197.83 * 4 = 791.3 tall
        XCTAssertEqual(quadWidth, 593.5, accuracy: 1.0, "Light shafts: width = 197.83 * 3")
        XCTAssertEqual(quadHeight, 791.3, accuracy: 1.0, "Light shafts: height = 197.83 * 4")
    }

    /// Dust motes real values: size=2.73, scale=(2, 2).
    func test_dustMotesRealValues() {
        let p = makeParticle(size: 2.73)
        let verts = encodeAndReadPositions(particle: p, objectScaleXY: SIMD2<Float>(2, 2))

        XCTAssertEqual(verts.count, 4)
        let quadWidth = abs(verts[1].x - verts[0].x)
        let quadHeight = abs(verts[2].y - verts[1].y)
        // Expected: 2.73 * 2 = 5.46
        XCTAssertEqual(quadWidth, 5.46, accuracy: 0.1, "Dust motes: width = 2.73 * 2")
        XCTAssertEqual(quadHeight, 5.46, accuracy: 0.1, "Dust motes: height = 2.73 * 2")
    }
}
