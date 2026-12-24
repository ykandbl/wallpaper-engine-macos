
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest
import simd

final class SceneObjectParentResolver_BugConditionTests: XCTestCase {

    // MARK: - Helpers

    private func imageObj(
        id: Int,
        origin: SIMD3<Float> = .zero,
        scale: SIMD3<Float> = .one,
        angles: SIMD3<Float> = .zero,
        parent: Int? = nil,
        name: String? = nil
    ) -> WESceneObject {
        WESceneObject(
            id: id,
            name: name,
            origin: origin,
            scale: scale,
            angles: angles,
            image: "models/test_\(id).json",
            parent: parent
        )
    }

    private func nonImageObj(
        id: Int,
        origin: SIMD3<Float> = .zero,
        parent: Int? = nil
    ) -> WESceneObject {
        WESceneObject(
            id: id,
            origin: origin,
            particle: "particles/test_\(id).json",
            parent: parent
        )
    }

    private func soundObj(
        id: Int,
        origin: SIMD3<Float> = .zero,
        parent: Int? = nil
    ) -> WESceneObject {
        WESceneObject(
            id: id,
            origin: origin,
            sound: ["sounds/test_\(id).mp3"],
            parent: parent
        )
    }

    private func emptyTransformObj(
        id: Int,
        origin: SIMD3<Float> = .zero,
        scale: SIMD3<Float> = .one,
        parent: Int? = nil
    ) -> WESceneObject {
        WESceneObject(
            id: id,
            origin: origin,
            scale: scale,
            parent: parent
        )
    }

    private func textObj(
        id: Int,
        origin: SIMD3<Float> = .zero,
        scale: SIMD3<Float> = .one,
        angles: SIMD3<Float> = .zero,
        parent: Int? = nil,
        scripted: Bool = false
    ) -> WESceneObject {
        let textValue: WESceneSettingValue = scripted
            ? .object([
                "value": .string("03:33"),
                "script": .string("export function update() { return '03:34'; }")
            ])
            : .string("03:33")
        return WESceneObject(
            id: id,
            origin: origin,
            scale: scale,
            angles: angles,
            parent: parent,
            extras: ["text": textValue]
        )
    }

    // MARK: - Property 1 — Bug Condition: Recursive Multi-Layer Origin Accumulation

    func test_P1_chainLen1_singleParent() {
        // O.parent = P, no further chain
        let p = imageObj(id: 1, origin: SIMD3<Float>(100, 200, 0))
        let o = imageObj(id: 2, origin: SIMD3<Float>(10, 20, 0), parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [p, o])
        let resolvedO = result.objects.first(where: { $0.id == 2 })!
        XCTAssertEqual(resolvedO.origin, SIMD3<Float>(110, 220, 0))
        XCTAssertEqual(result.warnings, [])
    }

    func test_P1_chainLen2_grandparent() {
        let gp = imageObj(id: 512, origin: SIMD3<Float>(2003, 1088, 0)) // 发型2 (root)
        let p  = imageObj(id: 469, origin: SIMD3<Float>(0, 0, 0), parent: 512) // 躯干
        let o  = imageObj(id: 477, origin: SIMD3<Float>(0, 0, 0), parent: 469) // 头
        let result = SceneObjectParentResolver.resolve(objects: [gp, p, o])
        let resolvedO = result.objects.first(where: { $0.id == 477 })!
        // 头.world = 头.origin + 躯干.origin + 发型2.origin = (0,0,0) + (0,0,0) + (2003,1088,0)
        XCTAssertEqual(resolvedO.origin, SIMD3<Float>(2003, 1088, 0))
    }

    func test_P1_chainLen3_threeAncestors() {
        let root = imageObj(id: 1, origin: SIMD3<Float>(1000, 2000, 0))
        let l3   = imageObj(id: 2, origin: SIMD3<Float>(100, 200, 0), parent: 1)
        let l2   = imageObj(id: 3, origin: SIMD3<Float>(10, 20, 0), parent: 2)
        let o    = imageObj(id: 4, origin: SIMD3<Float>(1, 2, 0), parent: 3)
        let result = SceneObjectParentResolver.resolve(objects: [root, l3, l2, o])
        let resolvedO = result.objects.first(where: { $0.id == 4 })!
        XCTAssertEqual(resolvedO.origin, SIMD3<Float>(1111, 2222, 0))
    }

    func test_P1_chainLen5_deeplyNested() {
        let a = imageObj(id: 1, origin: SIMD3<Float>(10000, 0, 0))
        let b = imageObj(id: 2, origin: SIMD3<Float>(1000, 0, 0), parent: 1)
        let c = imageObj(id: 3, origin: SIMD3<Float>(100, 0, 0), parent: 2)
        let d = imageObj(id: 4, origin: SIMD3<Float>(10, 0, 0), parent: 3)
        let e = imageObj(id: 5, origin: SIMD3<Float>(1, 0, 0), parent: 4)
        let result = SceneObjectParentResolver.resolve(objects: [a, b, c, d, e])
        let resolvedE = result.objects.first(where: { $0.id == 5 })!
        XCTAssertEqual(resolvedE.origin, SIMD3<Float>(11111, 0, 0))
    }

