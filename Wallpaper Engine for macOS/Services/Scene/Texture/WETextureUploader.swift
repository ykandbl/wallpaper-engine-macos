//
//  WETextureUploader.swift
//  Wallpaper Engine for macOS
//
//  Uploads a decoded WETextureImage to a Metal MTLTexture.
//  Handles both raw pixel data and image-encoded (JPEG/PNG) textures.
//
//  Not in SPM harness — uses Metal + CoreGraphics.
//
//  Validates: Requirements 2.6, 2.7
//

import Foundation
import Metal
import MetalKit
import CoreGraphics
import ImageIO
import AVFoundation
import CoreVideo
import QuartzCore
import os.log

/// AVFoundation-backed runtime for MP4 payloads embedded in scene `.tex`
/// containers. The player is muted like the reference texture player; scene
/// sound objects remain the only audible source.
public final class WEVideoTexturePlayer {
    private enum VideoOutputMode {
        case nv12BT709VideoRange
        case bgra
    }

    private static let logger = Logger(
        subsystem: "org.openwallpaperengine.mac",
        category: "VideoTexture"
    )

    public private(set) var currentTexture: MTLTexture

    private let device: MTLDevice
    private let player: AVPlayer
    private let item: AVPlayerItem
    private var output: AVPlayerItemVideoOutput
    private let textureCache: CVMetalTextureCache
    private let conversionPipeline: MTLComputePipelineState?
    private var outputMode: VideoOutputMode
    private var currentCVTextures: [CVMetalTexture] = []
    private var convertedTextures: [MTLTexture] = []
    private var nextConvertedTextureIndex = 0
    private var endObserver: NSObjectProtocol?
    private let temporaryURL: URL
    private let diagnosticPath: String
    private var desiredRate: Float = 1
    private var paused = false
    private var didLogOutputMode = false

