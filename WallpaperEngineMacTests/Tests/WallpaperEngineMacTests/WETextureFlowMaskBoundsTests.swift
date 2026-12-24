import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WETextureFlowMaskBoundsTests: XCTestCase {
    func testR8NonZeroMaskBoundsFindsActivePixelsAndClampsPadding() {
        let width = 6
        let height = 5
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels[1 * width] = 1
        pixels[4 * width + 4] = 255

        let bounds = WETextureDecoder.r8NonZeroMaskBounds(
            in: makeR8Image(width: width, height: height, pixels: pixels),
            padding: 2
        )

        XCTAssertEqual(
            bounds,
            WETexturePixelBounds(
                minX: 0, minY: 0, maxX: 6, maxY: 5,
                textureWidth: width, textureHeight: height
            )
        )
        XCTAssertEqual(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(width: width, height: height, pixels: pixels),
                padding: -1
            ),
            WETexturePixelBounds(
                minX: 0, minY: 1, maxX: 5, maxY: 5,
                textureWidth: width, textureHeight: height
            )
        )
    }

    func testR8NonZeroMaskBoundsReturnsNilForAllZeroMask() {
        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(
                    width: 4,
                    height: 3,
                    pixels: [UInt8](repeating: 0, count: 4 * 3)
                )
            )
        )
    }

    func testR8NonZeroMaskBoundsRejectsWrongFormatEncodedAnimatedAndNonClampTextures() {
        var activePixels = [UInt8](repeating: 0, count: 4 * 3)
        activePixels[1 * 4 + 2] = 255
        var validRG88Pixels = [UInt8](repeating: 0, count: 4 * 3 * 2)
        validRG88Pixels[(1 * 4 + 2) * 2] = 255

        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(
                    width: 4,
                    height: 3,
                    pixels: validRG88Pixels,
                    format: .rg88
                )
            )
        )
        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(
                    width: 4,
                    height: 3,
                    pixels: activePixels,
                    freeImageFormat: .png
                )
            )
        )
        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(
                    width: 4,
                    height: 3,
                    pixels: activePixels,
                    flags: [.clampUVs, .isGif]
                )
            )
        )
        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(
                    width: 4,
                    height: 3,
                    pixels: activePixels,
                    spritesheet: WETextureSpritesheet(
                        cols: 1,
                        rows: 1,
                        frameCount: 1,
                        totalDuration: 1,
                        frameWidth: 4,
                        frameHeight: 3
                    )
                )
            )
        )
        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(
                    width: 4,
                    height: 3,
                    pixels: activePixels,
                    flags: []
                )
            )
        )
    }

    func testR8NonZeroMaskBoundsUsesSelectedMipAndRejectsInvalidOrTruncatedMip() {
        let image = WETextureImage(
            textureWidth: 4,
            textureHeight: 4,
            imageWidth: 4,
            imageHeight: 4,
            format: .r8,
            flags: [.clampUVs],
            containerVersion: .texb0003,
            mipmaps: [
                WETextureMipmap(
                    width: 4,
                    height: 4,
                    pixels: Data([UInt8](repeating: 0, count: 4 * 4))
                ),
                WETextureMipmap(
                    width: 2,
                    height: 2,
                    pixels: Data([0, 0, 1, 0])
                )
            ]
        )

        XCTAssertEqual(
            WETextureDecoder.r8NonZeroMaskBounds(in: image, mipLevel: 1, padding: 0),
            WETexturePixelBounds(
                minX: 0, minY: 1, maxX: 1, maxY: 2,
                textureWidth: 2, textureHeight: 2
            )
        )
        XCTAssertNil(WETextureDecoder.r8NonZeroMaskBounds(in: image, mipLevel: -1))
        XCTAssertNil(WETextureDecoder.r8NonZeroMaskBounds(in: image, mipLevel: 2))
        XCTAssertNil(
            WETextureDecoder.r8NonZeroMaskBounds(
                in: makeR8Image(width: 3, height: 2, pixels: [0, 0, 0, 0, 1])
            )
        )
    }

    func testRG88FlowMaskBoundsFindsDeviationAndClampsPadding() {
        let width = 6
        let height = 5
        var pixels = [UInt8](repeating: 127, count: width * height * 2)
        func set(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8) {
            let offset = (y * width + x) * 2
            pixels[offset] = r
            pixels[offset + 1] = g
        }
        set(1, 2, 126, 127)
        set(4, 3, 127, 128)

        let image = makeImage(width: width, height: height, pixels: pixels, clampUVs: true)
        let bounds = WETextureDecoder.rg88FlowMaskBounds(in: image, padding: 1)

        XCTAssertEqual(
            bounds,
            WETexturePixelBounds(
                minX: 0, minY: 1, maxX: 6, maxY: 5,
                textureWidth: width, textureHeight: height
            )
        )
    }

    func testRG88FlowMaskBoundsRejectsUnsafeOrNeutralTextures() {
        let neutralPixels = [UInt8](repeating: 127, count: 4 * 4 * 2)
        XCTAssertNil(
            WETextureDecoder.rg88FlowMaskBounds(
                in: makeImage(width: 4, height: 4, pixels: neutralPixels, clampUVs: true)
            )
        )

        var activePixels = neutralPixels
        activePixels[(2 * 4 + 1) * 2] = 128
        XCTAssertNil(
            WETextureDecoder.rg88FlowMaskBounds(
                in: makeImage(width: 4, height: 4, pixels: activePixels, clampUVs: false)
            )
        )
    }

    func testRG88FlowMaskBoundsUsesSelectedMipAndRejectsTruncatedData() {
        let neutralMip0 = WETextureMipmap(
            width: 4,
            height: 4,
            pixels: Data([UInt8](repeating: 127, count: 4 * 4 * 2))
        )
        var mip1Pixels = [UInt8](repeating: 127, count: 2 * 2 * 2)
        mip1Pixels[(1 * 2 + 1) * 2 + 1] = 129
        let image = WETextureImage(
            textureWidth: 4,
            textureHeight: 4,
            imageWidth: 4,
            imageHeight: 4,
            format: .rg88,
            flags: [.clampUVs],
            containerVersion: .texb0003,
            mipmaps: [
                neutralMip0,
                WETextureMipmap(width: 2, height: 2, pixels: Data(mip1Pixels))
            ]
        )

        XCTAssertEqual(
            WETextureDecoder.rg88FlowMaskBounds(in: image, mipLevel: 1, padding: 0),
            WETexturePixelBounds(
                minX: 1, minY: 1, maxX: 2, maxY: 2,
                textureWidth: 2, textureHeight: 2
            )
        )
        XCTAssertNil(
            WETextureDecoder.rg88FlowMaskBounds(
                in: makeImage(
                    width: 4,
                    height: 4,
                    pixels: [UInt8](repeating: 127, count: 4),
                    clampUVs: true
                )
            )
        )
    }

    private func makeImage(
        width: Int,
        height: Int,
        pixels: [UInt8],
        clampUVs: Bool
    ) -> WETextureImage {
        WETextureImage(
            textureWidth: width,
            textureHeight: height,
            imageWidth: width,
            imageHeight: height,
            format: .rg88,
            flags: clampUVs ? [.clampUVs] : [],
            containerVersion: .texb0003,
            mipmaps: [
                WETextureMipmap(width: width, height: height, pixels: Data(pixels))
            ]
        )
    }

    private func makeR8Image(
        width: Int,
        height: Int,
        pixels: [UInt8],
        format: WETextureFormat = .r8,
        flags: WETextureFlags = [.clampUVs],
        freeImageFormat: WEFreeImageFormat = .unknown,
        spritesheet: WETextureSpritesheet? = nil
    ) -> WETextureImage {
        WETextureImage(
            textureWidth: width,
            textureHeight: height,
            imageWidth: width,
            imageHeight: height,
            format: format,
            flags: flags,
            containerVersion: .texb0003,
            freeImageFormat: freeImageFormat,
            mipmaps: [
                WETextureMipmap(width: width, height: height, pixels: Data(pixels))
            ],
            spritesheet: spritesheet
        )
    }
}
