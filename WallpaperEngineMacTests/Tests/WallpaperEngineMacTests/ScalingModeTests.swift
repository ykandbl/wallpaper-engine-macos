//
//  ScalingModeTests.swift
//  WallpaperEngineMacTests
//
//  Example-based tests for the `ScalingMode` enum. The cases / default
//  pair is small and discrete, so example tests are sufficient (the
//  property-test layer covers the larger geometry domain).
//
//  Validates: Requirements R5.1, R5.2
//

import XCTest
import WallpaperEngineMacSourcesUnderTest

final class ScalingModeTests: XCTestCase {

    /// Validates: Requirement R5.1 — exactly five scaling modes.
    func test_R5_1_scalingModeCount() {
        XCTAssertEqual(ScalingMode.allCases.count, 5)
    }

    /// Validates: Requirement R5.2 — default mode is `.fill`.
    func test_R5_2_defaultIsFill() {
        XCTAssertEqual(ScalingMode.default, .fill)
    }
}
