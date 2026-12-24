//
//  WESceneRoundTripTests.swift
//  WallpaperEngineMacTests
//
//  Tests for scene JSON data model: round-trip encoding/decoding,
//  and integration tests against real Workshop samples.
//
//  Validates: Property 4 (Requirement 3.3)
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class WESceneRoundTripTests: XCTestCase {

    // MARK: - P4: WEScene JSON round-trip

    /// Validates: Property 4 (Requirement 3.3)
    ///
    /// Decoding a scene JSON then re-encoding it should produce a
    /// value that decodes identically (structural equality).
    func test_property04_sceneRoundTrip() throws {
        let json = """
        {
            "camera": {
                "eye": "0.00000 0.00000 0.00000",
                "center": "0.00000 0.00000 -1.00000",
                "up": "0.00000 1.00000 0.00000"
            },
            "general": {
                "ambientcolor": "0.30000 0.30000 0.30000",
                "clearcolor": "0.70000 0.70000 0.70000",
                "clearenabled": true,
                "bloom": false,
                "nearz": 0.01,
                "farz": 10000.0,
                "fov": 50.0,
                "orthogonalprojection": { "width": 3840, "height": 2160 },
                "hdr": false,
                "zoom": 1.0
            },
            "objects": [
                {
                    "id": 16,
                    "name": "Splash",
                    "origin": "1920.00000 1080.00000 0.00000",
                    "size": "3840.00000 2160.00000",
                    "image": "models/Splash.json",
                    "castshadow": false
                }
            ],
            "version": 5
        }
        """
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        let scene = try decoder.decode(WEScene.self, from: data)

        // Verify parsed fields
        XCTAssertEqual(scene.camera.up.y, 1.0, accuracy: 0.001)
        XCTAssertEqual(scene.general.orthogonalprojection?.width, 3840)
        XCTAssertEqual(scene.general.orthogonalprojection?.height, 2160)
        XCTAssertEqual(scene.objects.count, 1)
        XCTAssertEqual(scene.objects[0].id, 16)
        XCTAssertEqual(scene.objects[0].name, "Splash")
        XCTAssertEqual(scene.objects[0].image, "models/Splash.json")
        XCTAssertEqual(scene.objects[0].size.x, 3840, accuracy: 0.01)
        XCTAssertEqual(scene.version, 5)

        // Round-trip: encode then decode again
        let encoder = JSONEncoder()
        let reEncoded = try encoder.encode(scene)
        let scene2 = try decoder.decode(WEScene.self, from: reEncoded)
        XCTAssertEqual(scene.camera.eye, scene2.camera.eye)
        XCTAssertEqual(scene.general.bloom, scene2.general.bloom)
        XCTAssertEqual(scene.objects.count, scene2.objects.count)
        XCTAssertEqual(scene.objects[0].id, scene2.objects[0].id)
        XCTAssertEqual(scene.objects[0].image, scene2.objects[0].image)
    }

    // MARK: - WESceneSettingValue round-trip

    func test_settingValue_roundTrip() throws {
        let json = """
        {"a": true, "b": 42, "c": 3.14, "d": "hello", "e": null, "f": [1, 2], "g": {"x": 1}}
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode([String: WESceneSettingValue].self, from: data)
        XCTAssertEqual(decoded["a"], .bool(true))
        XCTAssertEqual(decoded["b"], .int(42))
        XCTAssertEqual(decoded["e"], .null)

        let reEncoded = try JSONEncoder().encode(decoded)
        let decoded2 = try JSONDecoder().decode([String: WESceneSettingValue].self, from: reEncoded)
        XCTAssertEqual(decoded, decoded2)
    }

    // MARK: - WEModelDocument

    func test_modelDocument_decode() throws {
        let json = """
        {"autosize": true, "material": "materials/Splash.json", "passthrough": true, "puppet": "models/Splash_puppet.mdl"}
        """
        let model = try JSONDecoder().decode(WEModelDocument.self, from: Data(json.utf8))
        XCTAssertEqual(model.material, "materials/Splash.json")
        XCTAssertEqual(model.autosize, true)
        XCTAssertEqual(model.passthrough, true)
        XCTAssertEqual(model.puppet, "models/Splash_puppet.mdl")
    }

    // MARK: - WEMaterialDocument

    func test_materialDocument_decode() throws {
        let json = """
        {
            "passes": [{
                "blending": "translucent",
                "combos": {},
                "cullmode": "nocull",
                "depthtest": "disabled",
                "depthwrite": "disabled",
                "shader": "genericimage4",
                "textures": ["Splash"]
            }]
        }
        """
        let mat = try JSONDecoder().decode(WEMaterialDocument.self, from: Data(json.utf8))
        XCTAssertEqual(mat.passes.count, 1)
        XCTAssertEqual(mat.passes[0].shader, "genericimage4")
        XCTAssertEqual(mat.passes[0].textures, ["Splash"])
        XCTAssertEqual(mat.passes[0].blending, "translucent")
    }

    // MARK: - WEEffectDocument

    func test_effectDocument_decode() throws {
        let json = """
        {
            "version": 2,
            "replacementkey": "foliagesway",
            "name": "ui_editor_effect_foliage_sway_title",
            "group": "animate",
            "passes": [{"material": "materials/effects/foliagesway.json"}],
            "dependencies": ["materials/effects/foliagesway.json", "shaders/effects/foliagesway.frag"]
        }
        """
        let eff = try JSONDecoder().decode(WEEffectDocument.self, from: Data(json.utf8))
        XCTAssertEqual(eff.version, 2)
        XCTAssertEqual(eff.replacementkey, "foliagesway")
        XCTAssertEqual(eff.passes?.count, 1)
        XCTAssertEqual(eff.dependencies?.count, 2)
    }

    func test_effectFboDefaultsMissingScaleToOne() throws {
        let data = Data(#"{"name":"_rt_FullCompoBuffer1","format":"rgba_backbuffer"}"#.utf8)
        let fbo = try JSONDecoder().decode(WEEffectFbo.self, from: data)

        XCTAssertEqual(fbo.name, "_rt_FullCompoBuffer1")
        XCTAssertEqual(fbo.scale, 1)
        XCTAssertEqual(fbo.format, "rgba_backbuffer")
    }

    func test_objectPropertyScriptsSurviveDecodeAndRoundTrip() throws {
        let data = Data(#"""
        {
          "id": 220,
          "origin": {
            "script": "export function update(value) { return value; }",
            "scriptproperties": {
              "x": {"user":"position_x","value":42}
            },
            "value": "100 200 0"
          },
          "visible": {
            "script": "export function cursorClick(event) {}",
            "value": true
          }
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)
        XCTAssertEqual(object.origin, SIMD3<Float>(100, 200, 0))
        XCTAssertEqual(object.propertyScripts[.origin]?.initialValue, .string("100 200 0"))
        XCTAssertEqual(
            object.propertyScripts[.origin]?.scriptProperties["x"]?.userPropertyReference?.name,
            "position_x"
        )
        XCTAssertNotNil(object.propertyScripts[.visible])

        let roundTripped = try JSONDecoder().decode(
            WESceneObject.self,
            from: JSONEncoder().encode(object)
        )
        XCTAssertEqual(roundTripped, object)
    }

    func test_objectPropertyAnimationRetainsNamedSingleCurveAndSamplesIt() throws {
        let data = Data(#"""
        {
          "id": 339,
          "name": "character",
          "alpha": {
            "animation": {
              "c0": [
                {"frame":0,"value":1},
                {"frame":60,"value":0},
                {"frame":120,"value":1}
              ],
              "options": {
                "fps":30,
                "length":120,
                "mode":"single",
                "name":"947",
                "startpaused":true
              }
            },
            "value":1
          }
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)
        let animation = try XCTUnwrap(object.propertyAnimations[.alpha])

        XCTAssertEqual(object.alpha, 1)
        XCTAssertEqual(animation.name, "947")
        XCTAssertEqual(animation.mode, .single)
        XCTAssertEqual(animation.duration, 4, accuracy: 0.0001)
        XCTAssertTrue(animation.startPaused)
        XCTAssertFalse(animation.relative)
        XCTAssertEqual(animation.value(at: 2)?.resolvedDoubleValue, 0)

        let roundTripped = try JSONDecoder().decode(
            WESceneObject.self,
            from: JSONEncoder().encode(object)
        )
        XCTAssertEqual(roundTripped, object)
    }

    func test_startPausedPropertyAnimationUsesFrameZeroBeforePlayback() throws {
        let data = Data(#"""
        {
          "id": 727,
          "name": "character alternate",
          "alpha": {
            "animation": {
              "c0": [
                {"frame":0,"value":0},
                {"frame":60,"value":1},
                {"frame":120,"value":0}
              ],
              "options": {
                "fps":30,
                "length":120,
                "mode":"single",
                "name":"999",
                "startpaused":true
              }
            },
            "value":1
          }
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)
        let animation = try XCTUnwrap(object.propertyAnimations[.alpha])

        XCTAssertEqual(object.alpha, 1, "the envelope fallback remains preserved")
        XCTAssertEqual(
            animation.initialRuntimeValue.resolvedDoubleValue,
            0,
            "startpaused means active at frame zero, not inactive at the envelope fallback"
        )
        XCTAssertEqual(animation.value(at: 2)?.resolvedDoubleValue, 1)
    }

    func test_relativePropertyAnimationAddsCurveToEnvelopeBase() throws {
        let data = Data(#"""
        {
          "id": 164,
          "origin": {
            "animation": {
              "c0": [{"frame":0,"value":0}],
              "c1": [{"frame":0,"value":-209.93591}],
              "c2": [{"frame":0,"value":0}],
              "options": {
                "fps":60,
                "length":120,
                "mode":"single",
                "name":"Clock Up",
                "startpaused":true
              },
              "relative":true
            },
            "value":"5 5 0"
          }
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)
        let animation = try XCTUnwrap(object.propertyAnimations[.origin])
        let initial = try XCTUnwrap(
            animation.initialRuntimeValue.resolvedVector3Value
        )

        XCTAssertTrue(animation.relative)
        XCTAssertEqual(animation.initialRuntimeValue, .array([
            .double(5), .double(-204.93591), .double(0),
        ]))
        XCTAssertEqual(initial.x, 5, accuracy: 0.0001)
        XCTAssertEqual(initial.y, -204.93591, accuracy: 0.0001)
        XCTAssertEqual(initial.z, 0, accuracy: 0.0001)
    }

    // MARK: - Integration: real Workshop samples

    /// Decodes scene.json from all 3 test wallpapers via WEPackageReader.
    func test_integration_realSamples() throws {
        let sampleDir = TestEnvironment.path("OWE_SCENES", "")
        let fm = FileManager.default
        guard fm.fileExists(atPath: sampleDir) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }

        let decoder = JSONDecoder()

        for sid in ["3506891460", "3563908623", "3660265917"] {
            let pkgPath = "\(sampleDir)/\(sid)/scene.pkg"
            guard fm.fileExists(atPath: pkgPath) else { continue }
            let reader = try WEPackageReader(url: URL(fileURLWithPath: pkgPath))

            // scene.json
            guard reader.contains("scene.json") else {
                XCTFail("\(sid): missing scene.json")
                continue
            }
            let sceneData = try reader.read("scene.json")
            let scene = try decoder.decode(WEScene.self, from: sceneData)
            XCTAssertGreaterThan(scene.objects.count, 0, "\(sid): no objects")
            XCTAssertNotNil(scene.general.orthogonalprojection, "\(sid): no ortho")

            // model JSON for first image object
            if let firstImage = scene.objects.first(where: { $0.image != nil }) {
                let modelPath = firstImage.image!
                guard reader.contains(modelPath) else { continue }
                let modelData = try reader.read(modelPath)
                let model = try decoder.decode(WEModelDocument.self, from: modelData)
                XCTAssertFalse(model.material.isEmpty, "\(sid): empty material path")

                // material JSON
                guard reader.contains(model.material) else { continue }
                let matData = try reader.read(model.material)
                let mat = try decoder.decode(WEMaterialDocument.self, from: matData)
                XCTAssertGreaterThan(mat.passes.count, 0, "\(sid): no material passes")
                XCTAssertFalse(mat.passes[0].shader.isEmpty, "\(sid): empty shader")
            }
        }
    }

    // MARK: - Object with effects

    func test_objectWithEffects_decode() throws {
        let json = """
        {
            "id": 16,
            "name": "Splash",
            "origin": "1920.00000 1080.00000 0.00000",
            "size": "3840.00000 2160.00000",
            "image": "models/Splash.json",
            "castshadow": false,
            "effects": [{
                "id": 75,
                "file": "effects/foliagesway/effect.json",
                "visible": true,
                "passes": [{
                    "id": 76,
                    "textures": [null, "masks/foliagesway_mask", null],
                    "usertextures": [null, "background"],
                    "constantshadervalues": {"strength": 0.4, "scale": 0.05}
                }]
            }]
        }
        """
        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))
        XCTAssertEqual(obj.effects?.count, 1)
        XCTAssertEqual(obj.effects?[0].id, 75)
        XCTAssertEqual(obj.effects?[0].file, "effects/foliagesway/effect.json")
        XCTAssertEqual(obj.effects?[0].passes?.count, 1)
        XCTAssertEqual(obj.effects?[0].passes?[0].textures?.count, 3)
        XCTAssertEqual(obj.effects?[0].passes?[0].usertextures?.count, 2)
        XCTAssertEqual(obj.effects?[0].passes?[0].usertextures?[1], .string("background"))
    }

    // MARK: - Object with complex visible (script)

    func test_objectWithScriptVisible_decodesAsTrue() throws {
        let json = """
        {
            "id": 21,
            "name": "bar",
            "origin": "1920.00000 1080.00000 0.00000",
            "visible": {
                "script": "use strict;",
                "value": true
            }
        }
        """
        let obj = try JSONDecoder().decode(WESceneObject.self, from: Data(json.utf8))
        XCTAssertEqual(obj.visible, true)
    }

    func test_directTransformUserBindingPreservesEnvelopeAndBroadcastsSlider() throws {
        let json = """
        {
            "id": 22,
            "origin": "100.00000 200.00000 0.00000",
            "scale": {"user":"componentSize","value":"0.75000 0.75000 0.75000"}
        }
        """

        let decoder = JSONDecoder()
        let object = try decoder.decode(WESceneObject.self, from: Data(json.utf8))
        let setting = try XCTUnwrap(object.propertyUserSettings[.scale])
        XCTAssertEqual(setting.userPropertyReference?.name, "componentSize")
        XCTAssertEqual(object.scale, SIMD3<Float>(repeating: 0.75))

        let resolved = setting
            .resolvingUserProperties(["componentSize": .double(1.25)])
            .resolvedVector3Value
        XCTAssertEqual(resolved, SIMD3<Float>(repeating: 1.25))

        let encoded = try JSONEncoder().encode(object)
        let roundTripped = try decoder.decode(WESceneObject.self, from: encoded)
        XCTAssertEqual(roundTripped.propertyUserSettings[.scale], setting)
    }

    func test_scalarAndStringRuntimeCoercionsCoverParallaxAndText() {
        XCTAssertEqual(
            WESceneSettingValue.double(0.4).resolvedVector2Value,
            SIMD2<Float>(repeating: 0.4)
        )
        XCTAssertEqual(
            WESceneSettingValue.string("0.2 0.8").resolvedVector2Value,
            SIMD2<Float>(0.2, 0.8)
        )
        XCTAssertEqual(WESceneSettingValue.int(42).resolvedStringValue, "42")
    }
}
