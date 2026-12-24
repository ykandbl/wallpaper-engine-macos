//
//  WETextureBytesPerRow.swift
//  Wallpaper Engine for macOS
//
//  Computes bytes-per-row for Metal texture upload based on the
//  WE texture format. Block-compressed formats (DXT/BC) use 4×4
//  blocks; uncompressed formats use per-pixel byte counts.
//
//  Not in SPM harness — uses Metal types.
//
//  Validates: Requirement 2.6
//

import Foundation
import Metal

public enum WETextureBytesPerRow {

    /// Computes the bytes-per-row for a given format and width.
    ///
    /// For block-compressed formats (DXT1/3/5, BC7), the "row" is
    /// measured in 4×4 blocks, so width is divided by 4 (rounded up)
    /// then multiplied by the block byte size.
    public static func bytesPerRow(format: WETextureFormat, width: Int) -> Int {
        switch format {
        case .dxt1:
            // 4×4 block = 8 bytes
            return max(1, (width + 3) / 4) * 8
        case .dxt3, .dxt5:
            // 4×4 block = 16 bytes
            return max(1, (width + 3) / 4) * 16
        case .bc7:
            // 4×4 block = 16 bytes
            return max(1, (width + 3) / 4) * 16
        case .argb8888, .rgba1010102:
            return width * 4
        case .rgb888:
            // Metal doesn't have a native RGB8 format; we'll need to
            // expand to RGBA. For now, report the source stride.
            return width * 3
        case .rgb565:
            return width * 2
        case .rg88:
            return width * 2
        case .r8:
            return width
        case .rg1616f:
            return width * 4
        case .r16f:
            return width * 2
        case .rgba16161616f:
            return width * 8
        case .rgb161616f:
            return width * 6
        }
    }

    /// Computes the number of "rows" for a given format and height.
    ///
    /// For block-compressed formats (DXT1/3/5, BC7) the storage is laid out
    /// in 4×4 blocks, so the row count is `(height + 3) / 4` (i.e. one row
    /// per block-row). For uncompressed formats every pixel-row is its own
    /// row, so this returns `height` unchanged.
    ///
    /// Used together with `bytesPerRow(format:width:)` to compute the
    /// total mipmap byte size: `bytesPerRow * rowCount`.
    ///
    /// Mirrors the implicit accounting in
    /// Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/CTexture.cpp:91-93
    /// where `glCompressedTexImage2D` consumes `bufferSize` bytes for a
    /// (width, height) compressed level — those bytes equal
    /// `bytesPerRow * (height/4)` for DXT, not `bytesPerRow * height`.
    public static func rowCount(format: WETextureFormat, height: Int) -> Int {
        switch format {
        case .dxt1, .dxt3, .dxt5, .bc7:
            return max(1, (height + 3) / 4)
        case .argb8888, .rgba1010102,
             .rgb888, .rgb565,
             .rg88, .r8,
             .rg1616f, .r16f,
             .rgba16161616f, .rgb161616f:
            return height
        }
    }

    /// Maps WETextureFormat to the corresponding MTLPixelFormat.
    /// Returns nil for formats not supported in M1.
    public static func metalPixelFormat(for format: WETextureFormat) -> MTLPixelFormat? {
        switch format {
        // Despite the "ARGB8888" name, WE actually stores raw pixels in RGBA byte order.
        // Verified by inspecting raw pixel bytes from rosepetals.tex (R~200, G~150, B~120
        // for pink flower → matches RGBA layout). Linux ref CTexture.cpp also uses
        // GL_RGBA8 + textureFormat=GL_RGBA (no swizzle). So map to rgba8Unorm.
        case .argb8888:     return .rgba8Unorm
        case .dxt1:         return .bc1_rgba
        case .dxt3:         return .bc2_rgba
        case .dxt5:         return .bc3_rgba
        case .bc7:          return .bc7_rgbaUnorm
        case .r8:           return .r8Unorm
        case .rg88:         return .rg8Unorm
        case .r16f:         return .r16Float
        case .rg1616f:      return .rg16Float
        case .rgba16161616f: return .rgba16Float
        case .rgba1010102:  return .rgb10a2Unorm
        // Formats that need conversion or aren't directly supported:
        case .rgb888, .rgb565, .rgb161616f:
            return nil
        }
    }
}
