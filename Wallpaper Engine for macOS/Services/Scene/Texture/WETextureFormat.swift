//
//  WETextureFormat.swift
//  Wallpaper Engine for macOS
//
//  Format / flag enums for Wallpaper Engine `.tex` textures.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 2.1
//

import Foundation

/// Wallpaper Engine texture pixel format (4-byte uint32 in TEX header).
///
/// Sources: `Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/TextureParser.cpp`
/// `parseTextureFormat`. Not every format is implemented for upload —
/// `WETextureUploader` (Task 7) handles only the common subset.
public enum WETextureFormat: UInt32, Equatable, Sendable {
    case argb8888       = 0
    case rgb888         = 1
    case rgb565         = 2
    case dxt5           = 4
    case dxt3           = 6
    case dxt1           = 7
    case rg88           = 8
    case r8             = 9
    case rg1616f        = 10
    case r16f           = 11
    case bc7            = 12
    case rgba1010102    = 13
    case rgba16161616f  = 14
    case rgb161616f     = 15
}

/// Wallpaper Engine texture flags (4-byte uint32 in TEX header).
public struct WETextureFlags: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32
    public static let interpolation = WETextureFlags(rawValue: 1)
    public static let clampUVs      = WETextureFlags(rawValue: 2)
    public static let isGif         = WETextureFlags(rawValue: 4)
    public static let clampUVsBorder = WETextureFlags(rawValue: 8)
    public static let video          = WETextureFlags(rawValue: 32)
    public static let alphaChannelPriority = WETextureFlags(rawValue: 524_288)
    public init(rawValue: UInt32) { self.rawValue = rawValue }
}

    /// Container version detected from `TEXBxxxx` magic.
///
/// Note: the public docs at `Almamu/linux-wallpaperengine/docs/textures/`
/// only describe TEXB0001..0003, but real Workshop wallpapers use
/// TEXB0004 (which adds extra per-mipmap header bytes + an MP4 video
/// flag). Confirmed against 6 sample textures from 3 Workshop wallpapers.
public enum WETextureContainerVersion: Equatable, Sendable {
    case texb0001
    case texb0002
    case texb0003
    case texb0004
}

/// FreeImage format code stored in TEXB0003/0004 containers.
/// When non-unknown, the mipmap pixel data is encoded in this format
/// (e.g. JPEG, PNG) rather than being raw pixel bytes.
public enum WEFreeImageFormat: UInt32, Equatable, Sendable {
    case unknown = 0xFFFFFFFF  // -1 as unsigned
    case bmp = 0
    case jpeg = 2
    case png = 13
    case targa = 17
    case tiff = 18
    case webp = 35

    /// Whether the pixel data needs image decoding (not raw).
    public var needsImageDecoding: Bool {
        self != .unknown
    }
}
