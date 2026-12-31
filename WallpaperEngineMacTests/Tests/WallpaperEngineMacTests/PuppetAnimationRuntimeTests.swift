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

    func testParsesMDLV13WithoutAABBAndMeshFlagUsingMDLS1AndMDLA1() throws {
        var data = Data("MDLV0013\0".utf8)
        append(UInt32(0x0180_0009), to: &data) // top-level flag carries UV + skinning
        append(UInt32(1), to: &data)
        append(UInt32(1), to: &data)
        data.append(Data("materials/legacy13.json\0".utf8))
        append(UInt32(0), to: &data)
        // No AABB and no per-mesh flag in MDLV0013; vertex bytes follow directly.
        // 0x0180_0009 has pos(12) + skinBlend(16) + skinWeight(16) + uv(8) = 52 bytes.
        append(UInt32(52), to: &data)
        for value: Float in [0, 0, 0] { append(value, to: &data) }
        for value: UInt32 in [0, 0, 0, 0] { append(value, to: &data) }
        for value: Float in [1, 0, 0, 0] { append(value, to: &data) }
        for value: Float in [0.5, 0.5] { append(value, to: &data) }
        append(UInt32(6), to: &data)
        for value: UInt16 in [0, 0, 0] { append(value, to: &data) }

        // MDLS0001 has no MDLS0002+ trailing extension fields.
        data.append(Data("MDLS0001\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt16(1), to: &data)
        append(UInt16(0), to: &data)
        data.append(Data("\0".utf8))
        append(UInt32(1), to: &data)
        append(UInt32.max, to: &data)
        append(UInt32(64), to: &data)
        for value: Float in [
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            0, 0, 0, 1,
        ] { append(value, to: &data) }
        data.append(Data("\0".utf8))

        data.append(Data("MDLA0001\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(Int32(111), to: &data)
        append(UInt32(0), to: &data)
        data.append(Data("idle\0".utf8))
        data.append(Data("loop\0".utf8))
        append(Float(30), to: &data)
        append(Int32(2), to: &data)
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(Int32(0), to: &data)
        append(UInt32(2 * 36), to: &data)
        appendFrame(positionX: 0, to: &data)
        appendFrame(positionX: 4, to: &data)
        append(UInt32(0), to: &data)

        let mesh = try WEPuppetStaticMeshParser.parse(data)
        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.vertices.count, 1)
        XCTAssertEqual(mesh.rig?.bones.count, 1)
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [111])

        let animator = try WEPuppetAnimator(
            mesh: mesh,
            layers: [WEPuppetAnimationLayer(animation: .int(111))]
        )
        let deformed = animator.advance(deltaTime: 1.0 / 60.0)
        XCTAssertEqual(deformed[0].x, 2, accuracy: 0.001)
    }

    func testParsesMDLV16AndMDLA3WithAuxiliaryBoneFloatTrack() throws {
        var data = Data("MDLV0016\0".utf8)
        append(UInt32(0x0180_0009), to: &data)
        append(UInt32(1), to: &data)
        append(UInt32(1), to: &data)
        data.append(Data("materials/legacy16.json\0".utf8))
        append(UInt32(4), to: &data)
        // MDLV0016 has per-mesh flag, no AABB.
        append(UInt32(0x0180_0008), to: &data)
        append(UInt32(52), to: &data)
        for value: Float in [0, 0, 0] { append(value, to: &data) }
        for value: UInt32 in [0, 0, 0, 0] { append(value, to: &data) }
        for value: Float in [1, 0, 0, 0] { append(value, to: &data) }
        for value: Float in [0.25, 0.75] { append(value, to: &data) }
        append(UInt32(6), to: &data)
        for value: UInt16 in [0, 0, 0] { append(value, to: &data) }

        data.append(Data("MDLS0002\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt16(1), to: &data)
        append(UInt16(0), to: &data)
        data.append(Data("\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt32.max, to: &data)
        append(UInt32(64), to: &data)
        for value: Float in [
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            0, 0, 0, 1,
        ] { append(value, to: &data) }
        data.append(Data("\0".utf8))
        append(UInt16(0), to: &data)
        data.append(0)
        append(UInt32(0), to: &data)
        append(UInt32(0), to: &data)
        data.append(0)
        data.append(0)

        data.append(Data("MDLA0003\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt32(2), to: &data)

        // Clip 1 with auxiliary float track (flag == 1)
        append(Int32(267), to: &data)
        append(UInt32(0), to: &data)
        data.append(Data("clip1\0".utf8))
        data.append(Data("loop\0".utf8))
        append(Float(30), to: &data)
        append(Int32(2), to: &data)
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(Int32(0), to: &data)
        append(UInt32(2 * 36), to: &data)
        appendFrame(positionX: 0, to: &data)
        appendFrame(positionX: 2, to: &data)
        append(UInt32(0), to: &data) // metadataCount
        data.append(1) // extraTrackFlag == 1
        append(Int32(0), to: &data)
        append(UInt32(12), to: &data)
        for value: Float in [1, 1, 1] { append(value, to: &data) }
        data.append(Data([0, 0, 0, 0, 0])) // 5-byte trailer

        // Clip 2 after auxiliary track
        append(Int32(268), to: &data)
        append(UInt32(0), to: &data)
        data.append(Data("clip2\0".utf8))
        data.append(Data("loop\0".utf8))
        append(Float(30), to: &data)
        append(Int32(2), to: &data)
        append(UInt32(0), to: &data)
        append(UInt32(1), to: &data)
        append(Int32(0), to: &data)
        append(UInt32(2 * 36), to: &data)
        appendFrame(positionX: 0, to: &data)
        appendFrame(positionX: 6, to: &data)
        append(UInt32(0), to: &data)
        data.append(0) // extraTrackFlag == 0

        let mesh = try WEPuppetStaticMeshParser.parse(data)
        XCTAssertNil(mesh.rigIssue)
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [267, 268])
    }

    func testParsesStaticMDLV19WithTrailingZeroExtensionByteAndMDLA5() throws {
        var static19 = makeStaticMDLV23(modelHeader: "MDLV0019")
        static19.append(0) // single trailing 0x00 without MDLS
        let staticMesh = try WEPuppetStaticMeshParser.parse(static19)
        XCTAssertNil(staticMesh.rig)
        XCTAssertNil(staticMesh.rigIssue)
        XCTAssertEqual(staticMesh.vertices.count, 1)

        let animated19 = try WEPuppetStaticMeshParser.parse(
            makeAnimatedMDLV23(
                modelHeader: "MDLV0019",
                skeletonHeader: "MDLS0002",
                animationHeader: "MDLA0005"
            )
        )
        XCTAssertNil(animated19.rigIssue)
        XCTAssertEqual(animated19.rig?.animations.map(\.id), [7])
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

    func testTerminalAttachmentWithoutClipRetainsBindPoseAndRejectsTruncation() throws {
        let source = makeAnimatedMDLV23(attachmentName: "elbow")
        let skeleton = try XCTUnwrap(source.range(of: Data("MDLS0004\0".utf8)))
        let attachment = try XCTUnwrap(source.range(of: Data("MDAT0001\0".utf8)))
        let clips = try XCTUnwrap(source.range(of: Data("MDLA0006\0".utf8)))
        var data = Data(source[..<(clips.lowerBound - 2)])
        func setOffset(_ value: Int, at start: Int) {
            var encoded = UInt32(value).littleEndian
            withUnsafeBytes(of: &encoded) { data.replaceSubrange(start..<(start + 4), with: $0) }
        }
        setOffset(attachment.lowerBound, at: skeleton.upperBound)
        setOffset(data.count, at: attachment.upperBound)
        for bytes in [data, data + Data([0])] {
            let rig = try XCTUnwrap(WEPuppetStaticMeshParser.parse(bytes).rig)
            XCTAssertTrue(rig.animations.isEmpty)
            XCTAssertEqual(WEPuppetAttachmentPose.bindTranslations(for: rig)["elbow"], SIMD3(3, 4, 0))
        }
        for invalid in [Data(data.dropLast()), data + Data([1]), data + Data("MDL".utf8)] {
            XCTAssertNil(try WEPuppetStaticMeshParser.parse(invalid).rig)
        }
        setOffset(data.count - 1, at: attachment.upperBound)
        XCTAssertNil(try WEPuppetStaticMeshParser.parse(data).rig)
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

    func testAttachmentMatrixFollowsPoseAndKeepsDirectionsTranslationFree() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(makeAnimatedMDLV23(attachmentName: "anchor"))
        let parent = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7))], scriptDriven: true)
        let child = try WEPuppetAnimator(mesh: scriptRig(), layers: [], scriptDriven: true)
        let engine = ScriptEngine()
        let size = SIMD2<Float>(640, 480)
        let seed: [String: Any] = ["id": 2, "parent": 1, "name": "child"]
        engine.configureSceneLayers([
            ["id": 1, "name": "root", "origin": [10, 20, 0], "scale": [2, 3, 1]], seed
        ], canvasSize: size)
        engine.configureScriptBones([(1, parent), (2, child)])
        let handle = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                const root = thisLayer.getParent();
                if (root.getAttachmentIndex("unknown") !== -1 || root.getAttachmentMatrix(-1)
                    || root.getAttachmentMatrix(0.5) || root.getAttachmentMatrix(1)) return false;
                const matrix = root.getAttachmentMatrix(root.getAttachmentIndex("anchor"));
                const p = matrix.transformPoint(new Vec3(1, 1, 0));
                const d = matrix.transformDirection(new Vec3(1, 1, 0));
                thisLayer.setLocalBoneOrigin(0, new Vec3(p.x, p.y, d.x + d.y));
                return true;
            }
            """#, scriptProperties: [:], initialValue: true, layerSeed: seed, canvasSize: size, property: .visible
        )
        for i in 0...1 {
            engine.prepareScriptBones(deltaTime: 0.25, overrides: [:])
            engine.tickLayer(handle: handle, time: Double(i), deltaTime: 0.25, fps: 4)
            engine.applyScriptBones()
            XCTAssertEqual(child.localPose(0).origin, SIMD3(i == 0 ? 18 : 20, 35, 5))
            parent.advance(deltaTime: 0.25)
        }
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

    private func twoClips(padding: Int, secondID: Int32) throws -> Data {
        var data = makeAnimatedMDLV23()
        let header = try XCTUnwrap(data.range(of: Data("MDLA0006\0".utf8)))
        let count = header.upperBound + 4
        data[count] = 2
        let rest = data.suffix(from: count + 8)
        data.append(Data(repeating: 0, count: padding))
        append(secondID, to: &data)
        data.append(rest)
        return data
    }

    func testBytePaddedClipsRetainIDsAndRejectTruncation() throws {
        for (padding, id) in [(31, Int32(201)), (32, 256), (0, 1), (0, 257), (0, 7 + 1)] {
            let data = try twoClips(padding: padding, secondID: id)
            let parsed = try WEPuppetStaticMeshParser.parse(data)
            XCTAssertEqual(parsed.rig?.animations.map(\.id), [7, Int(id)])
            XCTAssertNil(try WEPuppetStaticMeshParser.parse(Data(data.dropLast(17))).rig)
        }
    }

    private func appendAlpha(_ tracks: [[Float]], numbered: Bool = false, to data: inout Data) {
        data.append(1)
        for (index, keys) in tracks.enumerated() {
            append(Int32(numbered ? index : 0), to: &data)
            append(UInt32(keys.count * 4), to: &data)
            for key in keys { append(key, to: &data) }
        }
    }

    func testBoneAlphaReadsBothRecordLayoutsAndLoopsWithPose() throws {
        for numbered in [false, true] {
            var data = makeAnimatedMDLV23(animationHeader: "MDLA0003", boneCount: 3)
            appendAlpha([[1, 1, 1], [1, 0, 1], [0, 1, 0]], numbered: numbered, to: &data)
            let mesh = try WEPuppetStaticMeshParser.parse(data)
            let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7))])
            for (time, values) in [(0.0, [Float(1), 1, 0]), (0.25, [1, 0.5, 0.5]),
                                   (0.25, [1, 0, 1]), (0.5, [1, 1, 0])] {
                rig.advance(deltaTime: time, deformVertices: false)
                XCTAssertEqual(rig.skinAlpha.map(\.x), values)
            }
        }
    }

    func testBoneAlphaUsesBlendAndResetsWhenHidden() throws {
        var data = makeAnimatedMDLV23()
        appendAlpha([[1, 0]], to: &data)
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        let visible: WESceneSettingValue = .object(["user": .string("show"), "value": .bool(true)])
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [
            .init(animation: .int(7), visible: visible, blend: .double(0.25))
        ], scriptDriven: true)
        rig.prepareScriptPose(deltaTime: 0.5, overrides: [:])
        rig.advance(deltaTime: 0.5)
        XCTAssertEqual(rig.skinAlpha.map(\.x), [0.75]) // script and draw share one sample
        rig.advance(deltaTime: 0, overrides: ["show": .bool(false)])
        XCTAssertEqual(rig.skinAlpha.map(\.x), [1])
    }

    func testUnselectedAlphaDoesNotChangePlainRigOrLeakAcrossClipSwitch() throws {
        var data = try twoClips(padding: 0, secondID: 257)
        appendAlpha([[0, 0]], to: &data)
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        let plain = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7))])
        XCTAssertTrue(plain.skinAlpha.isEmpty)
        let selection: WESceneSettingValue = .object(["user": .string("clip"), "value": .int(7)])
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: selection)])
        rig.advance(deltaTime: 0, overrides: ["clip": .int(257)])
        XCTAssertEqual(rig.skinAlpha.map(\.x), [0])
        rig.advance(deltaTime: 0)
        XCTAssertEqual(rig.skinAlpha.map(\.x), [1])
    }

    func testInvalidAlphaCannotPartiallyHideAnOtherwiseValidMesh() throws {
        for track in [[Float.nan, 0], [0], [0, Float.infinity], [0, 1]] {
            var data = makeAnimatedMDLV23(boneCount: 2)
            appendAlpha([[1, 0], track], to: &data)
            if track.last == 1 { data.removeLast() }
            let mesh = try WEPuppetStaticMeshParser.parse(data)
            let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7))])
            XCTAssertTrue(rig.skinAlpha.isEmpty)
            XCTAssertTrue(rig.hasInvalidAlphaTrack)
            XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, 1, accuracy: 0.001)
        }
    }

    func testBoneAlphaBlendsOpaqueAndAnimatedClipsWithoutDimmingTwice() throws {
        var data = try twoClips(padding: 0, secondID: 8)
        appendAlpha([[1, 0]], to: &data)
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [
            .init(animation: .int(7)), .init(animation: .int(8))
        ])
        rig.advance(deltaTime: 0.5)
        XCTAssertEqual(rig.skinAlpha.map(\.x), [0.5])
        rig.setLayerBlend(1, 0)
        rig.advance(deltaTime: 0)
        XCTAssertEqual(rig.skinAlpha.map(\.x), [1])
    }

    func testAlphaBeforeFollowingClipPreservesIDAndResetsAtLoopBoundary() throws {
        let original = makeAnimatedMDLV23()
        var data = try twoClips(padding: 0, secondID: 256)
        var block = Data()
        appendAlpha([[0, 1, 0]], to: &block)
        data.insert(contentsOf: block, at: original.count)
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        XCTAssertEqual(mesh.rig?.animations.map(\.id), [7, 256])
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7), rate: .int(-1))])
        rig.advance(deltaTime: 0.25)
        XCTAssertEqual(rig.skinAlpha.map(\.x), [0.5])
        rig.advance(deltaTime: 0.75)
        XCTAssertEqual(rig.skinAlpha.map(\.x), [0])
    }

    func testOpaqueAlphaIsANoOp() throws {
        var data = makeAnimatedMDLV23()
        appendAlpha([[1, 1]], to: &data)
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7))])
        XCTAssertFalse(rig.hasInvalidAlphaTrack)
        XCTAssertTrue(rig.skinAlpha.isEmpty)
    }

    func testAdditiveAnimationWithoutScriptUsesBindPoseAndRespectsVisibility() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(twoClips(padding: 31, secondID: 201))
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [
            .init(animation: .int(7)),
            .init(animation: .int(201), visible: .object(["user": .string("show"), "value": .bool(true)]),
                  blend: .double(0.5), additive: true)
        ])
        XCTAssertFalse(rig.acceptsScriptAngles)
        XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, 1.5, accuracy: 0.0001)
        XCTAssertEqual(rig.advance(deltaTime: 0, overrides: ["show": .bool(false)])[0].x,
                       1, accuracy: 0.0001)
        XCTAssertThrowsError(try WEPuppetAnimator(mesh: mesh, layers: [
            .init(animation: .int(7), additive: true, blendIn: true)
        ])) { XCTAssertEqual($0 as? WEPuppetAnimationRuntimeError, .unsupportedLayerFeatures) }
    }

    func testAdditiveBlendLayersDoNotDiluteMainTrack() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(twoClips(padding: 31, secondID: 201))
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [
            .init(animation: .int(7)), .init(animation: .int(201), additive: true)
        ], scriptDriven: true)
        rig.setLayerBlend(1, 0.5)
        rig.prepareScriptPose(deltaTime: 0.25, overrides: [:])
        XCTAssertEqual(rig.localPose(0).origin.x, 1.5, accuracy: 0.0001)
        XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, 1.5, accuracy: 0.0001)
        rig.setLayerBlend(1, 0)
        rig.prepareScriptPose(deltaTime: 0, overrides: [:])
        XCTAssertEqual(rig.localPose(0).origin.x, 1, accuracy: 0.0001)
    }

    func testScriptFrameSeekAndRateAreIndependentAcrossRigs() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(makeAnimatedMDLV23())
        let clip = WEPuppetAnimationLayer(name: "wind", animation: .int(7), rate: .double(2))
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [clip], scriptDriven: true)
        let other = try WEPuppetAnimator(mesh: mesh, layers: [clip], scriptDriven: true)
        let engine = ScriptEngine()
        let size = SIMD2<Float>(640, 480)
        let seed: [String: Any] = ["id": 4, "name": "rig"]
        engine.configureSceneLayers([seed, ["id": 5, "name": "other"]], canvasSize: size)
        engine.configureScriptBones([(4, rig), (5, other)])
        let handle = engine.createPropertyScript(
            source: #"""
            let n = 0;
            export function update(v) {
                const clip = thisLayer.getAnimationLayer("wind");
                if (n === 0) {
                    if (clip.rate !== 2) return false;
                    clip.rate = 0;
                    clip.setFrame(1);
                    clip.setFrame(NaN);
                    clip.rate = Infinity;
                    clip.rate = 1e100;
                }
                if (n === 2) clip.rate = -1;
                if (n === 3) { clip.pause(); clip.setFrame(99); }
                if (n === 4) { clip.setFrame(1); clip.stop(); }
                if (n === 5) { clip.stop(); clip.setFrame(0.25); }
                if (n === 6) { clip.play(); clip.rate = 2; clip.setFrame(-1); }
                n++;
                return thisScene.getLayer("other").getAnimationLayer(0).rate === 2;
            }
            """#, scriptProperties: [:], initialValue: true, layerSeed: seed, canvasSize: size, property: .visible
        )
        for (i, expected) in [Float(2), 2, 1.5, 2, 0, 0.5, 0, 1].enumerated() {
            engine.tickLayer(handle: handle, time: Double(i), deltaTime: 0.125, fps: 8)
            XCTAssertEqual(engine.propertyValue(handle: handle, property: .visible), .bool(true))
            engine.prepareScriptBones(deltaTime: 0.125, overrides: [:])
            engine.applyScriptBones()
            XCTAssertEqual(rig.advance(deltaTime: 0.125)[0].x, expected, accuracy: 0.0001, "step \(i)")
            XCTAssertEqual(other.advance(deltaTime: 0.125)[0].x, [Float(1), 2, 1, 0][i % 4], accuracy: 0.0001)
        }
    }

    func testSeekingAnAdditiveLayerDoesNotMoveTheBaseClip() throws {
        let mesh = try WEPuppetStaticMeshParser.parse(twoClips(padding: 31, secondID: 201))
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [
            .init(animation: .int(7)),
            .init(animation: .int(201), additive: true)
        ], scriptDriven: true)
        rig.setLayerRate(1, 0)
        rig.seekLayer(1, frame: 1)
        rig.prepareScriptPose(deltaTime: 0.25, overrides: [:])
        XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, 3, accuracy: 0.0001)
        rig.seekLayer(1, frame: .nan)
        rig.setLayerRate(1, .infinity)
        XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, 4, accuracy: 0.0001)
        rig.seekLayer(1, frame: 0)
        XCTAssertEqual(rig.advance(deltaTime: 0)[0].x, 2, accuracy: 0.0001)
    }

    func testNamedOneShotStopsHoldsAndReplaysWithoutLooping() throws {
        var data = makeAnimatedMDLV23()
        let mode = try XCTUnwrap(data.range(of: Data("loop\0".utf8)))
        data.replaceSubrange(mode, with: Data("single\0".utf8))
        let mesh = try WEPuppetStaticMeshParser.parse(data)
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(name: "click", animation: .int(7))], scriptDriven: true)
        let engine = ScriptEngine()
        let seed: [String: Any] = ["id": 4, "name": "rig"]
        let size = SIMD2<Float>(640, 480)
        engine.configureSceneLayers([seed], canvasSize: size)
        engine.configureScriptBones([(4, rig)])
        let handle = engine.createPropertyScript(
            source: #"""
            let n = 0;
            export function update(v) {
                const clip = thisLayer.getAnimationLayer("click");
                if (!clip || thisLayer.getAnimationLayer("missing") || clip !== thisLayer.getAnimationLayer(0)) return false;
                if (n === 0) clip.stop();
                if (n === 1 || n === 3 || n === 5) clip.play();
                if (n === 2) clip.pause();
                if (n === 6) { clip.stop(); clip.play(); }
                n++;
                return true;
            }
            """#, scriptProperties: [:], initialValue: true, layerSeed: seed, canvasSize: size, property: .visible
        )
        for (i, expected) in [Float(0), 1, 1, 2, 2, 1, 1].enumerated() {
            engine.tickLayer(handle: handle, time: Double(i), deltaTime: 0.25, fps: 4)
            engine.prepareScriptBones(deltaTime: 0.25, overrides: [:])
            engine.applyScriptBones()
            XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, expected, accuracy: 0.0001, "step \(i)")
        }
    }

    func testScriptReadsFreshClipAndDoesNotAccumulateOffsets() throws {
        let engine = ScriptEngine()
        let mesh = try WEPuppetStaticMeshParser.parse(makeAnimatedMDLV23())
        let rig = try WEPuppetAnimator(mesh: mesh, layers: [.init(animation: .int(7))], scriptDriven: true)
        let size = SIMD2<Float>(640, 480)
        let seed: [String: Any] = ["id": 4, "name": "rig"]
        engine.configureSceneLayers([seed], canvasSize: size)
        engine.configureScriptBones([(4, rig)])
        let handle = engine.createPropertyScript(
            source: #"""
            export function update(v) {
                const p = thisLayer;
                if (p.getBoneCount() !== 1 || p.getAnimationLayerCount() !== 1) return false;
                const o = p.getLocalBoneOrigin(0);
                o.x += 5;
                p.setLocalBoneOrigin(0, o);
                p.setLocalBoneOrigin(0, {x:1e70, y:0, z:0});
                p.setLocalBoneOrigin(-1, o);
                p.getAnimationLayer(0).blend = 0.5;
                return true;
            }
            """#, scriptProperties: [:], initialValue: true, layerSeed: seed, canvasSize: size, property: .visible
        )
        for i in 0..<3 {
            engine.prepareScriptBones(deltaTime: i == 0 ? 0.25 : 0, overrides: [:])
            engine.tickLayer(handle: handle, time: Double(i), deltaTime: 0.02, fps: 50)
            engine.applyScriptBones()
            XCTAssertEqual(rig.advance(deltaTime: 0.25)[0].x, i == 0 ? 6 : 5.5, accuracy: 0.0001)
        }
    }

    func testLocalBlurRequiresCompleteIndependentTargets() {
        func pass(_ target: String?, _ slots: [Int: String]) -> WEEffectPass {
            WEEffectPass(material: "filter", target: target, bind: slots.map { .init(name: $0.value, index: $0.key) })
        }
        func rgba(_ name: String, _ scale: Int) -> WEEffectFbo {
            WEEffectFbo(name: name, scale: scale, format: "rgba_backbuffer")
        }
        var direct = WEEffectDocument(passes: [.init(material: "filter")])
        XCTAssertTrue(direct.isDirectFilter)
        direct.passes?[0].target = "missing"
        XCTAssertFalse(direct.isDirectFilter)
        direct.passes = [pass(nil, [0: "previous"])]
        XCTAssertFalse(direct.isDirectFilter)
        var rays = WEEffectDocument(passes: [
            pass("a", [0: "previous"]), pass("b", [0: "a"]),
            pass("a", [0: "b"]), pass("b", [0: "a"]),
            pass(nil, [0: "b", 1: "previous"])
        ], fbos: [rgba("a", 2), rgba("b", 2)])
        XCTAssertFalse(rays.supportsLocalBlur)
        XCTAssertTrue(rays.supportsLocalBlur(fullscreenInput: true))
        rays.passes?[2].target = "b"
        XCTAssertFalse(rays.supportsLocalBlur(fullscreenInput: true))
        rays.passes?[2].target = "a"
        rays.passes?[4] = pass(nil, [0: "b", 1: "a"])
        XCTAssertFalse(rays.supportsLocalBlur(fullscreenInput: true))

        var lens = WEEffectDocument(passes: [
            pass("low", [0: "previous"]), pass("map", [0: "low"]),
            pass("x", [0: "previous", 2: "map"]), pass("y", [0: "x", 1: "previous", 2: "map"]),
            pass("blur", [0: "low", 1: "map"]), pass("low", [0: "blur", 2: "map"]),
            pass(nil, [0: "low", 1: "y", 2: "map"])
        ], fbos: [rgba("x", 1), rgba("low", 4), rgba("y", 1), rgba("blur", 4),
                  .init(name: "map", scale: 4, format: "rg88")])
        XCTAssertTrue(lens.supportsLocalBlur)
        lens.passes?[2].target = "y"
        XCTAssertFalse(lens.supportsLocalBlur)
        lens.passes?[2].target = "x"
        lens.passes?[6].bind?[0].index = 8
        XCTAssertFalse(lens.supportsLocalBlur)

        let levels = ["a", "b", "c", "d"]
        var fields = [WEEffectFbo](), steps = [WEEffectPass]()
        var input = "previous"
        for (index, a) in levels.enumerated() {
            let b = a + "tmp"
            fields += [rgba(a, 2 << index), rgba(b, 2 << index)]
            steps += [pass(a, [0: input]), pass(b, [0: a]), pass(a, [0: b])]
            input = a
        }
        for level in levels.dropLast().reversed() {
            steps.append(pass(level, [0: input]))
            input = level
        }
        steps.append(pass(nil, [0: input, 2: "previous"]))
        var glow = WEEffectDocument(passes: steps, fbos: fields)
        XCTAssertTrue(glow.supportsLocalBlur)
        glow.passes?[12].target = "d"
        XCTAssertFalse(glow.supportsLocalBlur)
        glow.passes = Array(steps.dropLast())
        XCTAssertFalse(glow.supportsLocalBlur)
        glow.passes = steps
        glow.fbos?[2].fit = 128
        XCTAssertFalse(glow.supportsLocalBlur)
    }

    func testScreenCacheRejectsAliasesAndIncompleteGraphs() throws {
        let a = WEEffectFbo(name: "A", format: "rgba8888", fit: 640)
        let b = WEEffectFbo(name: "B", format: "rgba8888", fit: 640)
        let cache = WEEffectFbo(name: "C", format: "rgba_backbuffer", unique: true)
        var graph = WEEffectDocument(passes: [
            .init(material: "stamp", target: "A", bind: [.init(name: "B", index: 0)]),
            .init(material: "copy", target: "B", bind: [.init(name: "A", index: 0)]),
            .init(material: "coat", target: "C", bind: [.init(name: "B", index: 0), .init(name: "previous", index: 1)]),
            .init(material: "show", bind: [.init(name: "C", index: 0)])
        ], fbos: [cache, a, b])
        XCTAssertTrue(graph.supportsScreenCache)
        XCTAssertFalse(graph.supportsSignedFeedback)
        XCTAssertEqual(a.fittedSize(width: 3840, height: 2160)?.height, 360)
        graph.passes?[0].target = "B"
        XCTAssertFalse(graph.supportsScreenCache)
        graph.passes?[0].target = "A"
        graph.passes?[2].bind?[1].index = 0
        XCTAssertFalse(graph.supportsScreenCache)
        graph.passes?.removeLast()
        XCTAssertFalse(graph.supportsScreenCache)
        var pair = WEEffectDocument(passes: [
            .init(material: "save", target: "C", bind: [.init(name: "previous", index: 0)]),
            .init(material: "read", bind: [.init(name: "C", index: 0)])
        ], fbos: [cache])
        XCTAssertTrue(pair.supportsScreenCache)
        pair.fbos?[0].unique = false
        XCTAssertFalse(pair.supportsScreenCache)
    }

    func testSignedFeedbackRequiresSeparateTargetsAndAComposite() throws {
        let a = WEEffectFbo(name: "A", format: "rg1616f", fit: 1280, unique: true)
        let b = WEEffectFbo(name: "B", format: "rg1616f", fit: 1280, unique: true)
        var doc = WEEffectDocument(passes: [
            .init(material: "force", target: "A", bind: [.init(name: "B", index: 0)]),
            .init(material: "step", target: "B", bind: [.init(name: "A", index: 0)]),
            .init(material: "mix", bind: [.init(name: "previous", index: 0), .init(name: "B", index: 3)])
        ], fbos: [a, b])
        XCTAssertTrue(doc.supportsSignedFeedback)
        XCTAssertEqual(a.fittedSize(width: 3968, height: 2232)?.height, 720)
        XCTAssertEqual(a.fittedSize(width: 900, height: 1600)?.width, 720)
        XCTAssertNil(WEEffectFbo(name: "F", format: "rg1616f", fit: Int.max).fittedSize(width: 1, height: 1))
        let encoded = try JSONEncoder().encode(doc)
        XCTAssertTrue(try JSONDecoder().decode(WEEffectDocument.self, from: encoded).supportsSignedFeedback)
        doc.passes?[0].target = "B"
        XCTAssertFalse(doc.supportsSignedFeedback)
        doc.passes?[0].target = "A"
        doc.passes?.removeLast()
        XCTAssertFalse(doc.supportsSignedFeedback)
    }

    func testShaderActiveRenamePreservesLongerNamesAndMetadata() {
        let source = "float active=1.; float _we_active=active; // active\nfloat inactive=0.;"
        let result = WPEShaderPreprocessor.polyfillActiveReservedWord(source)
        XCTAssertEqual(result, "float _we_active_=1.; float _we_active=_we_active_; // active\nfloat inactive=0.;")
    }

    func testTimelineAllowsRepeatedCellsAndUnevenHoldTimes() throws {
        func key(_ end: Float, _ row: Float) -> WESpriteTimeline.Key {
            .init(end: end, origin: SIMD2(0,row/3), axes: SIMD4(1,0,0,1.0/3))
        }
        let sheet = try XCTUnwrap(WESpriteTimeline([key(5,0),key(5.1,1),key(5.2,2),key(5.3,1)]))
        XCTAssertEqual(sheet.key(at: 4.99).origin.y, 0)
        XCTAssertEqual(sheet.key(at: 5.15).origin.y, 2.0/3, accuracy: 0.0001)
        XCTAssertEqual(sheet.key(at: 5.25).origin.y, 1.0/3, accuracy: 0.0001)
        XCTAssertEqual(sheet.key(at: 5.31).origin.y, 0)
        XCTAssertNil(WESpriteTimeline([key(1,0), key(2,1)]), "Do not auto-cycle a script-selected two-state clock")
        XCTAssertNil(WESpriteTimeline([key(1,0), key(0.5,1), key(2,0)]))
        XCTAssertNil(WESpriteTimeline([key(1,0), key(2,3)]))
    }

    private func makeAnimatedMDLV23(
        meshExtension: Data? = nil,
        modelHeader: String = "MDLV0023",
        skeletonHeader: String = "MDLS0004",
        animationHeader: String = "MDLA0006",
        attachmentName: String? = nil,
        boneCount: Int = 1
    ) -> Data {
        var data = makeStaticMDLV23(modelHeader: modelHeader)
        if let meshExtension {
            data.append(meshExtension)
        } else {
            data.append(Data([0, 0, 0])) // legal gap before the section marker
        }
        data.append(Data("\(skeletonHeader)\0".utf8))
        append(UInt32(0), to: &data)
        append(UInt16(boneCount), to: &data)
        append(UInt16(0), to: &data)

        for index in 0..<boneCount {
            data.append(Data((index == 0 ? "root\0" : "bone\(index)\0").utf8))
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
        }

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
        append(UInt32(boneCount), to: &data)
        for _ in 0..<boneCount {
            append(Int32(0), to: &data)
            append(UInt32(2 * 36), to: &data)
            appendFrame(positionX: 0, to: &data)
            appendFrame(positionX: 2, to: &data)
        }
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
