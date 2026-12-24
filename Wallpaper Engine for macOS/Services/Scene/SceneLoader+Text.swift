//
//  SceneLoader+Text.swift
//  Wallpaper Engine for macOS
//
//  Text object loading extension. Rasterizes static text content via
//  Core Text into a Metal texture, then creates an M1 fallback quad
//  (same path as image objects that fail WE shader compilation).
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp
//  for field parsing, effective pixel size computation, and quad construction.
//  Diverges on rasterization engine (Core Text vs FreeType) per design.md
//  §"前置管线对账表" — architecture-aligned, not line-for-line mirror.
//
//  Phase 1: static text rendering.
//  Phase 2: scripted text (JS evaluation via ScriptEngine).
//
//  Validates: Requirements 1.2–1.7, 3.1–3.7, 5.1–5.6, 6.1–6.3, 7.1–7.5
//

import Foundation
import Metal
import simd
import os.log
import CoreText
import CoreGraphics

// MARK: - TextRasterizer

/// Rasterizes text into a premultiplied-alpha RGBA CGImage using Core Text.
/// The caller is responsible for un-premultiplying if the render pipeline
/// expects straight alpha (the M1 fallback path uses sourceAlpha blending
/// which works correctly with premultiplied textures when the blend factors
/// are (one, oneMinusSourceAlpha) — but our M1 path uses
/// (sourceAlpha, oneMinusSourceAlpha) so we need straight alpha).
struct TextRasterizer {

    enum TextAlignment {
        case left, center, right
    }

    enum TextVerticalAlignment {
        case top, center, bottom
    }

    struct Config {
        let text: String
        let font: CTFont
        let color: SIMD3<Float>
        let alpha: Float
        let pointSize: Float
        let horizontalAlign: TextAlignment
        let verticalAlign: TextVerticalAlignment
        let boundingSize: SIMD2<Float>  // from obj.size; (0,0) = auto-fit
        let padding: Int
    }

