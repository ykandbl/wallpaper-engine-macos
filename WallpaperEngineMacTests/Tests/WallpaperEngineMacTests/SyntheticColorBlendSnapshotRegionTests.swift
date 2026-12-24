import XCTest
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class SyntheticColorBlendSnapshotRegionTests: XCTestCase {
    func testIdentityQuadRoundsOutAndPadsRegion() {
        let region = WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.5, 0.5),
            modelViewProjection: matrix_identity_float4x4,
            targetWidth: 1000,
            targetHeight: 800,
            isOrdinaryQuad: true
        )

        XCTAssertEqual(
            region,
            WESyntheticColorBlendSnapshotRegion(
                x: 373, y: 298, width: 254, height: 204
            )
        )
    }

    func testTranslationUsesTopOriginFramebufferCoordinates() {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(0.5, 0.5, 0, 1)

        let region = WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.4, 0.4),
            modelViewProjection: transform,
            targetWidth: 1000,
            targetHeight: 800,
            isOrdinaryQuad: true
        )

        XCTAssertEqual(
            region,
            WESyntheticColorBlendSnapshotRegion(
                x: 648, y: 118, width: 204, height: 164
            )
        )
    }

    func testRotationBoundsAllFourCornersConservatively() {
        let angle = Float.pi / 4
        let rotation = simd_float4x4(columns: (
            SIMD4<Float>(cos(angle), sin(angle), 0, 0),
            SIMD4<Float>(-sin(angle), cos(angle), 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))

        let region = WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.4, 0.2),
            modelViewProjection: rotation,
            targetWidth: 1000,
            targetHeight: 1000,
            isOrdinaryQuad: true
        )

        XCTAssertEqual(region?.x, 391)
        XCTAssertEqual(region?.y, 391)
        XCTAssertEqual(region?.width, 218)
        XCTAssertEqual(region?.height, 218)
    }

    func testPartiallyOffscreenQuadIsClampedAndPaddedInsideTarget() {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(-0.9, 0, 0, 1)

        let region = WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.6, 0.5),
            modelViewProjection: transform,
            targetWidth: 1000,
            targetHeight: 800,
            isOrdinaryQuad: true
        )

        XCTAssertEqual(
            region,
            WESyntheticColorBlendSnapshotRegion(
                x: 0, y: 298, width: 203, height: 204
            )
        )
    }

    func testNearFullRegionKeepsHistoricalFullFramePath() {
        XCTAssertNil(WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(1.95, 1.95),
            modelViewProjection: matrix_identity_float4x4,
            targetWidth: 1000,
            targetHeight: 1000,
            isOrdinaryQuad: true
        ))
    }

    func testUnsafeGeometryAndProjectionKeepHistoricalPath() {
        XCTAssertNil(WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.5, 0.5),
            modelViewProjection: matrix_identity_float4x4,
            targetWidth: 1000,
            targetHeight: 800,
            isOrdinaryQuad: false
        ))

        var behindProjection = matrix_identity_float4x4
        behindProjection.columns.3.w = -1
        XCTAssertNil(WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.5, 0.5),
            modelViewProjection: behindProjection,
            targetWidth: 1000,
            targetHeight: 800,
            isOrdinaryQuad: true
        ))

        var nonFinite = matrix_identity_float4x4
        nonFinite.columns.0.x = .nan
        XCTAssertNil(WESyntheticColorBlendSnapshotRegionPolicy.region(
            objectSize: SIMD2<Float>(0.5, 0.5),
            modelViewProjection: nonFinite,
            targetWidth: 1000,
            targetHeight: 800,
            isOrdinaryQuad: true
        ))
    }
}
