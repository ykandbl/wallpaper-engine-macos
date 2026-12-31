//
//  WERenderCompatibilityPolicy.swift
//  Wallpaper Engine for macOS
//
//  Small, pure policies shared by the scene loader and renderer. Keeping the
//  decisions independent from Metal/Core Text makes the compatibility edge
//  cases directly testable in the SwiftPM harness.
//


import Foundation
import simd

struct WEInitialTextRasterPlan: Equatable, Sendable {
    /// The string used only to create the first texture.
    let rasterText: String
    /// The real initial layer text passed to JavaScript and change detection.
    let scriptInitialText: String
    let usesTransparentPlaceholder: Bool
}

enum WEInitialTextRasterPolicy {
    /// A space satisfies Core Text's non-empty input requirement while
    /// rasterizing to transparent pixels in the fixed text bounding box.
    static let transparentPlaceholder = " "

    /// Returns nil only when there is neither static content nor a usable
    /// dynamic source capable of producing content on a later frame.
    static func makePlan(
        initialText: String,
        scriptSource: String?,
        hasDynamicTextBinding: Bool = false
    ) -> WEInitialTextRasterPlan? {
        if !initialText.isEmpty {
            return WEInitialTextRasterPlan(
                rasterText: initialText,
                scriptInitialText: initialText,
                usesTransparentPlaceholder: false
            )
        }

        let hasUsableScript = scriptSource?.isEmpty == false
        guard hasUsableScript || hasDynamicTextBinding else { return nil }
        return WEInitialTextRasterPlan(
            rasterText: transparentPlaceholder,
            scriptInitialText: "",
            usesTransparentPlaceholder: true
        )
    }
}

struct WETextRasterLayout: Equatable, Sendable {
    let canvasSize: SIMD2<Int>
    let sceneQuadSize: SIMD2<Float>
}

struct WETextLineLayout: Equatable, Sendable {
    let lines: [String]
    let lineAdvance: Float
    let blockHeight: Float
    /// Baseline offsets from the bottom of the text block, in top-to-bottom order.
    let baselineOffsets: [Float]
}

enum WETextLineLayoutPolicy {
    static func explicitLines(in text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    static func layout(
        lines: [String],
        ascent: Float,
        descent: Float,
        leading: Float,
        singleLineOpticalHeight: Float
    ) -> WETextLineLayout {
        let safeLines = lines.isEmpty ? [""] : lines
        let safeAscent = finiteNonnegative(ascent)
        let safeDescent = finiteNonnegative(descent)
        let safeLeading = finiteNonnegative(leading)
        let lineAdvance = max(1, safeAscent + safeDescent + safeLeading)

        if safeLines.count == 1 {
            let opticalHeight = finiteNonnegative(singleLineOpticalHeight)
            return WETextLineLayout(
                lines: safeLines,
                lineAdvance: lineAdvance,
                blockHeight: max(1, opticalHeight),
                baselineOffsets: [safeDescent]
            )
        }

        let lastLineIndex = safeLines.count - 1
        let blockHeight = max(
            1,
            safeAscent + safeDescent + Float(lastLineIndex) * lineAdvance
        )
        let baselineOffsets = safeLines.indices.map { index in
            safeDescent + Float(lastLineIndex - index) * lineAdvance
        }
        return WETextLineLayout(
            lines: safeLines,
            lineAdvance: lineAdvance,
            blockHeight: blockHeight,
            baselineOffsets: baselineOffsets
        )
    }

    private static func finiteNonnegative(_ value: Float) -> Float {
        value.isFinite ? max(0, value) : 0
    }
}

enum WETextRasterLayoutPolicy {
    private static let maximumCanvasDimension = 16_384
    private static let wallpaperEngineFontDPI: Float = 300
    private static let pointsPerInch: Float = 72
    private static let maximumAuthorPointSize: Float = 256

    static func rasterScale(for objectScale: SIMD3<Float>) -> Float {
        let candidate = max(abs(objectScale.x), abs(objectScale.y))
        return candidate.isFinite && candidate > 0.0001 ? candidate : 1
    }