    /// Rasterizes text into a premultiplied-alpha RGBA CGImage.
    /// Returns (image, actualSize) where actualSize is the pixel dimensions used.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:210-260
    /// (uploadQuadVertices + texture creation). Diverges: Core Text vs FreeType.
    static func rasterize(config: Config) -> (CGImage, SIMD2<Float>)? {
        guard !config.text.isEmpty else { return nil }

        // Create attributed string with font and color
        let r = CGFloat(config.color.x * config.alpha)
        let g = CGFloat(config.color.y * config.alpha)
        let b = CGFloat(config.color.z * config.alpha)
        let a = CGFloat(config.alpha)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let components: [CGFloat] = [r, g, b, a]
        guard let cgColor = CGColor(colorSpace: colorSpace, components: components) else {
            return nil
        }

        // Build CFAttributedString with Core Text attributes
        let attributes: [String: Any] = [
            kCTFontAttributeName as String: config.font,
            kCTForegroundColorAttributeName as String: cgColor
        ]
        // Wallpaper scripts use explicit newlines for vertical date/day labels.
        // Core Text's CTLine does not perform paragraph layout, so create one
        // line per authored row and retain empty rows for their vertical spacing.
        let textLines = WETextLineLayoutPolicy.explicitLines(in: config.text)
        let lines = textLines.map { text -> CTLine in
            let attrString = CFAttributedStringCreate(
                kCFAllocatorDefault,
                text as CFString,
                attributes as CFDictionary
            )!
            return CTLineCreateWithAttributedString(attrString)
        }
        let lineBounds = lines.map {
            CTLineGetBoundsWithOptions($0, .useOpticalBounds)
        }
        let lineLayout = WETextLineLayoutPolicy.layout(
            lines: textLines,
            ascent: Float(CTFontGetAscent(config.font)),
            descent: Float(CTFontGetDescent(config.font)),
            leading: Float(CTFontGetLeading(config.font)),
            singleLineOpticalHeight: Float(lineBounds.first?.height ?? 0)
        )

        // Determine canvas size
        let padding = Float(config.padding)
        let widestLine = lineBounds.reduce(CGFloat.zero) { width, bounds in
            max(width, bounds.width)
        }
        let measuredW = Float(ceil(widestLine)) + padding * 2
        let measuredH = ceil(lineLayout.blockHeight) + padding * 2

        let layout = WETextRasterLayoutPolicy.layout(
            authoredRasterBounds: config.boundingSize,
            measuredSize: SIMD2<Float>(measuredW, measuredH),
            rasterScale: 1
        )
        let canvasW = layout.canvasSize.x
        let canvasH = layout.canvasSize.y

        guard canvasW > 0, canvasH > 0 else { return nil }

        // Create CGContext (RGBA premultiplied alpha, 8-bit per channel)
        let bytesPerRow = canvasW * 4
        guard let context = CGContext(
            data: nil,
            width: canvasW,
            height: canvasH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Clear to transparent
        context.clear(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        // Compute draw position based on alignment
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:180-200
        // (alignment offset computation in render())
        let textHeight = lineLayout.blockHeight
        let availW = Float(canvasW)
        let availH = Float(canvasH)

        let yOffset: Float
        switch config.verticalAlign {
        case .top:
            // CGContext has Y-up; top-align means draw near the top of the canvas
            yOffset = availH - textHeight - padding
        case .center:
            yOffset = (availH - textHeight) / 2.0
        case .bottom:
            yOffset = padding
        }

        for index in lines.indices {
            let bounds = lineBounds[index]
            let textWidth = Float(bounds.width)
            let xOffset: Float
            switch config.horizontalAlign {
            case .left:
                xOffset = padding
            case .center:
                xOffset = (availW - textWidth) / 2.0
            case .right:
                xOffset = availW - textWidth - padding
            }

            context.textPosition = CGPoint(
                x: CGFloat(xOffset) - bounds.origin.x,
                y: CGFloat(yOffset + lineLayout.baselineOffsets[index])
            )
            CTLineDraw(lines[index], context)
        }

        // Un-premultiply alpha for straight-alpha pipeline
        // The M1 fallback uses (.sourceAlpha, .oneMinusSourceAlpha) blend which
        // expects straight alpha textures. Core Text draws premultiplied.
        // Mirrors the un-premultiply fix in commit e4bedab for CGContext textures.
        if let data = context.data {
            let pixels = data.bindMemory(to: UInt8.self, capacity: canvasW * canvasH * 4)
            for i in 0..<(canvasW * canvasH) {
                let offset = i * 4
                let alpha = pixels[offset + 3]
                guard alpha > 0 && alpha < 255 else { continue }
                let aFloat = Float(alpha) / 255.0
                pixels[offset + 0] = UInt8(min(255, Float(pixels[offset + 0]) / aFloat))
                pixels[offset + 1] = UInt8(min(255, Float(pixels[offset + 1]) / aFloat))
                pixels[offset + 2] = UInt8(min(255, Float(pixels[offset + 2]) / aFloat))
            }
        }

        guard let image = context.makeImage() else { return nil }
        return (image, SIMD2<Float>(Float(canvasW), Float(canvasH)))
    }
}

// MARK: - Font Resolution

/// Attempts to load a font from the wallpaper's asset directory.
/// Falls back to system font if not found or if name starts with "systemfont_".
///
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:80-130
/// (loadEmbeddedFont + loadSystemFont fallback logic).
func resolveFont(
    name: String?,
    resolver: AssetResolver,
    pointSize: CGFloat,
    logger: Logger
) -> CTFont {
    let systemFallback = CTFontCreateWithName("Helvetica Neue" as CFString, pointSize, nil)

    guard let fontName = name, !fontName.isEmpty else {
        return systemFallback
    }

    // System font names → use system fallback
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:95
    if fontName.hasPrefix("systemfont_") {
        return systemFallback
    }

    // Try loading embedded font from wallpaper assets
    do {
        let fontData = try resolver.read(fontName)
        guard let dataProvider = CGDataProvider(data: fontData as CFData) else {
            logger.warning("[TextObjDiag] Font data provider creation failed for '\(fontName, privacy: .private)', using system fallback")
            return systemFallback
        }
        guard let cgFont = CGFont(dataProvider) else {
            logger.warning("[TextObjDiag] CGFont creation failed for '\(fontName, privacy: .private)', using system fallback")
            return systemFallback
        }
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, pointSize, nil, nil)
        return ctFont
    } catch {
        logger.warning("[TextObjDiag] Font file not found: '\(fontName, privacy: .private)', using system fallback")
        return systemFallback
    }
}

// MARK: - Effective Pixel Size

/// Computes the effective rasterization pixel size, compensating for small object scales.
/// WE text objects often have scale ~0.09; rasterize at compensated resolution
/// so on-screen size matches intended pointsize after model scale is applied.
///
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp:165-175
/// (computeEffectivePixelSize).
func computeEffectivePixelSize(pointsize: Float, scale: SIMD3<Float>) -> Float {
    let avgScale = (scale.x + scale.y) * 0.5
    let compensate: Float
    if avgScale > 0 && avgScale < 1 {
        compensate = min(1.0 / avgScale, 32.0)
    } else {
        compensate = 1.0
    }
    return max(1.0, pointsize * compensate)
}

// MARK: - SceneLoader Extension

extension SceneLoader {

