import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneOptimizationModeSettingsTests: XCTestCase {
    func testPixelExactModeRoundTrips() throws {
        let original = PowerControlSettings(sceneOptimizationMode: .pixelExact)

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PowerControlSettings.self, from: encoded)

        XCTAssertEqual(decoded.sceneOptimizationMode, .pixelExact)
    }

    func testLegacySettingsDefaultToEnergySavingMode() throws {
        let legacyJSON = Data(#"{"targetFPS":60,"renderQuality":"high"}"#.utf8)

        let decoded = try JSONDecoder().decode(PowerControlSettings.self, from: legacyJSON)

        XCTAssertEqual(decoded.sceneOptimizationMode, .energySaving)
    }
}
