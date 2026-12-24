//
//  MouseParticlePositionOffset_BugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition fix verification for
//  mouse-particle-position-offset-fix (tasks.md Task 1 / 3.2).
//
//  -----------------------------------------------------------------
//  Correct formula (after fix):
//    CP.position = centeredMouse + offset
//    where centeredMouse = (mouseNorm.x*W - W/2, H/2 - mouseNorm.y*H, 0)
//
//  No origin subtraction — our architecture bakes origin into emitter
//  spawnOrigin, so CP.position is directly the mouse position in
//  particle world coords. The emitter then places particles at
//  origin + CP.position = correct world position.
//
//  Old buggy code subtracted (origin.x, -origin.y, origin.z) which
//  introduced a constant offset proportional to origin.
//
//  Validates: Requirements 2.1, 2.2
//  -----------------------------------------------------------------

import XCTest
import Foundation
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class MouseParticlePositionOffset_BugConditionTests: XCTestCase {

    // MARK: - Helper

    private func makeSimulator(origin: SIMD3<Float>, offset: SIMD3<Float> = .zero) -> WEParticleSimulator {
        let cpDef = WEParticleControlPoint(index: 0, flags: 1, offset: offset)
        return WEParticleSimulator(
            maxCount: 1,
            emitters: [],
            initializers: [],
            operators: [],
            origin: origin,
            spritesheet: nil,
            seed: 42,
            particleFlags: 0,
            controlPointDefs: [cpDef]
        )
    }

    // MARK: - Tests: CP.position = centeredMouse + offset (origin-independent)

    /// Non-zero origin, center mouse → CP should be (0, 0, 0) regardless of origin.
    /// centeredMouse = (0.5*3840 - 1920, 1080 - 0.5*2160, 0) = (0, 0, 0)
    func test_nonZeroOrigin_centerMouse_cpIsZero() {
        let sim = makeSimulator(origin: SIMD3<Float>(-131.15, -33.78, 0))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 3840,
            screenHeight: 2160
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 0, accuracy: 0.01)
        XCTAssertEqual(cp.position.y, 0, accuracy: 0.01)
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001)
    }

    /// Non-zero origin, off-center mouse → CP = centeredMouse only.
    /// centeredMouse = (0.75*3840 - 1920, 1080 - 0.25*2160, 0) = (960, 540, 0)
    func test_nonZeroOrigin_offCenterMouse_cpIsCenteredMouse() {
        let sim = makeSimulator(origin: SIMD3<Float>(-131.15, -33.78, 0))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.75, 0.25),
            screenWidth: 3840,
            screenHeight: 2160
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 960, accuracy: 0.01)
        XCTAssertEqual(cp.position.y, 540, accuracy: 0.01)
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001)
    }

    /// Large origin, corner mouse → CP = centeredMouse, origin doesn't affect it.
    /// centeredMouse = (0*1920 - 960, 540 - 0*1080, 0) = (-960, 540, 0)
    func test_largeOrigin_cornerMouse_cpIsCenteredMouse() {
        let sim = makeSimulator(origin: SIMD3<Float>(200, -150, 0))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0, 0),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, -960, accuracy: 0.01)
        XCTAssertEqual(cp.position.y, 540, accuracy: 0.01)
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001)
    }

    /// With offset: CP = centeredMouse + offset (origin still doesn't matter).
    /// centeredMouse = (0, 0, 0), offset = (10, 20, 0) → CP = (10, 20, 0)
    func test_nonZeroOrigin_withOffset_cpIsCenteredMousePlusOffset() {
        let sim = makeSimulator(origin: SIMD3<Float>(-131.15, -33.78, 0), offset: SIMD3<Float>(10, 20, 0))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 3840,
            screenHeight: 2160
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 10, accuracy: 0.01)
        XCTAssertEqual(cp.position.y, 20, accuracy: 0.01)
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001)
    }
}
