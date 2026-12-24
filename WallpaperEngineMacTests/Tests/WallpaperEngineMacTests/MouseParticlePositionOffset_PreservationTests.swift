
import XCTest
import Foundation
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class MouseParticlePositionOffset_PreservationTests: XCTestCase {

    // MARK: - Helpers

    /// Create a minimal WEParticleSimulator with a mouse-linked control point at index 0.
    private func makeSimulator(origin: SIMD3<Float>, offset: SIMD3<Float> = .zero) -> WEParticleSimulator {
        // flags=1 means linkMouse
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

    /// Create a simulator with a NON-mouse-linked control point (flags=0).
    private func makeNonMouseSimulator(origin: SIMD3<Float>, offset: SIMD3<Float> = .zero) -> WEParticleSimulator {
        // flags=0 means NOT linkMouse
        let cpDef = WEParticleControlPoint(index: 0, flags: 0, offset: offset)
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

    // MARK: - Property 2a: Zero-Origin Mouse CP Preservation

    /// For origin=(0,0,0), mouse=(0.5,0.5), screen=1920×1080:
    /// centeredMouse = (960-960, 540-540, 0) = (0, 0, 0)
    /// subtract (0, -0, 0) = (0, 0, 0)
    /// Result: (0, 0, 0)
    func test_zeroOrigin_centerMouse_producesZero() {
        let sim = makeSimulator(origin: .zero)

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 0, accuracy: 0.001,
            "Zero origin + center mouse → CP.x = 0")
        XCTAssertEqual(cp.position.y, 0, accuracy: 0.001,
            "Zero origin + center mouse → CP.y = 0")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Zero origin + center mouse → CP.z = 0")
    }

    /// For origin=(0,0,0), mouse=(0.25, 0.75), screen=1920×1080:
    /// centeredMouse = (480-960, 540-810, 0) = (-480, -270, 0)
    /// subtract (0, 0, 0) → Result: (-480, -270, 0)
    func test_zeroOrigin_offCenterMouse_producesCenteredMouseCoords() {
        let sim = makeSimulator(origin: .zero)

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.25, 0.75),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, -480, accuracy: 0.001,
            "Zero origin, mouse=(0.25,0.75) → CP.x = 0.25*1920 - 960 = -480")
        XCTAssertEqual(cp.position.y, -270, accuracy: 0.001,
            "Zero origin, mouse=(0.25,0.75) → CP.y = 540 - 0.75*1080 = -270")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Zero origin → CP.z = 0")
    }

    /// For origin=(0,0,0), mouse=(0, 0) (top-left), screen=1920×1080:
    /// centeredMouse = (0-960, 540-0, 0) = (-960, 540, 0)
    /// subtract (0, 0, 0) → Result: (-960, 540, 0)
    func test_zeroOrigin_topLeftMouse_producesCenteredMouseCoords() {
        let sim = makeSimulator(origin: .zero)

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0, 0),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, -960, accuracy: 0.001,
            "Zero origin, mouse=(0,0) → CP.x = 0 - 960 = -960")
        XCTAssertEqual(cp.position.y, 540, accuracy: 0.001,
            "Zero origin, mouse=(0,0) → CP.y = 540 - 0 = 540")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Zero origin → CP.z = 0")
    }

    /// For origin=(0,0,0), mouse=(1, 1) (bottom-right), screen=1920×1080:
    /// centeredMouse = (1920-960, 540-1080, 0) = (960, -540, 0)
    /// subtract (0, 0, 0) → Result: (960, -540, 0)
    func test_zeroOrigin_bottomRightMouse_producesCenteredMouseCoords() {
        let sim = makeSimulator(origin: .zero)

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(1, 1),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 960, accuracy: 0.001,
            "Zero origin, mouse=(1,1) → CP.x = 1920 - 960 = 960")
        XCTAssertEqual(cp.position.y, -540, accuracy: 0.001,
            "Zero origin, mouse=(1,1) → CP.y = 540 - 1080 = -540")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Zero origin → CP.z = 0")
    }

    /// Different screen resolution: origin=(0,0,0), mouse=(0.5,0.5), screen=2560×1440.
    /// centeredMouse = (1280-1280, 720-720, 0) = (0, 0, 0)
    func test_zeroOrigin_centerMouse_differentResolution() {
        let sim = makeSimulator(origin: .zero)

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 2560,
            screenHeight: 1440
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 0, accuracy: 0.001,
            "Zero origin + center mouse on 2560×1440 → CP.x = 0")
        XCTAssertEqual(cp.position.y, 0, accuracy: 0.001,
            "Zero origin + center mouse on 2560×1440 → CP.y = 0")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Zero origin → CP.z = 0")
    }

    // MARK: - Property 2b: Non-Mouse CP Preservation

    /// Non-mouse-linked control points (flags=0) are skipped by the
    /// guard clause. Their position should remain at the initial value
    /// regardless of mouse position or origin.
    func test_nonMouseCP_positionUnchanged_afterUpdate() {
        let sim = makeNonMouseSimulator(origin: SIMD3<Float>(960, 540, 0))

        // Record initial position
        let initialPosition = sim.controlPoints[0].position

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, initialPosition.x, accuracy: 0.001,
            "Non-mouse CP position.x should be unchanged after updateControlPoints")
        XCTAssertEqual(cp.position.y, initialPosition.y, accuracy: 0.001,
            "Non-mouse CP position.y should be unchanged after updateControlPoints")
        XCTAssertEqual(cp.position.z, initialPosition.z, accuracy: 0.001,
            "Non-mouse CP position.z should be unchanged after updateControlPoints")
    }

    /// Non-mouse CP with zero origin: position stays at initial value.
    func test_nonMouseCP_zeroOrigin_positionUnchanged() {
        let sim = makeNonMouseSimulator(origin: .zero)

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.75, 0.25),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        // Non-mouse CP with flags=0 and no offset: position initialized to .zero
        // (local space, offset is nil → .zero)
        XCTAssertEqual(cp.position.x, 0, accuracy: 0.001,
            "Non-mouse CP with zero origin stays at (0,0,0)")
        XCTAssertEqual(cp.position.y, 0, accuracy: 0.001,
            "Non-mouse CP with zero origin stays at (0,0,0)")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Non-mouse CP with zero origin stays at (0,0,0)")
    }

    /// Non-mouse CP called multiple times: position never changes.
    func test_nonMouseCP_multipleUpdates_positionStable() {
        let sim = makeNonMouseSimulator(origin: SIMD3<Float>(100, 200, 50))

        let initialPosition = sim.controlPoints[0].position

        // Call updateControlPoints multiple times with different mouse positions
        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.1, 0.9),
            screenWidth: 1920,
            screenHeight: 1080
        )
        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.9, 0.1),
            screenWidth: 1920,
            screenHeight: 1080
        )
        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 2560,
            screenHeight: 1440
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, initialPosition.x, accuracy: 0.001,
            "Non-mouse CP position.x stable across multiple updates")
        XCTAssertEqual(cp.position.y, initialPosition.y, accuracy: 0.001,
            "Non-mouse CP position.y stable across multiple updates")
        XCTAssertEqual(cp.position.z, initialPosition.z, accuracy: 0.001,
            "Non-mouse CP position.z stable across multiple updates")
    }

    // MARK: - Property 2c: Offset Preservation with Zero Origin

    /// For origin=(0,0,0), offset=(50, -30, 0), mouse=(0.5, 0.5), screen=1920×1080:
    /// centeredMouse = (0, 0, 0)
    /// + offset = (50, -30, 0)
    /// - (0, 0, 0) = (50, -30, 0)
    func test_zeroOrigin_withOffset_offsetAppliedCorrectly() {
        let sim = makeSimulator(origin: .zero, offset: SIMD3<Float>(50, -30, 0))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, 50, accuracy: 0.001,
            "Zero origin + offset=(50,-30,0) + center mouse → CP.x = 50")
        XCTAssertEqual(cp.position.y, -30, accuracy: 0.001,
            "Zero origin + offset=(50,-30,0) + center mouse → CP.y = -30")
        XCTAssertEqual(cp.position.z, 0, accuracy: 0.001,
            "Zero origin + offset=(50,-30,0) → CP.z = 0")
    }

    /// For origin=(0,0,0), offset=(100, 200, 10), mouse=(0.25, 0.75), screen=1920×1080:
    /// centeredMouse = (-480, -270, 0)
    /// + offset = (100, 200, 10)
    /// - (0, 0, 0) = (-380, -70, 10)
    func test_zeroOrigin_withOffset_offCenterMouse() {
        let sim = makeSimulator(origin: .zero, offset: SIMD3<Float>(100, 200, 10))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.25, 0.75),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, -380, accuracy: 0.001,
            "Zero origin + offset=(100,200,10) + mouse=(0.25,0.75) → CP.x = -480+100 = -380")
        XCTAssertEqual(cp.position.y, -70, accuracy: 0.001,
            "Zero origin + offset=(100,200,10) + mouse=(0.25,0.75) → CP.y = -270+200 = -70")
        XCTAssertEqual(cp.position.z, 10, accuracy: 0.001,
            "Zero origin + offset=(100,200,10) → CP.z = 0+10 = 10")
    }

    /// Offset with negative values: origin=(0,0,0), offset=(-50, -100, -5), mouse=(0.5, 0.5).
    /// centeredMouse = (0, 0, 0)
    /// + offset = (-50, -100, -5)
    /// - (0, 0, 0) = (-50, -100, -5)
    func test_zeroOrigin_withNegativeOffset() {
        let sim = makeSimulator(origin: .zero, offset: SIMD3<Float>(-50, -100, -5))

        sim.updateControlPoints(
            mousePositionNormalized: SIMD2<Float>(0.5, 0.5),
            screenWidth: 1920,
            screenHeight: 1080
        )

        let cp = sim.controlPoints[0]
        XCTAssertEqual(cp.position.x, -50, accuracy: 0.001,
            "Zero origin + negative offset → CP.x = -50")
        XCTAssertEqual(cp.position.y, -100, accuracy: 0.001,
            "Zero origin + negative offset → CP.y = -100")
        XCTAssertEqual(cp.position.z, -5, accuracy: 0.001,
            "Zero origin + negative offset → CP.z = -5")
    }
}
