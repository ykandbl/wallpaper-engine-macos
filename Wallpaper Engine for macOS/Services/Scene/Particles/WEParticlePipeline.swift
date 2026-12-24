//
//  WEParticlePipeline.swift
//  Wallpaper Engine for macOS
//
//  Self-contained Metal pipeline for particle rendering.
//  Bypasses the WE shader transpilation pipeline (spirv-cross etc.)
//  for M4 since the WE shader uses features (lighting/fog/refract/cutout)
//  that M4 intentionally disables anyway.
//
//  Vertex format (from WEParticleVertexEncoder):
//    [0] position.xy (float2)
//    [1] texCoord.xy (float2)
//    [2] color.rgba (float4)
//    Total: 8 floats / 32 bytes per vertex
//

import Foundation
import Metal
import simd

public enum WEParticlePipeline {

    /// Uniforms struct passed to vertex shader (must match Metal shader layout).
    public struct Uniforms {
        public var mvp: simd_float4x4

        public init(mvp: simd_float4x4) {
            self.mvp = mvp
        }
    }

    public struct UniformsRefract {
        public var mvp: simd_float4x4
        public var viewRight: SIMD4<Float>
        public var viewUp: SIMD4<Float>
        public var refractAmount: Float
        public var _pad0: Float
        public var _pad1: SIMD2<Float>