    /// Loads a text object into a WELoadedObject using Core Text rasterization.
    /// For scripted text objects (those with `text.script` field), also creates
    /// a ScriptedTextState for dynamic text updates.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp
    /// (setup + render). Diverges on rasterization engine (Core Text vs FreeType)
    /// per design.md §"前置管线对账表".
    ///
    /// - Parameters:
    ///   - obj: The scene object with text extras.
    ///   - resolver: Asset resolver for loading embedded fonts.
    ///   - device: Metal device for buffer/texture creation.
    ///   - projection: Orthographic projection for M1 quad NDC computation.
    ///   - textPipeline: The official R8-coverage text pipeline state.
    ///   - logger: Logger for diagnostics.
    /// - Returns: A tuple of (WELoadedObject, PendingScriptedTextState?) — the
    ///   descriptor is activated on MainActor after background loading.
    func loadTextObject(
        _ obj: WESceneObject,
        resolver: AssetResolver,
        device: MTLDevice,
        projection: WEOrthoProjection,
        textPipeline: MTLRenderPipelineState,
        logger: Logger,
        effectiveVisibility: WEEffectiveVisibility
    ) throws -> (WELoadedObject, PendingScriptedTextState?) {

        // --- Extract text fields from extras ---
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/ObjectParser.cpp:180-220
        // (parseText field extraction).

        let rawTextSetting = obj.extras["text"]
        let rawPointSizeSetting = obj.extras["pointsize"]
        let textContent = extractTextContent(from: obj.extras)
        let fontName = extractString(from: obj.extras, key: "font")
        let pointsize = extractFloat(from: obj.extras, key: "pointsize") ?? 32.0
        let hAlign = extractString(from: obj.extras, key: "horizontalalign")
                  ?? extractString(from: obj.extras, key: "alignment")
                  ?? "center"
        let vAlign = extractString(from: obj.extras, key: "verticalalign") ?? "center"
        let padding = extractInt(from: obj.extras, key: "padding") ?? 0
        let limitsWidth = obj.extras["limitwidth"]?.resolvedBoolValue ?? false
        let maxWidth = limitsWidth
            ? extractFloat(from: obj.extras, key: "maxwidth")
            : nil

        // Check for scripted text (Phase 2 — ScriptEngine integration)
        let isScripted = isScriptedText(from: obj.extras)
        let scriptSource = extractScriptSource(from: obj.extras)
        let textUserSetting = rawTextSetting?.userPropertyReference == nil
            ? nil
            : rawTextSetting
        let pointSizeUserSetting = rawPointSizeSetting?.userPropertyReference == nil
            ? nil
            : rawPointSizeSetting

        // A script-only text layer legitimately starts with an empty value and
        // produces its first visible string during the first script tick. Core
        // Text cannot rasterize an empty string, so create the object with an
        // invisible space while preserving the real initial value ("") for
        // JavaScript and change detection.
        guard let initialRasterPlan = WEInitialTextRasterPolicy.makePlan(
            initialText: textContent,
            scriptSource: scriptSource,
            hasDynamicTextBinding: textUserSetting != nil
        ) else {
            logger.info("[TextObjDiag] id=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" text is empty and has no usable script, skipping")
            throw TextObjectError.emptyText
        }

        // --- Resolve font ---
        // Wallpaper Engine rasterizes the authored point size at 300 DPI.
        // Our full-text texture is additionally rasterized at object scale;
        // the quad division below cancels only that implementation detail.
        let rasterScale = WETextRasterLayoutPolicy.rasterScale(for: obj.scale)
        let effectivePixelSize = WETextRasterLayoutPolicy.rasterPointSize(
            authorPointSize: pointsize,
            rasterScale: rasterScale
        )
        let font = resolveFont(
            name: fontName,
            resolver: resolver,
            pointSize: CGFloat(effectivePixelSize),
            logger: logger
        )

        // --- Parse alignment ---
        let horizontalAlign: TextRasterizer.TextAlignment
        switch hAlign.lowercased() {
        case "left": horizontalAlign = .left
        case "right": horizontalAlign = .right
        default: horizontalAlign = .center
        }

        let verticalAlign: TextRasterizer.TextVerticalAlignment
        switch vAlign.lowercased() {
        case "top": verticalAlign = .top
        case "bottom": verticalAlign = .bottom
        default: verticalAlign = .center
        }

        // --- Rasterize text ---
        // Canvas size = obj.size * scale (matches the quad's on-screen pixel size)
        // to avoid texture stretching.
        let authoredWidth = maxWidth ?? obj.size.x
        let rasterBoundsX = authoredWidth > 0 ? authoredWidth * rasterScale : 0
        let rasterBoundsY = obj.size.y > 0 ? obj.size.y * rasterScale : 0
        let config = TextRasterizer.Config(
            text: initialRasterPlan.rasterText,
            font: font,
            color: obj.color,
            alpha: 1.0,  // Alpha applied at render time via uniform, not baked into texture
            pointSize: effectivePixelSize,
            horizontalAlign: horizontalAlign,
            verticalAlign: verticalAlign,
            boundingSize: SIMD2<Float>(rasterBoundsX, rasterBoundsY),
            padding: padding
        )

        guard let (cgImage, actualSize) = TextRasterizer.rasterize(config: config) else {
            logger.warning("[TextObjDiag] id=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" rasterization failed")
            throw TextObjectError.rasterizationFailed
        }

        // --- Create Metal texture from CGImage ---
        let texWidth = cgImage.width
        let texHeight = cgImage.height
        let texDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: texWidth,
            height: texHeight,
            mipmapped: false
        )
        texDescriptor.usage = .shaderRead
        texDescriptor.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: texDescriptor) else {
            logger.warning("[TextObjDiag] id=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" Metal texture creation failed")
            throw TextObjectError.textureCreationFailed
        }

        // Copy CGImage pixel data into Metal texture
        guard let dataProvider = cgImage.dataProvider,
              let pixelData = dataProvider.data else {
            throw TextObjectError.textureCreationFailed
        }
        guard let coverage = WETextCoverageTexturePolicy.r8Coverage(
            fromRGBA: pixelData as Data,
            width: texWidth,
            height: texHeight,
            bytesPerRow: cgImage.bytesPerRow
        ) else {
            throw TextObjectError.textureCreationFailed
        }
        coverage.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, texWidth, texHeight),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: texWidth
            )
        }

