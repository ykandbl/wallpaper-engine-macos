
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class SceneLoader_BC3DecompressionTests: XCTestCase {

    // MARK: - Reference palette implementation (mirrors BC3 spec)

    /// Reference BC3 alpha palette (independent re-implementation of
    /// the spec used to validate WEBC3Decoder.decodeAlphaPalette).
    private static func referencePalette(a0: UInt8, a1: UInt8) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 8)
        p[0] = a0
        p[1] = a1
        if a0 > a1 {
            // 8-entry palette (linear interp, no zero / 255).
            p[2] = UInt8((6 * Int(a0) + 1 * Int(a1)) / 7)
            p[3] = UInt8((5 * Int(a0) + 2 * Int(a1)) / 7)
            p[4] = UInt8((4 * Int(a0) + 3 * Int(a1)) / 7)
            p[5] = UInt8((3 * Int(a0) + 4 * Int(a1)) / 7)
            p[6] = UInt8((2 * Int(a0) + 5 * Int(a1)) / 7)
            p[7] = UInt8((1 * Int(a0) + 6 * Int(a1)) / 7)
        } else {
            // 6-entry palette + index 6 = 0, index 7 = 255.
            p[2] = UInt8((4 * Int(a0) + 1 * Int(a1)) / 5)
            p[3] = UInt8((3 * Int(a0) + 2 * Int(a1)) / 5)
            p[4] = UInt8((2 * Int(a0) + 3 * Int(a1)) / 5)
            p[5] = UInt8((1 * Int(a0) + 4 * Int(a1)) / 5)
            p[6] = 0
            p[7] = 255
        }
        return p
    }

    // MARK: - Property 4: BC3 palette correctness (PBT)

    func test_P4_palette_matchesSpec_a0GreaterThanA1() {
        let endpointGen = Gen<(UInt8, UInt8)> { rng in
            var a = UInt8.random(in: 0...255, using: &rng)
            var b = UInt8.random(in: 0...255, using: &rng)
            if a == b { b = b > 0 ? b - 1 : 1 }
            // Force a > b branch for this test.
            if a < b { swap(&a, &b) }
            return (a, b)
        }
        forAllXCT(endpointGen, iterations: 200) { (a0, a1) in
            let computed = WEBC3Decoder.decodeAlphaPalette(a0: a0, a1: a1)
            let expected = Self.referencePalette(a0: a0, a1: a1)
            XCTAssertEqual(computed, expected,
                           "palette mismatch for (a0=\(a0), a1=\(a1))")
        }
    }

    func test_P4_palette_matchesSpec_a0LessOrEqualA1() {
        let endpointGen = Gen<(UInt8, UInt8)> { rng in
            var a = UInt8.random(in: 0...255, using: &rng)
            var b = UInt8.random(in: 0...255, using: &rng)
            // Force a <= b branch.
            if a > b { swap(&a, &b) }
            return (a, b)
        }
        forAllXCT(endpointGen, iterations: 200) { (a0, a1) in
            let computed = WEBC3Decoder.decodeAlphaPalette(a0: a0, a1: a1)
            let expected = Self.referencePalette(a0: a0, a1: a1)
            XCTAssertEqual(computed, expected,
                           "palette mismatch for (a0=\(a0), a1=\(a1))")
        }
    }

    // MARK: - sampleAlpha integration tests

    /// Build a single BC3 block (16 bytes) given a0, a1, and 16 palette
    /// indices (0..7).
    private static func makeBlock(a0: UInt8, a1: UInt8, indices: [Int]) -> Data {
        precondition(indices.count == 16)
        precondition(indices.allSatisfy { (0...7).contains($0) })
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = a0
        bytes[1] = a1
        // Pack 16 × 3-bit indices into 6 bytes, LSB first.
        var bits: UInt64 = 0
        for (i, idx) in indices.enumerated() {
            bits |= UInt64(idx & 0x7) << (UInt64(i) * 3)
        }
        for i in 0..<6 {
            bytes[2 + i] = UInt8((bits >> (UInt64(i) * 8)) & 0xFF)
        }
        // Color block (bytes 8..15): irrelevant for alpha sampling, fill 0.
        return Data(bytes)
    }

    /// Sanity: a 4×4 block with all alpha = a0 and all indices = 0
    /// returns a0 at every pixel.
    func test_P3_sampleAlpha_uniformBlock() throws {
        let block = Self.makeBlock(a0: 200, a1: 50, indices: [Int](repeating: 0, count: 16))
        for y in 0..<4 {
            for x in 0..<4 {
                let alpha = try WEBC3Decoder.sampleAlpha(
                    data: block, x: x, y: y, width: 4, height: 4
                )
                XCTAssertEqual(alpha, 200, "uniform block should return a0=200 at (\(x), \(y))")
            }
        }
    }

    /// Sanity: a block with a0=0, a1=255, and indices forming a checkerboard
    /// returns 0 at idx-0 positions and 255 at idx-1 positions.
    func test_P3_sampleAlpha_checkerboard() throws {
        // a0 < a1 → idx0=0, idx1=255 (the explicit endpoint values).
        // Place idx=0 at even tile pos, idx=1 at odd tile pos.
        var indices = [Int](repeating: 0, count: 16)
        for i in 0..<16 { indices[i] = (i % 2 == 0) ? 0 : 1 }
        let block = Self.makeBlock(a0: 0, a1: 255, indices: indices)
        for y in 0..<4 {
            for x in 0..<4 {
                let alpha = try WEBC3Decoder.sampleAlpha(
                    data: block, x: x, y: y, width: 4, height: 4
                )
                let idxInTile = y * 4 + x
                let expected: UInt8 = (idxInTile % 2 == 0) ? 0 : 255
                XCTAssertEqual(alpha, expected,
                               "checkerboard pixel (\(x), \(y)) should be \(expected)")
            }
        }
    }

    /// 8x8 mip0 (4 tiles, 64 bytes): each tile uniform with a different
    /// a0 to verify tile addressing works correctly.
    func test_P3_sampleAlpha_8x8MultiTile() throws {
        let tile00 = Self.makeBlock(a0: 10,  a1: 0, indices: [Int](repeating: 0, count: 16))
        let tile10 = Self.makeBlock(a0: 100, a1: 0, indices: [Int](repeating: 0, count: 16))
        let tile01 = Self.makeBlock(a0: 200, a1: 0, indices: [Int](repeating: 0, count: 16))
        let tile11 = Self.makeBlock(a0: 250, a1: 0, indices: [Int](repeating: 0, count: 16))
        // Layout: row-major by block coord. blocksPerRow = 8/4 = 2.
        //   block (0,0) | block (1,0)
        //   block (0,1) | block (1,1)
        var data = Data()
        data.append(tile00)
        data.append(tile10)
        data.append(tile01)
        data.append(tile11)
        XCTAssertEqual(data.count, 64)

        // Pixel (1, 1) is in tile (0, 0) → a0 = 10
        XCTAssertEqual(try WEBC3Decoder.sampleAlpha(data: data, x: 1, y: 1, width: 8, height: 8), 10)
        // Pixel (5, 1) is in tile (1, 0) → a0 = 100
        XCTAssertEqual(try WEBC3Decoder.sampleAlpha(data: data, x: 5, y: 1, width: 8, height: 8), 100)
        // Pixel (1, 5) is in tile (0, 1) → a0 = 200
        XCTAssertEqual(try WEBC3Decoder.sampleAlpha(data: data, x: 1, y: 5, width: 8, height: 8), 200)
        // Pixel (5, 5) is in tile (1, 1) → a0 = 250
        XCTAssertEqual(try WEBC3Decoder.sampleAlpha(data: data, x: 5, y: 5, width: 8, height: 8), 250)
    }

    /// Out-of-bounds throws.
    func test_sampleAlpha_throwsOnOutOfBounds() {
        let block = Self.makeBlock(a0: 0, a1: 0, indices: [Int](repeating: 0, count: 16))
        XCTAssertThrowsError(try WEBC3Decoder.sampleAlpha(
            data: block, x: -1, y: 0, width: 4, height: 4))
        XCTAssertThrowsError(try WEBC3Decoder.sampleAlpha(
            data: block, x: 0, y: 4, width: 4, height: 4))
    }

    /// Data-too-short throws.
    func test_sampleAlpha_throwsOnDataTooShort() {
        let truncated = Data([UInt8](repeating: 0, count: 8))
        XCTAssertThrowsError(try WEBC3Decoder.sampleAlpha(
            data: truncated, x: 0, y: 0, width: 4, height: 4))
    }

    // MARK: - Property 4 PBT: random block, all 16 indices

    /// For random BC3 blocks (random a0, a1, random indices), every
    /// pixel decoded by sampleAlpha matches the palette index lookup.
    func test_P4_randomBlock_allPixelsConsistent() {
        struct BlockSpec {
            let a0: UInt8
            let a1: UInt8
            let indices: [Int]
        }
        let specGen = Gen<BlockSpec> { rng in
            let a0 = UInt8.random(in: 0...255, using: &rng)
            let a1 = UInt8.random(in: 0...255, using: &rng)
            let indices = (0..<16).map { _ in Int.random(in: 0...7, using: &rng) }
            return BlockSpec(a0: a0, a1: a1, indices: indices)
        }
        forAllXCT(specGen, iterations: 200) { spec in
            let block = Self.makeBlock(a0: spec.a0, a1: spec.a1, indices: spec.indices)
            let palette = Self.referencePalette(a0: spec.a0, a1: spec.a1)
            for y in 0..<4 {
                for x in 0..<4 {
                    let pixelIdx = y * 4 + x
                    let expectedAlpha = palette[spec.indices[pixelIdx]]
                    let actual = try WEBC3Decoder.sampleAlpha(
                        data: block, x: x, y: y, width: 4, height: 4
                    )
                    XCTAssertEqual(actual, expectedAlpha,
                                   "(a0=\(spec.a0), a1=\(spec.a1), idx=\(spec.indices[pixelIdx])) at (\(x),\(y))")
                }
            }
        }
    }
}
