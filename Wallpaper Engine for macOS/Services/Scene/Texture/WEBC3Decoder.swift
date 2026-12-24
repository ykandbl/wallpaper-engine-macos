//
//  WEBC3Decoder.swift
//  Wallpaper Engine for macOS
//
//  CPU-side BC3 / DXT5 alpha-channel decoder for diagnostic sampling.
//
//  scene-3219908811-character-chain-render-fix Step 3 / Probe A:
//  the chain dxt5 .tex character objects (id=469 人物 躯干, id=492
//  人物发型) cannot be sampled by the existing argb8888 / rg88 path
//  in [TexShaderAlpha9], so we extend with a CPU BC3 decompressor to
//  read 9-region alpha values from mip0 — disambiguates 5b-data
//  (dxt5 content sparse, like 5a) from 5b-render (dxt5 full but
//  rendering pipeline collapses it).
//
//  scope (per bugfix.md Out of Scope #11): BC3 / DXT5 ONLY. Generic
//  BC1/BC2/BC4/BC5/BC6/BC7 全格式 CPU 解码 OUT OF SCOPE.
//
//  Algorithm: BC3 spec — each 4x4 tile encoded in 16 bytes:
//    bytes 0..7: alpha block
//      byte 0:    a0  (UInt8 endpoint)
//      byte 1:    a1  (UInt8 endpoint)
//      bytes 2..7: 48 bits = 16 × 3-bit palette indices, low bit first
//    bytes 8..15: color block (BC1 RGB, ignored for alpha sampling)
//
//  Alpha palette (8 entries) — chosen by comparing a0 vs a1
//  (Microsoft DirectX BC3 / S3TC DXT5 spec):
//    if a0 > a1:
//      idx0 = a0
//      idx1 = a1
//      idx2..6 = linear interp:  ((7-i)*a0 + i*a1) / 7  for i in 1..6
//                (idx2 = (6*a0+1*a1)/7, ..., idx6 = (1*a0+6*a1)/7)
//      idx7 unused in this branch (uses linear interp at i=7 = a1, idx 1)
//      Actually in 8-entry palette the layout is:
//        idx0 = a0
//        idx1 = a1
//        idx2 = (6*a0 + 1*a1) / 7
//        idx3 = (5*a0 + 2*a1) / 7
//        idx4 = (4*a0 + 3*a1) / 7
//        idx5 = (3*a0 + 4*a1) / 7
//        idx6 = (2*a0 + 5*a1) / 7
//        idx7 = (1*a0 + 6*a1) / 7
//    else (a0 <= a1):
//      idx0 = a0
//      idx1 = a1
//      idx2 = (4*a0 + 1*a1) / 5
//      idx3 = (3*a0 + 2*a1) / 5
//      idx4 = (2*a0 + 3*a1) / 5
//      idx5 = (1*a0 + 4*a1) / 5
//      idx6 = 0
//      idx7 = 255
//
//  References:
//    - Microsoft DirectX BC3 spec (S3TC / DXT5)
//    - Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
//      TextureParser.cpp:131-134 — confirms WE uses TextureFormat_DXT5
//      for compressed textures (no CPU decoder there; we implement here)
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//

import Foundation

/// CPU decompression of a single byte (alpha channel) from BC3 / DXT5
/// compressed mip0 data. Used for diagnostic sampling only — production
/// uploads still go through Metal's native `.bc3_rgbaUnorm` GPU path.
public enum WEBC3Decoder {

    public enum DecodeError: Error, Equatable, Sendable {
        /// Coordinates outside (0..<width, 0..<height).
        case coordOutOfBounds(x: Int, y: Int, width: Int, height: Int)
        /// `data` does not contain enough bytes for ceil(w/4) * ceil(h/4) blocks.
        case dataTooShort(have: Int, need: Int)
    }

