
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class ConditionEvaluatorTests: XCTestCase {

    func testStrictConditionSpellingAndLoopHintRetry() {
        XCTAssertFalse(ConditionEvaluator.evaluate("music.value !== 0", values: ["music": .string("0")]))
        XCTAssertTrue(ConditionEvaluator.evaluate("music.value === 1", values: ["music": .string("1")]))
        XCTAssertTrue(ConditionEvaluator.evaluate("music.value !== 0", values: ["music": .int(2)]))
        let source = "#version 330\n    [loop]\r\n    for (;;) { a[loop] = 1; }"
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: "missing uniform"))
        XCTAssertEqual(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: "syntax error"),
                       "#version 330\nfor (;;) { a[loop] = 1; }")
    }

    func testShortConditionsResolveOnlyDeclaredControls() throws {
        let project = Data(#"""
        {"general":{"properties":{
           "clock":{"type":"bool","value":true},
           "x":{"type":"slider","condition":"clock"},
           "y":{"type":"slider","condition":"clock.value"},
           "track":{"type":"combo","value":0},
           "volume":{"type":"slider","condition":"track != 0"},
           "unknown":{"type":"slider","condition":"garbage"}
        }}}
        """#.utf8)
        let fields = WEPropertyParser.parse(projectData: project)
        func condition(_ id: String) -> String? { fields.first { $0.id == id }?.condition }
        XCTAssertEqual(condition("x"), "clock.value")
        XCTAssertEqual(condition("y"), "clock.value")
        XCTAssertEqual(condition("unknown"), "garbage")
        XCTAssertFalse(ConditionEvaluator.evaluate(condition("x"), values: ["clock": .bool(false)]))
        XCTAssertFalse(ConditionEvaluator.evaluate(condition("volume"), values: ["track": .string("0")]))
        XCTAssertTrue(ConditionEvaluator.evaluate(condition("volume"), values: ["track": .string("1")]))
    }

    func testQuotedCategoriesAndDependentFields() {
        let expression = "(category.value == 'weather' || category.value == 'all') && snow.value && strength.value > 0"
        var values: [String: WEPropertyValue] = ["category": .string("actor"), "snow": .bool(true), "strength": .float(2)]
        XCTAssertEqual(ConditionEvaluator.parse(expression)?.dependencies, ["snow", "category", "strength"])
        XCTAssertFalse(ConditionEvaluator.evaluate(expression, values: values))
        values["category"] = .string("all")
        XCTAssertTrue(ConditionEvaluator.evaluate(expression, values: values))
        values["strength"] = .float(0)
        XCTAssertFalse(ConditionEvaluator.evaluate(expression, values: values))
        XCTAssertTrue(ConditionEvaluator.evaluate("snow.value || snow.value && false", values: values))
        XCTAssertNil(ConditionEvaluator.parse("(snow.value || false"))
        XCTAssertNil(ConditionEvaluator.parse("snow.value && arbitrary()"))
        XCTAssertNil(ConditionEvaluator.parse(String(repeating: "(", count: 100) + "true" + String(repeating: ")", count: 100)))
    }

    func testWorkshopLocaleAndUnderlyingOptionValuesAreSeparate() {
        let data = Data(#"""
        {"general":{"localization":{"zh-chs":{"user_mode":"**模式**","fast":"快速"},
        "zh-cht":{"user_mode":"模式選擇"},"en-us":{"user_mode":"Mode","fast":"Fast"}},
        "properties":{"mode":{"type":"combo","text":"user_mode","value":"high",
        "options":[{"label":"fast","value":"high"}]}}}}
        """#.utf8)
        let panel = WEPropertyParser.parse(projectData: data, languages: ["zh-Hans-CN"])
        XCTAssertEqual(panel.first?.text, "模式")
        XCTAssertEqual(panel.first?.comboOptions, [WEComboOption(label: "快速", value: "high")])
        XCTAssertEqual(panel.first?.defaultValue, .string("high"))
        let other = WEPropertyParser.parse(projectData: data, languages: ["zh-TW"])
        XCTAssertEqual(other.first?.text, "模式選擇")
        XCTAssertEqual(other.first?.comboOptions?.first?.label, "Fast")
    }

    func testManyFragmentScalarsUseOneBlockButKeepSamplersSeparate() {
        let declarations = (0..<34).map { "uniform float g_control\($0); // parameter" }.joined(separator: "\n")
        let sample = "uniform sampler2D g_Texture0;\n" + declarations
        let output = WPEShaderPreprocessor.packFragmentScalars(sample)
        XCTAssertTrue(output.contains("layout(std140) uniform WEFragmentParameters"))
        XCTAssertTrue(output.contains("uniform sampler2D g_Texture0;"))
        XCTAssertTrue(output.contains("float g_control33;"))
        XCTAssertEqual(WPEShaderPreprocessor.packFragmentScalars("uniform float g_control;"), "uniform float g_control;")
        let conditional = declarations + "\n#if OTHER\nuniform float extra;\n#endif"
        XCTAssertEqual(WPEShaderPreprocessor.packFragmentScalars(conditional), conditional)
    }

    override func setUp() {
        super.setUp()
        ConditionEvaluator._resetWarningDedupForTesting()
        ChainedConditionEvaluator._resetCycleWarningDedupForTesting()
    }

    // MARK: - Property 4 — Empty / Nil → True

    func test_P4_nilExpressionIsAlwaysTrue() {
        XCTAssertTrue(ConditionEvaluator.evaluate(nil, values: [:]))
    }

    func test_P4_emptyExpressionIsAlwaysTrue() {
        XCTAssertTrue(ConditionEvaluator.evaluate("", values: [:]))
    }

    func test_P4_whitespaceOnlyExpressionIsAlwaysTrue() {
        XCTAssertTrue(ConditionEvaluator.evaluate("   ", values: [:]))
    }

    // MARK: - Property 5 — Truthy Form (<key>.value)

    func test_P5_boolTrueIsTruthy() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "miku.value", values: ["miku": .bool(true)]
        ))
    }

    func test_P5_boolFalseIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "miku.value", values: ["miku": .bool(false)]
        ))
    }

    func test_P5_intZeroIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "x.value", values: ["x": .int(0)]
        ))
    }

    func test_P5_intNonZeroIsTruthy() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.value", values: ["x": .int(7)]
        ))
    }

    func test_P5_floatZeroIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "x.value", values: ["x": .float(0.0)]
        ))
    }

    func test_P5_floatNonZeroIsTruthy() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.value", values: ["x": .float(0.001)]
        ))
    }

    func test_P5_stringEmptyIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "s.value", values: ["s": .string("")]
        ))
    }

    func test_P5_stringZeroIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "s.value", values: ["s": .string("0")]
        ))
    }

    func test_P5_stringFalseIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "s.value", values: ["s": .string("false")]
        ))
    }

    func test_P5_stringFalseCapitalIsFalsy() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "s.value", values: ["s": .string("False")]
        ))
    }

    func test_P5_stringNonEmptyIsTruthy() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "s.value", values: ["s": .string("hello")]
        ))
    }

    // MARK: - Property 6 — Equality Form (<key>.value==<literal>)

    func test_P6_intEqualsLiteralOne() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.value==1", values: ["x": .int(1)]
        ))
    }

    func test_P6_intEqualsLiteralZeroNotMatchOne() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "x.value==1", values: ["x": .int(0)]
        ))
    }

    func test_P6_floatIntegralFormatsAsInt() {
        // dump only ever has integer literals like "0" / "1"; floats
        // that are integral should compare via String(Int(d)).
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.value==0", values: ["x": .float(0.0)]
        ))
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.value==1", values: ["x": .float(1.0)]
        ))
    }

    func test_P6_stringExactEquals() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "mode.value==1", values: ["mode": .string("1")]
        ))
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "mode.value==1", values: ["mode": .string("2")]
        ))
    }

    func test_P6_leadingNotNegatesWholeEqualityExpression() {
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "!dibu.value==0", values: ["dibu": .string("0")]
        ))
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "!dibu.value==0", values: ["dibu": .string("1")]
        ))
    }

    func test_P6_notEqualsAndNotTruthyForms() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "mode.value != 0", values: ["mode": .string("1")]
        ))
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "!enabled.value", values: ["enabled": .bool(true)]
        ))
    }

    func test_falseConstantIsHidden() {
        XCTAssertFalse(ConditionEvaluator.evaluate("false", values: [:]))
        XCTAssertTrue(ConditionEvaluator.evaluate("true", values: [:]))
    }

    func test_P6_dump_3219908811_combinedComboCondition() {
        // Real example: newproperty25.condition = "newproperty27.value==0"
        // newproperty27 is a combo with default value "0"
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "newproperty27.value==0",
            values: ["newproperty27": .string("0")]
        ))
        XCTAssertFalse(ConditionEvaluator.evaluate(
            "newproperty27.value==0",
            values: ["newproperty27": .string("1")]
        ))
    }


    func test_missingKeyReturnsTrueAndLogsOnce() {
        // Key not present in values → safe fallback true
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "ghost.value", values: [:]
        ))
        // calling again should not re-emit warning (dedup verified
        // by absence of crash; emission count not directly checked
        // but state machine must stay consistent)
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "ghost.value", values: [:]
        ))
    }

    func test_grammarMismatchReturnsTrue() {
        // Random text that doesn't match the whitelist
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "foo bar baz", values: [:]
        ))
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.notvalue", values: ["x": .bool(true)]
        ))
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "x.value!=0", values: ["x": .int(1)]
        ))
    }

    func test_colorTypeReturnsTrueWithWarning() {
        // Color is not a valid condition dependency; safe fallback.
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "tint.value", values: ["tint": .color(r: 1, g: 0, b: 0)]
        ))
    }

    func test_invalidIdentifierStartingWithDigit() {
        XCTAssertTrue(ConditionEvaluator.evaluate(
            "1bad.value", values: ["1bad": .bool(true)]
        ))
    }

    // MARK: - Parse output shape (used by chained evaluator)

    func test_parseTruthyForm() {
        XCTAssertEqual(
            ConditionEvaluator.parse("miku.value"),
            .truthy(key: "miku")
        )
    }

    func test_parseEqualsForm() {
        XCTAssertEqual(
            ConditionEvaluator.parse("newproperty27.value==0"),
            .equals(key: "newproperty27", literal: "0")
        )
    }

    func test_parseLeadingNotEqualsForm() {
        XCTAssertEqual(
            ConditionEvaluator.parse("!dibu.value==0"),
            .notEquals(key: "dibu", literal: "0")
        )
    }

    func test_parseEmptyReturnsNil() {
        XCTAssertNil(ConditionEvaluator.parse(nil))
        XCTAssertNil(ConditionEvaluator.parse(""))
        XCTAssertNil(ConditionEvaluator.parse("   "))
    }

    func test_parseInvalidReturnsNil() {
        XCTAssertNil(ConditionEvaluator.parse("garbage"))
        XCTAssertNil(ConditionEvaluator.parse("x.notvalue!=0"))
    }

    func test_parseNotEqualsForm() {
        XCTAssertEqual(
            ConditionEvaluator.parse("x.value!=0"),
            .notEquals(key: "x", literal: "0")
        )
    }
}

// MARK: - ChainedConditionEvaluator

final class ChainedConditionEvaluatorTests: XCTestCase {

    override func setUp() {
        super.setUp()
        ConditionEvaluator._resetWarningDedupForTesting()
        ChainedConditionEvaluator._resetCycleWarningDedupForTesting()
    }

    // MARK: - Helper

    private func descriptor(
        id: String,
        condition: String? = nil,
        type: WEPropertyType = .bool,
        defaultValue: WEPropertyValue = .bool(false)
    ) -> WEPropertyDescriptor {
        WEPropertyDescriptor(
            id: id, type: type, text: id, order: nil,
            defaultValue: defaultValue,
            condition: condition
        )
    }

    // MARK: - Visibility on simple inputs

    func test_noConditionAlwaysVisible() {
        let prop = descriptor(id: "x", condition: nil)
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(prop, allProps: [prop], values: [:]))
    }

    func test_emptyConditionAlwaysVisible() {
        let prop = descriptor(id: "x", condition: "")
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(prop, allProps: [prop], values: [:]))
    }

    func test_truthyHonored() {
        let master = descriptor(id: "miku", condition: nil)
        let child = descriptor(id: "child", condition: "miku.value")

        XCTAssertTrue(ChainedConditionEvaluator.isVisible(
            child, allProps: [master, child],
            values: ["miku": .bool(true)]
        ))
        XCTAssertFalse(ChainedConditionEvaluator.isVisible(
            child, allProps: [master, child],
            values: ["miku": .bool(false)]
        ))
    }

    // MARK: - Property 10 — Chained Propagation

    func test_P10_chainedPropagationMasterFalseHidesAllDescendants() {
        // M (no condition) ← C1 (depends on M) ← C2 (depends on C1)
        let m = descriptor(id: "M", condition: nil)
        let c1 = descriptor(id: "C1", condition: "M.value")
        let c2 = descriptor(id: "C2", condition: "C1.value")
        let all = [m, c1, c2]

        let valsFalse: [String: WEPropertyValue] = ["M": .bool(false), "C1": .bool(true), "C2": .bool(true)]
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(m, allProps: all, values: valsFalse))
        XCTAssertFalse(ChainedConditionEvaluator.isVisible(c1, allProps: all, values: valsFalse))
        XCTAssertFalse(ChainedConditionEvaluator.isVisible(c2, allProps: all, values: valsFalse))

        let valsTrue: [String: WEPropertyValue] = ["M": .bool(true), "C1": .bool(true), "C2": .bool(true)]
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(c1, allProps: all, values: valsTrue))
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(c2, allProps: all, values: valsTrue))
    }

    func test_P10_chainBreaksAtMiddleNode() {
        // M (true) — visible.
        // C1.condition = "M.value" → C1 visible iff M.value is truthy.
        // C2.condition = "C1.value" → C2 visible iff C1.value (the
        // CURRENT value, not C1's visibility) is truthy AND C1 itself
        // is visible.
        //
        // With M.value=true, C1.value=false, C2.value=true:
        //   M:  visible (no condition).
        //   C1: condition "M.value" evaluates true → C1 visible.
        //       (Note: C1's OWN current value is false, but a property
        //       being visible has nothing to do with whether its own
        //       toggle is on; C1 is the toggle, the user can see it
        //       and toggle it.)
        //   C2: depends on C1. ChainedEvaluator recurses to C1, finds
        //       it visible, then evaluates C2's own condition
        //       "C1.value" → C1.value is false → C2 hidden.
        let m = descriptor(id: "M", condition: nil)
        let c1 = descriptor(id: "C1", condition: "M.value")
        let c2 = descriptor(id: "C2", condition: "C1.value")
        let all = [m, c1, c2]

        let vals: [String: WEPropertyValue] = ["M": .bool(true), "C1": .bool(false), "C2": .bool(true)]

        XCTAssertTrue(ChainedConditionEvaluator.isVisible(m, allProps: all, values: vals))
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(c1, allProps: all, values: vals))
        XCTAssertFalse(ChainedConditionEvaluator.isVisible(c2, allProps: all, values: vals))
    }

    // MARK: - Batched visibility evaluation

    func test_conditionDependencyKeysCollectsEverySupportedReferenceForm() {
        let properties = [
            descriptor(id: "truthy", condition: "alpha.value"),
            descriptor(id: "notTruthy", condition: "!beta.value"),
            descriptor(id: "equals", condition: "gamma.value==1"),
            descriptor(id: "notEquals", condition: "delta.value!=off"),
            descriptor(id: "constantTrue", condition: "true"),
            descriptor(id: "constantFalse", condition: "false"),
            descriptor(id: "empty", condition: ""),
            descriptor(id: "invalid", condition: "not valid")
        ]

        XCTAssertEqual(
            ChainedConditionEvaluator.conditionDependencyKeys(in: properties),
            Set(["alpha", "beta", "gamma", "delta"])
        )
    }

    func test_visiblePropertiesMatchesIndividualEvaluation() {
        let master = descriptor(id: "master")
        let child = descriptor(id: "child", condition: "master.value")
        let grandchild = descriptor(id: "grandchild", condition: "child.value==1")
        let hidden = descriptor(id: "hidden", condition: "false")
        let malformed = descriptor(id: "malformed", condition: "not valid")
        let cycleA = descriptor(id: "cycleA", condition: "cycleB.value")
        let cycleB = descriptor(id: "cycleB", condition: "cycleA.value")
        let properties = [
            master, child, grandchild, hidden, malformed, cycleA, cycleB
        ]
        let values: [String: WEPropertyValue] = [
            "master": .bool(true),
            "child": .int(1),
            "cycleA": .bool(true),
            "cycleB": .bool(true)
        ]

        let expected = properties.filter {
            ChainedConditionEvaluator.isVisible(
                $0,
                allProps: properties,
                values: values
            )
        }
        XCTAssertEqual(
            ChainedConditionEvaluator.visibleProperties(
                in: properties,
                values: values
            ),
            expected
        )
    }

    func test_visiblePropertiesPreservesFirstMatchForDuplicateIDs() {
        let firstDuplicate = descriptor(id: "duplicate", condition: "false")
        let secondDuplicate = descriptor(id: "duplicate", condition: nil)
        let child = descriptor(id: "child", condition: "duplicate.value")
        let properties = [firstDuplicate, secondDuplicate, child]
        let values: [String: WEPropertyValue] = ["duplicate": .bool(true)]

        let visible = ChainedConditionEvaluator.visibleProperties(
            in: properties,
            values: values
        )

        XCTAssertEqual(visible, [secondDuplicate])
        XCTAssertFalse(ChainedConditionEvaluator.isVisible(
            child,
            allProps: properties,
            values: values
        ))
    }

    // MARK: - Property 7 — Cycle Safe

    func test_P7_directCycleReturnsTrueAndDoesNotInfiniteRecurse() {
        // P → Q → P (depth 2 cycle)
        let p = descriptor(id: "P", condition: "Q.value")
        let q = descriptor(id: "Q", condition: "P.value")
        let all = [p, q]
        let vals: [String: WEPropertyValue] = ["P": .bool(true), "Q": .bool(true)]

        // Must terminate (no stack overflow) and return true (safe fallback)
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(p, allProps: all, values: vals))
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(q, allProps: all, values: vals))
    }

    func test_P7_selfReferenceCycleReturnsTrue() {
        // P depends on P
        let p = descriptor(id: "P", condition: "P.value")
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(p, allProps: [p], values: ["P": .bool(true)]))
    }

    func test_P7_threeNodeCycleTerminates() {
        // A → B → C → A
        let a = descriptor(id: "A", condition: "B.value")
        let b = descriptor(id: "B", condition: "C.value")
        let c = descriptor(id: "C", condition: "A.value")
        let all = [a, b, c]
        let vals: [String: WEPropertyValue] = ["A": .bool(true), "B": .bool(true), "C": .bool(true)]

        // No stack overflow; result is safe fallback true (cycle implies
        // we cannot evaluate; the chain returns true on the cycle entry).
        XCTAssertTrue(ChainedConditionEvaluator.isVisible(a, allProps: all, values: vals))
    }

    // MARK: - Real dump scenarios

    func test_dump_3219908811_combinedComboMaster() {
        // newproperty27 is combo (default "0") with no condition.
        // newproperty25.condition = "newproperty27.value==0" — visible
        // when combo is in mode 0; hidden when combo is in mode 1.
        let combo = descriptor(
            id: "newproperty27",
            condition: nil,
            type: .combo,
            defaultValue: .string("0")
        )
        let dependent = descriptor(id: "newproperty25", condition: "newproperty27.value==0")
        let all = [combo, dependent]

        XCTAssertTrue(ChainedConditionEvaluator.isVisible(
            dependent, allProps: all,
            values: ["newproperty27": .string("0"), "newproperty25": .bool(true)]
        ))
        XCTAssertFalse(ChainedConditionEvaluator.isVisible(
            dependent, allProps: all,
            values: ["newproperty27": .string("1"), "newproperty25": .bool(true)]
        ))
    }
}
