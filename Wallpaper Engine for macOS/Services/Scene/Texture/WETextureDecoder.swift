//
//  WETextureDecoder.swift
//  Wallpaper Engine for macOS
//
//  Decodes Wallpaper Engine `.tex` texture files into `WETextureImage`
//  values containing one or more mipmap levels of raw pixel bytes.
//
//  The TEX format uses a layered binary layout:
//
//    File header (52 bytes):
//      9 bytes: "TEXV0005\0"
//      9 bytes: "TEXI0001\0"
//      4 bytes LE: format       (uint32, see WETextureFormat)
//      4 bytes LE: flags        (uint32, see WETextureFlags)
//      4 bytes LE: textureWidth   (padded to power-of-2)
//      4 bytes LE: textureHeight
//      4 bytes LE: imageWidth      (actual content)
//      4 bytes LE: imageHeight
//      4 bytes LE: unknown / skipped
//
//    Container header:
//      9 bytes: "TEXBxxxx\0" (0001..0004)
//      4 bytes LE: imageCount
//      [TEXB0003]: 4 bytes LE freeImageFormat
//      [TEXB0004]: 4 bytes LE freeImageFormat + 4 bytes LE isVideoMp4
//
//    For each image (typically 1):
//      4 bytes LE: mipmapCount
//      For each mipmap:
//        [TEXB0004 only]:
//          4 bytes LE: ignorable (editor metadata)
//          4 bytes LE: ignorable
//          null-terminated UTF-8 string: per-mipmap JSON metadata
//          4 bytes LE: ignorable
//        4 bytes LE: width
//        4 bytes LE: height
//        [TEXB0002/0003/0004]:
//          4 bytes LE: compression flag (0 = raw, 1 = LZ4)
//          4 bytes LE (signed): uncompressedSize
//        4 bytes LE (signed): compressedSize
//        N bytes: pixel data (raw or LZ4-compressed)
//
//  M1 ignores animation tail (TEXS0001+) — animated GIF textures are
//  treated as static (first frame only via mipmap[0]).
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5
//

import Foundation
import Compression

public struct WETextureMipmap: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Raw pixel data, already LZ4-decompressed if the source was compressed.
    /// Layout depends on `WETextureImage.format`.
    public let pixels: Data

    public init(width: Int, height: Int, pixels: Data) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

public struct WETextureImage: Equatable, Sendable {
    /// Padded power-of-2 size (the texture's allocated size).
    public let textureWidth: Int
    public let textureHeight: Int
    /// Actual content size (may be smaller than textureWidth/Height).
    public let imageWidth: Int
    public let imageHeight: Int
    public let format: WETextureFormat
    public let flags: WETextureFlags
    public let containerVersion: WETextureContainerVersion
    /// FreeImage format — when not .unknown, mipmap pixels are encoded
    /// (JPEG/PNG/etc) and need image decoding before GPU upload.
    public let freeImageFormat: WEFreeImageFormat
    /// The mip payload is an MP4 stream rather than image pixels.
    public let isVideo: Bool
    /// Mipmap levels, largest first (mipmaps[0] is the full-size image).
    public let mipmaps: [WETextureMipmap]
    /// Spritesheet animation metadata, parsed from TEXS section if present.
    /// nil if texture is not animated.
    public let spritesheet: WETextureSpritesheet?
    public let spriteTimeline: WESpriteTimeline?

    public init(
        textureWidth: Int, textureHeight: Int,
        imageWidth: Int, imageHeight: Int,
        format: WETextureFormat,
        flags: WETextureFlags,
        containerVersion: WETextureContainerVersion,
        freeImageFormat: WEFreeImageFormat = .unknown,
        isVideo: Bool = false,
        mipmaps: [WETextureMipmap],
        spritesheet: WETextureSpritesheet? = nil,
        spriteTimeline: WESpriteTimeline? = nil
    ) {
        self.textureWidth = textureWidth
        self.textureHeight = textureHeight
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.format = format
        self.flags = flags
        self.containerVersion = containerVersion
        self.freeImageFormat = freeImageFormat
        self.isVideo = isVideo
        self.mipmaps = mipmaps
        self.spritesheet = spritesheet
        self.spriteTimeline = spriteTimeline
    }
}

