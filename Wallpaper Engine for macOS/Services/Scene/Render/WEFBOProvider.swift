//
//  WEFBOProvider.swift
//  Wallpaper Engine for macOS
//
//  Manages all offscreen MTLTexture render targets (FBOs) for the
//  scene renderer. Textures are lazily created on first request and
//  cached by name for the scene's lifetime. Supports invalidation
//  on drawable size change and enforces a memory budget.
//
//  Naming convention:
//    _rt_imageLayerComposite_{objectId}_a/b — ping-pong buffers
//    _rt_FullFrameBuffer — full scene composite target
//    _rt_imageLayerAlbedo_{objectId} — multi-pass material intermediate
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//
//  Validates: Requirements 4.1, 4.2, 4.3, 4.4, 4.5, 4.6
//

import Foundation
import Metal
import os.log

@MainActor
public final class WEFBOProvider {

    // MARK: - Properties

    private let device: MTLDevice
    private let maxMemoryBytes: Int
    private var cache: [String: MTLTexture] = [:]
    private var memoryUsage: Int = 0
    private var budgetWarningLogged: Bool = false
    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "FBOProvider")

    // MARK: - Init

    public init(device: MTLDevice, maxMemoryBytes: Int = 512 * 1024 * 1024) {
        self.device = device
        self.maxMemoryBytes = maxMemoryBytes
    }

    // MARK: - Public API

    /// Get or create a named FBO texture. Returns the cached texture if it
    /// already exists with matching parameters. Returns nil if memory budget
    /// would be exceeded.
    public func getOrCreate(
        name: String,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> MTLTexture? {
        let normalizedWidth = max(width, 1)
        let normalizedHeight = max(height, 1)

        // Reuse only an exact descriptor match. Render-quality changes and
        // wallpaper switches can request the same logical target name at a
        // different size; returning the stale texture would make the UI say
        // 50%/75% while the GPU continued rendering the old full-size FBO.
        if let existing = cache[name] {
            if existing.width == normalizedWidth,
               existing.height == normalizedHeight,
               existing.pixelFormat == pixelFormat {
                return existing
            }

            let existingCost = existing.width
                * existing.height
                * Self.bytesPerPixel(for: existing.pixelFormat)
            cache.removeValue(forKey: name)
            memoryUsage = max(0, memoryUsage - existingCost)
        }

        // Calculate memory cost
        let bytesPerPixel = Self.bytesPerPixel(for: pixelFormat)
        let cost = normalizedWidth * normalizedHeight * bytesPerPixel

        // Check budget
        if memoryUsage + cost > maxMemoryBytes {
            if !budgetWarningLogged {
                logger.warning("FBO memory budget exceeded (\(self.memoryUsage + cost) > \(self.maxMemoryBytes)). Refusing allocation for '\(name)'")
                budgetWarningLogged = true
            }
            return nil
        }

        // Create texture
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: normalizedWidth,
            height: normalizedHeight,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private

        guard let texture = device.makeTexture(descriptor: desc) else {
            logger.error("Failed to create FBO texture '\(name)' (\(normalizedWidth)x\(normalizedHeight))")
            return nil
        }

        texture.label = name
        cache[name] = texture
        memoryUsage += cost
        return texture
    }


    /// Get or create a per-object ping-pong A/B render-target pair.
    ///
    /// Mirrors `catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:744-749`
    /// where each effect-bearing image object owns a dedicated A/B pair sized
    /// to `wpimgobj.size[0/1]`. Naming follows
    /// `Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CImage.cpp:104-114`:
    /// `_rt_imageLayerComposite_<objectId>_a/b`.
    ///
    /// Returns nil if either texture allocation hits the memory budget.
    public func obtainObjectPingPong(
        objectId: Int,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> (a: MTLTexture, b: MTLTexture)? {
        let nameA = "_rt_imageLayerComposite_\(objectId)_a"
        let nameB = "_rt_imageLayerComposite_\(objectId)_b"
        guard let a = getOrCreate(name: nameA, width: width, height: height, pixelFormat: pixelFormat),
              let b = getOrCreate(name: nameB, width: width, height: height, pixelFormat: pixelFormat) else {
            return nil
        }
        return (a, b)
    }

    /// Descriptor-keyed ping-pong pair shared by sequential effect objects.
    /// The renderer composites each object before encoding the next one, so
    /// objects with matching target geometry do not need distinct storage
    /// unless they participate in the cross-frame static-prefix cache.
    public func obtainReusablePingPong(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> (a: MTLTexture, b: MTLTexture)? {
        let normalizedWidth = max(width, 1)
        let normalizedHeight = max(height, 1)
        let descriptorKey = "\(normalizedWidth)x\(normalizedHeight)_\(pixelFormat.rawValue)"
        let nameA = "_rt_imageLayerComposite_reusable_\(descriptorKey)_a"
        let nameB = "_rt_imageLayerComposite_reusable_\(descriptorKey)_b"
        guard let a = getOrCreate(
            name: nameA,
            width: normalizedWidth,
            height: normalizedHeight,
            pixelFormat: pixelFormat
        ), let b = getOrCreate(
            name: nameB,
            width: normalizedWidth,
            height: normalizedHeight,
            pixelFormat: pixelFormat
        ) else {
            return nil
        }
        return (a, b)
    }

    /// Per-object named FBO for multi-pass effect chains (e.g. shine declares
    /// `_rt_HalfCompoBuffer1` / `_rt_HalfCompoBuffer2`).
    ///
    /// Mirrors `catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:776-790`:
    /// per-effect renderTarget creation where width/height equals
    /// `wpimgobj.size[0/1] / wpfbo.scale` (scale is a divisor — 1 = full, 2 =
    /// half resolution, 4 = quarter). Each (objectId, name) pair is allocated
    /// once and cached for the scene lifetime; releaseAll() at scene unload
    /// clears the cache.
    ///
    /// Cache key format: `_rt_named_<objectId>_<name>` to keep the same
    /// global cache as ping-pong / FullFrameBuffer (consistent budget
    /// accounting via getOrCreate).
    public func obtainNamedFbo(
        objectId: Int,
        name: String,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> MTLTexture? {
        let cacheKey = "_rt_named_\(objectId)_\(name)"
        return getOrCreate(name: cacheKey, width: width, height: height, pixelFormat: pixelFormat)
    }

    /// Named effect target shared across sequential objects in memory-heavy
    /// scenes. The logical FBO name remains part of the key so two targets
    /// used simultaneously by one effect can never alias each other.
    public func obtainReusableNamedFbo(
        name: String,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> MTLTexture? {
        let normalizedWidth = max(width, 1)
        let normalizedHeight = max(height, 1)
        let cacheKey = "_rt_named_reusable_\(name)_\(normalizedWidth)x\(normalizedHeight)_\(pixelFormat.rawValue)"
        return getOrCreate(
            name: cacheKey,
            width: normalizedWidth,
            height: normalizedHeight,
            pixelFormat: pixelFormat
        )
    }


    /// Release a specific FBO by name.
    public func release(name: String) {
        if let texture = cache.removeValue(forKey: name) {
            let bytesPerPixel = Self.bytesPerPixel(for: texture.pixelFormat)
            let cost = texture.width * texture.height * bytesPerPixel
            memoryUsage = max(0, memoryUsage - cost)
        }
    }

    /// Release all FBOs (on scene unload).
    public func releaseAll() {
        cache.removeAll()
        memoryUsage = 0
        budgetWarningLogged = false
    }

    /// Invalidate all cached FBOs (called on drawable size change).
    /// Next getOrCreate calls will create new textures at the new size.
    public func invalidateAll() {
        cache.removeAll()
        memoryUsage = 0
        budgetWarningLogged = false
    }

    /// Current total GPU memory usage estimate (bytes).
    public var currentMemoryUsage: Int {
        memoryUsage
    }

    /// Hard cache budget used by the renderer's scene-level allocation plan.
    public var memoryBudgetBytes: Int {
        maxMemoryBytes
    }

    /// Number of cached FBOs.
    public var cacheCount: Int {
        cache.count
    }

    // MARK: - Private

    private static func bytesPerPixel(for format: MTLPixelFormat) -> Int {
        switch format {
        case .bgra8Unorm, .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm_srgb:
            return 4
        case .rgba16Float:
            return 8
        case .rgba32Float:
            return 16
        case .r8Unorm:
            return 1
        case .rg8Unorm:
            return 2
        default:
            return 4  // conservative default
        }
    }
}
