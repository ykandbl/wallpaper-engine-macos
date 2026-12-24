import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneConditionalVisibilityTests: XCTestCase {

    func test_nestedVisibleBindingRetainsNameConditionAndFallback() throws {
        let data = Data(#"""
        {
          "id": 547,
          "name": "LonelyCAT CN",
          "visible": {
            "user": { "name": "language", "condition": "3" },
            "value": false
          }
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertFalse(object.visible)
        XCTAssertEqual(object.visibleUserPropertyName, "language")
        XCTAssertEqual(object.visibleUserPropertyCondition, .string("3"))
    }

    func test_nestedEffectBindingRetainsNameConditionAndFallback() throws {
        let data = Data(#"""
        {
          "id": 117,
          "visible": {
            "user": { "name": "barstyle", "condition": "2" },
            "value": false
          }
        }
        """#.utf8)

        let effect = try JSONDecoder().decode(WESceneEffect.self, from: data)

        XCTAssertFalse(effect.visible)
        XCTAssertEqual(effect.visibleUserPropertyName, "barstyle")
        XCTAssertEqual(effect.visibleUserPropertyCondition, .string("2"))
        XCTAssertFalse(effect.visibilityRule.isPermanentlyHidden)
        XCTAssertTrue(effect.visibilityRule.resolve(overrides: [
            "barstyle": .int(2),
        ]))
        XCTAssertFalse(effect.visibilityRule.resolve(overrides: [
            "barstyle": .int(1),
        ]))
    }

    func test_directObjectAndEffectBindingsRetainPropertyName() throws {
        let object = try JSONDecoder().decode(
            WESceneObject.self,
            from: Data(#"""
            {
              "id": 1,
              "visible": { "user": "showObject", "value": false }
            }
            """#.utf8)
        )
        let effect = try JSONDecoder().decode(
            WESceneEffect.self,
            from: Data(#"""
            {
              "id": 2,
              "visible": { "user": "showEffect", "value": true }
            }
            """#.utf8)
        )

        XCTAssertFalse(object.visible)
        XCTAssertEqual(object.visibleUserPropertyName, "showObject")
        XCTAssertNil(object.visibleUserPropertyCondition)
        XCTAssertTrue(effect.visible)
        XCTAssertEqual(effect.visibleUserPropertyName, "showEffect")
        XCTAssertNil(effect.visibleUserPropertyCondition)

        let objectRoundTrip = try JSONDecoder().decode(
            WESceneObject.self,
            from: JSONEncoder().encode(object)
        )
        let effectRoundTrip = try JSONDecoder().decode(
            WESceneEffect.self,
            from: JSONEncoder().encode(effect)
        )
        XCTAssertEqual(objectRoundTrip.visibleUserPropertyName, "showObject")
        XCTAssertNil(objectRoundTrip.visibleUserPropertyCondition)
        XCTAssertEqual(effectRoundTrip.visibleUserPropertyName, "showEffect")
        XCTAssertNil(effectRoundTrip.visibleUserPropertyCondition)
    }

    func test_objectAndEffectConditionalBindingsRoundTrip() throws {
        let object = WESceneObject(
            id: 11,
            visible: false,
            visibleUserPropertyName: "language",
            visibleUserPropertyCondition: .string("3")
        )
        let effect = WESceneEffect(
            id: 12,
            visible: true,
            visibleUserPropertyName: "barstyle",
            visibleUserPropertyCondition: .int(2)
        )

        let objectRoundTrip = try JSONDecoder().decode(
            WESceneObject.self,
            from: JSONEncoder().encode(object)
        )
        let effectRoundTrip = try JSONDecoder().decode(
            WESceneEffect.self,
            from: JSONEncoder().encode(effect)
        )

        XCTAssertFalse(objectRoundTrip.visible)
        XCTAssertEqual(objectRoundTrip.visibleUserPropertyName, "language")
        XCTAssertEqual(objectRoundTrip.visibleUserPropertyCondition, .string("3"))
        XCTAssertTrue(effectRoundTrip.visible)
        XCTAssertEqual(effectRoundTrip.visibleUserPropertyName, "barstyle")
        XCTAssertEqual(effectRoundTrip.visibleUserPropertyCondition, .int(2))
    }

    func test_sixLanguageBranchesResolveExactlyOneWholeSubtree() {
        var objects: [WESceneObject] = []
        for language in 1...6 {
            let rootID = language * 100
            var root = WESceneObject(
                id: rootID,
                visible: language == 1,
                image: "root.json",
                visibleUserPropertyName: "language"
            )
            root.visibleUserPropertyCondition = .string(String(language))
            objects.append(root)
            objects.append(WESceneObject(
                id: rootID + 1,
                visible: true,
                image: "ripple.json",
                parent: rootID
            ))
        }

        let resolved = WEEffectiveVisibilityResolver.resolve(objects: objects)

        for selectedLanguage in 1...6 {
            let overrides = ["language": WESceneSettingValue.string(String(selectedLanguage))]
            let visibleIDs = resolved.compactMap { id, visibility in
                visibility.resolve(overrides: overrides) ? id : nil
            }
            XCTAssertEqual(
                Set(visibleIDs),
                Set([selectedLanguage * 100, selectedLanguage * 100 + 1])
            )
        }
    }

    func test_staticHiddenAncestorPermanentlyHidesDescendant() {
        let objects = [
            WESceneObject(id: 1, visible: false),
            WESceneObject(id: 2, visible: true, image: "child.json", parent: 1),
        ]

        let resolved = WEEffectiveVisibilityResolver.resolve(objects: objects)

        XCTAssertEqual(resolved[2]?.isPermanentlyHidden, true)
        XCTAssertEqual(resolved[2]?.resolve(overrides: [:]), false)
    }

    func test_dynamicHiddenAncestorMustRemainLoadableAndCanBecomeVisible() {
        var parent = WESceneObject(
            id: 1,
            visible: false,
            visibleUserPropertyName: "enabled"
        )
        parent.visibleUserPropertyCondition = nil
        let child = WESceneObject(
            id: 2,
            visible: true,
            image: "child.json",
            parent: 1
        )

        let resolved = WEEffectiveVisibilityResolver.resolve(objects: [parent, child])

        XCTAssertEqual(resolved[2]?.isPermanentlyHidden, false)
        XCTAssertEqual(
            resolved[2]?.resolve(overrides: ["enabled": .double(0)]),
            false
        )
        XCTAssertEqual(
            resolved[2]?.resolve(overrides: ["enabled": .double(1)]),
            true
        )
    }

    func test_scriptedHiddenAncestorMustRemainLoadable() {
        let script = WEScenePropertyScript(
            source: "export function update(value) { return value; }",
            scriptProperties: [:],
            initialValue: .bool(false)
        )
        let parent = WESceneObject(
            id: 1,
            visible: false,
            propertyScripts: [.visible: script]
        )
        let child = WESceneObject(
            id: 2,
            visible: true,
            image: "child.json",
            parent: 1
        )

        let resolved = WEEffectiveVisibilityResolver.resolve(
            objects: [parent, child]
        )

        XCTAssertEqual(resolved[2]?.isPermanentlyHidden, false)
        XCTAssertEqual(resolved[2]?.resolve(overrides: [:]), false)
    }

    func test_missingParentAndCycleTerminateConservatively() {
        let missing = WESceneObject(id: 1, visible: true, parent: 999)
        let a = WESceneObject(id: 2, visible: true, parent: 3)
        let b = WESceneObject(id: 3, visible: true, parent: 2)

        let resolved = WEEffectiveVisibilityResolver.resolve(objects: [missing, a, b])

        XCTAssertEqual(resolved[1]?.resolve(overrides: [:]), true)
        XCTAssertEqual(resolved[2]?.resolve(overrides: [:]), true)
        XCTAssertEqual(resolved[3]?.resolve(overrides: [:]), true)
    }

    func test_cycleDoesNotPromoteOneObjectsStaticFalseToItsPeers() {
        let hidden = WESceneObject(id: 1, visible: false, parent: 2)
        let visible = WESceneObject(id: 2, visible: true, parent: 1)
        let descendant = WESceneObject(id: 3, visible: true, parent: 2)

        let resolved = WEEffectiveVisibilityResolver.resolve(
            objects: [hidden, visible, descendant]
        )

        // Each malformed chain fails open to its own known rule. The hidden
        // object's own literal false remains authoritative, but it cannot
        // permanently prune peers reached only through the cycle.
        XCTAssertEqual(resolved[1]?.isPermanentlyHidden, true)
        XCTAssertEqual(resolved[1]?.resolve(overrides: [:]), false)
        XCTAssertEqual(resolved[2]?.isPermanentlyHidden, false)
        XCTAssertEqual(resolved[2]?.resolve(overrides: [:]), true)
        XCTAssertEqual(resolved[3]?.isPermanentlyHidden, false)
        XCTAssertEqual(resolved[3]?.resolve(overrides: [:]), true)
    }

    func test_missingParentKeepsObjectsOwnStaticVisibility() {
        let object = WESceneObject(id: 1, visible: false, parent: 999)

        let resolved = WEEffectiveVisibilityResolver.resolve(objects: [object])

        XCTAssertEqual(resolved[1]?.isPermanentlyHidden, true)
        XCTAssertEqual(resolved[1]?.resolve(overrides: [:]), false)
    }

    func test_userSettingValueResolvesDirectAndRecursiveFallbackBindings() {
        let direct: WESceneSettingValue = .object([
            "user": .string("opacity"),
            "value": .double(1),
        ])
        XCTAssertEqual(
            direct.resolvingUserProperties(["opacity": .double(0.35)]),
            .double(0.35)
        )

        let recursive: WESceneSettingValue = .object([
            "user": .string("outer"),
            "value": .object([
                "user": .string("inner"),
                "value": .bool(false),
            ]),
        ])
        XCTAssertEqual(
            recursive.resolvingUserProperties(["inner": .bool(true)]),
            .bool(true)
        )
    }

    func test_conditionalBindingRecursivelyResolvesRuntimeWrapper() {
        let conditional: WESceneSettingValue = .object([
            "user": .object([
                "name": .string("language"),
                "condition": .string("3"),
            ]),
            "value": .bool(false),
        ])
        let runtimeWrapper: WESceneSettingValue = .object([
            "user": .string("selectedLanguage"),
            "value": .string("1"),
        ])

        XCTAssertEqual(
            conditional.resolvingUserProperties([
                "language": runtimeWrapper,
                "selectedLanguage": .int(3),
            ]),
            .bool(true)
        )
    }

    func test_recursiveOverrideCycleTerminatesAtFallback() {
        let recursive: WESceneSettingValue = .object([
            "user": .string("loop"),
            "value": .bool(true),
        ])

        let result = recursive.resolvingUserProperties(["loop": recursive])

        XCTAssertEqual(result.resolvedBoolValue, true)
    }

    func test_alphaBindingRetainsPropertyName() throws {
        let data = Data(#"""
        {
          "id": 312,
          "alpha": { "user": "clockopacity", "value": 1.0 }
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(object.alpha, 1, accuracy: 0.0001)
        XCTAssertEqual(object.alphaUserPropertyName, "clockopacity")
    }
}
