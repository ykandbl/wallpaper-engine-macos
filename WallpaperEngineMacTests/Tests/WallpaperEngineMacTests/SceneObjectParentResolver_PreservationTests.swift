
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest
import simd

final class SceneObjectParentResolver_PreservationTests: XCTestCase {

    // MARK: - 2.A — WESceneObject Codable round-trip (preservation 3.5)

    func test_2A_codableRoundTrip_minimalImageObject() throws {
        let original = WESceneObject(
            id: 100,
            name: "test",
            origin: SIMD3<Float>(1920, 1080, 0),
            size: SIMD2<Float>(800, 600),
            image: "models/test.json"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.name, original.name)
        XCTAssertEqual(decoded.origin, original.origin)
        XCTAssertEqual(decoded.size, original.size)
        XCTAssertEqual(decoded.image, original.image)
    }

    func test_2A_codableRoundTrip_fullImageObject() throws {
        let original = WESceneObject(
            id: 469,
            name: "人物 躯干",
            origin: SIMD3<Float>(0, 0, 0),
            scale: SIMD3<Float>(1, 1, 1),
            angles: SIMD3<Float>(0, 0, 0),
            size: SIMD2<Float>(4200, 2500),
            visible: true,
            alpha: 1.0,
            image: "models/torso.json"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(decoded, original)
    }

    func test_2A_codableRoundTrip_particleObject() throws {
        let original = WESceneObject(
            id: 200,
            name: "petals",
            origin: SIMD3<Float>(0, 0, 0),
            size: SIMD2<Float>(0, 0),
            particle: "models/particle.json"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.particle, original.particle)
        XCTAssertNil(decoded.image)
    }

    // MARK: - 2.B — Equatable contract (preservation 3.5)

    func test_2B_equatableSameFieldsAreEqual() {
        let a = WESceneObject(
            id: 100, name: "a",
            origin: SIMD3<Float>(1, 2, 3),
            image: "models/a.json"
        )
        let b = WESceneObject(
            id: 100, name: "a",
            origin: SIMD3<Float>(1, 2, 3),
            image: "models/a.json"
        )
        XCTAssertEqual(a, b)
    }

    func test_2B_equatableDifferentOrigin_notEqual() {
        let a = WESceneObject(
            id: 100, origin: SIMD3<Float>(1, 2, 3),
            image: "models/a.json"
        )
        let b = WESceneObject(
            id: 100, origin: SIMD3<Float>(4, 5, 6),
            image: "models/a.json"
        )
        XCTAssertNotEqual(a, b)
    }

    func test_2B_equatableDifferentId_notEqual() {
        let a = WESceneObject(id: 100, image: "a.json")
        let b = WESceneObject(id: 101, image: "a.json")
        XCTAssertNotEqual(a, b)
    }

    // MARK: - 2.C — origin parsing (preservation 3.1, 3.4 — ObjPosDiag baseline)

    func test_2C_originStringDecode_3floatTuple() throws {
        let json = """
        {
            "id": 100,
            "origin": "1920.00000 1080.00000 0.00000",
            "image": "a.json"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)

        XCTAssertEqual(decoded.origin.x, 1920, accuracy: 0.0001)
        XCTAssertEqual(decoded.origin.y, 1080, accuracy: 0.0001)
        XCTAssertEqual(decoded.origin.z, 0, accuracy: 0.0001)
    }

    func test_2C_originStringDecode_zeroOrigin() throws {
        let json = """
        {
            "id": 477,
            "name": "头",
            "origin": "0.00000 0.00000 0.00000",
            "image": "models/head.json"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)

        XCTAssertEqual(decoded.origin, SIMD3<Float>(0, 0, 0))
    }

    // MARK: - 2.D — size / scale / angles parsing (preservation 3.5)

    func test_2D_sizeStringDecode() throws {
        let json = """
        {
            "id": 100,
            "size": "4200.00000 2500.00000",
            "image": "a.json"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)

        XCTAssertEqual(decoded.size, SIMD2<Float>(4200, 2500))
    }

    // MARK: - 2.E — image / particle / sound nil cases (preservation 3.5)

    func test_2E_imageObjectNoParticle() {
        let obj = WESceneObject(id: 1, image: "test.json")
        XCTAssertNotNil(obj.image)
        XCTAssertNil(obj.particle)
        XCTAssertNil(obj.sound)
    }

    func test_2E_particleObjectNoImage() {
        let obj = WESceneObject(id: 1, particle: "test.json")
        XCTAssertNil(obj.image)
        XCTAssertNotNil(obj.particle)
    }

    // MARK: - 2.G — extras dictionary (preservation 3.5)

    func test_2G_extrasPreserveUnknownKeys() throws {
        let json = """
        {
            "id": 100,
            "image": "a.json",
            "customKey1": "customValue1",
            "customKey2": 42
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)

        XCTAssertNotNil(decoded.extras["customKey1"])
        XCTAssertNotNil(decoded.extras["customKey2"])
    }

    // MARK: - 2.H — visible field (preservation 3.5)

    func test_2H_visibleTrueDefault() {
        let obj = WESceneObject(id: 1, image: "a.json")
        XCTAssertTrue(obj.visible)
    }

    func test_2H_visibleBoolDecode() throws {
        let json = """
        {
            "id": 1,
            "visible": false,
            "image": "a.json"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertFalse(decoded.visible)
    }

    func test_2H_visibleMissing_defaultsTrue() throws {
        let json = """
        {
            "id": 1,
            "image": "a.json"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertTrue(decoded.visible)
    }


    func test_P9_parentFieldRoundTrip_withParentValue() throws {
        let original = WESceneObject(
            id: 477,
            name: "头",
            origin: SIMD3<Float>(0, 0, 0),
            image: "models/head.json",
            parent: 469
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
        XCTAssertEqual(decoded.parent, 469)
        XCTAssertEqual(decoded, original)
    }

    func test_P9_parentFieldRoundTrip_nilOmittedFromJSON() throws {
        let original = WESceneObject(
            id: 100,
            origin: SIMD3<Float>(1920, 1080, 0),
            image: "a.json"
            // parent: nil (default)
        )
        let data = try JSONEncoder().encode(original)
        let jsonString = String(data: data, encoding: .utf8)!
        XCTAssertFalse(jsonString.contains("\"parent\""), "parent key should not appear in JSON when nil; got: \(jsonString)")

        let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
        XCTAssertNil(decoded.parent)
        XCTAssertEqual(decoded, original)
    }

    func test_P9_parentFieldDecodeFromJSON_intValue() throws {
        let json = """
        {
            "id": 477,
            "name": "头",
            "origin": "0.00000 0.00000 0.00000",
            "image": "models/head.json",
            "parent": 469
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertEqual(decoded.parent, 469)
    }

    func test_P9_parentFieldMissing_decodesAsNil() throws {
        let json = """
        {
            "id": 100,
            "image": "a.json"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertNil(decoded.parent)
    }

    func test_P9_parentFieldNonInt_fallbackToNil() throws {
        let json = """
        {
            "id": 100,
            "image": "a.json",
            "parent": "469"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertNil(decoded.parent, "string parent should fall back to nil")
    }

    func test_P9_parentFieldNotInExtras() throws {
        // CRITICAL: parent must be in knownKeys so it does NOT leak into
        // extras dictionary. Otherwise encode would double-write (once via
        // encodeIfPresent, once via dynamic ext.encode).
        let json = """
        {
            "id": 100,
            "image": "a.json",
            "parent": 469
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WESceneObject.self, from: json)
        XCTAssertNil(decoded.extras["parent"], "parent must not leak into extras")
        XCTAssertEqual(decoded.parent, 469)
    }
}