    public init?(
        image: WETextureImage,
        device: MTLDevice,
        diagnosticPath: String? = nil
    ) {
        guard image.isVideo, let payload = image.mipmaps.first?.pixels else {
            return nil
        }
        self.device = device
        self.diagnosticPath = diagnosticPath ?? "(embedded video)"

        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("OpenWallpaperEngineVideoTextures", isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            temporaryURL = directory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("mp4")
            try payload.write(to: temporaryURL, options: .atomic)
        } catch {
            return nil
        }

        let asset = AVURLAsset(url: temporaryURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let initialTexture: MTLTexture
        if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil),
           let texture = try? MTKTextureLoader(device: device).newTexture(
                cgImage: cgImage,
                options: [.SRGB: false]
           ) {
            initialTexture = texture
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: 1,
                height: 1,
                mipmapped: false
            )
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                try? fileManager.removeItem(at: temporaryURL)
                return nil
            }
            var transparent: UInt32 = 0
            texture.replace(
                region: MTLRegionMake2D(0, 0, 1, 1),
                mipmapLevel: 0,
                withBytes: &transparent,
                bytesPerRow: MemoryLayout<UInt32>.size
            )
            initialTexture = texture
        }
        currentTexture = initialTexture

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else {
            try? fileManager.removeItem(at: temporaryURL)
            return nil
        }
        textureCache = cache

        conversionPipeline = Self.makeConversionPipeline(device: device)
        outputMode = conversionPipeline == nil ? .bgra : .nv12BT709VideoRange
        output = Self.makeVideoOutput(mode: outputMode)
        item = AVPlayerItem(asset: asset)
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.volume = 0
        player.actionAtItemEnd = .none

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }
        player.play()
    }

    deinit {
        player.pause()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        try? FileManager.default.removeItem(at: temporaryURL)
    }

    @discardableResult
    public func updateTexture(commandBuffer: MTLCommandBuffer) -> Bool {
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let pixelBuffer = output.copyPixelBuffer(
                forItemTime: itemTime,
                itemTimeForDisplay: nil
              ) else {
            return false
        }

        switch outputMode {
        case .nv12BT709VideoRange:
            return updateNV12Texture(
                pixelBuffer: pixelBuffer,
                commandBuffer: commandBuffer
            )
        case .bgra:
            return updateBGRATexture(pixelBuffer: pixelBuffer)
        }
    }

    private func updateBGRATexture(pixelBuffer: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            nil,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        ) == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            return false
        }

        currentCVTextures = [cvTexture]
        currentTexture = texture
        logOutputModeIfNeeded("BGRA fallback")
        return true
    }

    private func updateNV12Texture(
        pixelBuffer: CVPixelBuffer,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        guard let conversionPipeline,
              Self.isSupportedBT709VideoRange(pixelBuffer) else {
            switchToBGRAOutput(reason: "unsupported color metadata")
            return false
        }

        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        var lumaCVTexture: CVMetalTexture?
        var chromaCVTexture: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            nil,
            textureCache,
            pixelBuffer,
            nil,
            .r8Unorm,
            width,
            height,
            0,
            &lumaCVTexture
        ) == kCVReturnSuccess,
              CVMetalTextureCacheCreateTextureFromImage(
                nil,
                textureCache,
                pixelBuffer,
                nil,
                .rg8Unorm,
                chromaWidth,
                chromaHeight,
                1,
                &chromaCVTexture
              ) == kCVReturnSuccess,
              let lumaCVTexture,
              let chromaCVTexture,
              let lumaTexture = CVMetalTextureGetTexture(lumaCVTexture),
              let chromaTexture = CVMetalTextureGetTexture(chromaCVTexture),
              let convertedTexture = nextConvertedTexture(width: width, height: height),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            switchToBGRAOutput(reason: "Metal conversion resource failure")
            return false
        }

        encoder.label = "Scene video NV12 to BGRA"
        encoder.setComputePipelineState(conversionPipeline)
        encoder.setTexture(lumaTexture, index: 0)
        encoder.setTexture(chromaTexture, index: 1)
        encoder.setTexture(convertedTexture, index: 2)
        let threadWidth = conversionPipeline.threadExecutionWidth
        let threadHeight = max(
            1,
            conversionPipeline.maxTotalThreadsPerThreadgroup / threadWidth
        )
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(
                width: threadWidth,
                height: threadHeight,
                depth: 1
            )
        )
        encoder.endEncoding()

        currentCVTextures = [lumaCVTexture, chromaCVTexture]
        currentTexture = convertedTexture
        logOutputModeIfNeeded("NV12 BT.709 video-range + Metal conversion")
        return true
    }

    private func nextConvertedTexture(width: Int, height: Int) -> MTLTexture? {
        if convertedTextures.count != 3
            || convertedTextures.first?.width != width
            || convertedTextures.first?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            let textures = (0..<3).compactMap { _ in
                device.makeTexture(descriptor: descriptor)
            }
            guard textures.count == 3 else { return nil }
            convertedTextures = textures
            nextConvertedTextureIndex = 0
        }

        let texture = convertedTextures[nextConvertedTextureIndex]
        nextConvertedTextureIndex = (nextConvertedTextureIndex + 1)
            % convertedTextures.count
        return texture
    }

    private func switchToBGRAOutput(reason: String) {
        guard outputMode != .bgra else { return }
        item.remove(output)
        output = Self.makeVideoOutput(mode: .bgra)
        item.add(output)
        outputMode = .bgra
        currentCVTextures.removeAll(keepingCapacity: false)
        convertedTextures.removeAll(keepingCapacity: false)
        nextConvertedTextureIndex = 0
        didLogOutputMode = true
        Self.logger.info(
            "[SceneVideoTextureDiag] path=\(self.diagnosticPath, privacy: .private) mode=BGRA reason=\(reason, privacy: .public)"
        )
    }

    private func logOutputModeIfNeeded(_ mode: String) {
        guard !didLogOutputMode else { return }
        didLogOutputMode = true
        Self.logger.info(
            "[SceneVideoTextureDiag] path=\(self.diagnosticPath, privacy: .private) mode=\(mode, privacy: .public)"
        )
    }

    private static func makeVideoOutput(
        mode: VideoOutputMode
    ) -> AVPlayerItemVideoOutput {
        let pixelFormat: OSType = mode == .nv12BT709VideoRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            : kCVPixelFormatType_32BGRA
        return AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
    }

    private static func makeConversionPipeline(
        device: MTLDevice
    ) -> MTLComputePipelineState? {
        guard let library = try? device.makeLibrary(
            source: WEVideoColorConversion.shaderSource,
            options: nil
        ),
              let function = library.makeFunction(
                name: WEVideoColorConversion.functionName
              ) else {
            return nil
        }
        return try? device.makeComputePipelineState(function: function)
    }

    private static func isSupportedBT709VideoRange(
        _ pixelBuffer: CVPixelBuffer
    ) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer)
                == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(pixelBuffer) == 2 else {
            return false
        }
        return attachment(
            pixelBuffer,
            key: kCVImageBufferYCbCrMatrixKey,
            equals: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ) && attachment(
            pixelBuffer,
            key: kCVImageBufferColorPrimariesKey,
            equals: kCVImageBufferColorPrimaries_ITU_R_709_2
        ) && attachment(
            pixelBuffer,
            key: kCVImageBufferTransferFunctionKey,
            equals: kCVImageBufferTransferFunction_ITU_R_709_2
        ) && attachment(
            pixelBuffer,
            key: kCVImageBufferChromaLocationTopFieldKey,
            equals: kCVImageBufferChromaLocation_Left
        )
    }

    private static func attachment(
        _ pixelBuffer: CVPixelBuffer,
        key: CFString,
        equals expected: CFString
    ) -> Bool {
        guard let value = CVBufferCopyAttachment(pixelBuffer, key, nil) else {
            return false
        }
        return CFEqual(value, expected)
    }

    public func setPaused(_ value: Bool) {
        paused = value
        if value {
            player.pause()
        } else {
            player.playImmediately(atRate: desiredRate)
        }
    }

    public func setPlaybackRate(_ value: Float) {
        desiredRate = max(value, 0)
        if !paused {
            player.rate = desiredRate
        }
    }
}

