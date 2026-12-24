import XCTest
import WallpaperEngineMacSourcesUnderTest

/// Exercise the serialized blend modes separately from GPU composition.
final class BlendModeInjection_BugConditionTests: XCTestCase {
    private func check(_ mode: Int?) throws {
        var layer: [String: Any] = [
            "id": 41, "name": "Light", "image": "models/light.json",
            "color": "1 0.375 0.875", "alpha": 0.25
        ]
        layer["colorBlendMode"] = mode
        let data = try JSONSerialization.data(withJSONObject: layer)
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
        XCTAssertEqual(decoded.id, 41)
        XCTAssertEqual(decoded.colorBlendMode, mode ?? 0)
        XCTAssertEqual(decoded.color.x, 1, accuracy: 0.001)
        XCTAssertEqual(decoded.color.y, 0.375, accuracy: 0.001)
        XCTAssertEqual(decoded.color.z, 0.875, accuracy: 0.001)
        XCTAssertEqual(decoded.alpha, 0.25, accuracy: 0.001)
        let encoded = try JSONEncoder().encode(decoded)
        let copy = try JSONDecoder().decode(WESceneObject.self, from: encoded)
        XCTAssertEqual(copy.colorBlendMode, decoded.colorBlendMode)
    }

    func testAdditive() throws { try check(31) }
    func testDarken() throws { try check(1) }
    func testSubtract() throws { try check(4) }
    func testLighten() throws { try check(6) }
    func testZero() throws { try check(0) }
    func testMissingMode() throws { try check(nil) }
    func testRemainingModes() throws {
        for mode in 2...30 where mode != 4 && mode != 6 { try check(mode) }
    }
}
