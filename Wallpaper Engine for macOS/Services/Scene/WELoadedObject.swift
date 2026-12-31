//
//  WELoadedObject.swift
//  Wallpaper Engine for macOS
//
//  A single GPU-ready object within a loaded scene. Contains the
//  render pipeline state, vertex/index buffers, textures, and
//  uniform data needed for rendering.
//
//  M2 adds material passes, effects, and blend mode for multi-pass
//  rendering. The M1 fallback fields are retained for Tier 3 degradation.
//
//  Validates: Requirements 6.4, 6.5, 9.4
//

import Foundation
import Metal
import simd

public enum WESceneTransform {
    public static func modelMatrix(
        origin: SIMD3<Float>,
        scale: SIMD3<Float>,
        angles: SIMD3<Float>
    ) -> simd_float4x4 {
        let translate = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(origin.x, origin.y, origin.z, 1)
        ))
        if scale == .one && angles == .zero { return translate }

        let scaleMatrix = simd_float4x4(
            diagonal: SIMD4<Float>(scale.x, scale.y, scale.z, 1)
        )
        let cz = cos(angles.z), sz = sin(angles.z)
        let cy = cos(angles.y), sy = sin(angles.y)
        let cx = cos(angles.x), sx = sin(angles.x)
        let rotationZ = simd_float4x4(columns: (
            SIMD4<Float>(cz, sz, 0, 0),
            SIMD4<Float>(-sz, cz, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        let rotationY = simd_float4x4(columns: (
            SIMD4<Float>(cy, 0, -sy, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(sy, 0, cy, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        let rotationX = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, cx, sx, 0),
            SIMD4<Float>(0, -sx, cx, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        return translate * rotationZ * rotationY * rotationX * scaleMatrix
    }
}

public struct WELoadedPuppetClippingMask {
    public let flags: UInt32
    public let sourceRangeIndices: [Int]
    public let targetRangeIndices: [Int]
    public let materialPass: WELoadedMaterialPass

    public init(
        flags: UInt32,
        sourceRangeIndices: [Int],
        targetRangeIndices: [Int],
        materialPass: WELoadedMaterialPass
    ) {
        self.flags = flags
        self.sourceRangeIndices = sourceRangeIndices
        self.targetRangeIndices = targetRangeIndices
        self.materialPass = materialPass
    }
}

public final class WELoadedObject {
    /// Scene object ID (for sorting).
    public let id: Int
    /// Object name (for debugging).
    public let name: String?
    /// Model matrix (translation + scale + rotation).
    public let modelMatrix: simd_float4x4
    /// Resolved authoring transform retained for runtime property scripts.
    public let baseOrigin: SIMD3<Float>
    public let baseScale: SIMD3<Float>
    public let baseAngles: SIMD3<Float>
    // Script geometry is non-indexed. Each in-flight frame owns its upload.
    var scriptMeshStride = 0
    private var meshUploads = [MTLBuffer?](repeating: nil, count: 3)

    func uploadModel(_ script: ScriptEngine, frame: Int) -> (buffer: MTLBuffer, count: Int)? {
        script.withModelVertices(id: id, stride: scriptMeshStride) { bytes in
            if (meshUploads[frame]?.length ?? 0) < bytes.count {
                meshUploads[frame] = staticVertexBuffer.device.makeBuffer(length: bytes.count, options: .storageModeShared)
            }
            guard let buffer = meshUploads[frame], let src = bytes.baseAddress else { return nil }
            buffer.contents().copyMemory(from: src, byteCount: bytes.count)
            return (buffer, bytes.count / (scriptMeshStride * MemoryLayout<Float>.stride))
        }
    }

    /// Static vertex buffer (a textured quad or parsed Puppet bind pose).
    private let staticVertexBuffer: MTLBuffer
    /// Triple-buffered copies used only by CPU-skinned Puppet geometry.
    private let puppetVertexBuffers: [MTLBuffer]
    let skinInput: MTLBuffer?
    private var activePuppetVertexBufferIndex = 0
    public let puppetAnimator: WEPuppetAnimator?
    private let puppetBindAttachmentTranslations: [String: SIMD3<Float>]
    /// MDLV shape subranges used by Puppet depth ordering and clipping.
    public let puppetIndexRanges: [WEPuppetIndexRange]
    /// Original material variants compiled with CLIPPINGTARGET=1.
    public let puppetClippedMaterialPasses: [WELoadedMaterialPass]
    /// Simple positive Puppet masks. Unsupported composite/inverted masks are
    /// rejected by SceneLoader and leave these arrays empty.
    public let puppetClippingMasks: [WELoadedPuppetClippingMask]
    /// Precomputed source-range routing keeps the render loop allocation-free.
    public let puppetClippingMaskIndexBySourceRange: [Int: Int]

    /// Current geometry buffer. Non-animated objects always return the static
    /// buffer; animated Puppets rotate across three buffers with the renderer's
    /// existing in-flight frame index.
    public var vertexBuffer: MTLBuffer {
        guard !puppetVertexBuffers.isEmpty else { return staticVertexBuffer }
        return puppetVertexBuffers[activePuppetVertexBufferIndex]
    }
    /// Index buffer for the material geometry.
    public let indexBuffer: MTLBuffer
    /// Object-sized quad used to place the completed effect texture back into
    /// scene space. Puppet material geometry is not a four-vertex quad, so it
    /// cannot safely serve this separate final-composite role.
    public let effectCompositeVertexBuffer: MTLBuffer
    public let effectCompositeIndexBuffer: MTLBuffer
    /// Number of UInt16 indices used by the material pass.
    public let materialIndexCount: Int
    /// Object alpha (for blending).
    public let alpha: Float
    /// Whether this object is visible.
    public let visible: Bool

    // MARK: - M3 fields (parallax)

    /// Per-layer parallax depth from scene.json object (default (0,0)).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/ObjectParser.cpp:244.
    public let parallaxDepth: SIMD2<Float>
    /// Whether this is a fullscreen layer (skips parallax displacement).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Model/Model.h:18.
    public let fullscreen: Bool
    /// Whether the source model is a passthrough render target rather than
    /// ordinary image content. When every effect is hidden it must not copy
    /// the current framebuffer back into the scene.
    public let isPassthroughLayer: Bool
    /// Whether a passthrough layer starts its effect chain with a copy of the
    /// current framebuffer. Scene objects may disable this with the top-level
    /// `copybackground=false`, in which case the composelayer material
    /// starts transparent instead.
    public let copyBackground: Bool
    public let disableEventPropagation: Bool
    /// Layer width in pixels (for parallax scale factor).
    public let layerWidth: Float
    /// Object size in pixels (width × height). Used for effect ping-pong FBO sizing.
    /// Mirrors kde-wallpaper-plugin-ref WPSceneParser.cpp:744-753 — FBO size = object size.
    public let objectSize: SIMD2<Float>

    // MARK: - User-bound `visible` property name retention
    //
    // scene-user-property-visible-binding-fix Phase 1 — Commit 1.
    // Forwarded from `WESceneObject.visibleUserPropertyName` so the
    // SceneRenderer per-frame visibility gate (commit 2) can resolve
    // the runtime user-property value via `userPropertyOverrides`.
    // `nil` for non-user-bound objects.
    //
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    //   UserSettingParser.cpp:33-49 — see WESceneObject.swift docstring
    //   for the canonical ref citation.

    /// Property name forwarded from `WESceneObject.visibleUserPropertyName`
    /// for runtime user-property resolution at the renderer's per-frame
    /// visibility gate. `nil` for non-user-bound objects.
    public let visibleUserPropertyName: String?

    /// Literal equality condition for nested `user:{name,condition}`
    /// visibility bindings. `nil` means the property itself is a Bool.
    public let visibleUserPropertyCondition: WESceneSettingValue?

    /// Self + ancestor visibility rules flattened by SceneLoader. Keeping the
    /// chain on the loaded object makes the render-time gate hierarchy-aware
    /// without walking the scene graph every frame.
    public let effectiveVisibility: WEEffectiveVisibility

    /// User property controlling object alpha, when authored as
    /// `alpha:{user:<name>,value:<fallback>}`.
    public let alphaUserPropertyName: String?

    // MARK: - User-bound `color` property name retention
    //
    // scene-color-user-binding-fix Phase 1 — Commit 1.
    // Forwarded from `WESceneObject.colorUserPropertyName` so the
    // SceneRenderer per-frame `perObjectColor4` construction site
    // (commit 2) can resolve the runtime user-property value via
    // `userPropertyOverrides`. `nil` for non-user-bound objects.
    //
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    //   UserSettingParser.cpp:33-49 — see WESceneObject.swift docstring
    //   for the canonical ref citation. Mirrors the field-shape
    //   established by predecessor scene-user-property-visible-binding-
    //   fix Phase 1 commit 1 `visibleUserPropertyName`.

    /// Property name forwarded from `WESceneObject.colorUserPropertyName`
    /// for runtime user-property resolution at the renderer's per-frame
    /// perObjectColor4 construction site. `nil` for non-user-bound objects.
    public let colorUserPropertyName: String?
    public let propertyScripts: [WESceneScriptedProperty: WEScenePropertyScript]
    public let propertyAnimations: [WESceneScriptedProperty: WEScenePropertyAnimation]

    // MARK: - Per-object color × alpha × blend mode (kde mirror)
    //
    // scene-3219908811-multi-object-rendering-fix Phase 1 — plumb scene.json
    // declared `color` (rgb) and `colorBlendMode` from `WESceneObject` through
    // SceneLoader into the renderer. Phase 2 (SceneRenderer per-object
    // materialContext.color4 wiring) will read these as `(color × alpha)` to
    // produce the per-object g_Color4 fragment uniform — mirrors
    // catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:612-617.
    //
    // colorBlendMode is decoded but not consumed in Phase 1 (kde line 546-559
    // effectpassthrough push for colorBlendMode != 0 is Phase 2 / deferred to
    // a follow-up spec — design.md §"Single-Variable Plan + Commit
    // Choreography" Step 4).

    /// Per-object color (rgb) declared in scene.json. Default `(1, 1, 1)`
    /// mirrors kde NLOHMANN auto-binding default `WPImageObject.h:69`.
    public let color: SIMD3<Float>

    /// Per-object colorBlendMode declared in scene.json (0 = passthrough,
    /// non-zero = effectpassthrough material with `BLENDMODE = colorBlendMode`
    /// combo prepended to effects). Carried for Phase 2; not consumed yet.
    /// Default 0 mirrors kde `WPImageObject.h:70`.
    public let colorBlendMode: Int

    /// Per-object ping-pong A render target (nil for objects without effects).
    /// Mirrors kde-wallpaper-plugin-ref WPSceneParser.cpp:744-749 — `effect_ppong_a`
    /// sized to wpimgobj.size. Allocated by SceneLoader only when loadedEffects > 0
    /// (objects without effects keep nil to avoid wasting FBO memory).
    public let pingPongA: MTLTexture?

    /// Per-object ping-pong B render target (nil for objects without effects).
    /// Mirrors kde-wallpaper-plugin-ref WPSceneParser.cpp:744-749 — `effect_ppong_b`.
    public let pingPongB: MTLTexture?

    // MARK: - M2 fields

    /// Material passes (WE shader-based rendering).
    /// Empty if using Tier 3 fallback.
    public let materialPasses: [WELoadedMaterialPass]
    /// Effect chain (post-processing passes).
    public let effects: [WELoadedEffect]
    /// Whether the source object declares an effect layer. This remains true
    /// when every authored effect is temporarily hidden or fails to load so
    /// the base material keeps the same offscreen alpha contract.
    public let hasEffectLayer: Bool
    /// Blend mode from the first material pass (used for compositing).
    public let blendMode: WEBlendMode

    // MARK: - M1 fallback (Tier 3)

    /// M1 built-in pipeline state (used when WE shader fails).
    public let fallbackPipelineState: MTLRenderPipelineState?
    /// M1 fallback textures.
    public let fallbackTextures: [MTLTexture]

    // MARK: - Convenience

    /// Whether this object uses M2 material passes (vs M1 fallback).
    public var usesMaterialPasses: Bool {
        !materialPasses.isEmpty
    }

    /// The pipeline state to use for rendering (first material pass or fallback).
    public var pipelineState: MTLRenderPipelineState {
        materialPasses.first?.pipelineState ?? fallbackPipelineState!
    }

    /// Textures for M1-compatible rendering path.
    public var textures: [MTLTexture] {
        fallbackTextures
    }

    // MARK: - Init

    public init(
        id: Int,
        name: String?,
        modelMatrix: simd_float4x4,
        baseOrigin: SIMD3<Float> = .zero,
        baseScale: SIMD3<Float> = .one,
        baseAngles: SIMD3<Float> = .zero,
        vertexBuffer: MTLBuffer,
        indexBuffer: MTLBuffer,
        effectCompositeVertexBuffer: MTLBuffer? = nil,
        effectCompositeIndexBuffer: MTLBuffer? = nil,
        materialIndexCount: Int = 6,
        alpha: Float = 1.0,
        visible: Bool = true,
        parallaxDepth: SIMD2<Float> = .zero,
        fullscreen: Bool = false,
        isPassthroughLayer: Bool = false,
        copyBackground: Bool = true,
        disableEventPropagation: Bool = false,
        layerWidth: Float = 0,
        objectSize: SIMD2<Float> = SIMD2<Float>(1920, 1080),
        color: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        colorBlendMode: Int = 0,
        pingPongA: MTLTexture? = nil,
        pingPongB: MTLTexture? = nil,
        materialPasses: [WELoadedMaterialPass] = [],
        effects: [WELoadedEffect] = [],
        hasEffectLayer: Bool? = nil,
        blendMode: WEBlendMode = .normal,
        fallbackPipelineState: MTLRenderPipelineState? = nil,
        fallbackTextures: [MTLTexture] = [],
        visibleUserPropertyName: String? = nil,
        visibleUserPropertyCondition: WESceneSettingValue? = nil,
        effectiveVisibility: WEEffectiveVisibility? = nil,
        alphaUserPropertyName: String? = nil,
        colorUserPropertyName: String? = nil,
        propertyScripts: [WESceneScriptedProperty: WEScenePropertyScript] = [:],
        propertyAnimations: [WESceneScriptedProperty: WEScenePropertyAnimation] = [:],
        puppetAnimator: WEPuppetAnimator? = nil,
        puppetBindAttachmentTranslations: [String: SIMD3<Float>] = [:],
        puppetVertexBuffers: [MTLBuffer] = [],
        skinInput: MTLBuffer? = nil,
        puppetIndexRanges: [WEPuppetIndexRange] = [],
        puppetClippedMaterialPasses: [WELoadedMaterialPass] = [],
        puppetClippingMasks: [WELoadedPuppetClippingMask] = []
    ) {
        self.id = id
        self.name = name
        self.modelMatrix = modelMatrix
        self.baseOrigin = baseOrigin
        self.baseScale = baseScale
        self.baseAngles = baseAngles
        self.staticVertexBuffer = vertexBuffer
        self.puppetAnimator = puppetAnimator
        self.puppetBindAttachmentTranslations = puppetBindAttachmentTranslations
        self.puppetVertexBuffers = puppetVertexBuffers
        self.skinInput = skinInput
        self.puppetIndexRanges = puppetIndexRanges
        self.puppetClippedMaterialPasses = puppetClippedMaterialPasses
        self.puppetClippingMasks = puppetClippingMasks
        var maskIndexBySourceRange: [Int: Int] = [:]
        for (maskIndex, mask) in puppetClippingMasks.enumerated() {
            for sourceRangeIndex in mask.sourceRangeIndices {
                maskIndexBySourceRange[sourceRangeIndex] = maskIndex
            }
        }
        self.puppetClippingMaskIndexBySourceRange = maskIndexBySourceRange
        self.indexBuffer = indexBuffer
        self.effectCompositeVertexBuffer = effectCompositeVertexBuffer ?? vertexBuffer
        self.effectCompositeIndexBuffer = effectCompositeIndexBuffer ?? indexBuffer
        self.materialIndexCount = materialIndexCount
        self.alpha = alpha
        self.visible = visible
        self.parallaxDepth = parallaxDepth
        self.fullscreen = fullscreen
        self.isPassthroughLayer = isPassthroughLayer
        self.copyBackground = copyBackground
        self.disableEventPropagation = disableEventPropagation
        self.layerWidth = layerWidth
        self.objectSize = objectSize
        self.color = color
        self.colorBlendMode = colorBlendMode
        self.pingPongA = pingPongA
        self.pingPongB = pingPongB
        self.materialPasses = materialPasses
        self.effects = effects
        self.hasEffectLayer = hasEffectLayer ?? !effects.isEmpty
        self.blendMode = blendMode
        self.fallbackPipelineState = fallbackPipelineState
        self.fallbackTextures = fallbackTextures
        self.visibleUserPropertyName = visibleUserPropertyName
        self.visibleUserPropertyCondition = visibleUserPropertyCondition
        self.effectiveVisibility = effectiveVisibility ?? WEEffectiveVisibility(rules: [
            WEVisibilityRule(
                fallback: visible,
                userPropertyName: visibleUserPropertyName,
                userPropertyCondition: visibleUserPropertyCondition
            )
        ])
        self.alphaUserPropertyName = alphaUserPropertyName
        self.colorUserPropertyName = colorUserPropertyName
        self.propertyScripts = propertyScripts
        self.propertyAnimations = propertyAnimations
    }

    /// Advances CPU Puppet skinning and writes positions into the current
    /// in-flight buffer. The 9-float vertex stride is the established
    /// genericimage4 layout: position3 + uv2 + uv4.
    public func advancePuppetAnimation(
        deltaTime: Float,
        overrides: [String: WESceneSettingValue],
        frameIndex: Int
    ) {
        guard let puppetAnimator, puppetAnimator.needsAdvance else { return }
        let positions = puppetAnimator.advance(
            deltaTime: TimeInterval(deltaTime),
            overrides: overrides, deformVertices: skinInput == nil
        )
        guard !puppetVertexBuffers.isEmpty else { return }
        activePuppetVertexBufferIndex = frameIndex % puppetVertexBuffers.count
        let values = puppetVertexBuffers[activePuppetVertexBufferIndex]
            .contents()
            .assumingMemoryBound(to: Float.self)
        for (index, position) in positions.enumerated() {
            let base = index * 9
            values[base] = position.x
            values[base + 1] = position.y
            values[base + 2] = position.z
        }
    }

    /// Current named Puppet attachment translations in model space. Animated
    /// parents expose their latest bone pose; static parents retain bind pose.
    func currentPuppetAttachmentTranslations() -> [String: SIMD3<Float>] {
        puppetAnimator?.attachmentTranslations()
            ?? puppetBindAttachmentTranslations
    }

    /// M1-compatible convenience initializer (creates a Tier 3 fallback object).
    public convenience init(
        id: Int,
        name: String?,
        modelMatrix: simd_float4x4,
        baseOrigin: SIMD3<Float> = .zero,
        baseScale: SIMD3<Float> = .one,
        baseAngles: SIMD3<Float> = .zero,
        pipelineState: MTLRenderPipelineState,
        vertexBuffer: MTLBuffer,
        indexBuffer: MTLBuffer,
        textures: [MTLTexture],
        uniformBuffer: MTLBuffer,
        alpha: Float = 1.0,
        visible: Bool = true,
        parallaxDepth: SIMD2<Float> = .zero,
        fullscreen: Bool = false,
        isPassthroughLayer: Bool = false,
        copyBackground: Bool = true,
        disableEventPropagation: Bool = false,
        layerWidth: Float = 0,
        objectSize: SIMD2<Float> = SIMD2<Float>(1920, 1080),
        color: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        colorBlendMode: Int = 0,
        visibleUserPropertyName: String? = nil,
        visibleUserPropertyCondition: WESceneSettingValue? = nil,
        effectiveVisibility: WEEffectiveVisibility? = nil,
        alphaUserPropertyName: String? = nil,
        colorUserPropertyName: String? = nil,
        propertyScripts: [WESceneScriptedProperty: WEScenePropertyScript] = [:],
        propertyAnimations: [WESceneScriptedProperty: WEScenePropertyAnimation] = [:],
        puppetAnimator: WEPuppetAnimator? = nil,
        puppetBindAttachmentTranslations: [String: SIMD3<Float>] = [:]
    ) {
        self.init(
            id: id,
            name: name,
            modelMatrix: modelMatrix,
            baseOrigin: baseOrigin,
            baseScale: baseScale,
            baseAngles: baseAngles,
            vertexBuffer: vertexBuffer,
            indexBuffer: indexBuffer,
            alpha: alpha,
            visible: visible,
            parallaxDepth: parallaxDepth,
            fullscreen: fullscreen,
            isPassthroughLayer: isPassthroughLayer,
            copyBackground: copyBackground,
            disableEventPropagation: disableEventPropagation,
            layerWidth: layerWidth,
            objectSize: objectSize,
            color: color,
            colorBlendMode: colorBlendMode,
            fallbackPipelineState: pipelineState,
            fallbackTextures: textures,
            visibleUserPropertyName: visibleUserPropertyName,
            visibleUserPropertyCondition: visibleUserPropertyCondition,
            effectiveVisibility: effectiveVisibility,
            alphaUserPropertyName: alphaUserPropertyName,
            colorUserPropertyName: colorUserPropertyName,
            propertyScripts: propertyScripts,
            propertyAnimations: propertyAnimations,
            puppetAnimator: puppetAnimator,
            puppetBindAttachmentTranslations: puppetBindAttachmentTranslations
        )
        self._uniformBuffer = uniformBuffer
    }

    // Legacy uniform buffer (M1 compat)
    private var _uniformBuffer: MTLBuffer?
    public var uniformBuffer: MTLBuffer? { _uniformBuffer }
}

// MARK: - WELoadedMaterialPass

public struct WELoadedMaterialPass {
    // Only set by the loader for a verified static, one-to-one albedo sampler.
    var sparseSupport: WETexturePixelBounds? = nil
    var contentRect: WEImageContentRect? = nil
    public let pipelineState: MTLRenderPipelineState
    public let spriteTimeline: WESpriteTimeline?
    public let vertexLayout: WEUniformBufferLayout?
    public let fragmentLayout: WEUniformBufferLayout?
    public let bindings: WEUniformBindings
    public let textures: [MTLTexture?]
    public let texturesByName: [String: MTLTexture]
    /// Dynamic MP4-backed texture providers keyed by logical g_Texture slot.
    public let videoTexturesBySlot: [Int: WEVideoTexturePlayer]
    public let constantValues: [String: WESceneSettingValue]
    public let blendMode: WEBlendMode
    public let cullMode: MTLCullMode
    public let depthTest: MTLCompareFunction?
    public let metadata: WEShaderMetadataParser.WEShaderMetadata
    public let shader: String?
    /// Runtime render targets declared via sampler defaults such as
    /// `_rt_FullFrameBuffer`. These cannot be loaded from package VFS and
    /// must be resolved per frame by SceneRenderer during the material pass.
    public let runtimeRenderTargetSlots: [UInt: String]
    /// True only for an exact audited shader source whose full-frame sampler
    /// produces the same pixels when a uniform clear color is supplied by a
    /// 1x1 texture. Topology checks remain the renderer's responsibility.
    public let hasUniformFullFrameSamplerCertificate: Bool

    public init(
        pipelineState: MTLRenderPipelineState,
        spriteTimeline: WESpriteTimeline? = nil,
        vertexLayout: WEUniformBufferLayout? = nil,
        fragmentLayout: WEUniformBufferLayout? = nil,
        bindings: WEUniformBindings = WEUniformBindings(),
        textures: [MTLTexture?] = [],
        texturesByName: [String: MTLTexture] = [:],
        videoTexturesBySlot: [Int: WEVideoTexturePlayer] = [:],
        constantValues: [String: WESceneSettingValue] = [:],
        blendMode: WEBlendMode = .normal,
        cullMode: MTLCullMode = .none,
        depthTest: MTLCompareFunction? = nil,
        metadata: WEShaderMetadataParser.WEShaderMetadata = .init(),
        shader: String? = nil,
        runtimeRenderTargetSlots: [UInt: String] = [:],
        hasUniformFullFrameSamplerCertificate: Bool = false
    ) {
        self.pipelineState = pipelineState
        self.spriteTimeline = spriteTimeline
        self.vertexLayout = vertexLayout
        self.fragmentLayout = fragmentLayout
        self.bindings = WEUniformBinder.prepareBindings(
            bindings,
            constantValues: constantValues,
            metadata: metadata
        )
        self.textures = textures
        self.texturesByName = texturesByName
        self.videoTexturesBySlot = videoTexturesBySlot
        self.constantValues = constantValues
        self.blendMode = blendMode
        self.cullMode = cullMode
        self.depthTest = depthTest
        self.metadata = metadata
        self.shader = shader
        self.runtimeRenderTargetSlots = runtimeRenderTargetSlots
        self.hasUniformFullFrameSamplerCertificate = hasUniformFullFrameSamplerCertificate
    }
}

// MARK: - WELoadedEffect

public struct WELoadedEffect {
    public let effectId: Int
    public let passes: [WELoadedEffectPass]
    public let visible: Bool
    /// Property name forwarded from `WESceneEffect.visibleUserPropertyName`
    /// for runtime user-property resolution at the renderer's per-frame
    /// effect-level visibility gate (commit 2). `nil` for non-user-bound
    /// effects.
    ///
    /// scene-user-property-visible-binding-fix Phase 1 — Commit 1 HONEST
    /// FLAG paired with `WELoadedObject.visibleUserPropertyName`. Mirrors
    /// Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
    ///   ObjectParser.cpp:283 — same UserSetting mechanism for effect-
    ///   level visible. See `phase0-audit.md` for activation rationale.
    public let visibleUserPropertyName: String?
    /// Literal equality condition for nested combo-controlled visibility.
    public let visibleUserPropertyCondition: WESceneSettingValue?
    /// Named FBO declarations from `effect.json`'s top-level `fbos` array.
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPImageObject.h:39-40.
    /// Empty for single-pass effects (shake / waterwaves) → renderer uses the
    /// existing ping-pong A↔B path. Non-empty for multi-pass effects (shine
    /// declares `_rt_HalfCompoBuffer1/2` at scale=2) → renderer creates one
    /// MTLTexture per fbo via `WEFBOProvider.obtainNamedFbo` and exposes it
    /// through the per-effect `fboMap` dictionary.
    public let fbos: [WELoadedEffectFbo]
    public let supportsSignedFeedback: Bool
    let supportsRetainedComposite: Bool
    public let supportsScreenCache: Bool
    public let supportsLocalBlur: Bool
    let scriptName: String?

    public init(
        effectId: Int,
        passes: [WELoadedEffectPass],
        visible: Bool = true,
        fbos: [WELoadedEffectFbo] = [],
        supportsSignedFeedback: Bool = false,
        supportsScreenCache: Bool = false,
        supportsRetainedComposite: Bool = false,
        supportsLocalBlur: Bool = false,
        scriptName: String? = nil,
        visibleUserPropertyName: String? = nil,
        visibleUserPropertyCondition: WESceneSettingValue? = nil
    ) {
        self.effectId = effectId
        self.passes = passes
        self.visible = visible
        self.fbos = fbos
        self.supportsSignedFeedback = supportsSignedFeedback
        self.supportsRetainedComposite = supportsRetainedComposite
        self.supportsScreenCache = supportsScreenCache
        self.supportsLocalBlur = supportsLocalBlur
        self.scriptName = scriptName
        self.visibleUserPropertyName = visibleUserPropertyName
        self.visibleUserPropertyCondition = visibleUserPropertyCondition
    }

    public var visibilityRule: WEVisibilityRule {
        WEVisibilityRule(
            fallback: visible,
            userPropertyName: visibleUserPropertyName,
            userPropertyCondition: visibleUserPropertyCondition
        )
    }
}

/// The runtime needs the original format, fit and lifetime, not only scale.
public typealias WELoadedEffectFbo = WEEffectFbo

// MARK: - WELoadedEffectPass

public struct WELoadedEffectPassROI: Equatable, Sendable {
    /// Wallpaper Engine's logical sampler number (`g_TextureN`).
    public let textureSlot: Int
    public let bounds: WETexturePixelBounds

    public init(textureSlot: Int, bounds: WETexturePixelBounds) {
        self.textureSlot = textureSlot
        self.bounds = bounds
    }
}

struct WELoadedEffectTextureBinding {
    let binding: WETextureBinding
    let lookup: WEEffectTextureBindingLookupPlan
    let staticTexture: MTLTexture?
}

public struct WELoadedEffectPass {
    var hasBoundedShakeCertificate = false
    public let pipelineState: MTLRenderPipelineState
    public let vertexLayout: WEUniformBufferLayout?
    public let fragmentLayout: WEUniformBufferLayout?
    public let bindings: WEUniformBindings
    public let textures: [MTLTexture?]
    /// Textures keyed by sampler name (e.g. "g_Texture2" → noise texture).
    /// Used by renderer to bind via reflection (name → actual slot).
    public let texturesByName: [String: MTLTexture]
    /// Per-sampler address mode copied from the source TEX `clampUVs` flag.
    /// Missing entries preserve the historical repeat behavior.
    public let clampUVsByName: [String: Bool]
    /// Scene-texture property names keyed by logical `g_TextureN` slot.
    public let userTexturePropertiesBySlot: [Int: String]
    /// Optional conservative region for the energy-saving renderer path.
    /// `nil` means the pass must retain full-target execution.
    public let energySavingROI: WELoadedEffectPassROI?
    public let constantValues: [String: WESceneSettingValue]
    public let blendMode: WEBlendMode
    public let metadata: WEShaderMetadataParser.WEShaderMetadata
    /// Output FBO name. Empty / nil = renderer's default ping-pong B.
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPMaterial.h:27.
    /// Carried verbatim from `WEEffectPass.target` so the renderer can resolve
    /// it against the per-effect `fboMap` at draw time.
    public let target: String?
    /// Fragment-texture binding overrides indexed by `g_Texture<index>` slot.
    /// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPMaterial.h:28
    /// + WPMaterial.cpp:76-83. Each tuple `(name, index)` says "bind FBO named
    /// `name` to fragment slot `index`". Empty / missing → renderer uses the
    /// existing single-input fallback (g_Texture0 = ping-pong A).
    public let bind: [(name: String, index: Int)]

    /// Runtime render-target slots resolved per-frame by SceneRenderer.
    /// Maps reflected Metal fragment texture index → render-target name
    /// (e.g. `_rt_FullFrameBuffer`).
    /// Populated at load time when `extractSamplerDefaults` encounters a `_rt_*` annotation
    /// in shader source. The renderer resolves these to live MTLTexture handles at draw time.
    /// Empty for all passes that don't declare `_rt_*` sampler annotations.
    ///
    /// Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:850
    /// and SceneImageEffectLayer's resolution of _rt_*-annotated sampler defaults
    /// to the live render-graph texture (vs VFS file).
    ///
    /// scene-3219908811-color-blend-mode-effectpassthrough Commit 1 infrastructure.
    public let runtimeRenderTargetSlots: [UInt: String]
    let preparedFragmentTextureBindings: [WELoadedEffectTextureBinding]
    let preparedVertexTextureBindings: [WELoadedEffectTextureBinding]
    public init(
        pipelineState: MTLRenderPipelineState,
        vertexLayout: WEUniformBufferLayout? = nil,
        fragmentLayout: WEUniformBufferLayout? = nil,
        bindings: WEUniformBindings = WEUniformBindings(),
        textures: [MTLTexture?] = [],
        texturesByName: [String: MTLTexture] = [:],
        clampUVsByName: [String: Bool] = [:],
        userTexturePropertiesBySlot: [Int: String] = [:],
        energySavingROI: WELoadedEffectPassROI? = nil,
        constantValues: [String: WESceneSettingValue] = [:],
        blendMode: WEBlendMode = .normal,
        metadata: WEShaderMetadataParser.WEShaderMetadata = .init(),
        target: String? = nil,
        bind: [(name: String, index: Int)] = [],
        runtimeRenderTargetSlots: [UInt: String] = [:]
    ) {
        self.pipelineState = pipelineState
        self.vertexLayout = vertexLayout
        self.fragmentLayout = fragmentLayout
        let preparedBindings = WEUniformBinder.prepareBindings(
            bindings,
            constantValues: constantValues,
            metadata: metadata
        )
        self.bindings = preparedBindings
        self.textures = textures
        self.texturesByName = texturesByName
        self.clampUVsByName = clampUVsByName
        self.userTexturePropertiesBySlot = userTexturePropertiesBySlot
        self.energySavingROI = energySavingROI
        self.constantValues = constantValues
        self.blendMode = blendMode
        self.metadata = metadata
        self.target = target
        self.bind = bind
        self.runtimeRenderTargetSlots = runtimeRenderTargetSlots

        func prepareTextureBinding(
            _ binding: WETextureBinding
        ) -> WELoadedEffectTextureBinding {
            WELoadedEffectTextureBinding(
                binding: binding,
                lookup: WEEffectTextureBindingLookupPlan(
                    bindingName: binding.name,
                    userTexturePropertiesBySlot: userTexturePropertiesBySlot,
                    clampUVsByName: clampUVsByName
                ),
                staticTexture: texturesByName[binding.name]
            )
        }

        self.preparedFragmentTextureBindings =
            preparedBindings.fragmentTextures.map(prepareTextureBinding)
        self.preparedVertexTextureBindings =
            preparedBindings.vertexTextures.map(prepareTextureBinding)
    }
}