public enum WETextureUploader {

    /// RG88 is used for two different asset semantics by Wallpaper Engine.
    /// Most sprite masks store luminance in R and alpha in G, while effect
    /// vector fields (for example water-flow masks) require both R and G to
    /// remain independently sampleable by the shader.
    public enum RG88Usage: Equatable, Sendable {
        case luminanceAlpha
        case vectorField
    }

    private static let logger = Logger(subsystem: "org.openwallpaperengine.mac",
                                       category: "WETextureUploader")

    /// Uploads a decoded texture image to the GPU.
    ///
    /// If the texture has a freeImageFormat (JPEG/PNG/etc), the mipmap
    /// pixel data is decoded via CGImage first. Otherwise, raw pixel
    /// data is uploaded directly.
    ///
    /// - Parameter downsampleFactor: Scale factor for texture dimensions (0.0–1.0].
    ///   When < 1.0, image-encoded textures are resized before upload.
    ///   Raw/DXT textures skip mip0 and use mip1 if available.
    ///   Validates: Requirements 4.1–4.6
    /// - Parameter diagPath: optional asset-relative path used purely for
    ///   diagnostic logging when this function returns nil. Has no effect
    ///   on the upload itself. Pass the .tex path when available so the
    ///   magenta fallback can be traced back to a specific file.
    public static func upload(
        _ image: WETextureImage,
        device: MTLDevice,
        downsampleFactor: Float = 1.0,
        diagPath: String? = nil,
        rg88Usage: RG88Usage = .luminanceAlpha,
        captureSupport: ((WETexturePixelBounds) -> Void)? = nil
    ) -> MTLTexture? {
        guard let mip0 = image.mipmaps.first, mip0.width > 0, mip0.height > 0 else {
            logUploadNil(reason: "no mip0 or zero dims",
                         image: image, diagPath: diagPath)
            return nil
        }

        // Video payloads are decoded continuously by WEVideoTexturePlayer.
        guard !image.isVideo else { return nil }

        // If the texture is image-encoded (JPEG/PNG), decode via CGImage
        if image.freeImageFormat.needsImageDecoding {
            return uploadImageEncoded(image, device: device, downsampleFactor: downsampleFactor,
                                      diagPath: diagPath, captureSupport: captureSupport)
        }

        // Raw pixel upload path — for downsample, use mip1 if available
        if downsampleFactor < 1.0 && image.mipmaps.count > 1 {
            // Use mip1 as a cheaper approximation of downsampling for raw/DXT textures
            return uploadRawAtMipLevel(image, device: device, mipLevel: 1, diagPath: diagPath)
        }

        // Raw pixel upload path
        // Special case: RG88 in WE typically encodes "luminance + alpha" (R = grayscale,
        // G = alpha) per .tex-json's alphachannelpriority flag. Metal's rg8Unorm exposes
        // R/G as red/green, leaving B=0 and A=1 — visually wrong for "luminance+alpha"
        // sprites. Pre-expand to RGBA8 on CPU so the renderer pipeline stays generic.
        if image.format == .rg88, rg88Usage == .luminanceAlpha {
            return uploadRG88AsRGBA(image, device: device, diagPath: diagPath)
        }
        // R8 single-channel: replicate R to RGB and use white alpha.
        if image.format == .r8 {
            return uploadR8AsRGBA(image, device: device, diagPath: diagPath)
        }

        guard let pixelFormat = WETextureBytesPerRow.metalPixelFormat(for: image.format) else {
            logUploadNil(reason: "metalPixelFormat returned nil",
                         image: image, diagPath: diagPath)
            return nil
        }

        let texWidth = mip0.width
        let texHeight = mip0.height
        let expectedBPR = WETextureBytesPerRow.bytesPerRow(format: image.format, width: texWidth)
        let expectedRows = WETextureBytesPerRow.rowCount(format: image.format, height: texHeight)
        let expectedSize = expectedBPR * expectedRows
        guard mip0.pixels.count >= expectedSize else {
            logUploadNil(
                reason: "mip0 pixels (\(mip0.pixels.count)) < expected (\(expectedSize)) bpr=\(expectedBPR) rows=\(expectedRows)",
                image: image, diagPath: diagPath)
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: texWidth,
            height: texHeight,
            mipmapped: image.mipmaps.count > 1
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        if image.mipmaps.count > 1 {
            descriptor.mipmapLevelCount = image.mipmaps.count
        }

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            logUploadNil(reason: "device.makeTexture returned nil (raw)",
                         image: image, diagPath: diagPath)
            return nil
        }

        for (level, mip) in image.mipmaps.enumerated() {
            let bpr = WETextureBytesPerRow.bytesPerRow(format: image.format, width: mip.width)
            let rows = WETextureBytesPerRow.rowCount(format: image.format, height: mip.height)
            guard mip.pixels.count >= bpr * rows else { continue }
            let region = MTLRegionMake2D(0, 0, mip.width, mip.height)
            mip.pixels.withUnsafeBytes { raw in
                guard let baseAddress = raw.baseAddress else { return }
                texture.replace(region: region, mipmapLevel: level,
                                withBytes: baseAddress, bytesPerRow: bpr)
            }
        }
        return texture
    }

