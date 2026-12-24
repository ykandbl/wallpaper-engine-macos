import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneRenderTargetSizingTests: XCTestCase {
    func testPixelExactPreservesHistoricalTruncation() {
        let result = SceneRenderTargetSizing.fullFrameDimensions(
            projectionWidth: 1921,
            projectionHeight: 1081,
            drawableWidth: 3024,
            drawableHeight: 1964,
            resolutionScale: 0.75,
            optimizationMode: .pixelExact
        )

        XCTAssertEqual(result.width, Int(Float(1921) * 0.75))
        XCTAssertEqual(result.height, Int(Float(1081) * 0.75))
    }

    func testEnergySaving284UsesExactAspectCoverWithoutStretching() {
        let result = SceneRenderTargetSizing.fullFrameDimensions(
            projectionWidth: 5376,
            projectionHeight: 2880,
            drawableWidth: 3024,
            drawableHeight: 1964,
            resolutionScale: 1,
            optimizationMode: .energySaving
        )

        XCTAssertEqual(result, SceneRenderTargetDimensions(width: 3668, height: 1965))
        XCTAssertGreaterThanOrEqual(result.width, 3024)
        XCTAssertGreaterThanOrEqual(result.height, 1964)
        XCTAssertEqual(result.width * 2880, result.height * 5376)

        let authoredPixels = 5376 * 2880
        let energyPixels = result.width * result.height
        XCTAssertLessThan(Double(energyPixels) / Double(authoredPixels), 0.47)
    }

    func testEnergySavingNeverExceedsQualityTarget() {
        let projections = [(3841, 2160), (5376, 2880), (1920, 1080), (1, 1)]
        let drawables = [(3024, 1964), (1920, 1080), (800, 600), (1, 1)]
        let scales: [Float] = [0.5, 0.75, 1]

        for projection in projections {
            for drawable in drawables {
                for scale in scales {
                    let exact = SceneRenderTargetSizing.fullFrameDimensions(
                        projectionWidth: projection.0,
                        projectionHeight: projection.1,
                        drawableWidth: drawable.0,
                        drawableHeight: drawable.1,
                        resolutionScale: scale,
                        optimizationMode: .pixelExact
                    )
                    let energy = SceneRenderTargetSizing.fullFrameDimensions(
                        projectionWidth: projection.0,
                        projectionHeight: projection.1,
                        drawableWidth: drawable.0,
                        drawableHeight: drawable.1,
                        resolutionScale: scale,
                        optimizationMode: .energySaving
                    )
                    XCTAssertLessThanOrEqual(energy.width, exact.width)
                    XCTAssertLessThanOrEqual(energy.height, exact.height)
                }
            }
        }
    }

    func testEnergySavingResultIsEitherHistoricalOrExactAuthoredAspect() {
        let projections = [(5376, 2880), (4800, 2700), (2560, 1440), (3841, 2160)]
        for projection in projections {
            let exact = SceneRenderTargetSizing.fullFrameDimensions(
                projectionWidth: projection.0,
                projectionHeight: projection.1,
                drawableWidth: 3024,
                drawableHeight: 1964,
                resolutionScale: 1,
                optimizationMode: .pixelExact
            )
            let energy = SceneRenderTargetSizing.fullFrameDimensions(
                projectionWidth: projection.0,
                projectionHeight: projection.1,
                drawableWidth: 3024,
                drawableHeight: 1964,
                resolutionScale: 1,
                optimizationMode: .energySaving
            )

            if energy != exact {
                XCTAssertEqual(
                    energy.width * projection.1,
                    energy.height * projection.0
                )
            }
        }
    }

    func testInvalidDrawableFallsBackToHistoricalTarget() {
        let exact = SceneRenderTargetSizing.fullFrameDimensions(
            projectionWidth: 1920,
            projectionHeight: 1080,
            drawableWidth: 0,
            drawableHeight: 0,
            resolutionScale: 0.75,
            optimizationMode: .pixelExact
        )
        let energy = SceneRenderTargetSizing.fullFrameDimensions(
            projectionWidth: 1920,
            projectionHeight: 1080,
            drawableWidth: 0,
            drawableHeight: 0,
            resolutionScale: 0.75,
            optimizationMode: .energySaving
        )
        XCTAssertEqual(energy, exact)
    }
}
