import Foundation
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class DesktopOcclusionGeometryTests: XCTestCase {
    func testDesktopFocusImmediatelyResumesBeforeGeometrySettles() {
        let state = DesktopOcclusionGeometry.optimisticWindowState(
            currentVisibility: false,
            currentFullscreen: true,
            focusState: .appOrFinderFocused,
            appKitVisible: false
        )

        XCTAssertTrue(state.isWallpaperVisible)
        XCTAssertFalse(state.isOtherAppFullscreen)
    }

    func testOtherAppActivationNeverPausesAtTransitionEdge() {
        let state = DesktopOcclusionGeometry.optimisticWindowState(
            currentVisibility: true,
            currentFullscreen: false,
            focusState: .otherAppFocused,
            appKitVisible: false
        )

        XCTAssertTrue(state.isWallpaperVisible)
        XCTAssertFalse(state.isOtherAppFullscreen)
    }

    func testOtherAppActivationPreservesConfirmedHiddenState() {
        let state = DesktopOcclusionGeometry.optimisticWindowState(
            currentVisibility: false,
            currentFullscreen: true,
            focusState: .otherAppFocused,
            appKitVisible: false
        )

        XCTAssertFalse(state.isWallpaperVisible)
        XCTAssertTrue(state.isOtherAppFullscreen)
    }

    func testAppKitVisibleEdgeCanOnlyResume() {
        let state = DesktopOcclusionGeometry.optimisticWindowState(
            currentVisibility: false,
            currentFullscreen: false,
            focusState: .otherAppFocused,
            appKitVisible: true
        )

        XCTAssertTrue(state.isWallpaperVisible)
        XCTAssertFalse(state.isOtherAppFullscreen)
    }

    func testEmptyScreenListStaysVisibleDuringDisplayReconfiguration() {
        XCTAssertFalse(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [],
                windowRects: [CGRect(x: 0, y: 0, width: 1920, height: 1080)]
            )
        )
    }

    func testMaximizedWindowOccludesUsableDesktop() {
        let screen = CGRect(x: 0, y: 30, width: 1920, height: 962)

        XCTAssertEqual(
            DesktopOcclusionGeometry.coverageRatio(
                of: screen,
                by: [screen]
            ),
            1,
            accuracy: 0.000_001
        )
        XCTAssertTrue(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [screen],
                windowRects: [screen]
            )
        )
    }

    func testShowDesktopWindowMovedOffscreenExposesDesktop() {
        let screen = CGRect(x: 0, y: 30, width: 1920, height: 962)
        let movedWindow = CGRect(
            x: -1908,
            y: -81,
            width: 1920,
            height: 962
        )

        let coverage = DesktopOcclusionGeometry.coverageRatio(
            of: screen,
            by: [movedWindow]
        )
        XCTAssertLessThan(coverage, 0.01)
        XCTAssertFalse(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [screen],
                windowRects: [movedWindow]
            )
        )
    }

    func testTiledWindowsUseUnionCoverage() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = CGRect(x: 0, y: 0, width: 500, height: 800)
        let right = CGRect(x: 500, y: 0, width: 500, height: 800)

        XCTAssertEqual(
            DesktopOcclusionGeometry.coverageRatio(
                of: screen,
                by: [left, right]
            ),
            1,
            accuracy: 0.000_001
        )
        XCTAssertTrue(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [screen],
                windowRects: [left, right]
            )
        )
    }

    func testOverlappingWindowsDoNotDoubleCountCoverage() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        let first = CGRect(x: 0, y: 0, width: 60, height: 100)
        let second = CGRect(x: 40, y: 0, width: 40, height: 100)

        XCTAssertEqual(
            DesktopOcclusionGeometry.coverageRatio(
                of: screen,
                by: [first, second]
            ),
            0.8,
            accuracy: 0.000_001
        )
        XCTAssertFalse(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [screen],
                windowRects: [first, second]
            )
        )
    }

    func testEveryWallpaperScreenMustBeCovered() {
        let firstScreen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let secondScreen = CGRect(x: 1000, y: 0, width: 800, height: 600)

        XCTAssertFalse(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [firstScreen, secondScreen],
                windowRects: [firstScreen]
            )
        )
        XCTAssertTrue(
            DesktopOcclusionGeometry.isDesktopOccluded(
                screenRects: [firstScreen, secondScreen],
                windowRects: [firstScreen, secondScreen]
            )
        )
    }
}