    /// The official renderer passes the authored size to FreeType at 300 DPI
    /// and clamps it to 1...256 points. This renderer rasterizes the whole text
    /// canvas at `rasterScale`, then divides the quad by the same value before
    /// the model matrix reapplies object scale, so the font must use it too.
    static func rasterPointSize(
        authorPointSize: Float,
        rasterScale: Float
    ) -> Float {
        let safePointSize = authorPointSize.isFinite
            ? min(max(authorPointSize, 1), maximumAuthorPointSize)
            : 1
        let safeRasterScale = rasterScale.isFinite && rasterScale > 0
            ? rasterScale
            : 1
        return safePointSize
            * (wallpaperEngineFontDPI / pointsPerInch)
            * safeRasterScale
    }

    /// Authored text bounds are a minimum canvas, not a clipping rectangle.
    /// Scripted values such as `<Date>` routinely grow after the first tick.
    static func layout(
        authoredRasterBounds: SIMD2<Float>,
        measuredSize: SIMD2<Float>,
        rasterScale: Float
    ) -> WETextRasterLayout {
        let width = canvasDimension(
            authored: authoredRasterBounds.x,
            measured: measuredSize.x
        )
        let height = canvasDimension(
            authored: authoredRasterBounds.y,
            measured: measuredSize.y
        )
        let safeScale = rasterScale.isFinite && rasterScale > 0.0001
            ? rasterScale
            : 1
        return WETextRasterLayout(
            canvasSize: SIMD2<Int>(width, height),
            sceneQuadSize: SIMD2<Float>(Float(width), Float(height)) / safeScale
        )
    }

    private static func canvasDimension(authored: Float, measured: Float) -> Int {
        let safeAuthored = authored.isFinite ? max(0, authored) : 0
        let safeMeasured = measured.isFinite ? max(0, measured) : 0
        let requested = min(
            max(1, safeAuthored, safeMeasured),
            Float(maximumCanvasDimension)
        )
        return Int(ceil(requested))
    }
}

enum WETextCoverageTexturePolicy {
    /// Wallpaper Engine's regular-font material uploads a single-channel R8
    /// glyph atlas and reads its red channel as coverage. Core Text gives us
    /// RGBA pixels, so retain only alpha when building that texture.
    static func r8Coverage(
        fromRGBA bytes: Data,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> Data? {
        guard width > 0,
              height > 0,
              bytesPerRow >= width * 4,
              bytes.count >= bytesPerRow * height else {
            return nil
        }

        var coverage = Data(count: width * height)
        coverage.withUnsafeMutableBytes { destination in
            bytes.withUnsafeBytes { source in
                guard let destinationBase = destination.baseAddress?
                    .assumingMemoryBound(to: UInt8.self),
                      let sourceBase = source.baseAddress?
                    .assumingMemoryBound(to: UInt8.self) else {
                    return
                }
                for row in 0..<height {
                    let sourceRow = sourceBase + row * bytesPerRow
                    let destinationRow = destinationBase + row * width
                    for column in 0..<width {
                        destinationRow[column] = sourceRow[column * 4 + 3]
                    }
                }
            }
        }
        return coverage
    }
}

enum WEParallaxTransformPolicy {
    static let neutralPointer = SIMD2<Float>(repeating: 0.5)

    /// KDE's scene renderer treats parallax input as a normalized, top-origin
    /// pointer centered at (0.5, 0.5). The pointer offset is converted into
    /// scene units before the authored per-axis depth and global amount apply.
    static func worldTranslation(
        objectPosition: SIMD2<Float>,
        cameraPosition: SIMD2<Float>,
        pointerPosition: SIMD2<Float>,
        projectionSize: SIMD2<Float>,
        depth: SIMD2<Float>,
        amount: Float,
        mouseInfluence: Float
    ) -> SIMD2<Float> {
        let pointerOffset = SIMD2<Float>(
            (0.5 - pointerPosition.x) * projectionSize.x,
            (pointerPosition.y - 0.5) * projectionSize.y
        ) * mouseInfluence
        return (objectPosition - cameraPosition + pointerOffset)
            * depth
            * amount
    }