        // --- Build M1 quad buffers (with M2-compatible NDC formula) ---
        // Text objects use M1 render path (fallback pipeline) but must use the
        // same coordinate system as M2 objects (which use makeKdeViewProjection).
        // The M2 VP maps origin (x,y) to NDC as:
        //   ndc_x = (x / projW) * 2 - 1
        //   ndc_y = (y / projH) * 2 - 1  (NO Y flip — kde VP handles Y-down)
        // The old M1 formula had `cy = -((y/projH)*2 - 1)` which flips Y — wrong
        // for scenes where image objects go through M2 VP.
        let textLayout = WETextRasterLayoutPolicy.layout(
            authoredRasterBounds: SIMD2<Float>(rasterBoundsX, rasterBoundsY),
            measuredSize: actualSize,
            rasterScale: rasterScale
        )
        let quadSizeX = textLayout.sceneQuadSize.x
        let quadSizeY = textLayout.sceneQuadSize.y

        let projW = Float(projection.width)
        let projH = Float(projection.height)
        let halfW = (quadSizeX / 2.0) * obj.scale.x
        let halfH = (quadSizeY / 2.0) * obj.scale.y
        // M2-compatible NDC center (no Y flip)
        let cx = (obj.origin.x / projW) * 2.0 - 1.0
        let cy = (obj.origin.y / projH) * 2.0 - 1.0
        let sx = (halfW / projW) * 2.0
        let sy = (halfH / projH) * 2.0

        // Apply Z rotation (angles.z in radians).
        // NDC aspect ratio correction: since projection is not square (3840x2160),
        // rotating in NDC space distorts the angle. We need to account for the
        // aspect ratio when rotating corners.
        let aspect = projW / projH  // 3840/2160 = 1.778
        let cosA = cos(obj.angles.z)
        let sinA = sin(obj.angles.z)

        let corners: [(Float, Float)] = [
            (-sx, -sy),  // bottom-left
            ( sx, -sy),  // bottom-right
            ( sx,  sy),  // top-right
            (-sx,  sy),  // top-left
        ]