/// Integer bounds inside one decoded texture mip. `maxX` / `maxY` are
/// exclusive so the region maps directly to Metal copy/scissor dimensions.
public struct WETexturePixelBounds: Equatable, Sendable {
    public let minX: Int
    public let minY: Int
    public let maxX: Int
    public let maxY: Int
    public let textureWidth: Int
    public let textureHeight: Int

    public var width: Int { maxX - minX }
    public var height: Int { maxY - minY }

    public init(
        minX: Int,
        minY: Int,
        maxX: Int,
        maxY: Int,
        textureWidth: Int,
        textureHeight: Int
    ) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
        self.textureWidth = textureWidth
        self.textureHeight = textureHeight
    }
}

/// Timed sprite keys can reuse atlas cells (for instance open/half/blink/half).
/// A regular particle grid cannot represent this order or the hold times.
public struct WESpriteTimeline: Equatable, Sendable {
    struct Key: Equatable, Sendable {
        let end: Float
        let origin: SIMD2<Float>
        let axes: SIMD4<Float>
    }
    let keys: [Key]
    init?(_ keys: [Key]) {
        guard keys.count > 1 else { return nil }
        // Only auto-play timelines with revisited cells. A regular grid can be
        // a script-selected display (for example an AM/PM indicator).
        var previous: Float = 0
        var cells = Set<SIMD2<Float>>()
        for key in keys {
            guard key.end.isFinite, key.end > previous,
                  key.axes.x > 0, key.axes.w > 0, key.axes.y == 0, key.axes.z == 0,
                  key.origin.x >= 0, key.origin.y >= 0,
                  key.origin.x + key.axes.x <= 1.00001, key.origin.y + key.axes.w <= 1.00001
            else { return nil }
            cells.insert(key.origin)
            previous = key.end
        }
        guard cells.count > 1, cells.count < keys.count else { return nil }
        self.keys = keys
    }

    func key(at time: Float) -> Key {
        let t = time.isFinite ? max(time, 0).truncatingRemainder(dividingBy: keys[keys.count - 1].end) : 0
        var lo = 0, hi = keys.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if t < keys[mid].end { hi = mid } else { lo = mid + 1 }
        }
        return keys[lo]
    }
}

/// Spritesheet animation metadata derived from TEXS section frames.
public struct WETextureSpritesheet: Equatable, Sendable {
    /// Number of columns in the sprite grid.
    public let cols: Int
    /// Number of rows in the sprite grid.
    public let rows: Int
    /// Total number of frames.
    public let frameCount: Int
    /// Total animation duration in seconds (sum of all frametimes).
    public let totalDuration: Float
    /// Per-frame width in pixels (from frame data).
    public let frameWidth: Float
    /// Per-frame height in pixels (from frame data).
    public let frameHeight: Float

    public init(
        cols: Int, rows: Int,
        frameCount: Int,
        totalDuration: Float,
        frameWidth: Float, frameHeight: Float
    ) {
        self.cols = cols
        self.rows = rows
        self.frameCount = frameCount
        self.totalDuration = totalDuration
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
    }
}

/// TEXS section version (animation/spritesheet frame metadata).
public enum WEAnimatedVersion: Equatable, Sendable {
    case texs0001  // older: integer x/y/width/height
    case texs0002  // float x/y/width1/width2/height2/height1
    case texs0003  // texs0002 + gifWidth/gifHeight prefix
}

public enum WETextureDecoder {

