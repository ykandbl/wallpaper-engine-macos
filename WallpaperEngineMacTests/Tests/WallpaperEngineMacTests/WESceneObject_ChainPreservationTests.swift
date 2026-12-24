
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest
import simd

final class WESceneObject_ChainPreservationTests: XCTestCase {

    // MARK: - Generators (mirrors predecessor spec's integerOrigin3Gen pattern)

    /// SIMD3<Float> with components in {-1000, -999, ..., 1000}. Integer
    /// values survive WEVectorParser.formatVec3's %.5f roundtrip exactly.
    private static let integerOrigin3Gen: Gen<SIMD3<Float>> = Gen { rng in
        SIMD3<Float>(
            Float(Int.random(in: -1000...1000, using: &rng)),
            Float(Int.random(in: -1000...1000, using: &rng)),
            Float(Int.random(in: -1000...1000, using: &rng))
        )
    }

    /// SIMD3<Float> with non-zero integer components (avoids degenerate
    /// scale=0 case which would make the test trivially pass).
    private static let integerScale3Gen: Gen<SIMD3<Float>> = Gen { rng in
        // Sample {1, 2, 3, ..., 10} positive integers — common WE scales.
        SIMD3<Float>(
            Float(Int.random(in: 1...10, using: &rng)),
            Float(Int.random(in: 1...10, using: &rng)),
            Float(Int.random(in: 1...10, using: &rng))
        )
    }

    private static let integerAngles3Gen: Gen<SIMD3<Float>> = Gen { rng in
        SIMD3<Float>(
            Float(Int.random(in: -360...360, using: &rng)),
            Float(Int.random(in: -360...360, using: &rng)),
            Float(Int.random(in: -360...360, using: &rng))
        )
    }

    private static let integerSize2Gen: Gen<SIMD2<Float>> = Gen { rng in
        SIMD2<Float>(
            Float(Int.random(in: 0...4096, using: &rng)),
            Float(Int.random(in: 0...4096, using: &rng))
        )
    }

    /// Random WESceneObject with integer-valued vectors, optional fields
    /// kept simple. parent=nil by default; tests set it explicitly when
    /// chain semantics are exercised.
    private static func makeObjectGen(
        idRange: ClosedRange<Int> = 1...10000,
        parent: Int? = nil,
        isImage: Bool = true
    ) -> Gen<WESceneObject> {
        Gen<WESceneObject> { rng in
            let id = Int.random(in: idRange, using: &rng)
            let nameLen = Int.random(in: 0...12, using: &rng)
            var name: String? = nil
            if nameLen > 0 {
                let chars = Array("abcdefghijklmnop")
                var s = ""
                s.reserveCapacity(nameLen)
                for _ in 0..<nameLen {
                    s.append(chars[Int.random(in: 0..<chars.count, using: &rng)])
                }
                name = s
            }
            return WESceneObject(
                id: id,
                name: name,
                origin: integerOrigin3Gen.run(&rng),
                scale: integerScale3Gen.run(&rng),
                angles: integerAngles3Gen.run(&rng),
                size: integerSize2Gen.run(&rng),
                visible: Bool.random(using: &rng),
                alpha: Float(Int.random(in: 0...100, using: &rng)) / 100.0,
                image: isImage ? "materials/test.json" : nil,
                particle: isImage ? nil : "particles/test.json",
                sound: nil,
                effects: nil,
                castshadow: false,
                clampuvs: false,
                disablepropagation: false,
                locktransforms: false,
                solid: false,
                parent: parent
            )
        }
    }

