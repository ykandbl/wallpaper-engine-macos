import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneAuxiliaryScriptDecodeTests: XCTestCase {
    func testEffectAndConstantSettingScriptsRemainAvailable() throws {
        let data = Data(#"""
        {
          "id": 7,
          "name": "Layer",
          "maxwidth": {
            "script": "export function update(value){ return value + 1; }",
            "value": 1200
          },
          "effects": [{
            "id": 2,
            "visible": {
              "script": "export function update(value){ return thisLayer.visible; }",
              "value": false
            },
            "passes": [{
              "constantshadervalues": {
                "insideAlpha": {
                  "script": "export function update(value){ return new Vec2(1); }",
                  "scriptproperties": {"alpha": {"user": "opacity", "value": 0.5}},
                  "value": "0 0"
                }
              }
            }]
          }]
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)
        let effect = try XCTUnwrap(object.effects?.first)
        let constant = try XCTUnwrap(
            effect.passes?.first?.constantshadervalues?["insideAlpha"]
        )

        XCTAssertEqual(effect.visible, false)
        XCTAssertTrue(effect.visibleScript?.source.contains("thisLayer.visible") == true)
        XCTAssertEqual(effect.visibleScript?.initialValue, .bool(false))
        XCTAssertEqual(
            constant.scenePropertyScript?.initialValue,
            .string("0 0")
        )
        XCTAssertNotNil(object.extras["maxwidth"]?.scenePropertyScript)
    }
}