    /// The reference interpolates by elapsed time divided by the authored
    /// delay. A zero delay means immediate tracking.
    static func smoothingFactor(delay: Float, deltaTime: Float) -> Float {
        guard deltaTime.isFinite, deltaTime > 0 else { return 0 }
        guard delay.isFinite, delay > 0 else { return 1 }
        return min(deltaTime / delay, 1)
    }
}

/// A cutout uses image-space UVs even when the block-compressed mip is
/// padded on the right/bottom. Encoded images and atlases have their own UVs.
struct WEImageContentRect: Equatable {
    let size: SIMD2<Float>
    let uvMax: SIMD2<Float>

    init?(_ image: WETextureImage) {
        guard image.format == .dxt5, image.freeImageFormat == .unknown,
              !image.isVideo, image.spritesheet == nil, image.spriteTimeline == nil,
              let mip = image.mipmaps.first,
              mip.width == image.textureWidth, mip.height == image.textureHeight,
              image.imageWidth > 0, image.imageHeight > 0,
              image.imageWidth <= mip.width, image.imageHeight <= mip.height,
              image.imageWidth < mip.width || image.imageHeight < mip.height else { return nil }
        size = SIMD2(Float(image.imageWidth), Float(image.imageHeight))
        uvMax = size / SIMD2(Float(mip.width), Float(mip.height))
    }
}

enum WEPassthroughLayerRenderPolicy {
    /// Keep paint order intact. Only flatten a complete, uninterrupted run of
    /// supported images following its transparent parent. Null nodes need not
    /// draw; particles, nested compositions and interleaved siblings are barriers.
    static func imageGroups(
        order: [Int], parents: [Int: Int], containers: Set<Int>, supported: Set<Int>
    ) -> [Int: [Int]] {
        guard !containers.isEmpty, Set(order).count == order.count else { return [:] }
        var runs: [Int: [Int]] = [:]
        var invalid = Set<Int>()
        var last: Int?
        for id in order {
            var node = id
            var seen = Set<Int>()
            while let parent = parents[node], seen.insert(node).inserted {
                if containers.contains(parent) {
                    if !supported.contains(id) || last != (runs[parent]?.last ?? parent) {
                        invalid.insert(parent)
                    }
                    runs[parent, default: []].append(id)
                    break
                }
                node = parent
            }
            last = id
        }
        return runs.filter { !invalid.contains($0.key) }
    }

    static let legacyCompositionModelPath = "models/util/composelayer.json"

    /// Wallpaper Engine normally stores this switch as a top-level scene
    /// object field, alongside the nested `config` dictionary. Accept the
    /// nested form as a compatibility fallback for third-party assets.
    /// Missing or malformed values preserve the engine default: copy the
    /// current framebuffer.
    static func copyBackground(
        fromObjectExtras extras: [String: WESceneSettingValue]
    ) -> Bool {
        if let value = extras["copybackground"] {
            return value.resolvedBoolValue ?? true
        }
        if case .object(let config)? = extras["config"],
           let value = config["copybackground"] {
            return value.resolvedBoolValue ?? true
        }
        return true
    }

    /// `composelayer.frag` implements a transparent starting surface through
    /// its existing CLEARALPHA combo. Keep the override scoped to passthrough
    /// layers so an unrelated material that happens to expose the same combo
    /// retains its authored value.
    static func clearAlphaComboOverride(
        isPassthroughLayer: Bool,
        copyBackground: Bool
    ) -> Int? {
        isPassthroughLayer && !copyBackground ? 1 : nil
    }

    /// Keep straight RGBA for ordinary effects and passthrough copies.
    /// A multipart translucent puppet first assembles its overlapping pieces
    /// with source-over. That offscreen result is already premultiplied.
    static func materialBlendModeOverride(
        isPassthroughLayer: Bool,
        copyBackground: Bool,
        hasEffectLayer: Bool = false,
        layeredPuppet: Bool = false
    ) -> WEBlendMode? {
        if layeredPuppet && !isPassthroughLayer { return nil }
        return hasEffectLayer || (isPassthroughLayer && !copyBackground) ? .disabled : nil
    }

