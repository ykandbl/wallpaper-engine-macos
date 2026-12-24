import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneStaticUniformCache_PreservationTests: XCTestCase {
    func test_literalConstantSurvivesSameNamedUserOverride() {
        let constants: [String: WESceneSettingValue] = [
            "color": .string("0 0.098039 1"),
            "tolerance": .double(0.29)
        ]
        let overrides: [String: WESceneSettingValue] = [
            "color": .string("0 1 1")
        ]

        let resolved = constants.resolvingUserProperties(overrides)

        XCTAssertEqual(resolved, constants)
    }

    func test_explicitUserReferenceUsesRuntimeOverride() {
        let constants: [String: WESceneSettingValue] = [
            "color": .object([
                "user": .string("keyColor"),
                "value": .string("0 0.098039 1")
            ])
        ]
        let overrides: [String: WESceneSettingValue] = [
            "keyColor": .string("1 0 0")
        ]

        let resolved = constants.resolvingUserProperties(overrides)

        XCTAssertEqual(resolved["color"], .string("1 0 0"))
    }

    func test_unrelatedOverrideIsNotInjectedIntoPassConstants() {
        let constants: [String: WESceneSettingValue] = [
            "alpha": .double(0.5)
        ]
        let overrides: [String: WESceneSettingValue] = [
            "unrelated": .bool(true)
        ]

        let resolved = constants.resolvingUserProperties(overrides)

        XCTAssertEqual(resolved, constants)
        XCTAssertNil(resolved["unrelated"])
    }

    func test_emptyOverridesPreservePassConstants() {
        let constants: [String: WESceneSettingValue] = [
            "enabled": .bool(true),
            "amount": .double(0.75),
            "mode": .int(2)
        ]

        XCTAssertEqual(constants.resolvingUserProperties([:]), constants)
    }

    func test_rebuildWithChangedOverridesReresolvesOnlyExplicitReferences() {
        let constants: [String: WESceneSettingValue] = [
            "amount": .object([
                "user": .string("strength"),
                "value": .double(0.25)
            ]),
            "color": .string("0 0.098039 1")
        ]

        let first = constants.resolvingUserProperties([
            "strength": .double(0.5),
            "color": .string("0 1 1")
        ])
        let rebuilt = constants.resolvingUserProperties([
            "strength": .double(0.9),
            "color": .string("1 0 0")
        ])

        XCTAssertEqual(first["amount"], .double(0.5))
        XCTAssertEqual(rebuilt["amount"], .double(0.9))
        XCTAssertEqual(first["color"], .string("0 0.098039 1"))
        XCTAssertEqual(rebuilt["color"], .string("0 0.098039 1"))
    }
}
