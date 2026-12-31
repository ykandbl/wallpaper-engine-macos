import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class RenderCompatibilityPolicyTests: XCTestCase {
    func testAttachedCutoutsShareParallaxWithoutCapturingSiblingsOrCycles() {
        let root = WESceneObject(id: 1, origin: SIMD3(500, 400, 0))
        let rig = WESceneObject(id: 2, image: "arm", parent: 1)
        let child = WESceneObject(id: 3, image: "hand", parent: 2, extras: ["attachment": .string("wrist")])
        let detail = WESceneObject(id: 4, image: "detail", parent: 3)
        let sibling = WESceneObject(id: 5, image: "sky", parent: 1)
        var objects = [root, rig, child, detail, sibling]
        XCTAssertEqual(SceneObjectParentResolver.cutoutAnchors(in: objects), [2: 1, 3: 1, 4: 1])
        objects[0].disablepropagation = true
        XCTAssertTrue(SceneObjectParentResolver.cutoutAnchors(in: objects).isEmpty)
        objects[0].disablepropagation = false
        objects[0].parent = 2
        XCTAssertTrue(SceneObjectParentResolver.cutoutAnchors(in: objects).isEmpty)
        XCTAssertTrue(SceneObjectParentResolver.cutoutAnchors(in: [root, rig, sibling]).isEmpty)
    }

    func testPaddedCutoutUsesOnlyTheImageRect() throws {
        func image(_ w: Int, _ h: Int, mip: Int = 192, encoded: Bool = false) -> WETextureImage {
            WETextureImage(textureWidth: 192, textureHeight: 128,
                           imageWidth: w, imageHeight: h, format: .dxt5, flags: [],
                           containerVersion: .texb0004, freeImageFormat: encoded ? .png : .unknown,
                           mipmaps: [.init(width: mip, height: 128, pixels: Data())])
        }
        let rect = try XCTUnwrap(WEImageContentRect(image(144, 112)))
        XCTAssertEqual(rect.size, SIMD2(144, 112))
        XCTAssertEqual(rect.uvMax, SIMD2(0.75, 0.875))
        XCTAssertNil(WEImageContentRect(image(192, 128)))
        XCTAssertNil(WEImageContentRect(image(193, 120)))
        XCTAssertNil(WEImageContentRect(image(144, 0)))
        XCTAssertNil(WEImageContentRect(image(144, 112, mip: 144)))
        XCTAssertNil(WEImageContentRect(image(144, 112, encoded: true)))
    }

    func testCompositionConsumesOnlyUninterruptedSupportedDescendants() {
        func groups(_ ids: [Int], supported: Set<Int> = [3, 4]) -> [Int: [Int]] {
            WEPassthroughLayerRenderPolicy.imageGroups(
                order: ids, parents: [2: 1, 3: 2, 4: 3, 6: 7, 7: 6],
                containers: [1], supported: supported
            )
        }
        XCTAssertEqual(groups([1, 3, 4, 5]), [1: [3, 4]]) // 2 is a non-drawing transform.
        XCTAssertEqual(groups([6, 7, 1, 4, 3]), [1: [4, 3]])
        XCTAssertTrue(groups([1, 3, 5, 4]).isEmpty)
        XCTAssertTrue(groups([1, 3, 4], supported: [3]).isEmpty)
        XCTAssertTrue(groups([4, 1, 3]).isEmpty)
        XCTAssertTrue(groups([1, 3, 3]).isEmpty)
    }

    func testSharedAdditiveDoesNotChangeEffectOrOrdinaryComposites() {
        for object in WEBlendMode.allCases {
            for material in WEBlendMode.allCases {
                for count in 0...2 {
                    for effects in [true, false] {
                        let actual = WESharedCompositePolicy.isAdditive(
                            hasEffectLayer: effects, passCount: count,
                            objectBlend: object, materialBlend: material
                        )
                        XCTAssertEqual(actual, object == .additive && material == .additive
                                       && count == 1 && !effects)
                    }
                }
            }
        }
    }

    func testSkinMatrixDataIsNotJustWeightedPosition() {
        let header = "#if SKINNING\nuniform mat4x3 g_Bones[BONECOUNT];\n"
        let ordinary = "p = mul(vec4(p,1), g_Bones[a_BlendIndices.x] * a_BlendWeights.x);"
        let channel = "mat4x3 pose = g_Bones[ a_BlendIndices.x ];"
        XCTAssertTrue(WEScriptSkinPolicy.readsBoneChannels(header + channel))
        XCTAssertTrue(WEScriptSkinPolicy.readsBoneChannels(header + "vec3 p = g_Bones[2][3];"))
        XCTAssertFalse(WEScriptSkinPolicy.readsBoneChannels(header + ordinary))
        XCTAssertFalse(WEScriptSkinPolicy.readsBoneChannels(channel))
    }

    func test_refractSnapshotRequiresAVisibleRefractConsumer() {
        XCTAssertTrue(WERefractSnapshotPolicy.requiresSnapshot(
            refractEnabled: true,
            resolvedVisible: true
        ))
        XCTAssertFalse(WERefractSnapshotPolicy.requiresSnapshot(
            refractEnabled: true,
            resolvedVisible: false
        ))
        XCTAssertFalse(WERefractSnapshotPolicy.requiresSnapshot(
            refractEnabled: false,
            resolvedVisible: true
        ))
    }

    func test_directMaterialSceneRequiresMeasuredMinimumEligibleObjects() {
        XCTAssertFalse(WEDirectMaterialRenderPolicy.shouldEnableScene(
            eligibleObjectCount: 0
        ))
        XCTAssertFalse(WEDirectMaterialRenderPolicy.shouldEnableScene(
            eligibleObjectCount: 1
        ))
        XCTAssertFalse(WEDirectMaterialRenderPolicy.shouldEnableScene(
            eligibleObjectCount: 2
        ))
        XCTAssertFalse(WEDirectMaterialRenderPolicy.shouldEnableScene(
            eligibleObjectCount: 4
        ))
        XCTAssertTrue(WEDirectMaterialRenderPolicy.shouldEnableScene(
            eligibleObjectCount: 5
        ))
    }

    func test_directMaterialAllowsSingleOrdinaryNormalOrTranslucentPass() {
        for blendMode in [WEBlendMode.normal, .translucent] {
            XCTAssertTrue(WEDirectMaterialRenderPolicy.canRenderDirectlyToFullFrame(
                isPassthroughLayer: false,
                hasEffectLayer: false,
                materialPassCount: 1,
                objectBlendMode: blendMode,
                materialBlendMode: blendMode,
                hasRuntimeRenderTargets: false,
                hasPuppetGeometry: false
            ))
        }
    }

    func test_directMaterialRejectsSpecializedRenderGraphs() {
        let cases: [(Bool, Bool, Int, Bool, Bool)] = [
            (true, false, 1, false, false),
            (false, true, 1, false, false),
            (false, false, 2, false, false),
            (false, false, 1, true, false),
            (false, false, 1, false, true),
        ]

        for (passthrough, effectLayer, passCount, runtimeTarget, puppet) in cases {
            XCTAssertFalse(WEDirectMaterialRenderPolicy.canRenderDirectlyToFullFrame(
                isPassthroughLayer: passthrough,
                hasEffectLayer: effectLayer,
                materialPassCount: passCount,
                objectBlendMode: .normal,
                materialBlendMode: .normal,
                hasRuntimeRenderTargets: runtimeTarget,
                hasPuppetGeometry: puppet
            ))
        }
    }

    func test_directMaterialRejectsBlendMismatchAndUnsupportedModes() {
        XCTAssertFalse(WEDirectMaterialRenderPolicy.canRenderDirectlyToFullFrame(
            isPassthroughLayer: false,
            hasEffectLayer: false,
            materialPassCount: 1,
            objectBlendMode: .normal,
            materialBlendMode: .translucent,
            hasRuntimeRenderTargets: false,
            hasPuppetGeometry: false
        ))
        for blendMode in [WEBlendMode.additive, .disabled] {
            XCTAssertFalse(WEDirectMaterialRenderPolicy.canRenderDirectlyToFullFrame(
                isPassthroughLayer: false,
                hasEffectLayer: false,
                materialPassCount: 1,
                objectBlendMode: blendMode,
                materialBlendMode: blendMode,
                hasRuntimeRenderTargets: false,
                hasPuppetGeometry: false
            ))
        }
        XCTAssertFalse(WEDirectMaterialRenderPolicy.canRenderDirectlyToFullFrame(
            isPassthroughLayer: false,
            hasEffectLayer: false,
            materialPassCount: 1,
            objectBlendMode: .normal,
            materialBlendMode: nil,
            hasRuntimeRenderTargets: false,
            hasPuppetGeometry: false
        ))
    }

    func test_pendingFullFrameClearAcceptsOnlyAuditedCompositionShaders() {
        let vertex = "882e6a03e8a522ae3141f177a9e0dcf0344c02b48e7e4c784a3b3eeea1c44b4a"
        for fragment in [
            "bcf261ed44fd6fb36eac07c5899c5f15bb376d8ab105643687fa5fb376cfeb5c",
            "7599b513a73f1f5d42c8926fea3922b2b1cf8649d5b4ecb76639205df8b0a2e0",
        ] {
            XCTAssertTrue(WEPendingFullFrameClearPolicy.certifiesUniformSampler(
                vertexSHA256: vertex,
                fragmentSHA256: fragment
            ))
        }

        XCTAssertFalse(WEPendingFullFrameClearPolicy.certifiesUniformSampler(
            vertexSHA256: vertex,
            fragmentSHA256: String(repeating: "0", count: 64)
        ))
    }

    func test_pendingFullFrameClearRequiresCompletePassthroughTopology() {
        let target = WEPendingFullFrameClearPolicy.fullFrameTargetName
        XCTAssertTrue(WEPendingFullFrameClearPolicy.canSubstituteUniformClear(
            isPassthroughLayer: true,
            materialPassCount: 1,
            materialHasUniformSamplerCertificate: true,
            materialRuntimeTargetNames: [target],
            effectRuntimeTargetNames: []
        ))

        let rejected: [(Bool, Int, Bool, [String], [String])] = [
            (false, 1, true, [target], []),
            (true, 2, true, [target], []),
            (true, 1, false, [target], []),
            (true, 1, true, [], []),
            (true, 1, true, [target, target], []),
            (true, 1, true, [target], [target]),
            (true, 1, true, [target], ["_rt_Unknown"]),
        ]
        for (passthrough, passCount, certified, materialTargets, effectTargets) in rejected {
            XCTAssertFalse(WEPendingFullFrameClearPolicy.canSubstituteUniformClear(
                isPassthroughLayer: passthrough,
                materialPassCount: passCount,
                materialHasUniformSamplerCertificate: certified,
                materialRuntimeTargetNames: materialTargets,
                effectRuntimeTargetNames: effectTargets
            ))
        }
    }

    func test_emptyStaticTextHasNoInitialRasterPlan() {
        XCTAssertNil(
            WEInitialTextRasterPolicy.makePlan(
                initialText: "",
                scriptSource: nil
            )
        )
    }

    func test_emptyScriptedTextCreatesTransparentPlaceholderButKeepsEmptyInitialValue() throws {
        let plan = try XCTUnwrap(
            WEInitialTextRasterPolicy.makePlan(
                initialText: "",
                scriptSource: "export function update() { return '03:33'; }"
            )
        )

        XCTAssertEqual(plan.rasterText, " ")
        XCTAssertEqual(plan.scriptInitialText, "")
        XCTAssertTrue(plan.usesTransparentPlaceholder)
    }

    func test_emptyScriptedTextWithEmptySourceStillSkips() {
        XCTAssertNil(
            WEInitialTextRasterPolicy.makePlan(
                initialText: "",
                scriptSource: ""
            )
        )
    }

    func test_emptyUserBoundTextCreatesTransparentPlaceholder() throws {
        let plan = try XCTUnwrap(
            WEInitialTextRasterPolicy.makePlan(
                initialText: "",
                scriptSource: nil,
                hasDynamicTextBinding: true
            )
        )

        XCTAssertEqual(plan.rasterText, " ")
        XCTAssertEqual(plan.scriptInitialText, "")
        XCTAssertTrue(plan.usesTransparentPlaceholder)
    }

    func test_nonEmptyTextUsesOriginalStringForRasterAndScriptSeed() throws {
        let plan = try XCTUnwrap(
            WEInitialTextRasterPolicy.makePlan(
                initialText: "03:33",
                scriptSource: "script"
            )
        )

        XCTAssertEqual(plan.rasterText, "03:33")
        XCTAssertEqual(plan.scriptInitialText, "03:33")
        XCTAssertFalse(plan.usesTransparentPlaceholder)
    }

    func test_textRasterLayoutExpandsBeyondAuthoredBoundsForLongDynamicText() {
        let layout = WETextRasterLayoutPolicy.layout(
            authoredRasterBounds: SIMD2<Float>(256, 86),
            measuredSize: SIMD2<Float>(374.2, 74.1),
            rasterScale: 0.1
        )

        XCTAssertEqual(layout.canvasSize, SIMD2<Int>(375, 86))
        XCTAssertEqual(layout.sceneQuadSize.x, 3_750, accuracy: 0.001)
        XCTAssertEqual(layout.sceneQuadSize.y, 860, accuracy: 0.001)
    }

    func test_textRasterLayoutKeepsAuthoredMinimumWhenGlyphsFit() {
        let layout = WETextRasterLayoutPolicy.layout(
            authoredRasterBounds: SIMD2<Float>(320, 120),
            measuredSize: SIMD2<Float>(180, 72),
            rasterScale: 0.5
        )

        XCTAssertEqual(layout.canvasSize, SIMD2<Int>(320, 120))
        XCTAssertEqual(layout.sceneQuadSize, SIMD2<Float>(640, 240))
    }

    func test_textRasterLayoutUsesAbsoluteScaleForMirroredText() {
        XCTAssertEqual(
            WETextRasterLayoutPolicy.rasterScale(
                for: SIMD3<Float>(-0.26424, 0.1901, 1)
            ),
            0.26424,
            accuracy: 0.00001
        )
    }

    func test_textRasterPointSizeMatchesOfficial300DPIAtObjectRasterScale() {
        XCTAssertEqual(
            WETextRasterLayoutPolicy.rasterPointSize(
                authorPointSize: 140,
                rasterScale: 0.18
            ),
            105,
            accuracy: 0.0001
        )
    }

    func test_textRasterPointSizeMatches3351072238DateDefaults() {
        XCTAssertEqual(
            WETextRasterLayoutPolicy.rasterPointSize(
                authorPointSize: 176.54201,
                rasterScale: 0.18
            ),
            132.40651,
            accuracy: 0.0001
        )
    }

    func test_textRasterPointSizeUsesAbsoluteMirroredCanvasScale() {
        let rasterScale = WETextRasterLayoutPolicy.rasterScale(
            for: SIMD3<Float>(-0.25, 0.2, 1)
        )
        XCTAssertEqual(
            WETextRasterLayoutPolicy.rasterPointSize(
                authorPointSize: 80,
                rasterScale: rasterScale
            ),
            83.333_336,
            accuracy: 0.0001
        )
        XCTAssertEqual(rasterScale, 0.25, accuracy: 0.0001)
    }

    func test_textRasterPointSizeMatchesOfficialAuthorSizeClamp() {
        XCTAssertEqual(
            WETextRasterLayoutPolicy.rasterPointSize(
                authorPointSize: 300,
                rasterScale: 0.25
            ),
            266.666_66,
            accuracy: 0.0001
        )
    }

    func test_textRasterPointSizeFallsBackForInvalidPointSize() {
        XCTAssertEqual(
            WETextRasterLayoutPolicy.rasterPointSize(
                authorPointSize: .nan,
                rasterScale: 1
            ),
            4.166_666_5,
            accuracy: 0.0001
        )
    }

    func test_textExplicitLinesPreserveVerticalCharactersAndBlankRows() {
        XCTAssertEqual(
            WETextLineLayoutPolicy.explicitLines(in: "1\n5\n\nN"),
            ["1", "5", "", "N"]
        )
    }

    func test_textExplicitLinesNormalizePlatformLineEndings() {
        XCTAssertEqual(
            WETextLineLayoutPolicy.explicitLines(in: "A\r\nB\rC\n"),
            ["A", "B", "C", ""]
        )
    }

    func test_textMultilineLayoutUsesFontMetricsForStableRowSpacing() {
        let layout = WETextLineLayoutPolicy.layout(
            lines: ["S", "U", "N"],
            ascent: 75,
            descent: 25,
            leading: 10,
            singleLineOpticalHeight: 82
        )

        XCTAssertEqual(layout.lineAdvance, 110)
        XCTAssertEqual(layout.blockHeight, 320)
        XCTAssertEqual(layout.baselineOffsets, [245, 135, 25])
    }

    func test_textSingleLineLayoutRetainsExistingOpticalHeight() {
        let layout = WETextLineLayoutPolicy.layout(
            lines: ["Date"],
            ascent: 75,
            descent: 25,
            leading: 10,
            singleLineOpticalHeight: 82
        )

        XCTAssertEqual(layout.blockHeight, 82)
        XCTAssertEqual(layout.baselineOffsets, [25])
    }

    func test_textCoverageExtractsAlphaIntoOfficialR8Layout() throws {
        let rgba = Data([
            10, 20, 30, 40,
            50, 60, 70, 80,
            90, 91, 92, 93,
            0, 0, 0, 0,
        ])

        let coverage = try XCTUnwrap(
            WETextCoverageTexturePolicy.r8Coverage(
                fromRGBA: rgba,
                width: 2,
                height: 2,
                bytesPerRow: 8
            )
        )

        XCTAssertEqual(coverage, Data([40, 80, 93, 0]))
    }

    func test_textCoverageHonorsPaddedSourceRows() throws {
        let rgba = Data([
            1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0,
            9, 10, 11, 12, 13, 14, 15, 16, 0, 0, 0, 0,
        ])

        let coverage = try XCTUnwrap(
            WETextCoverageTexturePolicy.r8Coverage(
                fromRGBA: rgba,
                width: 2,
                height: 2,
                bytesPerRow: 12
            )
        )

        XCTAssertEqual(coverage, Data([4, 8, 12, 16]))
    }

    func test_textCoverageRejectsShortInput() {
        XCTAssertNil(
            WETextCoverageTexturePolicy.r8Coverage(
                fromRGBA: Data([1, 2, 3, 4]),
                width: 2,
                height: 1,
                bytesPerRow: 8
            )
        )
    }

    func test_parallaxCenterIsNeutralForCameraCenteredLayer() {
        let translation = WEParallaxTransformPolicy.worldTranslation(
            objectPosition: SIMD2<Float>(1_920, 1_080),
            cameraPosition: SIMD2<Float>(1_920, 1_080),
            pointerPosition: SIMD2<Float>(0.5, 0.5),
            projectionSize: SIMD2<Float>(3_840, 2_160),
            depth: SIMD2<Float>(0.05, 0.05),
            amount: 0.5,
            mouseInfluence: 0.5
        )

        XCTAssertEqual(translation, .zero)
    }

    func test_zeroDepthLayerDoesNotMoveWithPointer() {
        let translation = WEParallaxTransformPolicy.worldTranslation(
            objectPosition: SIMD2<Float>(609, 1_663),
            cameraPosition: SIMD2<Float>(1_920, 1_080),
            pointerPosition: SIMD2<Float>(0, 1),
            projectionSize: SIMD2<Float>(3_840, 2_160),
            depth: .zero,
            amount: 0.5,
            mouseInfluence: 0.5
        )

        XCTAssertEqual(translation, .zero)
    }

    func test_parallaxUsesAuthoredDepthInsteadOfLayerWidth() {
        let translation = WEParallaxTransformPolicy.worldTranslation(
            objectPosition: SIMD2<Float>(1_920, 1_080),
            cameraPosition: SIMD2<Float>(1_920, 1_080),
            pointerPosition: SIMD2<Float>(0, 0),
            projectionSize: SIMD2<Float>(3_840, 2_160),
            depth: SIMD2<Float>(0.05, 0.05),
            amount: 0.5,
            mouseInfluence: 0.5
        )

        XCTAssertEqual(translation.x, 24, accuracy: 0.0001)
        XCTAssertEqual(translation.y, -13.5, accuracy: 0.0001)
    }

    func test_parallaxDelayUsesElapsedTimeRatio() {
        XCTAssertEqual(
            WEParallaxTransformPolicy.smoothingFactor(
                delay: 0.5,
                deltaTime: 1.0 / 60.0
            ),
            1.0 / 30.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            WEParallaxTransformPolicy.smoothingFactor(
                delay: 0,
                deltaTime: 1.0 / 60.0
            ),
            1
        )
    }

    func test_passthroughClassificationUsesModelMetadataForNonBuiltinPaths() {
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.isPassthroughLayer(
                modelPassthrough: true,
                imagePath: "models/custom/post-process.json"
            )
        )
    }

    func test_passthroughClassificationKeepsBuiltinPathCompatibilityFallback() {
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.isPassthroughLayer(
                modelPassthrough: false,
                imagePath: "MODELS/UTIL/COMPOSELAYER.JSON"
            )
        )
    }

    func test_copyBackgroundDefaultsToTrueWhenConfigIsMissing() {
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.copyBackground(
                fromObjectExtras: [:]
            )
        )
    }

    func test_copyBackgroundPreservesExplicitTopLevelTrue() {
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.copyBackground(
                fromObjectExtras: [
                    "copybackground": .bool(true)
                ]
            )
        )
    }

    func test_copyBackgroundPreservesExplicitTopLevelFalseAndEnablesClearAlpha() {
        let copyBackground = WEPassthroughLayerRenderPolicy.copyBackground(
            fromObjectExtras: [
                "copybackground": .bool(false)
            ]
        )

        XCTAssertFalse(copyBackground)
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.clearAlphaComboOverride(
                isPassthroughLayer: true,
                copyBackground: copyBackground
            ),
            1
        )
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.materialBlendModeOverride(
                isPassthroughLayer: true,
                copyBackground: copyBackground
            ),
            .disabled
        )
        XCTAssertNil(
            WEPassthroughLayerRenderPolicy.clearAlphaComboOverride(
                isPassthroughLayer: false,
                copyBackground: copyBackground
            )
        )
        XCTAssertNil(
            WEPassthroughLayerRenderPolicy.materialBlendModeOverride(
                isPassthroughLayer: false,
                copyBackground: copyBackground
            )
        )
    }

    func test_copyBackgroundAcceptsNestedCompatibilityFallback() {
        XCTAssertFalse(
            WEPassthroughLayerRenderPolicy.copyBackground(
                fromObjectExtras: [
                    "config": .object(["copybackground": .bool(false)])
                ]
            )
        )
    }

    func test_sceneObjectDecodeRetainsRealTopLevelCopyBackgroundShape() throws {
        let json = #"{"id":656,"image":"models/util/composelayer.json","config":{"passthrough":true},"copybackground":false}"#.data(using: .utf8)!
        let object = try JSONDecoder().decode(WESceneObject.self, from: json)

        XCTAssertEqual(
            object.extras["config"],
            .object(["passthrough": .bool(true)])
        )
        XCTAssertEqual(object.extras["copybackground"], .bool(false))
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.copyBackground(
                fromObjectExtras: object.extras
            ),
            false
        )
    }

    func test_ordinaryImagesMayRenderWithoutEffectsAndUseM1() {
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.shouldRenderEffectChain(
                isPassthroughLayer: false,
                hasVisibleEffects: false
            )
        )
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.allowsM1Rendering(
                isPassthroughLayer: false
            )
        )
    }

    func test_passthroughLayerOnlyRendersWithVisibleEffectsAndNeverUsesM1() {
        XCTAssertFalse(
            WEPassthroughLayerRenderPolicy.shouldRenderEffectChain(
                isPassthroughLayer: true,
                hasVisibleEffects: false
            )
        )
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.shouldRenderEffectChain(
                isPassthroughLayer: true,
                hasVisibleEffects: true
            )
        )
        XCTAssertFalse(
            WEPassthroughLayerRenderPolicy.allowsM1Rendering(
                isPassthroughLayer: true
            )
        )
    }

    func test_passthroughMaterialUsesSceneProjectionButOrdinaryImageUsesLocalProjection() {
        XCTAssertTrue(
            WEPassthroughLayerRenderPolicy.usesSceneSpaceMaterialProjection(
                isPassthroughLayer: true
            )
        )
        XCTAssertFalse(
            WEPassthroughLayerRenderPolicy.usesSceneSpaceMaterialProjection(
                isPassthroughLayer: false
            )
        )
    }

    func testMultipartCutoutsAccumulateBeforeEffectsWithoutDoubleAlpha() {
        typealias Policy = WEPassthroughLayerRenderPolicy
        XCTAssertNil(Policy.materialBlendModeOverride(
            isPassthroughLayer: false, copyBackground: true, hasEffectLayer: true, layeredPuppet: true
        ))
        XCTAssertEqual(Policy.materialBlendModeOverride(
            isPassthroughLayer: true, copyBackground: false, hasEffectLayer: true, layeredPuppet: true
        ), .disabled)
        XCTAssertEqual(Policy.effectLayerCompositeMode(blendMode: .translucent, offscreenBlend: .translucent),
                       .premultipliedOver)
        XCTAssertEqual(Policy.effectLayerCompositeMode(blendMode: .translucent, offscreenBlend: .disabled),
                       .straightAlphaOver)
        XCTAssertEqual(Policy.effectLayerCompositeMode(blendMode: .additive, offscreenBlend: .disabled),
                       .straightAlphaAdditive)
    }

    func test_effectLayerForcesStraightAlphaMaterialOutput() {
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.materialBlendModeOverride(
                isPassthroughLayer: false,
                copyBackground: true,
                hasEffectLayer: true
            ),
            .disabled
        )
        XCTAssertNil(
            WEPassthroughLayerRenderPolicy.materialBlendModeOverride(
                isPassthroughLayer: false,
                copyBackground: true,
                hasEffectLayer: false
            )
        )
    }

    func test_effectLayerRestoresAuthoredBlendAtFinalComposite() {
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.effectLayerCompositeMode(
                blendMode: .normal
            ),
            .overwrite
        )
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.effectLayerCompositeMode(
                blendMode: .disabled
            ),
            .overwrite
        )
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.effectLayerCompositeMode(
                blendMode: .translucent
            ),
            .straightAlphaOver
        )
        XCTAssertEqual(
            WEPassthroughLayerRenderPolicy.effectLayerCompositeMode(
                blendMode: .additive
            ),
            .straightAlphaAdditive
        )
    }
}
