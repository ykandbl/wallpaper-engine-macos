import Metal
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WEVideoColorConversionTests: XCTestCase {
    func testBT709VideoRangeReferenceMapsNeutralBlackAndWhite() {
        let black = WEVideoColorConversion.bt709VideoRangeRGB(
            y: 16.0 / 255.0,
            cb: 128.0 / 255.0,
            cr: 128.0 / 255.0
        )
        let white = WEVideoColorConversion.bt709VideoRangeRGB(
            y: 235.0 / 255.0,
            cb: 128.0 / 255.0,
            cr: 128.0 / 255.0
        )

        XCTAssertEqual(black.x, 0, accuracy: 0.000_001)
        XCTAssertEqual(black.y, 0, accuracy: 0.000_001)
        XCTAssertEqual(black.z, 0, accuracy: 0.000_001)
        XCTAssertEqual(white.x, 1, accuracy: 0.000_001)
        XCTAssertEqual(white.y, 1, accuracy: 0.000_001)
        XCTAssertEqual(white.z, 1, accuracy: 0.000_001)
    }

    func testMetalKernelMatchesReferenceConversion() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal is unavailable")
        }
        let library = try device.makeLibrary(
            source: WEVideoColorConversion.shaderSource,
            options: nil
        )
        guard let function = library.makeFunction(
            name: WEVideoColorConversion.functionName
        ) else {
            XCTFail("Missing NV12 conversion kernel")
            return
        }
        let pipeline = try device.makeComputePipelineState(function: function)

        let cases: [(y: UInt8, cb: UInt8, cr: UInt8)] = [
            (16, 128, 128),
            (235, 128, 128),
            (81, 90, 240),
            (145, 54, 34),
        ]
        for testCase in cases {
            let actual = try convert(
                y: testCase.y,
                cb: testCase.cb,
                cr: testCase.cr,
                device: device,
                queue: queue,
                pipeline: pipeline
            )
            let expected = WEVideoColorConversion.bt709VideoRangeRGB(
                y: Float(testCase.y) / 255.0,
                cb: Float(testCase.cb) / 255.0,
                cr: Float(testCase.cr) / 255.0
            )
            XCTAssertEqual(Int(actual.r), Int((expected.x * 255).rounded()), accuracy: 1)
            XCTAssertEqual(Int(actual.g), Int((expected.y * 255).rounded()), accuracy: 1)
            XCTAssertEqual(Int(actual.b), Int((expected.z * 255).rounded()), accuracy: 1)
            XCTAssertEqual(actual.a, 255)
        }
    }

    func testMetalKernelInterpolatesLeftSitedChroma() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal is unavailable")
        }
        let library = try device.makeLibrary(
            source: WEVideoColorConversion.shaderSource,
            options: nil
        )
        guard let function = library.makeFunction(
            name: WEVideoColorConversion.functionName
        ) else {
            XCTFail("Missing NV12 conversion kernel")
            return
        }
        let pipeline = try device.makeComputePipelineState(function: function)
        let actual = try convert(
            width: 4,
            height: 2,
            lumaBytes: [UInt8](repeating: 128, count: 8),
            chromaWidth: 2,
            chromaHeight: 1,
            chromaBytes: [64, 192, 192, 64],
            device: device,
            queue: queue,
            pipeline: pipeline
        )
        let expectedChroma: [(cb: UInt8, cr: UInt8)] = [
            (64, 192),
            (128, 128),
            (192, 64),
            (192, 64),
        ]

        for (x, chroma) in expectedChroma.enumerated() {
            let expected = WEVideoColorConversion.bt709VideoRangeRGB(
                y: 128.0 / 255.0,
                cb: Float(chroma.cb) / 255.0,
                cr: Float(chroma.cr) / 255.0
            )
            let offset = x * 4
            XCTAssertEqual(Int(actual[offset]), Int((expected.z * 255).rounded()), accuracy: 1)
            XCTAssertEqual(Int(actual[offset + 1]), Int((expected.y * 255).rounded()), accuracy: 1)
            XCTAssertEqual(Int(actual[offset + 2]), Int((expected.x * 255).rounded()), accuracy: 1)
            XCTAssertEqual(actual[offset + 3], 255)
        }
    }

    private func convert(
        y: UInt8,
        cb: UInt8,
        cr: UInt8,
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipeline: MTLComputePipelineState
    ) throws -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
        let bytes = try convert(
            width: 2,
            height: 2,
            lumaBytes: [UInt8](repeating: y, count: 4),
            chromaWidth: 1,
            chromaHeight: 1,
            chromaBytes: [cb, cr],
            device: device,
            queue: queue,
            pipeline: pipeline
        )
        return (bytes[0], bytes[1], bytes[2], bytes[3])
    }

    private func convert(
        width: Int,
        height: Int,
        lumaBytes: [UInt8],
        chromaWidth: Int,
        chromaHeight: Int,
        chromaBytes: [UInt8],
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipeline: MTLComputePipelineState
    ) throws -> [UInt8] {
        let luma = try makeTexture(
            device: device,
            pixelFormat: .r8Unorm,
            width: width,
            height: height,
            bytes: lumaBytes,
            bytesPerRow: width
        )
        let chroma = try makeTexture(
            device: device,
            pixelFormat: .rg8Unorm,
            width: chromaWidth,
            height: chromaHeight,
            bytes: chromaBytes,
            bytesPerRow: chromaWidth * 2
        )
        let outputDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        outputDescriptor.storageMode = .shared
        outputDescriptor.usage = [.shaderWrite]
        guard let output = device.makeTexture(descriptor: outputDescriptor),
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw TestError.resourceAllocation
        }

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(luma, index: 0)
        encoder.setTexture(chroma, index: 1)
        encoder.setTexture(output, index: 2)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1)
        )
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw error
        }

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        output.getBytes(
            &bytes,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        return bytes
    }

    private func makeTexture(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat,
        width: Int,
        height: Int,
        bytes: [UInt8],
        bytesPerRow: Int
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw TestError.resourceAllocation
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: bytes,
            bytesPerRow: bytesPerRow
        )
        return texture
    }

    private enum TestError: Error {
        case resourceAllocation
    }
}
