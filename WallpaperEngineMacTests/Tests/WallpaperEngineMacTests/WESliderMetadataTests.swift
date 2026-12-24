import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WESliderMetadataTests: XCTestCase {
    func testParserRetainsStepAndPrecision() throws {
        let data = Data(#"""
        {
          "general": {
            "properties": {
              "radius": {
                "type": "slider",
                "text": "Radius",
                "value": 0.78,
                "min": 0,
                "max": 2,
                "step": 0.01,
                "precision": 3
              }
            }
          }
        }
        """#.utf8)

        let descriptor = try XCTUnwrap(
            WEPropertyParser.parse(projectData: data).first
        )
        XCTAssertEqual(descriptor.sliderStep, 0.01)
        XCTAssertEqual(descriptor.sliderPrecision, 3)
    }

    func testNormalizationSnapsToAuthoredStepFromMinimum() {
        let descriptor = WEPropertyDescriptor(
            id: "offset",
            type: .slider,
            text: "Offset",
            order: nil,
            defaultValue: .float(0),
            sliderMin: -1,
            sliderMax: 1,
            sliderStep: 0.001,
            sliderPrecision: 4
        )

        XCTAssertEqual(
            WEPropertyStore.normalize(
                value: .float(0.12349),
                descriptor: descriptor
            ),
            .float(0.123)
        )
    }
}