    private static func modelMatrix(for object: WESceneObject) -> simd_float4x4 {
        let translate = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(object.origin.x, object.origin.y, object.origin.z, 1)
        ))
        let scale = simd_float4x4(
            diagonal: SIMD4<Float>(
                object.scale.x,
                object.scale.y,
                object.scale.z,
                1
            )
        )
        let cz = cos(object.angles.z), sz = sin(object.angles.z)
        let cy = cos(object.angles.y), sy = sin(object.angles.y)
        let cx = cos(object.angles.x), sx = sin(object.angles.x)
        let rotationZ = simd_float4x4(columns: (
            SIMD4<Float>(cz, sz, 0, 0),
            SIMD4<Float>(-sz, cz, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        let rotationY = simd_float4x4(columns: (
            SIMD4<Float>(cy, 0, -sy, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(sy, 0, cy, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        let rotationX = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, cx, sx, 0),
            SIMD4<Float>(0, -sx, cx, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        return translate * rotationZ * rotationY * rotationX * scale
    }


    func test_P12_singleObjectNoParent_codableRoundTrips() {
        forAllXCT(Self.makeObjectGen(), iterations: 200) { obj in
            let data = try JSONEncoder().encode(obj)
            let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
            XCTAssertEqual(obj, decoded, "WESceneObject round-trip must be byte-identical")
        }
    }

    /// Round-trip of a single WESceneObject WITH parent set — chain root
    /// or chain child case.
    func test_P12_singleObjectWithParent_codableRoundTrips() {
        let gen = Gen<WESceneObject> { rng in
            let parentId = Int.random(in: 1...10000, using: &rng)
            return Self.makeObjectGen(parent: parentId).run(&rng)
        }
        forAllXCT(gen, iterations: 200) { obj in
            let data = try JSONEncoder().encode(obj)
            let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
            XCTAssertEqual(obj, decoded, "WESceneObject(parent=\(obj.parent ?? -1)) round-trip must be byte-identical")
            XCTAssertEqual(decoded.parent, obj.parent, "parent field preserved")
        }
    }

    /// Round-trip of a non-image type (particle) — Property 13 territory
    /// but easiest to exercise here.
    func test_P12_nonImageType_codableRoundTrips() {
        forAllXCT(Self.makeObjectGen(isImage: false), iterations: 200) { obj in
            let data = try JSONEncoder().encode(obj)
            let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
            XCTAssertEqual(obj, decoded, "non-image WESceneObject round-trip must be byte-identical")
            XCTAssertNil(decoded.image)
            XCTAssertNotNil(decoded.particle)
        }
    }
}

// MARK: - SceneObjectParentResolver baseline (Property 11)

extension WESceneObject_ChainPreservationTests {


    func test_P11_noParent_resolveByteIdentical() {
        let listGen = Gen<[WESceneObject]>.array(
            of: Self.makeObjectGen(parent: nil),
            length: 1...20
        )
        forAllXCT(listGen, iterations: 200) { objs in
            let result = SceneObjectParentResolver.resolve(objects: objs)
            XCTAssertEqual(result.warnings.count, 0, "no-parent input must produce 0 warnings")
            XCTAssertEqual(result.objects.count, objs.count)
            for (i, obj) in objs.enumerated() {
                XCTAssertEqual(result.objects[i], obj,
                               "no-parent object[\(i)] (id=\(obj.id)) must be byte-identical")
            }
        }
    }

    /// Single-layer parent chain (depth=1): child.worldOrigin is the
    /// parent's affine transform applied to child.origin; child.worldScale =
    /// child.scale * parent.scale. Scale accumulation shipped in
    /// scene-parent-scale-accumulation-fix; this preservation test tracks
    /// the current contract instead of the pre-fix origin-only baseline.
    func test_P11_singleLayerChain_accumulatesOriginAndScale() {
        struct ChainPair {
            let parent: WESceneObject
            let child: WESceneObject
        }
        let pairGen = Gen<ChainPair> { rng in
            let parent = Self.makeObjectGen(idRange: 1...100).run(&rng)
            let child = Self.makeObjectGen(idRange: 101...200, parent: parent.id).run(&rng)
            return ChainPair(parent: parent, child: child)
        }
        forAllXCT(pairGen, iterations: 200) { pair in
            let input = [pair.parent, pair.child]
            let result = SceneObjectParentResolver.resolve(objects: input)
            XCTAssertEqual(result.objects.count, 2)
            // Parent unchanged (parent has no parent of its own).
            XCTAssertEqual(result.objects[0], pair.parent,
                           "parent must be byte-identical (no own parent)")
            // Child translation is transformed by the parent's complete local
            // transform before the parent's origin is added.
            let parentMatrix = Self.modelMatrix(for: pair.parent)
            let expectedPoint = parentMatrix * SIMD4<Float>(
                pair.child.origin.x,
                pair.child.origin.y,
                pair.child.origin.z,
                1
            )
            let expectedChildOrigin = SIMD3<Float>(
                expectedPoint.x,
                expectedPoint.y,
                expectedPoint.z
            )
            let expectedChildScale = pair.child.scale * pair.parent.scale
            XCTAssertEqual(result.objects[1].origin, expectedChildOrigin,
                           "child.origin must be transformed by parent")
            XCTAssertEqual(result.objects[1].scale, expectedChildScale,
                           "child.scale must be child.scale * parent.scale")
            XCTAssertEqual(
                result.objects[1].angles,
                pair.child.angles + pair.parent.angles,
                "flattened child angles must include the parent"
            )
            XCTAssertEqual(result.objects[1].size, pair.child.size,
                           "child.size must be byte-identical to input")
            XCTAssertEqual(result.objects[1].visible, pair.child.visible,
                           "child.visible must be byte-identical to input")
            XCTAssertEqual(result.objects[1].alpha, pair.child.alpha,
                           "child.alpha must be byte-identical to input")
            XCTAssertEqual(result.objects[1].image, pair.child.image,
                           "child.image must be byte-identical to input")
            XCTAssertEqual(result.objects[1].parent, pair.child.parent,
                           "child.parent reference preserved")
        }
    }

    func test_P11_multiLayerChain_originAccumulates() {
        let root = WESceneObject(id: 100, origin: SIMD3<Float>(10, 20, 30), image: "m.json")
        let mid = WESceneObject(id: 200, origin: SIMD3<Float>(1, 2, 3),
                                image: "m.json", parent: 100)
        let leaf = WESceneObject(id: 300, origin: SIMD3<Float>(100, 200, 300),
                                 image: "m.json", parent: 200)
        let result = SceneObjectParentResolver.resolve(objects: [root, mid, leaf])
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(result.objects[0].origin, SIMD3<Float>(10, 20, 30),
                       "root.origin unchanged")
        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(11, 22, 33),
                       "mid.origin = mid.origin + root.origin")
        XCTAssertEqual(result.objects[2].origin, SIMD3<Float>(111, 222, 333),
                       "leaf.origin = leaf.origin + mid.origin + root.origin (recursive)")
    }

    /// Cycle detection: self-reference triggers warning + origin fallback.
    func test_P11_cycleDetection_selfReference() {
        let cyc = WESceneObject(id: 1, origin: SIMD3<Float>(5, 5, 5),
                                image: "m.json", parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [cyc])
        XCTAssertEqual(result.warnings.count, 1)
        if case .selfReference(let id, _) = result.warnings[0] {
            XCTAssertEqual(id, 1)
        } else {
            XCTFail("expected selfReference warning, got \(result.warnings[0])")
        }
        XCTAssertEqual(result.objects[0].origin, SIMD3<Float>(5, 5, 5),
                       "self-reference falls back to original origin")
    }

    /// Cycle detection: 2-node cycle (a→b→a).
    func test_P11_cycleDetection_twoNodeCycle() {
        let a = WESceneObject(id: 1, origin: SIMD3<Float>(1, 0, 0),
                              image: "m.json", parent: 2)
        let b = WESceneObject(id: 2, origin: SIMD3<Float>(0, 1, 0),
                              image: "m.json", parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [a, b])
        XCTAssertEqual(result.warnings.count, 2, "both objects emit cycle warning")
        // Both fall back to original origin (cycle complete fallback).
        XCTAssertEqual(result.objects[0].origin, a.origin,
                       "cycle a: fallback to original")
        XCTAssertEqual(result.objects[1].origin, b.origin,
                       "cycle b: fallback to original")
    }

    /// A sound ancestor terminates the visual transform chain.
    func test_P11_soundAncestor_terminatesChain() {
        let soundParent = WESceneObject(
            id: 100,
            origin: SIMD3<Float>(50, 50, 0),
            image: nil,
            sound: ["s.mp3"]
        )
        let imageChild = WESceneObject(
            id: 200,
            origin: SIMD3<Float>(10, 20, 30),
            image: "m.json",
            parent: 100
        )
        let result = SceneObjectParentResolver.resolve(objects: [soundParent, imageChild])
        XCTAssertEqual(result.warnings.count, 1)
        if case .parentNotImage(let id, let pid) = result.warnings[0] {
            XCTAssertEqual(id, 200)
            XCTAssertEqual(pid, 100)
        } else {
            XCTFail("expected parentNotImage warning, got \(result.warnings[0])")
        }
        // Non-image-parent on the FIRST ancestor: keep original origin.
        XCTAssertEqual(result.objects[1].origin, imageChild.origin,
                       "non-image first ancestor: child keeps original origin")
    }

    /// Missing parent terminates chain (parent id not in scene).
    func test_P11_missingParent_keepsOriginal() {
        let orphan = WESceneObject(
            id: 200,
            origin: SIMD3<Float>(10, 20, 30),
            image: "m.json",
            parent: 999  // not in scene
        )
        let result = SceneObjectParentResolver.resolve(objects: [orphan])
        XCTAssertEqual(result.warnings.count, 1)
        if case .parentNotFound(let id, _, let pid) = result.warnings[0] {
            XCTAssertEqual(id, 200)
            XCTAssertEqual(pid, 999)
        } else {
            XCTFail("expected parentNotFound warning, got \(result.warnings[0])")
        }
        XCTAssertEqual(result.objects[0].origin, orphan.origin,
                       "missing-parent: child keeps original origin")
    }


    /// Mixed list: some chain objects + some non-chain objects. Verify
    /// resolve() does not touch non-chain objects (parent==nil and not
    /// referenced by anyone — `isInChain == false`).
    func test_P9_nonChainObjectsUnaffected() {
        struct Mixed {
            let nonChain: [WESceneObject]
            let chainRoot: WESceneObject
            let chainChild: WESceneObject
        }
        let mixedGen = Gen<Mixed> { rng in
            // 1-5 non-chain objects (no parent, not referenced by chain).
            let nonChainCount = Int.random(in: 1...5, using: &rng)
            let nonChain = (0..<nonChainCount).map { i in
                Self.makeObjectGen(idRange: (1000 + i * 10)...(1000 + i * 10 + 5),
                                   parent: nil).run(&rng)
            }
            let root = Self.makeObjectGen(idRange: 1...100).run(&rng)
            let child = Self.makeObjectGen(idRange: 101...200,
                                            parent: root.id).run(&rng)
            return Mixed(nonChain: nonChain, chainRoot: root, chainChild: child)
        }
        forAllXCT(mixedGen, iterations: 200) { mixed in
            var input = mixed.nonChain
            input.append(mixed.chainRoot)
            input.append(mixed.chainChild)
            let result = SceneObjectParentResolver.resolve(objects: input)
            // Non-chain objects come first → indices 0..<nonChain.count.
            for (i, obj) in mixed.nonChain.enumerated() {
                XCTAssertEqual(result.objects[i], obj,
                               "non-chain object[\(i)] id=\(obj.id) must be byte-identical")
            }
        }
    }
}
