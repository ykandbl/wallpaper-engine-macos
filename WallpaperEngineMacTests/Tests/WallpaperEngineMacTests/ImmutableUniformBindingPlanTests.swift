import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class ImmutableUniformBindingPlanTests: XCTestCase {
    func testDirectUniformNameKeepsPriorityOverMaterialName() {
        let plan = WEUniformConstantLookupPlan(
            uniformName: "g_Value",
            materialName: "ui_value",
            constantValues: [
                "g_Value": .string("1 2"),
                "ui_value": .string("3 4"),
            ]
        )

        XCTAssertEqual(plan.baselineValue, .string("1 2"))
        XCTAssertEqual(
            plan.resolve(in: [
                "g_Value": .string("5 6"),
                "ui_value": .string("7 8"),
            ]),
            .string("5 6")
        )
    }

    func testMaterialFallbackStillObservesRuntimeMutation() {
        let plan = WEUniformConstantLookupPlan(
            uniformName: "g_Value",
            materialName: "ui_value",
            constantValues: ["ui_value": .double(0.25)]
        )

        XCTAssertEqual(plan.baselineValue, .double(0.25))
        XCTAssertEqual(
            plan.resolve(in: ["ui_value": .double(0.75)]),
            .double(0.75)
        )
    }

    func testBaselineUsesAuthoredFallbackWithoutFreezingUserValue() {
        let envelope: WESceneSettingValue = .object([
            "user": .string("strength"),
            "value": .double(0.4),
        ])
        let plan = WEUniformConstantLookupPlan(
            uniformName: "g_Strength",
            materialName: nil,
            constantValues: ["g_Strength": envelope]
        )

        XCTAssertEqual(plan.baselineValue, .double(0.4))
        XCTAssertEqual(
            plan.resolve(in: ["g_Strength": .double(0.9)]),
            .double(0.9)
        )
    }

    func testTextureSlotParserAcceptsOnlyExactLogicalBindings() {
        XCTAssertEqual(WEUniformBindingNamePlan.textureSlot("g_Texture0"), 0)
        XCTAssertEqual(WEUniformBindingNamePlan.textureSlot("g_Texture12"), 12)
        XCTAssertNil(WEUniformBindingNamePlan.textureSlot("g_Texture"))
        XCTAssertNil(
            WEUniformBindingNamePlan.textureSlot("g_Texture2Resolution")
        )
        XCTAssertNil(WEUniformBindingNamePlan.textureSlot("other_Texture2"))
    }

    func testPreparedStandardUniformPlanClassifiesDirectBindings() {
        let expected: [(String, WEStandardUniformBindingPlan)] = [
            ("g_ModelViewProjectionMatrix", .modelViewProjectionMatrix),
            ("g_ModelViewProjectionMatrixInverse", .modelViewProjectionMatrixInverse),
            ("g_ViewProjectionMatrix", .viewProjectionMatrix),
            ("g_ModelMatrix", .modelMatrix),
            ("g_EffectTextureProjectionMatrix", .effectTextureProjectionMatrix),
            ("g_EffectTextureProjectionMatrixInverse", .effectTextureProjectionMatrix),
            ("g_Time", .time),
            ("g_Daytime", .daytime),
            ("g_PointerPosition", .pointerPosition),
            ("g_Color4", .color4),
            ("g_EyePosition", .eyePosition),
            ("g_OrientationUp", .orientationUp),
            ("g_OrientationRight", .orientationRight),
            ("g_OrientationForward", .orientationForward),
            ("g_ViewUp", .viewUp),
            ("g_ViewRight", .viewRight),
            ("g_RenderVar0", .renderVar0),
            ("g_RenderVar1", .renderVar1),
            ("g_Texture0Rotation", .texture0Rotation),
            ("g_Texture0Translation", .texture0Translation),
            ("g_Texture12Resolution", .textureResolution(12)),
            ("g_Texture+2Resolution", .textureResolution(2)),
            ("g_Texture-2Resolution", .textureResolution(-2)),
        ]

        for (name, plan) in expected {
            XCTAssertEqual(WEStandardUniformBindingPlan(name: name), plan, name)
        }
    }

    func testPreparedStandardUniformPlanPreservesAudioPrefixFallback() {
        XCTAssertEqual(
            WEStandardUniformBindingPlan(name: "g_AudioSpectrum16Left"),
            .audioSpectrum16
        )
        XCTAssertEqual(
            WEStandardUniformBindingPlan(name: "g_AudioSpectrum32Right"),
            .audioSpectrum32
        )
        XCTAssertEqual(
            WEStandardUniformBindingPlan(name: "g_AudioSpectrum64Left"),
            .audioSpectrum64
        )
        XCTAssertEqual(
            WEStandardUniformBindingPlan(name: "g_AudioSpectrumUnexpected"),
            .unknownAudioSpectrum
        )
        XCTAssertEqual(
            WEStandardUniformBindingPlan(name: "g_TextureResolution"),
            .none
        )
        XCTAssertEqual(
            WEStandardUniformBindingPlan(name: "g_Texture2ResolutionExtra"),
            .none
        )
        XCTAssertEqual(WEStandardUniformBindingPlan(name: "g_TimeExtra"), .none)
    }

    func testPreparedEffectTexturePlanMatchesLegacyMetadataLookups() {
        let userProperties = [
            0: "baseTexture",
            2: "maskTexture",
            -2: "signedTexture",
        ]
        let clampModes = [
            "g_Texture0": false,
            "g_Texture2": true,
            "g_Texture-2": true,
            "customSampler": true,
        ]
        let names = [
            "g_Texture0",
            "g_Texture2",
            "g_Texture-2",
            "g_Texture+2",
            "g_Texture",
            "g_Texture2Extra",
            "customSampler",
        ]

        for name in names {
            let legacySlot = WEUniformBindingNamePlan.textureSlot(name)
            let plan = WEEffectTextureBindingLookupPlan(
                bindingName: name,
                userTexturePropertiesBySlot: userProperties,
                clampUVsByName: clampModes
            )

            XCTAssertEqual(plan.bindingName, name)
            XCTAssertEqual(plan.logicalSlot, legacySlot, name)
            XCTAssertEqual(
                plan.userPropertyName,
                legacySlot.flatMap { userProperties[$0] },
                name
            )
            XCTAssertEqual(plan.clampsUVs, clampModes[name] == true, name)
        }
    }
}