    // MARK: - Property 2 — Preservation: No Side Effects on Non-Bug Inputs

    func test_P2_noParentObjectUntouched() {
        let o = imageObj(id: 1, origin: SIMD3<Float>(500, 600, 0))
        let result = SceneObjectParentResolver.resolve(objects: [o])
        XCTAssertEqual(result.objects, [o])
        XCTAssertEqual(result.warnings, [])
    }

    func test_P2_mixedInputsByteIdenticalForNonBug() {
        let plain = imageObj(id: 1, origin: SIMD3<Float>(100, 100, 0))
        let particle = nonImageObj(id: 2, origin: SIMD3<Float>(50, 50, 0))
        let withValidChain = imageObj(id: 3, origin: SIMD3<Float>(1, 2, 0), parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [plain, particle, withValidChain])

        // plain (no parent): byte-identical
        XCTAssertEqual(result.objects[0], plain)
        // particle (non-image, has no parent): byte-identical
        XCTAssertEqual(result.objects[1], particle)
        // withValidChain: origin updated only
        XCTAssertEqual(result.objects[2].origin, SIMD3<Float>(101, 102, 0))
        // All other fields of withValidChain byte-identical
        XCTAssertEqual(result.objects[2].id, withValidChain.id)
        XCTAssertEqual(result.objects[2].image, withValidChain.image)
        XCTAssertEqual(result.objects[2].parent, withValidChain.parent)
    }

    // MARK: - Property 3 — Multi-Layer (Grandparent INCLUDED)
    //
    // Already covered by Property 1 chainLen=2/3/5 cases. Add explicit
    // contrast assertion to ensure single-layer behavior is NOT used.

    func test_P3_chainLen2_grandparentIncluded() {
        let gp = imageObj(id: 1, origin: SIMD3<Float>(1000, 2000, 0))
        let p  = imageObj(id: 2, origin: SIMD3<Float>(0, 0, 0), parent: 1)
        let o  = imageObj(id: 3, origin: SIMD3<Float>(0, 0, 0), parent: 2)
        let result = SceneObjectParentResolver.resolve(objects: [gp, p, o])
        let resolvedO = result.objects.first(where: { $0.id == 3 })!

        // Must NOT be (0,0,0) + (0,0,0) = (0,0,0) — that would be single-layer broken behavior
        XCTAssertNotEqual(resolvedO.origin, SIMD3<Float>(0, 0, 0))
        // Should be (0,0,0) + (0,0,0) + (1000,2000,0) = (1000,2000,0) — grandparent included
        XCTAssertEqual(resolvedO.origin, SIMD3<Float>(1000, 2000, 0))
    }

    // MARK: - Property 4 — Self-Reference Fallback

    func test_P4_selfReferenceFallback() {
        let o = imageObj(id: 1, origin: SIMD3<Float>(500, 600, 0), parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [o])

        XCTAssertEqual(result.objects[0].origin, SIMD3<Float>(500, 600, 0))
        XCTAssertEqual(result.warnings, [.selfReference(id: 1, name: nil)])
    }

    // MARK: - Property 5 — Parent Not Found Fallback

    func test_P5_parentNotFoundFallback() {
        let o = imageObj(id: 1, origin: SIMD3<Float>(500, 600, 0), parent: 999)
        let result = SceneObjectParentResolver.resolve(objects: [o])

        XCTAssertEqual(result.objects[0].origin, SIMD3<Float>(500, 600, 0))
        XCTAssertEqual(result.warnings, [.parentNotFound(id: 1, name: nil, parentId: 999)])
    }

    // MARK: - Property 6 — Cycle Fallback (Two-Node)

    func test_P6_twoNodeCycle_bothFallback() {
        let a = imageObj(id: 1, origin: SIMD3<Float>(100, 100, 0), parent: 2)
        let b = imageObj(id: 2, origin: SIMD3<Float>(200, 200, 0), parent: 1)

        let start = Date()
        let result = SceneObjectParentResolver.resolve(objects: [a, b])
        let elapsed = Date().timeIntervalSince(start)

        // Both origins unchanged
        XCTAssertEqual(result.objects[0].origin, SIMD3<Float>(100, 100, 0))
        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(200, 200, 0))

        // Two cycleDetected warnings (one per object)
        XCTAssertEqual(result.warnings.count, 2)
        XCTAssertTrue(result.warnings.contains(.cycleDetected(id: 1)))
        XCTAssertTrue(result.warnings.contains(.cycleDetected(id: 2)))

