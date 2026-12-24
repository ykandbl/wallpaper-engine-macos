//
//  ParticlePerspectiveProjectionTests.swift
//  WallpaperEngineMacTests
//
//  Regression coverage for pixel-matched perspective particles.
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticlePerspectiveProjectionTests: XCTestCase {

    /// Across authored scene sizes and FOVs, the derived camera distance must
    /// project the z=0 plane to exactly the orthographic scene height.
    func test_cameraDistance_pixelMatchesOrthographicPlane() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<250 {
            let height = Float.random(in: 64...8192, using: &rng)
            let fov = Float.random(in: 10...150, using: &rng)
            let distance = WEParticleProjectionMath.cameraDistance(
                orthographicHeight: height,
                fovDegrees: fov
            )
            let reconstructedHeight = 2 * distance * tan(fov * .pi / 360)
            XCTAssertEqual(reconstructedHeight, height, accuracy: max(0.002, height * 1e-5))
        }
    }

    func test_wallpaper284_cameraDistance_removesFixed1000ScaleError() {
        let distance = WEParticleProjectionMath.cameraDistance(
            orthographicHeight: 2700,
            fovDegrees: 50
        )
        XCTAssertEqual(distance, 2895.0842, accuracy: 0.001)
        XCTAssertEqual(distance / 1000, 2.8950841, accuracy: 0.0001)
    }

    func test_cameraDistance_sanitizesInvalidInputs() {
        let distance = WEParticleProjectionMath.cameraDistance(
            orthographicHeight: .nan,
            fovDegrees: .infinity
        )
        XCTAssertTrue(distance.isFinite)
        XCTAssertGreaterThan(distance, 0)
    }

    /// Locks the app-only wiring that cannot be compiled into this pure SPM
    /// harness: authored projection dimensions and perspectiveoverridefov must
    /// reach the particle projection path.
    func test_appProjectionWiring_usesAuthoredSceneSemantics() throws {
        var repositoryRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { repositoryRoot.deleteLastPathComponent() }

        let rendererURL = repositoryRoot
            .appendingPathComponent("Wallpaper Engine for macOS/Services/Scene/Particles/SceneRenderer+Particles.swift")
        let loaderURL = repositoryRoot
            .appendingPathComponent("Wallpaper Engine for macOS/Services/Scene/SceneLoader.swift")
        let renderer = try String(contentsOf: rendererURL, encoding: .utf8)
        let loader = try String(contentsOf: loaderURL, encoding: .utf8)

        XCTAssertTrue(renderer.contains("WEParticleProjectionMath.cameraDistance"))
        XCTAssertTrue(renderer.contains("projectionWidth: Int"))
        XCTAssertTrue(renderer.contains("projectionHeight: Int"))
        XCTAssertTrue(renderer.contains("screenWidth: Float(max(projectionWidth, 1))"))
        XCTAssertTrue(renderer.contains("screenHeight: Float(max(projectionHeight, 1))"))
        XCTAssertFalse(renderer.contains("SIMD4<Float>(0, 0, -1000, 1)"))
        XCTAssertTrue(loader.contains("perspectiveoverridefov"))
    }
}
