import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class AudioUniformValueParsingTests: XCTestCase {
    func testCommaSeparatedAudioBarBoundsKeepBothComponents() {
        XCTAssertEqual(
            WESceneSettingValue.parseFloatComponents("0.0, 1.0"),
            [0.0, 1.0]
        )
    }

    func testWhitespaceSeparatedWorkshopVectorsArePreserved() {
        XCTAssertEqual(
            WESceneSettingValue.parseFloatComponents(" 0\t0.5\n1 "),
            [0.0, 0.5, 1.0]
        )
    }

    func testMalformedTokensDoNotShiftValidComponents() {
        XCTAssertEqual(
            WESceneSettingValue.parseFloatComponents("0, invalid, 0.45"),
            [0.0, 0.45]
        )
    }
}