        // Rotate in pixel-space (correct for aspect ratio), then convert back to NDC.
        // NDC x maps to projW pixels, NDC y maps to projH pixels.
        // To rotate correctly: convert NDC offset to pixels, rotate, convert back.
        var vertices: [Float] = []
        let uvs: [(Float, Float)] = [(0, 1), (1, 1), (1, 0), (0, 0)]
        for i in 0..<4 {
            let (lx, ly) = corners[i]
            // Convert NDC offset to pixel space (multiply by half-projection)
            let px = lx * (projW / 2.0)
            let py = ly * (projH / 2.0)
            // Rotate in pixel space
            let rpx = px * cosA - py * sinA
            let rpy = px * sinA + py * cosA
            // Convert back to NDC
            let rx = rpx / (projW / 2.0) + cx
            let ry = rpy / (projH / 2.0) + cy
            let (u, v) = uvs[i]
            vertices.append(contentsOf: [rx, ry, u, v])
        }

        let indices: [UInt16] = [0, 1, 2, 0, 2, 3]

        let vertexBuffer = device.makeBuffer(
            bytes: vertices,
            length: vertices.count * MemoryLayout<Float>.size,
            options: .storageModeShared
        )!
        let indexBuffer = device.makeBuffer(
            bytes: indices,
            length: indices.count * MemoryLayout<UInt16>.size,
            options: .storageModeShared
        )!

        // --- Create uniform buffer (alpha) ---
        var alphaVal = obj.alpha
        let uniformBuffer = device.makeBuffer(
            bytes: &alphaVal,
            length: MemoryLayout<Float>.size,
            options: .storageModeShared
        )!

        // --- Compute model matrix ---
        let modelMatrix = Self.computeModelMatrix(obj: obj)

        // --- Diagnostic logging ---
        let truncatedText = String(textContent.prefix(50))
        let objectSize = SIMD2<Float>(quadSizeX, quadSizeY)
        logger.info("[TextObjDiag] id=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" text=\"\(truncatedText, privacy: .private)\" font=\"\(fontName ?? "(system)", privacy: .private)\" pointsize=\(pointsize) effectivePixelSize=\(effectivePixelSize) size=(\(objectSize.x), \(objectSize.y)) texSize=(\(texWidth), \(texHeight)) origin=(\(obj.origin.x), \(obj.origin.y), \(obj.origin.z)) scale=(\(obj.scale.x), \(obj.scale.y), \(obj.scale.z)) visible=\(obj.visible) hAlign=\"\(hAlign, privacy: .public)\" vAlign=\"\(vAlign, privacy: .public)\" padding=\(padding) scripted=\(isScripted) transparentPlaceholder=\(initialRasterPlan.usesTransparentPlaceholder) path=M1-kdeNDC")

        // --- Build WELoadedObject (M1 fallback path, kde-compatible NDC) ---
        let loadedObject = WELoadedObject(
            id: obj.id,
            name: obj.name,
            modelMatrix: modelMatrix,
            baseOrigin: obj.origin,
            baseScale: obj.scale,
            baseAngles: obj.angles,
            pipelineState: textPipeline,
            vertexBuffer: vertexBuffer,
            indexBuffer: indexBuffer,
            textures: [texture],
            uniformBuffer: uniformBuffer,
            alpha: obj.alpha,
            visible: obj.visible,
            disableEventPropagation: obj.disablepropagation,
            objectSize: SIMD2<Float>(objectSize.x, objectSize.y),
            color: obj.color,
            colorBlendMode: obj.colorBlendMode,
            visibleUserPropertyName: obj.visibleUserPropertyName,
            visibleUserPropertyCondition: obj.visibleUserPropertyCondition,
            effectiveVisibility: effectiveVisibility,
            alphaUserPropertyName: obj.alphaUserPropertyName,
            colorUserPropertyName: obj.colorUserPropertyName,
            propertyScripts: obj.propertyScripts,
            propertyAnimations: obj.propertyAnimations
        )