    /// Linux Wallpaper Engine uses the model's `passthrough` field. The exact
    /// built-in path remains a compatibility fallback for incomplete/older
    /// asset packs whose model metadata omits that flag.
    static func isPassthroughLayer(
        modelPassthrough: Bool,
        imagePath: String?
    ) -> Bool {
        modelPassthrough
            || imagePath?.lowercased() == legacyCompositionModelPath
    }

    /// Tier-3/M1 cannot run a passthrough layer's effect chain. Drawing its
    /// base material alone feeds the framebuffer back into the scene.
    static func allowsM1Rendering(isPassthroughLayer: Bool) -> Bool {
        !isPassthroughLayer
    }

    /// A passthrough layer has no independent visible content. It should only
    /// enter M2 when at least one effect will actually execute this frame.
    static func shouldRenderEffectChain(
        isPassthroughLayer: Bool,
        hasVisibleEffects: Bool
    ) -> Bool {
        !isPassthroughLayer || hasVisibleEffects
    }

    /// `composelayer.vert` fills its destination from texture coordinates but
    /// derives `v_ScreenCoord` from the scene-space MVP. Ordinary image
    /// material passes instead use an object-local camera. Treating both the
    /// same makes a composition layer sample the entire framebuffer and then
    /// shrink that copy into the layer's transformed quad.
    static func usesSceneSpaceMaterialProjection(
        isPassthroughLayer: Bool
    ) -> Bool {
        isPassthroughLayer
    }

    /// Do not apply source alpha twice when the base pass already blended
    /// overlapping pieces onto the transparent offscreen target.
    static func effectLayerCompositeMode(
        blendMode: WEBlendMode,
        offscreenBlend: WEBlendMode? = nil
    ) -> WEEffectLayerCompositeMode {
        switch blendMode {
        case .normal, .disabled:
            return .overwrite
        case .translucent:
            return offscreenBlend == .translucent ? .premultipliedOver : .straightAlphaOver
        case .additive:
            return .straightAlphaAdditive
        }
    }
}

enum WEPendingFullFrameClearPolicy {
    static let fullFrameTargetName = "_rt_FullFrameBuffer"

    /// Exact source pairs whose fragment stage only samples g_Texture0 and
    /// optionally clears alpha. A custom shader that reuses the familiar stem
    /// does not inherit this certificate.
    private static let uniformSamplerSourcePairs: Set<String> = [
        // Current shared-assets composelayer (`gl_FragColor.a = 0`).
        "882e6a03e8a522ae3141f177a9e0dcf0344c02b48e7e4c784a3b3eeea1c44b4a:bcf261ed44fd6fb36eac07c5899c5f15bb376d8ab105643687fa5fb376cfeb5c",
        // Official 2.8.8 asset variant (`gl_FragColor.a = 0.0`).
        "882e6a03e8a522ae3141f177a9e0dcf0344c02b48e7e4c784a3b3eeea1c44b4a:7599b513a73f1f5d42c8926fea3922b2b1cf8649d5b4ecb76639205df8b0a2e0",
    ]

    static func certifiesUniformSampler(
        vertexSHA256: String,
        fragmentSHA256: String
    ) -> Bool {
        uniformSamplerSourcePairs.contains(
            "\(vertexSHA256.lowercased()):\(fragmentSHA256.lowercased())"
        )
    }