        // Termination: must complete fast (no infinite loop)
        XCTAssertLessThan(elapsed, 0.1, "cycle detection took too long; suspect infinite loop")
    }

    // MARK: - Property 7 — Cycle Fallback (Multi-Node A→B→C→A)

    func test_P7_threeNodeCycle_allFallback() {
        let a = imageObj(id: 1, origin: SIMD3<Float>(10, 0, 0), parent: 2)
        let b = imageObj(id: 2, origin: SIMD3<Float>(20, 0, 0), parent: 3)
        let c = imageObj(id: 3, origin: SIMD3<Float>(30, 0, 0), parent: 1)

        let start = Date()
        let result = SceneObjectParentResolver.resolve(objects: [a, b, c])
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result.objects[0].origin, SIMD3<Float>(10, 0, 0))
        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(20, 0, 0))
        XCTAssertEqual(result.objects[2].origin, SIMD3<Float>(30, 0, 0))

        XCTAssertEqual(result.warnings.count, 3)
        XCTAssertLessThan(elapsed, 0.1)
    }

    // MARK: - Property 8 — Particle hierarchy

    func test_P8_particleWithParent_accumulatesTransform() {
        let p = imageObj(id: 1, origin: SIMD3<Float>(100, 200, 0))
        let particle = nonImageObj(id: 2, origin: SIMD3<Float>(50, 60, 0), parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [p, particle])

        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(150, 260, 0))
        XCTAssertEqual(result.warnings, [])
    }

    // MARK: - Property 10 — Order Preservation

    func test_P10_orderPreserved() {
        let objs = [
            imageObj(id: 100),
            imageObj(id: 50),
            imageObj(id: 200, parent: 100),
            imageObj(id: 75),
        ]
        let result = SceneObjectParentResolver.resolve(objects: objs)
        XCTAssertEqual(result.objects.map { $0.id }, [100, 50, 200, 75])
    }

    // MARK: - Property 11 — Identity on Pure-Preservation Input

    func test_P11_pureNoParentInputIsIdentity() {
        let objs = [
            imageObj(id: 1, origin: SIMD3<Float>(100, 100, 0)),
            imageObj(id: 2, origin: SIMD3<Float>(200, 200, 0)),
            nonImageObj(id: 3, origin: SIMD3<Float>(300, 300, 0)),
        ]
        let result = SceneObjectParentResolver.resolve(objects: objs)
        XCTAssertEqual(result.objects, objs)
        XCTAssertEqual(result.warnings, [])
    }

    func test_P11_emptyInputReturnsEmpty() {
        let result = SceneObjectParentResolver.resolve(objects: [])
        XCTAssertEqual(result.objects, [])
        XCTAssertEqual(result.warnings, [])
    }

    // MARK: - Property 12 — Unrelated fields stay byte-identical

    func test_P12_onlyOriginChanges() {
        let p = imageObj(id: 1, origin: SIMD3<Float>(100, 200, 0), name: "parent")
        let o = WESceneObject(
            id: 2,
            name: "child",
            origin: SIMD3<Float>(0, 0, 0),
            scale: SIMD3<Float>(2, 2, 2),
            angles: SIMD3<Float>(45, 0, 0),
            size: SIMD2<Float>(800, 600),
            visible: false,
            alpha: 0.5,
            image: "models/child.json",
            castshadow: true,
            clampuvs: true,
            parent: 1,
            extras: ["custom": .int(42)]
        )

        let result = SceneObjectParentResolver.resolve(objects: [p, o])
        let resolvedO = result.objects[1]

        // Origin updated
        XCTAssertEqual(resolvedO.origin, SIMD3<Float>(100, 200, 0))
        // Parent transform is translation-only, so all other fields remain
        // byte-identical.
        XCTAssertEqual(resolvedO.id, o.id)
        XCTAssertEqual(resolvedO.name, o.name)
        XCTAssertEqual(resolvedO.scale, o.scale)
        XCTAssertEqual(resolvedO.angles, o.angles)
        XCTAssertEqual(resolvedO.size, o.size)
        XCTAssertEqual(resolvedO.visible, o.visible)
        XCTAssertEqual(resolvedO.alpha, o.alpha)
        XCTAssertEqual(resolvedO.image, o.image)
        XCTAssertEqual(resolvedO.castshadow, o.castshadow)
        XCTAssertEqual(resolvedO.clampuvs, o.clampuvs)
        XCTAssertEqual(resolvedO.parent, o.parent)
        XCTAssertEqual(resolvedO.extras, o.extras)
    }

    // MARK: - Edge cases (design.md §8)

    func test_edge_parentIsNonImage_fallback() {
        let particle = soundObj(id: 1, origin: SIMD3<Float>(100, 100, 0))
        let o = imageObj(id: 2, origin: SIMD3<Float>(50, 50, 0), parent: 1)
        let result = SceneObjectParentResolver.resolve(objects: [particle, o])

        // Image with non-image parent: origin unchanged + warning
        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(50, 50, 0))
        XCTAssertEqual(result.warnings, [.parentNotImage(id: 2, parentId: 1)])
    }

    func test_emptyTransformParent_accumulatesOriginAndScale() {
        let group = emptyTransformObj(
            id: 398,
            origin: SIMD3<Float>(100, 200, 0),
            scale: SIMD3<Float>(2, 3, 1)
        )
        let child = imageObj(
            id: 63,
            origin: SIMD3<Float>(10, 20, 0),
            parent: 398,
            name: "character"
        )

        let result = SceneObjectParentResolver.resolve(objects: [group, child])

        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(120, 260, 0))
        XCTAssertEqual(result.objects[1].scale, SIMD3<Float>(2, 3, 1))
        XCTAssertEqual(result.warnings, [])
    }

    func test_parentScaleTransformsChildTranslation_3377869625HeadFixture() {
        let body = imageObj(
            id: 727,
            origin: SIMD3<Float>(2044.08130, 1222.26099, 0),
            scale: SIMD3<Float>(repeating: 0.47326),
            name: "人"
        )
        let head = imageObj(
            id: 65,
            origin: SIMD3<Float>(-175.67566, 1806.98486, 0),
            parent: 727,
            name: "头"
        )

        let result = SceneObjectParentResolver.resolve(objects: [body, head])
        let resolvedHead = result.objects[1]
        let matrix = try! XCTUnwrap(result.modelMatricesByID[65])

        XCTAssertEqual(resolvedHead.origin.x, 1960.94104, accuracy: 0.0002)
        XCTAssertEqual(resolvedHead.origin.y, 2077.43464, accuracy: 0.0002)
        XCTAssertEqual(matrix.columns.3.x, resolvedHead.origin.x, accuracy: 0.0001)
        XCTAssertEqual(matrix.columns.3.y, resolvedHead.origin.y, accuracy: 0.0001)
        XCTAssertEqual(resolvedHead.scale.x, 0.47326, accuracy: 0.00001)
        XCTAssertEqual(result.warnings, [])
    }

    func test_parentRotationAndScaleComposeAsAffineTransform() {
        let parent = imageObj(
            id: 1,
            origin: SIMD3<Float>(100, 200, 0),
            scale: SIMD3<Float>(2, 3, 1),
            angles: SIMD3<Float>(0, 0, .pi / 2)
        )
        let child = imageObj(
            id: 2,
            origin: SIMD3<Float>(10, 20, 0),
            scale: SIMD3<Float>(0.5, 0.25, 1),
            angles: SIMD3<Float>(0, 0, 0.1),
            parent: 1
        )

        let result = SceneObjectParentResolver.resolve(objects: [parent, child])
        let resolvedChild = result.objects[1]
        let matrix = try! XCTUnwrap(result.modelMatricesByID[2])

        // Parent applies S first: (10,20) -> (20,60), then Rz(+90):
        // (-60,20), then translation -> (40,220).
        XCTAssertEqual(resolvedChild.origin.x, 40, accuracy: 0.0001)
        XCTAssertEqual(resolvedChild.origin.y, 220, accuracy: 0.0001)
        XCTAssertEqual(matrix.columns.3.x, 40, accuracy: 0.0001)
        XCTAssertEqual(matrix.columns.3.y, 220, accuracy: 0.0001)
        XCTAssertEqual(resolvedChild.angles.z, .pi / 2 + 0.1, accuracy: 0.0001)
    }

    func test_runtimeGroupOverrideRecomposesDescendantWorldMatrix() {
        let group = emptyTransformObj(
            id: 1,
            origin: SIMD3<Float>(100, 200, 0),
            scale: SIMD3<Float>(2, 3, 1)
        )
        let child = imageObj(
            id: 2,
            origin: SIMD3<Float>(10, 20, 0),
            parent: 1
        )
        let overrides = [
            1: SceneObjectParentResolver.LocalTransform(
                origin: SIMD3<Float>(300, 400, 0),
                scale: SIMD3<Float>(4, 5, 1),
                angles: .zero
            )
        ]

        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [group, child],
            localTransformsByID: overrides
        )
        let childMatrix = try! XCTUnwrap(matrices[2])

        XCTAssertEqual(childMatrix.columns.3.x, 340, accuracy: 0.0001)
        XCTAssertEqual(childMatrix.columns.3.y, 500, accuracy: 0.0001)
        XCTAssertEqual(childMatrix.columns.0.x, 4, accuracy: 0.0001)
        XCTAssertEqual(childMatrix.columns.1.y, 5, accuracy: 0.0001)
    }

    func test_runtimeScriptOriginRemainsLocalToAuthoredParent() {
        let group = emptyTransformObj(
            id: 1,
            origin: SIMD3<Float>(2_408, 971, 0)
        )
        let scriptedComponent = emptyTransformObj(
            id: 2,
            origin: SIMD3<Float>(-488, 109, 0),
            parent: 1
        )
        let child = imageObj(
            id: 3,
            origin: SIMD3<Float>(20, 30, 0),
            parent: 2
        )
        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [group, scriptedComponent, child],
            localTransformsByID: [
                2: .init(
                    origin: SIMD3<Float>(-1_359, -719, 0),
                    scale: .one,
                    angles: .zero
                )
            ]
        )

        XCTAssertNil(matrices[2])
        XCTAssertEqual(matrices[3]?.columns.3.x, 1_069)
        XCTAssertEqual(matrices[3]?.columns.3.y, 282)
    }

    func test_runtimeLocalOriginStillComposesAllAncestors() {
        let root = emptyTransformObj(
            id: 1,
            origin: SIMD3<Float>(100, 200, 0)
        )
        let parent = emptyTransformObj(
            id: 2,
            origin: SIMD3<Float>(30, 40, 0),
            parent: 1
        )
        let child = imageObj(
            id: 3,
            origin: SIMD3<Float>(5, 6, 0),
            parent: 2
        )
        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [root, parent, child]
        )

        XCTAssertEqual(matrices[3]?.columns.3.x, 135)
        XCTAssertEqual(matrices[3]?.columns.3.y, 246)
    }

    func test_runtimePuppetAttachmentOffsetsChildBeforeParentAffineTransform() {
        let parent = WESceneObject(
            id: 1,
            origin: SIMD3<Float>(100, 200, 0),
            scale: SIMD3<Float>(2, 3, 1),
            angles: SIMD3<Float>(0, 0, .pi / 2),
            image: "models/parent.json"
        )
        let child = WESceneObject(
            id: 2,
            origin: SIMD3<Float>(10, 20, 0),
            image: "models/child.json",
            parent: 1,
            extras: ["attachment": .string("Attachment")]
        )

        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [parent, child],
            puppetAttachmentTranslationsByParentID: [
                1: ["Attachment": SIMD3<Float>(3, 4, 0)]
            ]
        )
        let childMatrix = try! XCTUnwrap(matrices[2])

        // Child local (10,20) + attachment (3,4), then parent S/R/T.
        XCTAssertEqual(childMatrix.columns.3.x, 28, accuracy: 0.0001)
        XCTAssertEqual(childMatrix.columns.3.y, 226, accuracy: 0.0001)
    }

    func test_runtimeTransformPlanMatchesLegacyDynamicResolution() {
        let root = emptyTransformObj(
            id: 1,
            origin: SIMD3<Float>(100, 200, 0),
            scale: SIMD3<Float>(2, 3, 1)
        )
        let child = WESceneObject(
            id: 2,
            origin: SIMD3<Float>(10, 20, 0),
            size: SIMD2<Float>(400, 200),
            image: "models/child.json",
            parent: 1,
            extras: [
                "alignment": .string("bottomleft"),
                "attachment": .string("Hand")
            ]
        )
        let objects = [root, child]
        let overrides = [
            1: SceneObjectParentResolver.LocalTransform(
                origin: SIMD3<Float>(300, 400, 0),
                scale: SIMD3<Float>(4, 5, 1),
                angles: SIMD3<Float>(0, 0, .pi / 4)
            ),
            2: SceneObjectParentResolver.LocalTransform(
                origin: SIMD3<Float>(30, 40, 0),
                scale: SIMD3<Float>(0.5, 0.75, 1),
                angles: SIMD3<Float>(0, 0, 0.2)
            )
        ]
        let attachments = [1: ["Hand": SIMD3<Float>(3, 4, 0)]]
        let legacy = SceneObjectParentResolver.resolveModelMatrices(
            objects: objects,
            localTransformsByID: overrides,
            puppetAttachmentTranslationsByParentID: attachments
        )
        let plan = SceneObjectParentResolver.makeRuntimeTransformPlan(
            objects: objects
        )
        let planned = SceneObjectParentResolver.resolveModelMatrices(
            plan: plan,
            localTransformsByIndex: objects.map {
                overrides[$0.id] ?? .init(object: $0)
            },
            puppetAttachmentTranslationsByParentID: attachments
        )

        XCTAssertEqual(plan.objectCount, objects.count)
        assertMatricesEqual(planned, legacy)
    }

    func test_runtimeTransformPlanMatchesMalformedChainFallbacks() {
        let missingParent = imageObj(id: 10, parent: 999)
        let cycleA = imageObj(
            id: 20,
            origin: SIMD3<Float>(10, 20, 0),
            parent: 21
        )
        let cycleB = imageObj(
            id: 21,
            origin: SIMD3<Float>(30, 40, 0),
            parent: 20
        )
        let soundParent = WESceneObject(id: 30, sound: ["audio/test.ogg"])
        let stoppedChild = imageObj(
            id: 31,
            origin: SIMD3<Float>(50, 60, 0),
            parent: 30
        )
        let objects = [
            missingParent, cycleA, cycleB, soundParent, stoppedChild
        ]
        let legacy = SceneObjectParentResolver.resolveModelMatrices(
            objects: objects
        )
        let plan = SceneObjectParentResolver.makeRuntimeTransformPlan(
            objects: objects
        )
        let planned = SceneObjectParentResolver.resolveModelMatrices(
            plan: plan,
            localTransformsByIndex: objects.map {
                .init(object: $0)
            }
        )

        assertMatricesEqual(planned, legacy)
    }

    func test_runtimeHierarchyPlanResolvesDynamicVisibilityAndParallax() {
        let root = emptyTransformObj(id: 1)
        let blockedParent = WESceneObject(
            id: 2,
            disablepropagation: true,
            parent: 1
        )
        let child = emptyTransformObj(id: 3, parent: 2)
        let plan = SceneObjectParentResolver.makeRuntimeHierarchyPlan(
            objects: [root, blockedParent, child]
        )

        let values = SceneObjectParentResolver.resolveRuntimeHierarchy(
            plan: plan,
            ownVisibilityByIndex: [true, false, true],
            localParallaxDepthByIndex: [
                SIMD2<Float>(1, 1),
                SIMD2<Float>(2, 2),
                SIMD2<Float>(3, 3),
            ]
        )

        XCTAssertEqual(plan.count, 3)
        XCTAssertEqual(
            values?.visibilityByID,
            [1: true, 2: false, 3: false]
        )
        XCTAssertEqual(
            values?.parallaxDepthByID,
            [
                1: SIMD2<Float>(1, 1),
                2: SIMD2<Float>(1, 1),
                3: SIMD2<Float>(3, 3),
            ]
        )
    }

    func test_runtimeHierarchyPlanMatchesMalformedAndDuplicateSemantics() {
        let missing = emptyTransformObj(id: 10, parent: 999)
        let cycleA = emptyTransformObj(id: 20, parent: 21)
        let cycleB = emptyTransformObj(id: 21, parent: 20)
        let duplicateFirst = emptyTransformObj(id: 30)
        let duplicateLast = emptyTransformObj(id: 30)
        let duplicateChild = emptyTransformObj(id: 31, parent: 30)
        let objects = [
            missing,
            cycleA,
            cycleB,
            duplicateFirst,
            duplicateLast,
            duplicateChild,
        ]
        let plan = SceneObjectParentResolver.makeRuntimeHierarchyPlan(
            objects: objects
        )

        let values = SceneObjectParentResolver.resolveRuntimeHierarchy(
            plan: plan,
            ownVisibilityByIndex: [false, false, true, false, true, true],
            localParallaxDepthByIndex: [
                SIMD2<Float>(10, 10),
                SIMD2<Float>(20, 20),
                SIMD2<Float>(21, 21),
                SIMD2<Float>(30, 30),
                SIMD2<Float>(35, 35),
                SIMD2<Float>(31, 31),
            ]
        )

        XCTAssertEqual(
            values?.visibilityByID,
            [10: false, 20: false, 21: true, 30: true, 31: true]
        )
        XCTAssertEqual(
            values?.parallaxDepthByID,
            [
                10: SIMD2<Float>(10, 10),
                20: SIMD2<Float>(21, 21),
                21: SIMD2<Float>(20, 20),
                30: SIMD2<Float>(35, 35),
                31: SIMD2<Float>(35, 35),
            ]
        )
    }

    func test_runtimeHierarchyPlanRejectsMismatchedDynamicInputs() {
        let plan = SceneObjectParentResolver.makeRuntimeHierarchyPlan(
            objects: [emptyTransformObj(id: 1)]
        )

        XCTAssertNil(SceneObjectParentResolver.resolveRuntimeHierarchy(
            plan: plan,
            ownVisibilityByIndex: [],
            localParallaxDepthByIndex: []
        ))
    }

    private func assertMatricesEqual(
        _ lhs: [Int: simd_float4x4],
        _ rhs: [Int: simd_float4x4],
        accuracy: Float = 0.000_001,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(lhs.keys.sorted(), rhs.keys.sorted(), file: file, line: line)
        for id in rhs.keys {
            guard let left = lhs[id], let right = rhs[id] else { continue }
            for column in 0..<4 {
                XCTAssertEqual(
                    left[column].x,
                    right[column].x,
                    accuracy: accuracy,
                    file: file,
                    line: line
                )
                XCTAssertEqual(left[column].y, right[column].y, accuracy: accuracy, file: file, line: line)
                XCTAssertEqual(left[column].z, right[column].z, accuracy: accuracy, file: file, line: line)
                XCTAssertEqual(left[column].w, right[column].w, accuracy: accuracy, file: file, line: line)
            }
        }
    }

    func test_runtimeCycleFallsBackToQueriedLocalTransform() {
        let a = imageObj(id: 1, origin: SIMD3<Float>(10, 20, 0), parent: 2)
        let b = imageObj(id: 2, origin: SIMD3<Float>(30, 40, 0), parent: 1)
        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [a, b],
            localTransformsByID: [
                1: .init(
                    origin: SIMD3<Float>(50, 60, 0),
                    scale: .one,
                    angles: .zero
                )
            ]
        )

        XCTAssertEqual(matrices[1]?.columns.3.x, 50)
        XCTAssertEqual(matrices[1]?.columns.3.y, 60)
        XCTAssertEqual(matrices[2]?.columns.3.x, 30)
        XCTAssertEqual(matrices[2]?.columns.3.y, 40)
    }

    func test_imageBottomLeftAlignmentConvertsAnchorToCenteredOrigin() {
        let image = WESceneObject(
            id: 1,
            origin: SIMD3<Float>(-63.45, -89.85, 0),
            size: SIMD2<Float>(4_000, 2_300),
            image: "models/image.json",
            extras: ["alignment": .string("bottomleft")]
        )

        let result = SceneObjectParentResolver.resolve(objects: [image])
        let matrix = try! XCTUnwrap(result.modelMatricesByID[1])

        XCTAssertEqual(matrix.columns.3.x, 1_936.55, accuracy: 0.001)
        XCTAssertEqual(matrix.columns.3.y, 1_060.15, accuracy: 0.001)
    }

    func test_imageTopRightAlignmentUsesBothAxesCaseInsensitively() {
        let origin = SceneObjectParentResolver.imageAlignedOrigin(
            origin: SIMD3<Float>(1_000, 900, 0),
            size: SIMD2<Float>(400, 200),
            alignment: "TopRight"
        )

        XCTAssertEqual(origin, SIMD3<Float>(800, 800, 0))
    }

    func test_imageAlignmentDoesNotAffectTextOrTransformGroups() {
        let text = WESceneObject(
            id: 1,
            origin: SIMD3<Float>(100, 200, 0),
            size: SIMD2<Float>(400, 200),
            extras: [
                "text": .string("03:33"),
                "alignment": .string("bottomleft")
            ]
        )
        let child = imageObj(id: 2, parent: 1)
        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [text, child]
        )

        XCTAssertEqual(matrices[1]?.columns.3.x, 100)
        XCTAssertEqual(matrices[1]?.columns.3.y, 200)
        XCTAssertEqual(matrices[2]?.columns.3.x, 100)
        XCTAssertEqual(matrices[2]?.columns.3.y, 200)
    }

    func test_runtimeImageOriginOverrideRetainsAuthoredAlignment() {
        let image = WESceneObject(
            id: 1,
            origin: .zero,
            size: SIMD2<Float>(400, 200),
            image: "models/image.json",
            extras: ["alignment": .string("bottomleft")]
        )
        let matrices = SceneObjectParentResolver.resolveModelMatrices(
            objects: [image],
            localTransformsByID: [
                1: .init(
                    origin: SIMD3<Float>(10, 20, 0),
                    scale: .one,
                    angles: .zero
                )
            ]
        )

        XCTAssertEqual(matrices[1]?.columns.3.x, 210)
        XCTAssertEqual(matrices[1]?.columns.3.y, 120)
    }

    func test_3655429099_characterGroup_usesRealParentCoordinates() {
        let characterGroup = emptyTransformObj(
            id: 398,
            origin: SIMD3<Float>(1832.12, 1027.80701, 0)
        )
        let mainCharacterLayer = imageObj(
            id: 63,
            origin: SIMD3<Float>(337.88, 230.69299, 0),
            parent: 398,
            name: "19主体"
        )

        let result = SceneObjectParentResolver.resolve(
            objects: [characterGroup, mainCharacterLayer]
        )

        XCTAssertEqual(result.objects[1].origin.x, 2170.0, accuracy: 0.001)
        XCTAssertEqual(result.objects[1].origin.y, 1258.5, accuracy: 0.001)
        XCTAssertEqual(result.objects[1].origin.z, 0.0, accuracy: 0.001)
        XCTAssertEqual(result.warnings, [])
    }

    // MARK: - Text renderables share the scene parent hierarchy

    func test_textObject_accumulatesMultiLayerGroupOriginAndScale() {
        let root = emptyTransformObj(
            id: 547,
            origin: SIMD3<Float>(1920, 1080, 0),
            scale: SIMD3<Float>(1.25, 0.8, 1)
        )
        let group = emptyTransformObj(
            id: 636,
            origin: SIMD3<Float>(20, -30, 0),
            scale: SIMD3<Float>(0.5, 2, 1),
            parent: 547
        )
        let localAngles = SIMD3<Float>(0, 0, 0.35)
        let clock = textObj(
            id: 637,
            origin: SIMD3<Float>(-2.80615, 656.14172, 0),
            scale: SIMD3<Float>(1.06436, 1.05061, 1),
            angles: localAngles,
            parent: 636,
            scripted: true
        )

        let result = SceneObjectParentResolver.resolve(objects: [root, group, clock])
        let resolvedClock = result.objects[2]

        XCTAssertEqual(resolvedClock.origin.x, 1943.24616, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.origin.y, 2105.82675, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.origin.z, 0, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.scale.x, 0.665225, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.scale.y, 1.680976, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.scale.z, 1, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.angles, localAngles,
                       "the existing local Z-rotation semantics must be preserved")
        XCTAssertEqual(result.warnings, [])
    }

    func test_3299228616_clockParentCoordinates_moveTextFromLeftEdgeToCenter() {
        let languageGroup = emptyTransformObj(
            id: 547,
            origin: SIMD3<Float>(1920, 1080, 0)
        )
        let clockGroup = emptyTransformObj(id: 636, parent: 547)
        let clock = textObj(
            id: 637,
            origin: SIMD3<Float>(-2.80615, 656.14172, 0),
            scale: SIMD3<Float>(1.06436, 1.05061, 1),
            parent: 636,
            scripted: true
        )

        let result = SceneObjectParentResolver.resolve(
            objects: [languageGroup, clockGroup, clock]
        )
        let resolvedClock = result.objects[2]

        XCTAssertEqual(resolvedClock.origin.x, 1917.19385, accuracy: 0.0002)
        XCTAssertEqual(resolvedClock.origin.y, 1736.14172, accuracy: 0.0002)
        let ndcX = resolvedClock.origin.x / 3840 * 2 - 1
        XCTAssertEqual(ndcX, -0.0014615, accuracy: 0.00001)
    }

    func test_parentlessTextObject_isByteIdentical() {
        let text = textObj(
            id: 10,
            origin: SIMD3<Float>(640, 360, 0),
            scale: SIMD3<Float>(0.25, 0.25, 1),
            angles: SIMD3<Float>(0, 0, 0.2),
            scripted: true
        )

        let result = SceneObjectParentResolver.resolve(objects: [text])

        XCTAssertEqual(result.objects, [text])
        XCTAssertEqual(result.warnings, [])
    }

    func test_textLayerCanBeTransformAncestor() {
        let textParent = textObj(
            id: 10,
            origin: SIMD3<Float>(100, 200, 0),
            scale: SIMD3<Float>(2, 3, 1)
        )
        let imageChild = imageObj(
            id: 11,
            origin: SIMD3<Float>(10, 20, 0),
            parent: 10
        )

        let result = SceneObjectParentResolver.resolve(objects: [textParent, imageChild])

        XCTAssertEqual(result.objects[1].origin, SIMD3<Float>(120, 260, 0))
        XCTAssertEqual(result.objects[1].scale, SIMD3<Float>(2, 3, 1))
        XCTAssertEqual(result.warnings, [])
    }

    func test_PBT_textGroupChains_composeAffineOriginAndScale_preserveAngles() {
        struct TextChain {
            let rootOrigin: SIMD3<Float>
            let groupOrigin: SIMD3<Float>
            let textOrigin: SIMD3<Float>
            let rootScale: SIMD3<Float>
            let groupScale: SIMD3<Float>
            let textScale: SIMD3<Float>
            let textAngles: SIMD3<Float>
        }

        let gen = Gen<TextChain> { rng in
            func vector(_ range: ClosedRange<Float>) -> SIMD3<Float> {
                SIMD3<Float>(
                    Float.random(in: range, using: &rng),
                    Float.random(in: range, using: &rng),
                    Float.random(in: range, using: &rng)
                )
            }
            return TextChain(
                rootOrigin: vector(-4000...4000),
                groupOrigin: vector(-1000...1000),
                textOrigin: vector(-500...500),
                rootScale: vector(0.1...3),
                groupScale: vector(0.1...3),
                textScale: vector(0.1...3),
                textAngles: vector(-Float.pi...Float.pi)
            )
        }

        forAllXCT(gen, iterations: 200, seed: 0x3299_2286_16) { chain in
            let root = self.emptyTransformObj(
                id: 1,
                origin: chain.rootOrigin,
                scale: chain.rootScale
            )
            let group = self.emptyTransformObj(
                id: 2,
                origin: chain.groupOrigin,
                scale: chain.groupScale,
                parent: 1
            )
            let text = self.textObj(
                id: 3,
                origin: chain.textOrigin,
                scale: chain.textScale,
                angles: chain.textAngles,
                parent: 2,
                scripted: true
            )

            let result = SceneObjectParentResolver.resolve(objects: [root, group, text])
            let resolvedText = result.objects[2]

            XCTAssertEqual(
                resolvedText.origin,
                chain.rootOrigin + chain.rootScale * (
                    chain.groupOrigin + chain.groupScale * chain.textOrigin
                )
            )
            XCTAssertEqual(
                resolvedText.scale,
                chain.textScale * chain.groupScale * chain.rootScale
            )
            XCTAssertEqual(resolvedText.angles, chain.textAngles)
            XCTAssertEqual(result.warnings, [])
        }
    }
}