    /// Decodes image-encoded mipmap data (JPEG/PNG) via CGImage and
    /// uploads as BGRA8 texture.
    private static func uploadImageEncoded(
        _ image: WETextureImage,
        device: MTLDevice,
        downsampleFactor: Float = 1.0,
        diagPath: String?,
        captureSupport: ((WETexturePixelBounds) -> Void)?
    ) -> MTLTexture? {
        guard let mip0 = image.mipmaps.first else {
            logUploadNil(reason: "image-encoded: no mip0",
                         image: image, diagPath: diagPath)
            return nil
        }

        // Decode JPEG/PNG data via CGImageSource
        guard let source = CGImageSourceCreateWithData(mip0.pixels as CFData, nil) else {
            logUploadNil(
                reason: "image-encoded: CGImageSourceCreateWithData failed (mip0 \(mip0.pixels.count) bytes)",
                image: image, diagPath: diagPath)
            return nil
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            logUploadNil(
                reason: "image-encoded: CGImageSourceCreateImageAtIndex failed (mip0 \(mip0.pixels.count) bytes)",
                image: image, diagPath: diagPath)
            return nil
        }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            logUploadNil(reason: "image-encoded: cgImage has zero dim \(width)x\(height)",
                         image: image, diagPath: diagPath)
            return nil
        }