    /// A pending clear can replace the material's live full-frame input only
    /// when the complete read topology is known. Effects with their own live
    /// frame reads keep the materialized full-size target.
    static func canSubstituteUniformClear(
        isPassthroughLayer: Bool,
        materialPassCount: Int,
        materialHasUniformSamplerCertificate: Bool,
        materialRuntimeTargetNames: [String],
        effectRuntimeTargetNames: [String]
    ) -> Bool {
        isPassthroughLayer
            && materialPassCount == 1
            && materialHasUniformSamplerCertificate
            && materialRuntimeTargetNames == [fullFrameTargetName]
            && effectRuntimeTargetNames.isEmpty
    }
}

enum WEScriptSkinPolicy {
    // Ordinary weighted skinning works on the CPU. A vertex program that
    // extracts a whole matrix can also use its translation as animation data
    // (e.g. the lifetime of each sprite), which a deformed position loses.
    static func readsBoneChannels(_ source: String) -> Bool {
        guard source.contains("SKINNING"), source.contains("mat4x3") else { return false }
        return source.range(of: #"g_Bones\s*\[(?!\s*(?:a_BlendIndices\b|BONECOUNT\b))"#,
                            options: .regularExpression) != nil
            || source.range(of: #"\bmat4x3\s+\w+\s*=\s*g_Bones\s*\[\s*a_BlendIndices\.[xyzw]\s*\]\s*;"#,
                            options: .regularExpression) != nil
    }
}

enum WESharedCompositePolicy {
    // Only this simple chain is known to contain premultiplied additive RGB.
    // Effect targets and multi-pass outputs can have different alpha semantics.
    static func isAdditive(hasEffectLayer: Bool, passCount: Int,
                           objectBlend: WEBlendMode, materialBlend: WEBlendMode?) -> Bool {
        !hasEffectLayer && passCount == 1 && objectBlend == .additive && materialBlend == .additive
    }
}

enum WEDirectMaterialRenderPolicy {
    /// Small topologies did not clear the sustained-benefit gate in measured
    /// complex Scenes. Five is the smallest topology with a repeatable win,
    /// without identifying a wallpaper or weakening visual compatibility.
    static let minimumEligibleObjectCount = 5

    static func shouldEnableScene(eligibleObjectCount: Int) -> Bool {
        eligibleObjectCount >= minimumEligibleObjectCount
    }

    /// A single ordinary image pass already carries the object's authored
    /// blend state and scene-space transform. It can write the full-frame
    /// target directly only when no later stage depends on the offscreen
    /// material result or on specialized Puppet geometry.
    static func canRenderDirectlyToFullFrame(
        isPassthroughLayer: Bool,
        hasEffectLayer: Bool,
        materialPassCount: Int,
        objectBlendMode: WEBlendMode,
        materialBlendMode: WEBlendMode?,
        hasRuntimeRenderTargets: Bool,
        hasPuppetGeometry: Bool
    ) -> Bool {
        guard !isPassthroughLayer,
              !hasEffectLayer,
              materialPassCount == 1,
              materialBlendMode == objectBlendMode,
              !hasRuntimeRenderTargets,
              !hasPuppetGeometry else {
            return false
        }

        switch objectBlendMode {
        case .normal, .translucent:
            return true
        case .additive, .disabled:
            return false
        }
    }
}

enum WERefractSnapshotPolicy {
    /// A full-frame snapshot has a consumer only when a REFRACT particle is
    /// actually visible in the current user-property state.
    static func requiresSnapshot(
        refractEnabled: Bool,
        resolvedVisible: Bool
    ) -> Bool {
        refractEnabled && resolvedVisible
    }
}

struct WESyntheticColorBlendSnapshotRegion: Equatable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    var pixelCount: Int64 {
        Int64(width) * Int64(height)
    }
}

/// Proves a conservative source region for the synthetic color-blend pass.
/// The shader still receives a full-size snapshot texture, so its screen UVs
/// and sampling contract do not change; only the blit that refreshes the
/// pixels potentially read by the current object is reduced.
enum WESyntheticColorBlendSnapshotRegionPolicy {
    private static let edgePaddingPixels = 2
    private static let maximumUsefulAreaRatio = 0.9
    private static let minimumPositiveW: Float = 0.00001