        public init(
            mvp: simd_float4x4,
            viewRight: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 0),
            viewUp: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 0),
            refractAmount: Float
        ) {
            self.mvp = mvp
            self.viewRight = viewRight
            self.viewUp = viewUp
            self.refractAmount = refractAmount
            self._pad0 = 0
            self._pad1 = .zero
        }
    }

    /// Build a particle render pipeline for the given blend mode.
    /// Returns nil on failure (caller should fall back to skip rendering).
    ///
    /// When `refractEnabled == true`, uses the REFRACT shader variant
    /// (entry points `we_particle_vertex_refract` / `we_particle_fragment_refract`,
    /// expects `UniformsRefract` at `[[buffer(1)]]`, samples
    /// `[[texture(1)]]` as normal map and `[[texture(3)]]` as the
    /// pre-particle fullFrameBuffer snapshot).
    ///
    /// When `refractEnabled == false`, uses the existing shader source
    /// byte-identically — non-REFRACT particle path is **not** modified
    /// by this function (Property 3 / Requirement 7.1).
    public static func makePipeline(
        device: MTLDevice,
        blendMode: WEBlendMode,
        refractEnabled: Bool = false,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> MTLRenderPipelineState? {
        let source = refractEnabled ? shaderSourceRefract : shaderSource
        let vertexEntry = refractEnabled ? "we_particle_vertex_refract" : "we_particle_vertex"
        let fragmentEntry = refractEnabled ? "we_particle_fragment_refract" : "we_particle_fragment"

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: nil)
        } catch {
            print("[WEParticlePipeline] Failed to compile shader library (refract=\(refractEnabled)): \(error)")
            return nil
        }

        guard let vertFunc = library.makeFunction(name: vertexEntry),
              let fragFunc = library.makeFunction(name: fragmentEntry) else {
            print("[WEParticlePipeline] Missing vertex/fragment functions (refract=\(refractEnabled))")
            return nil
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertFunc
        desc.fragmentFunction = fragFunc
        desc.colorAttachments[0].pixelFormat = pixelFormat

        // Configure blending — identical for both variants per R4.4.
        if blendMode.isBlendingEnabled {
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = metalBlendFactor(blendMode.sourceRGB)
            desc.colorAttachments[0].destinationRGBBlendFactor = metalBlendFactor(blendMode.destinationRGB)
            desc.colorAttachments[0].sourceAlphaBlendFactor = metalBlendFactor(blendMode.sourceAlpha)
            desc.colorAttachments[0].destinationAlphaBlendFactor = metalBlendFactor(blendMode.destinationAlpha)
        }

        // Vertex descriptor — identical for both variants (same vertex
        // layout from WEParticleVertexEncoder).
        let vd = MTLVertexDescriptor()
        // attribute 0: position.xyz at offset 0
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        // attribute 1: texCoord.xy at offset 12
        vd.attributes[1].format = .float2
        vd.attributes[1].offset = 12
        vd.attributes[1].bufferIndex = 0
        // attribute 2: color.rgba at offset 20
        vd.attributes[2].format = .float4
        vd.attributes[2].offset = 20
        vd.attributes[2].bufferIndex = 0
        // layout
        vd.layouts[0].stride = 36
        vd.layouts[0].stepFunction = .perVertex
        desc.vertexDescriptor = vd

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            print("[WEParticlePipeline] Failed to create pipeline state (refract=\(refractEnabled)): \(error)")
            return nil
        }
    }

    private static func metalBlendFactor(_ f: WEBlendFactor) -> MTLBlendFactor {
        switch f {
        case .zero: return .zero
        case .one: return .one
        case .sourceAlpha: return .sourceAlpha
        case .oneMinusSourceAlpha: return .oneMinusSourceAlpha
        }
    }

    /// Embedded Metal shader source — particle quad rendering.
    /// Trivial: vertex applies MVP, fragment samples texture × color.
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ParticleVertexIn {
        float3 position [[attribute(0)]];
        float2 texCoord [[attribute(1)]];
        float4 color    [[attribute(2)]];
    };

    struct ParticleVertexOut {
        float4 position [[position]];
        float2 texCoord;
        float4 color;
    };

    struct ParticleUniforms {
        float4x4 mvp;
    };

    vertex ParticleVertexOut we_particle_vertex(
        ParticleVertexIn in [[stage_in]],
        constant ParticleUniforms& u [[buffer(1)]]
    ) {
        ParticleVertexOut out;
        out.position = u.mvp * float4(in.position, 1.0);
        out.texCoord = in.texCoord;
        out.color = in.color;
        return out;
    }

    fragment float4 we_particle_fragment(
        ParticleVertexOut in [[stage_in]],
        texture2d<float> tex [[texture(0)]],
        sampler s [[sampler(0)]]
    ) {
        float4 sampled = tex.sample(s, in.texCoord);
        // Multiply by per-vertex modulation color
        float4 result = sampled * in.color;
        // Keep straight-alpha output. The material pipeline already uses
        // sourceAlpha as its RGB blend factor; premultiplying here would apply
        // alpha twice. This is especially destructive for subtle additive
        // particles such as rain (authored alpha 0.05...0.3).
        // Mirrors official genericparticle.frag:70-124, which writes `color`
        // directly after texture × vertex-color modulation.
        return result;
    }
    """

    /// REFRACT shader variant — used by particle materials with
    /// `combos.REFRACT == 1`. Mirrors the WE PC genericparticle shader's
    /// `REFRACT && NORMALMAP` branch under our ortho-2D simplifications
    /// (see design.md §"前置管线对账表" for the full ref-vs-ours mapping).
    ///
    /// Mirrors: catsout/wallpaper-engine-kde-plugin/assets/shaders/genericparticle.frag:95-106
    ///          (REFRACT && NORMALMAP branch — the screen-space refraction sample)
    ///        + catsout/wallpaper-engine-kde-plugin/assets/shaders/common_fragment.h:35-49
    ///          (DecompressNormalWithMask, ARGB branch)
    ///        + catsout/wallpaper-engine-kde-plugin/assets/shaders/common_particles.h:88-107
    ///          (ComputeScreenRefractionTangents, ortho-2D degenerate per design.md §2.2.B)
    ///
    /// Notes on departures from ref (all justified in design.md §"前置管线对账表"):
    ///   - No `.rrrg` swizzle on g_Texture0: CPU `WETextureUploader.uploadRG88AsRGBA`
    ///     already expanded RG88→RGBA8 to (white, white, white, alphaMask), so the
    ///     fragment reads alpha mask directly from `tex0.a` (Property 6 / R8.3).
    ///   - g_ViewRight=(1,0,0,0) and g_ViewUp=(0,1,0,0) injected as constants in
    ///     `UniformsRefract`. Under these values the ref `ComputeScreenRefractionTangents`
    ///     formula collapses to `screenTangents = (refractAmount, 0, 0, refractAmount)`
    ///     (Property 12). The vertex shader writes the closed-form result directly.
    ///   - The reference formula produces bottom-origin OpenGL UVs. Metal
    ///     render-target sampling is top-origin, so both the NDC base Y and
    ///     the resulting GL offset direction are converted here.
    private static let shaderSourceRefract = """
    #include <metal_stdlib>
    using namespace metal;

    struct ParticleVertexIn {
        float3 position [[attribute(0)]];
        float2 texCoord [[attribute(1)]];
        float4 color    [[attribute(2)]];
    };

    struct ParticleVertexOutRefract {
        float4 position [[position]];
        float2 texCoord;
        float4 color;
        float3 screenCoord;     // (clip.x, clip.y, clip.w)
        float4 screenTangents;  // (refractAmount, 0, 0, refractAmount) under ortho 2D
    };

    struct ParticleUniformsRefract {
        float4x4 mvp;
        float4 viewRight;     // = (1, 0, 0, 0) from Swift side
        float4 viewUp;        // = (0, 1, 0, 0) from Swift side
        float refractAmount;
        float _pad0;
        float2 _pad1;
    };

    // Mirrors common_particles.h:88-107 ComputeScreenRefractionTangents
    // under ortho 2D (right=(1,0,0), up=(0,1,0), g_ViewRight=(1,0,0),
    // g_ViewUp=(0,1,0)). All dot products collapse to identity, then
    // multiplied by refractAmount.
    vertex ParticleVertexOutRefract we_particle_vertex_refract(
        ParticleVertexIn in [[stage_in]],
        constant ParticleUniformsRefract& u [[buffer(1)]]
    ) {
        ParticleVertexOutRefract out;
        out.position = u.mvp * float4(in.position, 1.0);
        out.texCoord = in.texCoord;
        out.color = in.color;
        out.screenCoord = float3(out.position.x, out.position.y, out.position.w);
        out.screenTangents = float4(u.refractAmount, 0.0, 0.0, u.refractAmount);
        return out;
    }

    fragment float4 we_particle_fragment_refract(
        ParticleVertexOutRefract in [[stage_in]],
        texture2d<float> tex0 [[texture(0)]],   // albedo (alpha mask in .a after CPU RG88 expand)
        texture2d<float> tex1 [[texture(1)]],   // normal map (argb8888)
        texture2d<float> tex3 [[texture(3)]],   // Refract_Snapshot_Texture (pre-particle fullFrameBuffer)
        sampler s0 [[sampler(0)]],
        sampler s1 [[sampler(1)]],
        sampler s3 [[sampler(3)]]
    ) {
        // (1) Albedo / alpha mask. CPU-side WETextureUploader.uploadRG88AsRGBA
        //     already expanded source G channel into the destination alpha,
        //     so .a is the alpha mask directly (Property 6).
        float4 sampled = tex0.sample(s0, in.texCoord);
        float4 color = in.color * sampled;

        // (2) Decompress normal with mask. Mirrors common_fragment.h:35-49
        //     ARGB branch (TEX1FORMAT != FORMAT_RG88):
        //         normal.xw = normal.wx;            // swap r ↔ a
        //         normal.xy = normal.xy * 2 - 1;    // unpack signed
        //         normal.z  = sqrt(saturate(1 - x² - y²));
        //     After the .xw=.wx swap: original .a → normal.x, original .x → normal.w
        float4 nSample = tex1.sample(s1, in.texCoord);
        float4 normal;
        normal.x = nSample.a * 2.0 - 1.0;
        normal.y = nSample.y * 2.0 - 1.0;
        normal.z = sqrt(saturate(1.0 - normal.x * normal.x - normal.y * normal.y));
        normal.w = nSample.x;     // mask in .w

        // (3) Screen-space refraction offset (mirrors genericparticle.frag:97-100).
        float2 refractOffset = in.screenTangents.xy * normal.x
                             + in.screenTangents.zw * normal.y;

        // (4) Convert Metal NDC to top-origin render-target UV. The reference
        //     first negates offset.y for GL's bottom-origin texture space;
        //     converting the complete GL coordinate to Metal cancels that
        //     negation, leaving the raw offset used above.
        float2 ndc = in.screenCoord.xy / in.screenCoord.z;
        float2 refractTexCoord = float2(ndc.x * 0.5 + 0.5,
                                       0.5 - ndc.y * 0.5)
                               + refractOffset * normal.w * in.color.a;
        float3 bgRgb = tex3.sample(s3, refractTexCoord).rgb;

        // (5) Compose. Multiply background through albedo color (water tint).
        color.rgb *= bgRgb;

        // NOTE: do NOT premultiply by alpha here. Material blending=translucent
        // uses (sourceAlpha, oneMinusSourceAlpha) which already multiplies the
        // source RGB by alpha at blend time; doing it in the shader would
        // double-multiply and darken to near black.
        return color;
    }
    """
}