        // Apply downsample factor (Requirement 4.1–4.3, 4.6)
        let originalWidth = width
        let originalHeight = height
        let finalWidth = max(1, Int(Float(width) * downsampleFactor))
        let finalHeight = max(1, Int(Float(height) * downsampleFactor))

        // [QualityDiag] — texture resolution diagnostic (Requirement 4.4, 6.2)
        if downsampleFactor < 1.0 {
            let qualityLogger = Logger(subsystem: "com.openWE.qualitySettings", category: "textureResolution")
            qualityLogger.info("[QualityDiag] texture '\(diagPath ?? "(unknown)", privacy: .private)' originalSize=\(originalWidth)x\(originalHeight) downsampleFactor=\(downsampleFactor) loadedSize=\(finalWidth)x\(finalHeight)")
        }

        // Render CGImage to BGRA8 bitmap (at final dimensions)
        let bytesPerRow = finalWidth * 4
        let totalBytes = bytesPerRow * finalHeight
        var pixelData = [UInt8](repeating: 0, count: totalBytes)

        guard let context = CGContext(
            data: &pixelData,
            width: finalWidth,
            height: finalHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            logUploadNil(
                reason: "image-encoded: CGContext init failed for \(finalWidth)x\(finalHeight)",
                image: image, diagPath: diagPath)
            return nil
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: finalWidth, height: finalHeight))

        // Un-premultiply alpha: CGContext with premultipliedFirst produces
        // premultiplied BGRA pixels, but WE's material pass blend uses straight
        // alpha (.sourceAlpha, .oneMinusSourceAlpha) matching kde ref. Without
        // un-premultiply, alpha<255 pixels get double-premultiplied at the
        // material pass blend step → visible dark lines at alpha boundaries.
        // See: scene-3231229110 竖线 bug fix.
        //
        // Layout: BGRA (byteOrder32Little + premultipliedFirst → B at [0], G at [1], R at [2], A at [3])
        let pixelCount = finalWidth * finalHeight
        for i in 0..<pixelCount {
            let offset = i * 4
            let a = pixelData[offset + 3]
            guard a > 0 && a < 255 else { continue }  // skip fully opaque or fully transparent
            let af = Float(a) / 255.0
            pixelData[offset + 0] = UInt8(min(255.0, Float(pixelData[offset + 0]) / af))  // B
            pixelData[offset + 1] = UInt8(min(255.0, Float(pixelData[offset + 1]) / af))  // G
            pixelData[offset + 2] = UInt8(min(255.0, Float(pixelData[offset + 2]) / af))  // R
        }

        // Inspect only the specialized static albedo upload. No Metal readback.
        if let captureSupport, let bounds = pixelData.withUnsafeBytes({
            WESparseLayerPolicy.support($0, width: finalWidth, height: finalHeight)
        }) {
            captureSupport(bounds)
        }

        // Create Metal texture
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: finalWidth,
            height: finalHeight,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            logUploadNil(
                reason: "image-encoded: device.makeTexture returned nil for \(finalWidth)x\(finalHeight)",
                image: image, diagPath: diagPath)
            return nil
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, finalWidth, finalHeight),
            mipmapLevel: 0,
            withBytes: pixelData,
            bytesPerRow: bytesPerRow
        )
        return texture
    }

    /// Expand RG88 (luminance + alpha) to RGBA8 on the CPU so it renders
    /// correctly through the standard texture sampling path.
    private static func uploadRG88AsRGBA(
        _ image: WETextureImage,
        device: MTLDevice,
        diagPath: String?
    ) -> MTLTexture? {
        guard let mip0 = image.mipmaps.first, mip0.width > 0, mip0.height > 0 else {
            logUploadNil(reason: "rg88: no mip0 or zero dims",
                         image: image, diagPath: diagPath)
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: mip0.width,
            height: mip0.height,
            mipmapped: image.mipmaps.count > 1
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        if image.mipmaps.count > 1 {
            descriptor.mipmapLevelCount = image.mipmaps.count
        }

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            logUploadNil(reason: "rg88: device.makeTexture returned nil",
                         image: image, diagPath: diagPath)
            return nil
        }

        for (level, mip) in image.mipmaps.enumerated() {
            let pixelCount = mip.width * mip.height
            // Source RG88 = 2 bytes per pixel
            guard mip.pixels.count >= pixelCount * 2 else { continue }
            // Destination RGBA = 4 bytes per pixel
            var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
            mip.pixels.withUnsafeBytes { srcRaw in
                guard let src = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for i in 0..<pixelCount {
                    let r = src[i * 2]
                    let a = src[i * 2 + 1]
                    rgba[i * 4 + 0] = r
                    rgba[i * 4 + 1] = r
                    rgba[i * 4 + 2] = r
                    rgba[i * 4 + 3] = a
                }
            }
            texture.replace(
                region: MTLRegionMake2D(0, 0, mip.width, mip.height),
                mipmapLevel: level,
                withBytes: rgba,
                bytesPerRow: mip.width * 4
            )
        }
        return texture
    }

    /// Expand R8 (single channel grayscale) to RGBA8 with full alpha.
    private static func uploadR8AsRGBA(
        _ image: WETextureImage,
        device: MTLDevice,
        diagPath: String?
    ) -> MTLTexture? {
        guard let mip0 = image.mipmaps.first, mip0.width > 0, mip0.height > 0 else {
            logUploadNil(reason: "r8: no mip0 or zero dims",
                         image: image, diagPath: diagPath)
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: mip0.width,
            height: mip0.height,
            mipmapped: image.mipmaps.count > 1
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        if image.mipmaps.count > 1 {
            descriptor.mipmapLevelCount = image.mipmaps.count
        }

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            logUploadNil(reason: "r8: device.makeTexture returned nil",
                         image: image, diagPath: diagPath)
            return nil
        }

        for (level, mip) in image.mipmaps.enumerated() {
            let pixelCount = mip.width * mip.height
            guard mip.pixels.count >= pixelCount else { continue }
            var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
            mip.pixels.withUnsafeBytes { srcRaw in
                guard let src = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for i in 0..<pixelCount {
                    let r = src[i]
                    rgba[i * 4 + 0] = r
                    rgba[i * 4 + 1] = r
                    rgba[i * 4 + 2] = r
                    rgba[i * 4 + 3] = 255
                }
            }
            texture.replace(
                region: MTLRegionMake2D(0, 0, mip.width, mip.height),
                mipmapLevel: level,
                withBytes: rgba,
                bytesPerRow: mip.width * 4
            )
        }
        return texture
    }

    public static func makeFallbackTexture(device: MTLDevice) -> MTLTexture? {
        logger.warning(
            "[FallbackTextureEmit] WETextureUploader.makeFallbackTexture invoked at \(Thread.callStackSymbols.prefix(8).joined(separator: "|"), privacy: .public)"
        )
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var pixel: [UInt8] = [255, 0, 255, 255]
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                        withBytes: &pixel, bytesPerRow: 4)
        return texture
    }


    /// Single point for emitting nil-return diagnostics. Reports path, raw
    /// format / container / fif so the magenta fallback can be matched back
    /// to a specific .tex without cross-referencing source.
    private static func logUploadNil(reason: String,
                                     image: WETextureImage,
                                     diagPath: String?) {
        let mip0 = image.mipmaps.first
        let path = diagPath ?? "<unknown>"
        let mipDesc = mip0.map { "\($0.width)x\($0.height)/\($0.pixels.count)B" } ?? "no-mip0"
        let containerDesc: String
        switch image.containerVersion {
        case .texb0001: containerDesc = "TEXB0001"
        case .texb0002: containerDesc = "TEXB0002"
        case .texb0003: containerDesc = "TEXB0003"
        case .texb0004: containerDesc = "TEXB0004"
        }
        logger.warning("""
            upload returned nil: path=\(path, privacy: .private) \
            reason=\(reason, privacy: .public) \
            format=\(image.format.rawValue, privacy: .public) \
            flags=\(image.flags.rawValue, privacy: .public) \
            container=\(containerDesc, privacy: .public) \
            fif=\(image.freeImageFormat.rawValue, privacy: .public) \
            mip0=\(mipDesc, privacy: .public) \
            mips=\(image.mipmaps.count, privacy: .public)
            """)
    }

    /// Upload raw texture data at a specific mip level (for downsample approximation).
    /// Used when downsampleFactor < 1.0 and the texture has multiple mipmaps.
    /// Falls back to mip0 if the requested level doesn't exist.
    private static func uploadRawAtMipLevel(
        _ image: WETextureImage,
        device: MTLDevice,
        mipLevel: Int,
        diagPath: String?
    ) -> MTLTexture? {
        let level = min(mipLevel, image.mipmaps.count - 1)
        let mip = image.mipmaps[level]
        guard mip.width > 0, mip.height > 0 else {
            // Fall back to standard upload at mip0
            return upload(image, device: device, downsampleFactor: 1.0, diagPath: diagPath)
        }

        guard let pixelFormat = WETextureBytesPerRow.metalPixelFormat(for: image.format) else {
            return upload(image, device: device, downsampleFactor: 1.0, diagPath: diagPath)
        }

        let bpr = WETextureBytesPerRow.bytesPerRow(format: image.format, width: mip.width)
        let rows = WETextureBytesPerRow.rowCount(format: image.format, height: mip.height)
        guard mip.pixels.count >= bpr * rows else {
            return upload(image, device: device, downsampleFactor: 1.0, diagPath: diagPath)
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: mip.width,
            height: mip.height,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            return nil
        }

        let region = MTLRegionMake2D(0, 0, mip.width, mip.height)
        mip.pixels.withUnsafeBytes { raw in
            guard let baseAddress = raw.baseAddress else { return }
            texture.replace(region: region, mipmapLevel: 0,
                            withBytes: baseAddress, bytesPerRow: bpr)
        }

        // [QualityDiag] — texture resolution diagnostic for raw textures
        let qualityLogger = Logger(subsystem: "com.openWE.qualitySettings", category: "textureResolution")
        let mip0 = image.mipmaps[0]
        qualityLogger.info("[QualityDiag] texture '\(diagPath ?? "(unknown)", privacy: .private)' originalSize=\(mip0.width)x\(mip0.height) usedMipLevel=\(level) loadedSize=\(mip.width)x\(mip.height)")

        return texture
    }
}