        // --- Phase 2: defer ScriptEngine initialization to the loader actor ---
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CText.cpp
        // (script setup in constructor) + ScriptEngine.cpp:270-350. The loader
        // finishes all GPU/IO work first, then activates the scene-owned VM on
        // the same serial actor before transferring ownership to MainActor.
        var pendingScriptState: PendingScriptedTextState? = nil
        let usableScriptSource = scriptSource.flatMap { $0.isEmpty ? nil : $0 }
        let needsRuntimeTextState = usableScriptSource != nil
            || textUserSetting != nil
            || pointSizeUserSetting != nil
            || obj.colorUserPropertyName != nil
            || obj.extras["maxwidth"]?.scenePropertyScript != nil
        if needsRuntimeTextState {
            let scriptProps = isScripted
                ? extractScriptProperties(from: obj.extras)
                : [:]
            pendingScriptState = PendingScriptedTextState(
                    scriptSource: usableScriptSource,
                    scriptProperties: scriptProps,
                    textUserSetting: textUserSetting,
                    pointSizeUserSetting: pointSizeUserSetting,
                    basePointSize: pointsize,
                    baseMaxWidth: maxWidth,
                    colorUserPropertyName: obj.colorUserPropertyName,
                    initialText: initialRasterPlan.scriptInitialText,
                    objectId: obj.id,
                    objectName: obj.name,
                    currentTexture: texture,
                    currentVertexBuffer: vertexBuffer,
                    currentIndexBuffer: indexBuffer,
                    rasterConfig: config,
                    rasterScale: rasterScale,
                    projection: projection,
                    objOrigin: obj.origin,
                    objScale: obj.scale,
                    objAngles: obj.angles,
                    objSize: SIMD2<Float>(quadSizeX, quadSizeY)
                )
            logger.info("[ScriptTextDiag] id=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" scriptActivation=pending initialText=\"\(truncatedText, privacy: .private)\"")
        } else if isScripted {
            logger.warning("[ScriptTextError] id=\(obj.id) name=\"\(obj.name ?? "", privacy: .private)\" script source is empty — falling back to static text")
        }

        return (loadedObject, pendingScriptState)
    }

    // MARK: - Private Helpers

    /// Extracts text content from the extras dictionary.
    /// Handles both plain string and {value, script} object forms.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/ObjectParser.cpp:180-195
    /// (parseText content extraction).
    private func extractTextContent(from extras: [String: WESceneSettingValue]) -> String {
        guard let textValue = extras["text"] else { return "" }

        switch textValue {
        case .string(let s):
            // Plain string text content (Req 1.3)
            return s
        case .object(let dict):
            // Object form: check for "value" sub-field (Req 1.4)
            if let valueField = dict["value"], case .string(let s) = valueField {
                return s
            }
            // If only script with no value, return empty (Req 8.5)
            return ""
        default:
            return ""
        }
    }

    /// Checks if the text field contains a script sub-field.
    private func isScriptedText(from extras: [String: WESceneSettingValue]) -> Bool {
        guard let textValue = extras["text"], case .object(let dict) = textValue else {
            return false
        }
        return dict["script"] != nil
    }

    /// Extracts the script source string from the text extras object.
    /// The script is stored at `extras["text"]["script"]` as a string.
    private func extractScriptSource(from extras: [String: WESceneSettingValue]) -> String? {
        guard let textValue = extras["text"], case .object(let dict) = textValue else {
            return nil
        }
        guard let scriptValue = dict["script"] else { return nil }
        if case .string(let s) = scriptValue { return s }
        return nil
    }

    /// Extracts raw scriptproperties so user-setting envelopes remain live
    /// after scene load instead of being flattened to their fallback values.
    ///
    /// scene.json format:
    /// ```json
    /// "scriptproperties": {
    ///   "use24hFormat": { "value": true },
    ///   "delimiter": { "value": ":" }
    /// }
    /// ```
    private func extractScriptProperties(
        from extras: [String: WESceneSettingValue]
    ) -> [String: WESceneSettingValue] {
        guard let textValue = extras["text"], case .object(let dict) = textValue else {
            return [:]
        }
        guard let propsValue = dict["scriptproperties"], case .object(let propsDict) = propsValue else {
            return [:]
        }

        return propsDict
    }

    /// Extracts a string value from extras by key.
    private func extractString(from extras: [String: WESceneSettingValue], key: String) -> String? {
        extras[key]?.resolvedStringValue
    }

    /// Extracts a float value from extras by key.
    private func extractFloat(from extras: [String: WESceneSettingValue], key: String) -> Float? {
        extras[key]?.resolvedDoubleValue.map(Float.init)
    }

    /// Extracts an int value from extras by key.
    private func extractInt(from extras: [String: WESceneSettingValue], key: String) -> Int? {
        extras[key]?.resolvedDoubleValue.map(Int.init)
    }
}

// MARK: - TextObjectError

enum TextObjectError: Error, LocalizedError {
    case emptyText
    case rasterizationFailed
    case textureCreationFailed

    var errorDescription: String? {
        switch self {
        case .emptyText: return "Text content is empty"
        case .rasterizationFailed: return "Core Text rasterization failed"
        case .textureCreationFailed: return "Metal texture creation failed"
        }
    }
}