    static func region(
        objectSize: SIMD2<Float>,
        modelViewProjection: simd_float4x4,
        targetWidth: Int,
        targetHeight: Int,
        isOrdinaryQuad: Bool
    ) -> WESyntheticColorBlendSnapshotRegion? {
        guard isOrdinaryQuad,
              objectSize.x.isFinite,
              objectSize.y.isFinite,
              objectSize.x > 0,
              objectSize.y > 0,
              targetWidth > 0,
              targetHeight > 0 else {
            return nil
        }

        let halfWidth = objectSize.x * 0.5
        let halfHeight = objectSize.y * 0.5
        let corners = [
            SIMD4<Float>(-halfWidth, -halfHeight, 0, 1),
            SIMD4<Float>( halfWidth, -halfHeight, 0, 1),
            SIMD4<Float>( halfWidth,  halfHeight, 0, 1),
            SIMD4<Float>(-halfWidth,  halfHeight, 0, 1),
        ]

        var minimumX = Double.greatestFiniteMagnitude
        var minimumY = Double.greatestFiniteMagnitude
        var maximumX = -Double.greatestFiniteMagnitude
        var maximumY = -Double.greatestFiniteMagnitude

        for corner in corners {
            let clip = modelViewProjection * corner
            guard clip.x.isFinite,
                  clip.y.isFinite,
                  clip.z.isFinite,
                  clip.w.isFinite,
                  clip.w > minimumPositiveW else {
                // A quad crossing or behind the projection plane is not safe
                // to bound from its projected vertices alone.
                return nil
            }

            let ndcX = Double(clip.x / clip.w)
            let ndcY = Double(clip.y / clip.w)
            guard ndcX.isFinite, ndcY.isFinite else { return nil }

            let pixelX = (ndcX * 0.5 + 0.5) * Double(targetWidth)
            // Metal's default viewport has framebuffer row zero at the top.
            let pixelY = (0.5 - ndcY * 0.5) * Double(targetHeight)
            minimumX = min(minimumX, pixelX)
            minimumY = min(minimumY, pixelY)
            maximumX = max(maximumX, pixelX)
            maximumY = max(maximumY, pixelY)
        }

        let clampedMinX = min(max(minimumX, 0), Double(targetWidth))
        let clampedMinY = min(max(minimumY, 0), Double(targetHeight))
        let clampedMaxX = min(max(maximumX, 0), Double(targetWidth))
        let clampedMaxY = min(max(maximumY, 0), Double(targetHeight))

        let x0 = max(
            0,
            Int(floor(clampedMinX)) - edgePaddingPixels
        )
        let y0 = max(
            0,
            Int(floor(clampedMinY)) - edgePaddingPixels
        )
        let x1 = min(
            targetWidth,
            Int(ceil(clampedMaxX)) + edgePaddingPixels
        )
        let y1 = min(
            targetHeight,
            Int(ceil(clampedMaxY)) + edgePaddingPixels
        )
        guard x1 > x0, y1 > y0 else { return nil }

        let region = WESyntheticColorBlendSnapshotRegion(
            x: x0,
            y: y0,
            width: x1 - x0,
            height: y1 - y0
        )
        let targetPixelCount = Double(targetWidth) * Double(targetHeight)
        guard Double(region.pixelCount) < targetPixelCount * maximumUsefulAreaRatio else {
            return nil
        }
        return region
    }
}

enum WEEffectLayerCompositeMode: Equatable, Sendable {
    case premultipliedOver
    case straightAlphaOver
    case straightAlphaAdditive
    case overwrite
}

// Energy Saving only: skip empty pixels. A failed proof means an ordinary full draw.
// Certificates cover the actual GLSL after includes, macros and variant selection.
// Matching the asset name or the top-level file alone is not sufficient.
enum WESparseLayerPolicy {
    static func isEnabled(for mode: SceneOptimizationMode) -> Bool {
        mode == .energySaving
    }

    static func isPlainImage(vertex: String, fragment: String) -> Bool {
        vertex == "b15e14be274bc41d01341c70506099bac0a36cf6274ade821066f4fdd07c868a"
            && fragment == "7580d67724a7adcfd57626390e1950f60a76a5af1f38835604a1d09718da67cf"
    }

    static func isBoundedShake(vertex: String, fragment: String) -> Bool {
        vertex == "679b7fc0c8347fd94e1f57bd3a147e4708305e1503b47bea808fb6c352f6de54"
            && fragment == "141d619f8b8ef4d8db284a6c4480bca4bd6da63ad47668c23de01eb7f3791e72"
    }

