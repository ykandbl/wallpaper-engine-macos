import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class PuppetAnimationRuntimeTests: XCTestCase {
    func testAnimationLayerDecodesAllFieldsAndResolvesUserFallbacks() throws {
        let json = Data(#"""
        {
          "id": 287,
          "name": "Animation 1",
          "animation": 284,
          "rate": {"user":"puppet_rate","value":1.25},
          "visible": true,
          "blend": {"user":"puppet_blend","value":0.75},
          "additive": false,
          "blendin": false,
          "blendout": false,
          "blendtime": 0.5
        }
        """#.utf8)

        let layer = try JSONDecoder().decode(WEPuppetAnimationLayer.self, from: json)

        XCTAssertEqual(layer.id, 287)
        XCTAssertEqual(layer.name, "Animation 1")
        XCTAssertEqual(layer.resolvedAnimationID(), 284)
        XCTAssertEqual(layer.resolvedRate(), 1.25)
        XCTAssertEqual(layer.resolvedBlend(), 0.75)
        XCTAssertTrue(layer.resolvedVisible())
        XCTAssertFalse(layer.additive)
        XCTAssertFalse(layer.blendIn)
        XCTAssertFalse(layer.blendOut)
        XCTAssertEqual(layer.blendTime, 0.5)
        XCTAssertEqual(
            layer.resolvedRate(overrides: ["puppet_rate": .double(2)]),
            2
        )
        XCTAssertEqual(
            layer.resolvedBlend(overrides: ["puppet_blend": .double(0.25)]),
            0.25
        )

        let roundTripped = try JSONDecoder().decode(
            WEPuppetAnimationLayer.self,
            from: JSONEncoder().encode(layer)
        )
        XCTAssertEqual(roundTripped, layer)
    }

    func testParsesMDLS4AndMDLA6AfterTheStaticMesh() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(makeAnimatedMDLV23())

        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.bones.count, 1)
        XCTAssertEqual(mesh.rig?.bones[0].name, "root")
        XCTAssertNil(mesh.rig?.bones[0].parent)
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [7])
        XCTAssertEqual(mesh.rig?.animations[0].mode, .loop)
        XCTAssertEqual(mesh.rig?.animations[0].fps, 2)
        XCTAssertEqual(mesh.rig?.animations[0].length, 2)
        XCTAssertEqual(mesh.rig?.animations[0].framesByBone[0].count, 2)
        XCTAssertEqual(mesh.vertices[0].blendIndices, SIMD4<UInt32>(0, 0, 0, 0))
        XCTAssertEqual(mesh.vertices[0].blendWeights, SIMD4<Float>(1, 0, 0, 0))
    }

    func testParsesMDATAttachmentAndTracksAnimatedBonePose() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(
            makeAnimatedMDLV23(attachmentName: "Attachment")
        )

        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.attachments, [
            WEPuppetAttachment(
                boneIndex: 0,
                name: "Attachment",
                localMatrix: [
                    1, 0, 0, 0,
                    0, 1, 0, 0,
                    0, 0, 1, 0,
                    3, 4, 0, 1,
                ]
            ),
        ])
        let rig = try XCTUnwrap(mesh.rig)
        XCTAssertEqual(
            WEPuppetAttachmentPose.bindTranslations(for: rig)["Attachment"],
            SIMD3<Float>(3, 4, 0)
        )

        let animator = try WEPuppetAnimator(
            mesh: mesh,
            layers: [WEPuppetAnimationLayer(animation: .int(7))]
        )
        _ = animator.advance(deltaTime: 0.25)
        XCTAssertEqual(
            animator.attachmentTranslations()["Attachment"],
            SIMD3<Float>(4, 4, 0)
        )
    }

    func testParsesMDLV21WithMDLS3AndMDLA6() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(
            makeAnimatedMDLV23(
                modelHeader: "MDLV0021",
                skeletonHeader: "MDLS0003",
                animationHeader: "MDLA0006"
            )
        )

        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.bones.map(\.name), ["root"])
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [7])
    }

    func testParsesMDLV17WithMDLS2AndMDLA4() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(
            makeAnimatedMDLV23(
                modelHeader: "MDLV0017",
                skeletonHeader: "MDLS0002",
                animationHeader: "MDLA0004"
            )
        )

        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.bones.map(\.name), ["root"])
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [7])
    }

    func testMalformedRigPreservesTheValidStaticMesh() throws {
        var data = makeStaticMDLV23()
        data.append(Data("MDLS0004\0".utf8))

        let mesh = try WEPuppetStaticMeshParser.parse(data)

        XCTAssertEqual(mesh.vertices.count, 1)
        XCTAssertEqual(mesh.indices, [0, 0, 0])
        XCTAssertNil(mesh.rig)
        XCTAssertEqual(mesh.rigIssue, .truncated)
    }

    func testParsesPuppetIndexRangesAndClippingMasks() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(
            makeAnimatedMDLV23(meshExtension: makeClippingMeshExtension())
        )

        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.indexRanges, [
            WEPuppetIndexRange(
                boneIndex: 2,
                depthOffset: 0,
                indexStart: 0,
                indexCount: 3
            ),
            WEPuppetIndexRange(
                boneIndex: 3,
                depthOffset: 200,
                indexStart: 0,
                indexCount: 3
            ),
        ])
        XCTAssertEqual(mesh.clippingMasks, [
            WEPuppetClippingMask(
                id: 978,
                texturePath: "masks/clipping_mask_4e1adff0",
                flags: 0,
                sourceRangeIndices: [1],
                targetRangeIndices: [0]
            ),
        ])
    }

    func testMalformedPuppetMeshExtensionDoesNotDiscardTheRig() throws {
        var malformed = Data([0, 1])
        append(UInt32(16), to: &malformed)
        for value: UInt32 in [0, 0, 0, 4] { append(value, to: &malformed) }
        append(UInt32(0), to: &malformed)

        let mesh = try WEPuppetStaticMeshParser.parse(
            makeAnimatedMDLV23(meshExtension: malformed)
        )

        XCTAssertTrue(mesh.indexRanges.isEmpty)
        XCTAssertTrue(mesh.clippingMasks.isEmpty)
        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [7])
    }

    func testAnimatorInterpolatesLoopFramesAndSkinsTheVertex() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(makeAnimatedMDLV23())
        let animator = try WEPuppetAnimator(
            mesh: mesh,
            layers: [WEPuppetAnimationLayer(animation: .int(7))]
        )

        let halfway = animator.advance(deltaTime: 0.25)
        XCTAssertEqual(halfway[0].x, 1, accuracy: 0.0001)
        XCTAssertEqual(halfway[0].y, 0, accuracy: 0.0001)

        let looped = animator.advance(deltaTime: 0.75)
        XCTAssertEqual(looped[0].x, 0, accuracy: 0.0001)
    }

    func testAnimatorUsesLayerRateBlendVisibilityAndZeroDelta() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(makeAnimatedMDLV23())
        let layer = WEPuppetAnimationLayer(
            animation: .int(7),
            rate: .double(2),
            visible: .object(["user": .string("show"), "value": .bool(true)]),
            blend: .double(0.5)
        )
        let animator = try WEPuppetAnimator(mesh: mesh, layers: [layer])

        let paused = animator.advance(deltaTime: 0)
        XCTAssertEqual(paused[0].x, 0, accuracy: 0.0001)

        let blended = animator.advance(deltaTime: 0.125)
        XCTAssertEqual(blended[0].x, 0.5, accuracy: 0.0001)

        let hidden = animator.advance(
            deltaTime: 0.125,
            overrides: ["show": .bool(false)]
        )
        XCTAssertEqual(hidden[0].x, 0, accuracy: 0.0001)
    }

    private func scriptRig() throws -> WEPuppetStaticMesh {
        let identity: [Float] = [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]
        var translated = identity
        translated[12] = 1
        return WEPuppetStaticMesh(
            vertices: [.init(position: SIMD3(2,0,0), texCoord: .zero,
                             blendIndices: SIMD4(1,0,0,0))],
            indices: [0,0,0], rig: WEPuppetRig(
                bones: [.init(name: "base", parent: nil, localBindMatrix: identity),
                        .init(name: "tip", parent: 0, localBindMatrix: translated)],
                animations: []
            )
        )
    }

    func testCompleteSkeletonWithoutAnimationBlock() throws {
        let source = makeAnimatedMDLV23()
        let clip = try XCTUnwrap(source.range(of: Data("MDLA0006".utf8)))
        var data = Data(source[..<clip.lowerBound])
        let header = try XCTUnwrap(data.range(of: Data("MDLS0004\0".utf8)))
        var end = UInt32(data.count - 1).littleEndian
        withUnsafeBytes(of: &end) { data.replaceSubrange(header.upperBound..<(header.upperBound + 4), with: $0) }
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.bones.map(\.name), ["root"])
        XCTAssertEqual(mesh.rig?.animations, [])
        XCTAssertThrowsError(try WEPuppetAnimator(mesh: mesh, layers: []))
        XCTAssertNoThrow(try WEPuppetAnimator(mesh: mesh, layers: [], scriptDriven: true))
        data.removeLast(2)
        XCTAssertNil(try WEPuppetStaticMeshParser.parse(data).rig)
        var bad = source
        bad.replaceSubrange(clip, with: Data("MDLA0999".utf8))
        XCTAssertEqual(try WEPuppetStaticMeshParser.parse(bad).rigIssue, .unsupportedAnimationVersion("MDLA0999"))
    }

    func testScriptRadiansPropagateThroughParentAndPersist() throws {
        let rig = try WEPuppetAnimator(mesh: scriptRig(), layers: [], scriptDriven: true)
        XCTAssertEqual(rig.advance(deltaTime: 1)[0], SIMD3(2,0,0))
        rig.setLocalBoneAngles(1, SIMD3(0,0,.pi/2))
        let a = rig.advance(deltaTime: 0)[0]
        XCTAssertEqual(a.x, 1, accuracy: 0.0001)
        XCTAssertEqual(a.y, 1, accuracy: 0.0001)
        rig.setLocalBoneAngles(0, SIMD3(0,0,.pi/2))
        rig.setLocalBoneAngles(1, SIMD3(0,0,.nan))
        rig.setLocalBoneAngles(-1, .zero)
        rig.setLocalBoneAngles(2, .zero)
        let b = rig.advance(deltaTime: 0.02)[0]
        XCTAssertEqual(b.x, -1, accuracy: 0.0001)
        XCTAssertEqual(b.y, 1, accuracy: 0.0001)
        XCTAssertEqual(rig.advance(deltaTime: 0.02)[0], b)
        rig.setLocalBoneAngles(0, .zero)
        rig.setLocalBoneAngles(1, .zero)
        XCTAssertEqual(rig.advance(deltaTime: 0.02)[0], SIMD3(2,0,0))
    }

    func testCrossLayerBoneScriptBatchesWritesAndRejectsBadIndices() throws {
        let engine = ScriptEngine()
        let a = try WEPuppetAnimator(mesh: scriptRig(), layers: [], scriptDriven: true)
        let b = try WEPuppetAnimator(mesh: scriptRig(), layers: [], scriptDriven: true)
        let size = SIMD2<Float>(640, 480)
        let source: [String: Any] = ["id": 9, "name": "controller"]
        engine.configureSceneLayers([source, ["id": 10, "name": "first"], ["id": 11, "name": "second"]], canvasSize: size)
        engine.configureScriptBones([(10, a), (11, b)])
        let controller = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                const p = thisScene.getLayer("first"), q = thisScene.getLayer("second");
                if (p.getBoneIndex("missing") !== -1 || p.getBoneIndex("base") !== 0 ||
                    p.getBoneIndex("toString") !== -1) return false;
                const i = p.getBoneIndex("tip");
                p.setLocalBoneAngles(i, new Vec3(0,0,-0.4));
                p.setLocalBoneAngles(i, new Vec3(0,0,Math.PI/2));
                p.setLocalBoneAngles(2, new Vec3(0,0,Math.PI));
                p.setLocalBoneAngles(i, {x: 0, y: 0, z: Infinity});
                q.setLocalBoneAngles(0.25, new Vec3(0,0,Math.PI));
                return true;
            }
            """#, scriptProperties: [:], initialValue: true, layerSeed: source,
            canvasSize: size, property: .visible
        )
        for i in 0...1 {
            engine.tickLayer(handle: controller, time: Double(i), deltaTime: 0.02, fps: 50)
            engine.applyScriptBones()
        }
        let v = a.advance(deltaTime: 0.02)[0]
        XCTAssertEqual(v.x, 1, accuracy: 0.0001)
        XCTAssertEqual(v.y, 1, accuracy: 0.0001)
        XCTAssertEqual(b.advance(deltaTime: 0.02)[0], SIMD3(2,0,0))
    }

    func testScriptOnlyPaletteCanSkipCPUDeformation() throws {
        let a = try WEPuppetAnimator(mesh: scriptRig(), layers: [], scriptDriven: true)
        a.setLocalBoneAngles(0, SIMD3(0,0,.pi/2))
        let vertices = a.advance(deltaTime: 0.02, deformVertices: false)
        XCTAssertEqual(vertices[0], SIMD3(2,0,0))
        XCTAssertEqual(a.skinMatrices[1].columns.0.y, 1, accuracy: 0.0001)
        XCTAssertEqual(a.skinMatrices[1].columns.0.x, 0, accuracy: 0.0001)
    }

    private func makeAnimatedMDLV23(
        meshExtension: Data? = nil,
        modelHeader: String = "MDLV0023",
        skeletonHeader: String = "MDLS0004",
        animationHeader: String = "MDLA0006",
        attachmentName: String? = nil
    ) -> Data {
        var data = makeStaticMDLV23(modelHeader: modelHeader)
        if let meshExtension {
            data.append(meshExtension)
        } else {
            data.append(Data([0, 0, 0])) // legal gap before the section marker
        }
        data.append(Data("\(skeletonHeader)\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt16(1), to: &data)
        append(UInt16(0), to: &data)

        data.append(Data("root\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt32.max, to: &data)
        append(UInt32(64), to: &data)
        for value: Float in [
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            0, 0, 0, 1,
        ] { append(value, to: &data) }
        data.append(Data("{}\0".utf8))

        append(UInt16(0), to: &data)
        data.append(0) // has_trans
        append(UInt32(0), to: &data)
        append(UInt32(0), to: &data)
        data.append(0) // has_offset_trans
        data.append(0) // has_index

        data.append(Data([0, 0])) // legal gap before optional MDAT
        if let attachmentName {
            data.append(Data("MDAT0001\0".utf8))
            append(UInt32(0), to: &data)
            append(UInt16(1), to: &data)
            append(UInt16(0), to: &data)
            data.append(Data("\(attachmentName)\0".utf8))
            for value: Float in [
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1, 0,
                3, 4, 0, 1,
            ] { append(value, to: &data) }
        }
        data.append(Data([0, 0])) // legal gap before MDLA
        data.append(Data("\(animationHeader)\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(Int32(7), to: &data)
        append(UInt32(0), to: &data)
        data.append(Data("move\0".utf8))
        data.append(Data("loop\0".utf8))
        append(Float(2), to: &data)
        append(Int32(2), to: &data)
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(Int32(0), to: &data)
        append(UInt32(2 * 36), to: &data)
        appendFrame(positionX: 0, to: &data)
        appendFrame(positionX: 2, to: &data)
        append(UInt32(0), to: &data)
        return data
    }

    private func makeClippingMeshExtension() -> Data {
        var data = Data([0, 1]) // no auxiliary vertices; index ranges follow
        append(UInt32(32), to: &data)
        for value: UInt32 in [2, 0, 0, 3, 3, 200, 0, 3] {
            append(value, to: &data)
        }
        append(UInt32(1), to: &data)
        append(UInt64(978), to: &data)
        data.append(Data("masks/clipping_mask_4e1adff0\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(UInt32(1), to: &data)
        append(UInt32(1), to: &data)
        append(UInt32(0), to: &data)
        return data
    }

    private func makeStaticMDLV23(modelHeader: String = "MDLV0023") -> Data {
        var data = Data("\(modelHeader)\0".utf8)
        append(UInt32(0x0180_0009), to: &data)
        append(UInt32(1), to: &data)
        append(UInt32(1), to: &data)
        data.append(Data("materials/test.json\0".utf8))
        append(UInt32(0), to: &data)
        for value: Float in [0, 0, 0, 1, 1, 1] { append(value, to: &data) }
        append(UInt32(0x0180_0008), to: &data)
        append(UInt32(52), to: &data)
        for value: Float in [0, 0, 0] { append(value, to: &data) }
        for value: UInt32 in [0, 0, 0, 0] { append(value, to: &data) }
        for value: Float in [1, 0, 0, 0] { append(value, to: &data) }
        for value: Float in [0.25, 0.75] { append(value, to: &data) }
        append(UInt32(6), to: &data)
        for value: UInt16 in [0, 0, 0] { append(value, to: &data) }
        return data
    }

    private func appendFrame(positionX: Float, to data: inout Data) {
        for value: Float in [positionX, 0, 0] { append(value, to: &data) }
        for value: Float in [0, 0, 0] { append(value, to: &data) }
        for value: Float in [1, 1, 1] { append(value, to: &data) }
    }

    private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private func append(_ value: Float, to data: inout Data) {
        append(value.bitPattern, to: &data)
    }
}
