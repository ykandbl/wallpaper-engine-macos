import Metal
import XCTest

/// GPU-level proof for the Scene renderer's final presentation optimization.
///
/// The legacy path samples an already single-sampled scene texture into a
/// fullscreen multisample attachment, blends it over opaque black, then
/// resolves. The optimized path samples the same texture into a single-sample
/// target, disables blending, and forces alpha to one. Because the fullscreen
/// quad covers every output sample, both paths must produce identical BGRA8
/// bytes. Keeping this as a Metal test protects that invariant across GPUs.
final class ScenePresentationEquivalenceTests: XCTestCase {
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut present_vertex(uint vid [[vertex_id]],
                                     constant float4& params [[buffer(0)]]) {
        const float2 positions[6] = {
            float2(-1, -1), float2( 1, -1), float2( 1,  1),
            float2(-1, -1), float2( 1,  1), float2(-1,  1)
        };
        const float2 texCoords[6] = {
            float2(0, 1), float2(1, 1), float2(1, 0),
            float2(0, 1), float2(1, 0), float2(0, 0)
        };
        VertexOut out;
        out.position = float4(positions[vid], 0, 1);
        out.texCoord = texCoords[vid] * params.xy + params.zw;
        return out;
    }

    fragment float4 legacy_fragment(VertexOut in [[stage_in]],
                                     texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        return tex.sample(s, in.texCoord);
    }

    fragment float4 optimized_fragment(VertexOut in [[stage_in]],
                                        texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear,
                            address::clamp_to_edge);
        float4 color = tex.sample(s, in.texCoord);
        return float4(color.rgb, 1.0);
    }
    """

    func testSingleSampleOpaquePresentMatchesLegacyMSAAResolveByteForByte() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal is unavailable")
        }
        let sampleCount = device.supportsTextureSampleCount(4)
            ? 4
            : (device.supportsTextureSampleCount(2) ? 2 : 1)
        guard sampleCount > 1 else {
            throw XCTSkip("Device has no multisample support")
        }
        guard let queue = device.makeCommandQueue() else {
            XCTFail("Unable to create Metal command queue")
            return
        }

        let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        let legacyPipeline = try makePipeline(
            device: device,
            library: library,
            fragment: "legacy_fragment",
            sampleCount: sampleCount,
            blending: true
        )
        let optimizedPipeline = try makePipeline(
            device: device,
            library: library,
            fragment: "optimized_fragment",
            sampleCount: 1,
            blending: false
        )
        let input = try makeInputTexture(device: device, width: 127, height: 93)

        let cases: [(width: Int, height: Int, params: SIMD4<Float>)] = [
            (64, 64, SIMD4<Float>(1, 1, 0, 0)),
            (63, 47, SIMD4<Float>(0.73, 1, 0.135, 0)),
            (97, 55, SIMD4<Float>(1, 0.61, 0, 0.195)),
        ]

        for testCase in cases {
            let legacy = try renderLegacy(
                device: device,
                queue: queue,
                pipeline: legacyPipeline,
                input: input,
                width: testCase.width,
                height: testCase.height,
                sampleCount: sampleCount,
                params: testCase.params
            )
            let optimized = try renderOptimized(
                device: device,
                queue: queue,
                pipeline: optimizedPipeline,
                input: input,
                width: testCase.width,
                height: testCase.height,
                params: testCase.params
            )

            XCTAssertEqual(
                legacy,
                optimized,
                "Presentation bytes differ for \(testCase.width)x\(testCase.height), params=\(testCase.params)"
            )
        }
    }

    private func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        fragment: String,
        sampleCount: Int,
        blending: Bool
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "present_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.sampleCount = sampleCount
        descriptor.colorAttachments[0].isBlendingEnabled = blending
        if blending {
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func makeInputTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw TestError.allocation("input texture")
        }

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var state: UInt32 = 0x2846_6340
        for index in bytes.indices {
            state = state &* 1_664_525 &+ 1_013_904_223
            bytes[index] = UInt8(truncatingIfNeeded: state >> 16)
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: bytes,
            bytesPerRow: width * 4
        )
        return texture
    }

    private func renderLegacy(
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipeline: MTLRenderPipelineState,
        input: MTLTexture,
        width: Int,
        height: Int,
        sampleCount: Int,
        params: SIMD4<Float>
    ) throws -> [UInt8] {
        let resolve = try makeOutputTexture(device: device, width: width, height: height)
        let msaaDescriptor = MTLTextureDescriptor()
        msaaDescriptor.textureType = .type2DMultisample
        msaaDescriptor.pixelFormat = .bgra8Unorm
        msaaDescriptor.width = width
        msaaDescriptor.height = height
        msaaDescriptor.sampleCount = sampleCount
        msaaDescriptor.usage = [.renderTarget]
        msaaDescriptor.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
        guard let msaa = device.makeTexture(descriptor: msaaDescriptor) else {
            throw TestError.allocation("MSAA texture")
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaa
        pass.colorAttachments[0].resolveTexture = resolve
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        return try encodeAndRead(
            queue: queue,
            pass: pass,
            pipeline: pipeline,
            input: input,
            output: resolve,
            width: width,
            height: height,
            params: params
        )
    }

    private func renderOptimized(
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipeline: MTLRenderPipelineState,
        input: MTLTexture,
        width: Int,
        height: Int,
        params: SIMD4<Float>
    ) throws -> [UInt8] {
        let output = try makeOutputTexture(device: device, width: width, height: height)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        return try encodeAndRead(
            queue: queue,
            pass: pass,
            pipeline: pipeline,
            input: input,
            output: output,
            width: width,
            height: height,
            params: params
        )
    }

    private func makeOutputTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw TestError.allocation("output texture")
        }
        return texture
    }

    private func encodeAndRead(
        queue: MTLCommandQueue,
        pass: MTLRenderPassDescriptor,
        pipeline: MTLRenderPipelineState,
        input: MTLTexture,
        output: MTLTexture,
        width: Int,
        height: Int,
        params: SIMD4<Float>
    ) throws -> [UInt8] {
        let bytesPerRow = ((width * 4 + 255) / 256) * 256
        guard let readback = queue.device.makeBuffer(
            length: bytesPerRow * height,
            options: .storageModeShared
        ), let commandBuffer = queue.makeCommandBuffer() else {
            throw TestError.allocation("command resources")
        }

        var mutableParams = params
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw TestError.encoder
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&mutableParams, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        encoder.setFragmentTexture(input, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()

        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            throw TestError.encoder
        }
        blit.copy(
            from: output,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: readback,
            destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow,
            destinationBytesPerImage: bytesPerRow * height
        )
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw error
        }

        let source = readback.contents().assumingMemoryBound(to: UInt8.self)
        var compact = [UInt8]()
        compact.reserveCapacity(width * height * 4)
        for row in 0..<height {
            let start = source.advanced(by: row * bytesPerRow)
            compact.append(contentsOf: UnsafeBufferPointer(start: start, count: width * 4))
        }
        return compact
    }

    private enum TestError: Error {
        case allocation(String)
        case encoder
    }
}