    // Scan the actual upload once, not the compressed source or a sampled frame.
    // Include transparent RGB: subsequent shaders can consume *all four* channels.
    static func support(_ bytes: UnsafeRawBufferPointer, width w: Int, height h: Int) -> WETexturePixelBounds? {
        guard (1...16384).contains(w), (1...16384).contains(h),
              w * h >= 1_000_000, bytes.count == w * h * 4 else { return nil }
        func nonzero(_ i: Int) -> Bool {
            bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) != 0
        }
        if nonzero(0) && nonzero(w * h - 1) { return nil }
        var left = w, right = 0, top = h, bottom = 0
        for y in 0..<h {
            let row = y * w
            var x = 0
            while x < w && !nonzero(row + x) { x += 1 }
            guard x < w else { continue }
            left = min(left, x)
            top = min(top, y)
            bottom = y + 1
            var end = w
            while end > right && !nonzero(row + end - 1) { end -= 1 }
            right = max(right, end)
            if (right - left) * (bottom - top) * 2 >= w * h { return nil }
        }
        // Repeat sampling can pull the opposite edge into a linear footprint.
        // Only consider islands strictly inside the texture; keep a filter halo.
        guard left < right, left >= 4, top >= 4, right <= w - 4, bottom <= h - 4,
              (right - left + 8) * (bottom - top + 8) * 2 < w * h else { return nil }
        return WETexturePixelBounds(minX: left - 4, minY: top - 4,
                                    maxX: right + 4, maxY: bottom + 4,
                                    textureWidth: w, textureHeight: h)
    }

    // This exact variant clamps its oscillation before multiplying by a
    // normalized flow vector and strength squared. Allow twice that radius,
    // plus 4 texels for sampling and raster precision. Refuse unknown inputs.
    static func shakeSupport(_ input: WETexturePixelBounds,
                             constants: [String: WESceneSettingValue]) -> WETexturePixelBounds? {
        guard constants.count == 4,
              constants["bounds"] == .string("0 1"),
              constants["friction"] == .string("1 1"),
              let speed = scalar(constants["speed"]), abs(speed) <= 10,
              let strength = scalar(constants["strength"]), abs(strength) <= 0.25 else { return nil }
        let w = input.textureWidth, h = input.textureHeight
        let radius = 2 * strength * strength
        let dx = Int(ceil(radius * Double(w))) + 4
        let dy = Int(ceil(radius * Double(h))) + 4
        let box = WETexturePixelBounds(minX: max(0, input.minX - dx), minY: max(0, input.minY - dy),
                                       maxX: min(w, input.maxX + dx), maxY: min(h, input.maxY + dy),
                                       textureWidth: w, textureHeight: h)
        return box.width * box.height * 2 < w * h ? box : nil
    }

    private static func scalar(_ value: WESceneSettingValue?) -> Double? {
        switch value {
        case .double(let x): return x.isFinite ? x : nil
        case .int(let x): return Double(x)
        default: return nil
        }
    }

    // Composite only when the *current* transform maps the entire quad nearly
    // 1:1. For an affine map, extremal deviations occur at the four corners.
    // Keep an additional 2-pixel margin beyond the permitted 16-pixel error.
    static func compositeSupport(_ b: WETexturePixelBounds,
                                 mvp: simd_float4x4) -> WETexturePixelBounds? {
        let w = b.textureWidth, h = b.textureHeight
        let half = SIMD2<Float>(Float(w), Float(h)) * 0.5
        guard mvp.columns.0.w == 0, mvp.columns.1.w == 0, mvp.columns.3.w == 1 else { return nil }
        for x in [-half.x, half.x] {
            for y in [-half.y, half.y] {
                let p = mvp * SIMD4<Float>(x, y, 0, 1)
                guard abs(p.x * half.x - x) <= 16, abs(p.y * half.y - y) <= 16 else { return nil }
            }
        }
        return WETexturePixelBounds(minX: max(0, b.minX - 18), minY: max(0, b.minY - 18),
                                    maxX: min(w, b.maxX + 18), maxY: min(h, b.maxY + 18),
                                    textureWidth: w, textureHeight: h)
    }
}