    /// Finds the non-neutral region of a static RG88 flow mask. Wallpaper
    /// Engine encodes a zero vector as `(127, 127)`; pixels outside the
    /// returned bounds therefore contribute only the tiny 127/255-vs-0.5
    /// quantization drift accepted by the optional energy-saving mode.
    ///
    /// The analysis is deliberately narrow. Unknown formats, animated masks,
    /// non-clamped UVs, encoded images, and malformed byte counts all return
    /// `nil`, making the renderer keep its exact full-frame path.
    public static func rg88FlowMaskBounds(
        in image: WETextureImage,
        mipLevel: Int = 0,
        neutral: UInt8 = 127,
        padding: Int = 8
    ) -> WETexturePixelBounds? {
        guard image.format == .rg88,
              image.freeImageFormat == .unknown,
              image.spritesheet == nil,
              image.flags.contains(.clampUVs),
              image.mipmaps.indices.contains(mipLevel) else {
            return nil
        }

        let mip = image.mipmaps[mipLevel]
        guard mip.width > 0, mip.height > 0 else { return nil }
        let bytesPerRow = mip.width * 2
        guard mip.pixels.count >= bytesPerRow * mip.height else { return nil }

        var minX = mip.width
        var minY = mip.height
        var maxX = -1
        var maxY = -1
        mip.pixels.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<mip.height {
                let row = bytes + y * bytesPerRow
                for x in 0..<mip.width {
                    let offset = x * 2
                    if row[offset] != neutral || row[offset + 1] != neutral {
                        minX = min(minX, x)
                        minY = min(minY, y)
                        maxX = max(maxX, x)
                        maxY = max(maxY, y)
                    }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else { return nil }
        let safePadding = max(0, padding)
        return WETexturePixelBounds(
            minX: max(0, minX - safePadding),
            minY: max(0, minY - safePadding),
            maxX: min(mip.width, maxX + 1 + safePadding),
            maxY: min(mip.height, maxY + 1 + safePadding),
            textureWidth: mip.width,
            textureHeight: mip.height
        )
    }

    /// Finds the non-zero region of a static R8 opacity mask. Certified
    /// mask-local effects are identity wherever this mask is zero, so Energy
    /// Saving can restrict their fragment work to the returned bounds without
    /// changing the render-target size or stretching the wallpaper.
    ///
    /// This helper deliberately accepts only raw, clamped, non-animated R8
    /// textures. Encoded, repeating, animated, malformed, and unknown inputs
    /// return `nil`, keeping the renderer on its full-target compatibility
    /// path.
    public static func r8NonZeroMaskBounds(
        in image: WETextureImage,
        mipLevel: Int = 0,
        padding: Int = 8
    ) -> WETexturePixelBounds? {
        guard image.format == .r8,
              image.freeImageFormat == .unknown,
              image.spritesheet == nil,
              !image.flags.contains(.isGif),
              image.flags.contains(.clampUVs),
              image.mipmaps.indices.contains(mipLevel) else {
            return nil
        }

        let mip = image.mipmaps[mipLevel]
        guard mip.width > 0, mip.height > 0 else { return nil }
        let bytesPerRow = mip.width
        guard mip.pixels.count >= bytesPerRow * mip.height else { return nil }

        var minX = mip.width
        var minY = mip.height
        var maxX = -1
        var maxY = -1
        mip.pixels.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<mip.height {
                let row = bytes + y * bytesPerRow
                for x in 0..<mip.width where row[x] != 0 {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }

        guard maxX >= minX, maxY >= minY else { return nil }
        let safePadding = max(0, padding)
        return WETexturePixelBounds(
            minX: max(0, minX - safePadding),
            minY: max(0, minY - safePadding),
            maxX: min(mip.width, maxX + 1 + safePadding),
            maxY: min(mip.height, maxY + 1 + safePadding),
            textureWidth: mip.width,
            textureHeight: mip.height
        )
    }

    /// Decodes a TEX byte stream into a structured image with mipmaps.
    ///
    /// - Parameter data: Full bytes of a `.tex` file.
    /// - Returns: A `WETextureImage` value-type, ready for upload.
    /// - Throws: `WETextureError` for any structural problem.
    public static func decode(_ data: Data) throws -> WETextureImage {
        var cursor = 0
        let total = data.count
        let base = data.startIndex

        // MARK: Helpers (alignment-safe LE readers)
        func readByte() throws -> UInt8 {
            guard cursor + 1 <= total else {
                throw WETextureError.malformed("EOF reading byte at \(cursor)")
            }
            let b = data[base + cursor]
            cursor += 1
            return b
        }

        func readUInt32() throws -> UInt32 {
            guard cursor + 4 <= total else {
                throw WETextureError.malformed("EOF reading uint32 at \(cursor)")
            }
            let b0 = UInt32(data[base + cursor])
            let b1 = UInt32(data[base + cursor + 1])
            let b2 = UInt32(data[base + cursor + 2])
            let b3 = UInt32(data[base + cursor + 3])
            cursor += 4
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }

        func readInt32() throws -> Int32 {
            return Int32(bitPattern: try readUInt32())
        }

        func readFloat() throws -> Float {
            let bits = try readUInt32()
            return Float(bitPattern: bits)
        }

        func readBytes(_ count: Int) throws -> Data {
            guard count >= 0 else {
                throw WETextureError.malformed("negative read length \(count)")
            }
            guard cursor + count <= total else {
                throw WETextureError.malformed("EOF reading \(count) bytes at \(cursor)")
            }
            let start = base + cursor
            let chunk = data[start..<start + count]
            cursor += count
            return Data(chunk)
        }

        /// Reads a fixed-width buffer and decodes it as UTF-8 up to the
        /// first null byte.
        func readFixedString(_ count: Int) throws -> String {
            let raw = try readBytes(count)
            let trimmed = raw.prefix(while: { $0 != 0 })
            guard let s = String(bytes: trimmed, encoding: .utf8) else {
                throw WETextureError.malformed("non-UTF8 string at \(cursor - count)")
            }
            return s
        }

        /// Reads UTF-8 bytes up to and including a null terminator.
        func readNullTerminatedString() throws -> String {
            var bytes: [UInt8] = []
            while cursor < total {
                let b = try readByte()
                if b == 0 { break }
                bytes.append(b)
            }
            return String(bytes: bytes, encoding: .utf8) ?? ""
        }

        // MARK: 1. File header (TEXV0005 + TEXI0001)
        let v = try readFixedString(9)
        guard v == "TEXV0005" else {
            throw WETextureError.invalidHeader("file magic: \(v)")
        }
        let i = try readFixedString(9)
        guard i == "TEXI0001" else {
            throw WETextureError.invalidHeader("sub-magic: \(i)")
        }

        let formatRaw = try readUInt32()
        guard let format = WETextureFormat(rawValue: formatRaw) else {
            throw WETextureError.unsupportedFormat(rawValue: formatRaw)
        }
        let flags = WETextureFlags(rawValue: try readUInt32())
        let texW = Int(try readUInt32())
        let texH = Int(try readUInt32())
        let imgW = Int(try readUInt32())
        let imgH = Int(try readUInt32())
        _ = try readUInt32()  // unknown

        // MARK: 2. Container magic + per-version extras
        let cv = try readFixedString(9)
        let containerVersion: WETextureContainerVersion
        switch cv {
        case "TEXB0001": containerVersion = .texb0001
        case "TEXB0002": containerVersion = .texb0002
        case "TEXB0003": containerVersion = .texb0003
        case "TEXB0004": containerVersion = .texb0004
        default:
            throw WETextureError.unsupportedContainer(cv)
        }

        let imageCount = Int(try readUInt32())
        guard imageCount > 0 && imageCount <= 4096 else {
            throw WETextureError.malformed("imageCount out of range: \(imageCount)")
        }

        // Container-specific extras come AFTER imageCount per the
        // reference implementation (parseContainer reads imageCount
        // first, then branches on container magic).
        //
        // TEXB0004 special rule (from linux-wallpaperengine-ref
        // TextureParser.cpp line 192): if freeImageFormat != FIF_MP4
        // (35), the container is downgraded to TEXB0003 behavior for
        // mipmap parsing (no per-mipmap JSON header). Only MP4 video
        // textures use the full TEXB0004 per-mipmap header.
        var effectiveVersion = containerVersion
        var parsedFIF: WEFreeImageFormat = .unknown
        var isVideo = flags.contains(.video)
        switch containerVersion {
        case .texb0003:
            let fifRaw = try readUInt32()
            parsedFIF = WEFreeImageFormat(rawValue: fifRaw) ?? .unknown
        case .texb0004:
            let fifRaw = try readUInt32()
            let isVideoMp4 = try readUInt32()
            isVideo = isVideo || isVideoMp4 == 1
            let resolvedFIF: UInt32
            if fifRaw == 0xFFFF_FFFF && isVideoMp4 == 1 {
                resolvedFIF = 35  // FIF_MP4
            } else {
                resolvedFIF = fifRaw
            }
            parsedFIF = WEFreeImageFormat(rawValue: resolvedFIF) ?? .unknown
            if resolvedFIF != 35 {
                effectiveVersion = .texb0003
            }
        case .texb0001, .texb0002:
            break
        }
        var allMipmaps: [WETextureMipmap] = []

        for imageIdx in 0..<imageCount {
            let mipmapCount = Int(try readUInt32())
            guard mipmapCount > 0 && mipmapCount <= 32 else {
                throw WETextureError.malformed(
                    "mipmapCount out of range: \(mipmapCount) (image \(imageIdx))"
                )
            }

            for _ in 0..<mipmapCount {
                // TEXB0004 has extra per-mipmap header before width/height.
                // Only applies when effectiveVersion remains .texb0004
                // (i.e., the texture is an MP4 video texture).
                if effectiveVersion == .texb0004 {
                    _ = try readUInt32()                    // ignorable
                    _ = try readUInt32()                    // ignorable
                    _ = try readNullTerminatedString()      // mipmap JSON metadata
                    _ = try readUInt32()                    // ignorable
                }

                let mipW = Int(try readUInt32())
                let mipH = Int(try readUInt32())

                let compression: UInt32
                let uncompressedSize: Int
                if effectiveVersion == .texb0001 {
                    // TEXB0001 has no compression field; data is always raw,
                    // and uncompressedSize equals compressedSize.
                    compression = 0
                    uncompressedSize = 0  // sentinel; real value taken below
                } else {
                    compression = try readUInt32()
                    let raw = try readInt32()
                    uncompressedSize = raw < 0 ? 0 : Int(raw)
                }
                let compressedSize = Int(try readInt32())
                guard compressedSize >= 0 && compressedSize <= total else {
                    throw WETextureError.malformed(
                        "compressedSize out of range: \(compressedSize)"
                    )
                }

                let pixels: Data
                if compression == 1 {
                    let compressed = try readBytes(compressedSize)
                    pixels = try lz4Decompress(
                        compressed: compressed,
                        expectedSize: uncompressedSize
                    )
                } else {
                    // Raw bytes; if uncompressedSize was -1/0 (TEXB0001),
                    // fall back to compressedSize as the effective length.
                    pixels = try readBytes(compressedSize)
                }

                if imageIdx == 0 {
                    allMipmaps.append(
                        WETextureMipmap(width: mipW, height: mipH, pixels: pixels)
                    )
                }
            }
        }

        // TEXB0003 assets in the wild can carry MP4 data with only the
        // TextureFlags_Video bit. Verify the payload signature as a final,
        // container-version-independent guard.
        if let payload = allMipmaps.first?.pixels,
           payload.count >= 8,
           payload.subdata(in: 4..<8) == Data("ftyp".utf8) {
            isVideo = true
        }

        // MARK: 4. Optional TEXS section (animation/spritesheet frames)
        // Only present when isGif flag is set. Format documented in
        // linux-wallpaperengine-ref TextureParser::parseAnimations.
        var spritesheet: WETextureSpritesheet? = nil
        var spriteTimeline: WESpriteTimeline?
        if flags.contains(.isGif) && cursor + 9 <= total {
            let texsMagic = try readFixedString(9)
            let animVersion: WEAnimatedVersion?
            switch texsMagic {
            case "TEXS0001": animVersion = .texs0001
            case "TEXS0002": animVersion = .texs0002
            case "TEXS0003": animVersion = .texs0003
            default: animVersion = nil
            }

            if let av = animVersion {
                let frameCount = Int(try readUInt32())
                guard frameCount > 0 && frameCount <= 4096 else {
                    throw WETextureError.malformed(
                        "TEXS frameCount out of range: \(frameCount)"
                    )
                }

                // TEXS0003 has gifWidth/gifHeight before frame data
                if av == .texs0003 {
                    _ = try readUInt32() // gifWidth
                    _ = try readUInt32() // gifHeight
                }

                var totalDuration: Float = 0
                var timedKeys: [WESpriteTimeline.Key] = []
                var firstFrameWidth: Float = 0
                var firstFrameHeight: Float = 0

                for frameIdx in 0..<frameCount {
                    if av == .texs0001 {
                        // Old format: integer fields
                        _ = try readUInt32()                    // frameNumber
                        let frametime = try readFloat()
                        _ = try readUInt32()                    // x
                        _ = try readUInt32()                    // y
                        let w = Float(try readUInt32())         // width1
                        _ = try readUInt32()                    // unknown
                        _ = try readUInt32()                    // unknown
                        let h = Float(try readUInt32())         // height1
                        totalDuration += frametime
                        if frameIdx == 0 {
                            firstFrameWidth = w
                            firstFrameHeight = h
                        }
                    } else {
                        // TEXS0002/0003: float fields
                        let page = try readUInt32()
                        let frametime = try readFloat()
                        let x = try readFloat(), y = try readFloat()
                        let width1 = try readFloat(), width2 = try readFloat()
                        let height2 = try readFloat(), height1 = try readFloat()
                        totalDuration += frametime
                        if page == 0, texW > 0, texH > 0 {
                            let w = Float(texW), h = Float(texH)
                            timedKeys.append(.init(
                                end: totalDuration, origin: SIMD2(x / w, y / h),
                                axes: SIMD4(width1 / w, width2 / h, height2 / w, height1 / h)
                            ))
                        }
                        if frameIdx == 0 {
                            firstFrameWidth = width1
                            firstFrameHeight = height1
                        }
                    }
                }

                if timedKeys.count == frameCount { spriteTimeline = WESpriteTimeline(timedKeys) }
                // Compute spritesheet grid from texture dimensions and first frame size
                if firstFrameWidth > 0 && firstFrameHeight > 0 && texW > 0 && texH > 0 {
                    let cols = Int((Float(texW) / firstFrameWidth).rounded())
                    let rows = Int((Float(texH) / firstFrameHeight).rounded())
                    // Only populate spritesheet metadata if the inferred grid can hold all frames
                    // (this prevents GIFs where frameW == textureW from being treated as 1x1 spritesheets)
                    if cols > 0 && rows > 0 && cols * rows >= frameCount {
                        spritesheet = WETextureSpritesheet(
                            cols: cols, rows: rows,
                            frameCount: frameCount,
                            totalDuration: totalDuration,
                            frameWidth: firstFrameWidth,
                            frameHeight: firstFrameHeight
                        )
                    }
                }
            }
        }

        return WETextureImage(
            textureWidth: texW,
            textureHeight: texH,
            imageWidth: imgW,
            imageHeight: imgH,
            format: format,
            flags: flags,
            containerVersion: containerVersion,
            freeImageFormat: parsedFIF,
            isVideo: isVideo,
            mipmaps: allMipmaps,
            spritesheet: spritesheet,
            spriteTimeline: spriteTimeline
        )
    }

    // MARK: - LZ4 raw block decompression

    /// Decompresses an LZ4 raw block (no frame header) using Apple's
    /// Compression framework. Wallpaper Engine's TEX format uses raw
    /// LZ4 blocks, not the framed LZ4 stream.
    private static func lz4Decompress(
        compressed: Data, expectedSize: Int
    ) throws -> Data {
        guard expectedSize > 0 else { return Data() }

        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: expectedSize)
        defer { dstBuffer.deallocate() }

        let written: Int = compressed.withUnsafeBytes { srcRaw in
            guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return compression_decode_buffer(
                dstBuffer, expectedSize,
                src, compressed.count,
                nil, COMPRESSION_LZ4_RAW
            )
        }

        guard written == expectedSize else {
            throw WETextureError.decompressionFailed(
                "LZ4 produced \(written) bytes, expected \(expectedSize)"
            )
        }
        return Data(bytes: dstBuffer, count: expectedSize)
    }
}