    /// Compute the byte offset of the BC3 alpha-block byte for a single
    /// 4x4 tile that contains pixel (x, y).
    /// Returns: alpha block start = tileIndex * 16 (color block follows
    /// at +8, but is irrelevant to alpha sampling).
    @inlinable
    static func tileAlphaBlockOffset(x: Int, y: Int, width: Int) -> Int {
        let blockX = x / 4
        let blockY = y / 4
        // Per BC3 spec: blocks are stored row-major, 16 bytes per block,
        // with width rounded up to a multiple of 4.
        let blocksPerRow = (width + 3) / 4
        let tileIndex = blockY * blocksPerRow + blockX
        return tileIndex * 16
    }

    /// Decode the alpha palette used by a BC3 alpha block.
    ///
    /// Returns 8 alpha endpoint values matching the BC3 alpha index table
    /// — used by `sampleAlpha(...)` to look up a single pixel's alpha.
    @inlinable
    public static func decodeAlphaPalette(a0: UInt8, a1: UInt8) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 8)
        p[0] = a0
        p[1] = a1
        if a0 > a1 {
            // 8-entry interpolation:
            // p[i+2] = ((7 - i) * a0 + (i + 1) * a1) / 7  for i in 0..<6
            // i.e. p[2] = (6*a0+1*a1)/7, ..., p[7] = (1*a0+6*a1)/7
            for i in 0..<6 {
                let n0 = 6 - i
                let n1 = i + 1
                p[i + 2] = UInt8((Int(a0) * n0 + Int(a1) * n1) / 7)
            }
        } else {
            // 6-entry interpolation + 0 + 255:
            // p[i+2] = ((5 - i - 1) * a0 + (i + 1) * a1) / 5  for i in 0..<4
            // p[6] = 0, p[7] = 255
            for i in 0..<4 {
                let n0 = 4 - i
                let n1 = i + 1
                p[i + 2] = UInt8((Int(a0) * n0 + Int(a1) * n1) / 5)
            }
            p[6] = 0
            p[7] = 255
        }
        return p
    }

    /// Sample the alpha channel at (x, y) from BC3-compressed mip0 data.
    ///
    /// - Parameters:
    ///   - data: raw bytes of mip0 (size = ceil(w/4) * ceil(h/4) * 16
    ///     for BC3; caller is responsible for passing the right slice
    ///     when multiple mip levels are concatenated)
    ///   - x: 0-indexed pixel x coordinate, must satisfy 0 <= x < width
    ///   - y: 0-indexed pixel y coordinate, must satisfy 0 <= y < height
    ///   - width: pixel width of mip0
    ///   - height: pixel height of mip0
    /// - Returns: 0..255 alpha value at (x, y)
    /// - Throws: `DecodeError.coordOutOfBounds` /
    ///   `DecodeError.dataTooShort`
    public static func sampleAlpha(
        data: Data,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    ) throws -> UInt8 {
        guard x >= 0, x < width, y >= 0, y < height else {
            throw DecodeError.coordOutOfBounds(x: x, y: y, width: width, height: height)
        }
        let blocksPerRow = (width + 3) / 4
        let blocksPerCol = (height + 3) / 4
        let neededBytes = blocksPerRow * blocksPerCol * 16
        guard data.count >= neededBytes else {
            throw DecodeError.dataTooShort(have: data.count, need: neededBytes)
        }
        let blockOffset = tileAlphaBlockOffset(x: x, y: y, width: width)
        // Sub-coord within the 4x4 tile: row 0..3, col 0..3.
        let subX = x % 4
        let subY = y % 4
        let pixelIndexInTile = subY * 4 + subX  // 0..15

        // Read bytes 0..7 of the alpha block.
        let a0 = data[blockOffset + 0]
        let a1 = data[blockOffset + 1]
        // Bytes 2..7 = 48 bits packed as 16 × 3-bit indices, LSB first.
        // Read as a single 48-bit little-endian integer for clarity.
        var bits: UInt64 = 0
        for i in 0..<6 {
            bits |= UInt64(data[blockOffset + 2 + i]) << (UInt64(i) * 8)
        }
        // Extract the 3-bit index for our pixel.
        let shift = pixelIndexInTile * 3
        let paletteIndex = Int((bits >> shift) & 0x7)

        let palette = decodeAlphaPalette(a0: a0, a1: a1)
        return palette[paletteIndex]
    }
}
