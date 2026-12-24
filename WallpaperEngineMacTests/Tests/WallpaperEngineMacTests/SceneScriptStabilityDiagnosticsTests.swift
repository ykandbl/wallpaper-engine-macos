import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneScriptStabilityDiagnosticsTests: XCTestCase {
    func testDependencyInspectionReportsKnownDynamicIndicators() {
        let indicators = SceneScriptDependencyIndicators.inspect(
            source: """
            export function update() {
                const target = thisScene.getLayer('Target');
                shared.last = engine.runtime + engine.frametime;
                target.origin.x = input.cursorWorldPosition.x;
                thisScene.playSound('sound.ogg');
                return audio64[3] + Math.random();
            }
            """,
            hasScriptProperties: true,
            hasCursorEvents: true
        )

        XCTAssertTrue(indicators.contains(.timing))
        XCTAssertTrue(indicators.contains(.audio))
        XCTAssertTrue(indicators.contains(.pointer))
        XCTAssertTrue(indicators.contains(.crossLayer))
        XCTAssertTrue(indicators.contains(.sharedState))
        XCTAssertTrue(indicators.contains(.nondeterministic))
        XCTAssertTrue(indicators.contains(.scriptProperties))
        XCTAssertTrue(indicators.contains(.cursorEvents))
        XCTAssertTrue(indicators.contains(.hostActions))
    }

    func testStabilitySummaryIsObservationalAndDistinguishesSignedZero() {
        var diagnostics = SceneScriptStabilityDiagnostics(
            seeds: [
                SceneScriptStabilitySeed(
                    objectID: 1,
                    property: .origin,
                    source: "export function update(value) { return value; }",
                    hasScriptProperties: false,
                    hasCursorEvents: false,
                    initialValue: .string("1 2 3")
                ),
                SceneScriptStabilitySeed(
                    objectID: 2,
                    property: .alpha,
                    source: "export function update() { return engine.runtime; }",
                    hasScriptProperties: false,
                    hasCursorEvents: false,
                    initialValue: .double(1)
                ),
                SceneScriptStabilitySeed(
                    objectID: 3,
                    property: .alpha,
                    source: "export function update(value) { return value; }",
                    hasScriptProperties: false,
                    hasCursorEvents: false,
                    initialValue: .double(-0.0)
                ),
            ],
            frameWindow: 2
        )

        diagnostics.record(
            objectID: 1,
            property: .origin,
            value: .string("1 2 3")
        )
        diagnostics.record(
            objectID: 2,
            property: .alpha,
            value: .double(1)
        )
        diagnostics.record(
            objectID: 3,
            property: .alpha,
            value: .double(0.0)
        )
        XCTAssertNil(diagnostics.finishFrame())

        diagnostics.record(
            objectID: 1,
            property: .origin,
            value: .string("1 2 3")
        )
        diagnostics.record(
            objectID: 2,
            property: .alpha,
            value: .double(1)
        )
        diagnostics.record(
            objectID: 3,
            property: .alpha,
            value: .double(0.0)
        )
        let summary = diagnostics.finishFrame()

        XCTAssertEqual(summary?.frames, 2)
        XCTAssertEqual(summary?.scripts, 3)
        XCTAssertEqual(summary?.samples, 6)
        XCTAssertEqual(summary?.changedSamples, 1)
        XCTAssertEqual(summary?.unchangedSamples, 5)
        XCTAssertEqual(summary?.everChangedScripts, 1)
        XCTAssertEqual(summary?.neverChangedScripts, 2)
        XCTAssertEqual(summary?.scriptsWithKnownDynamicIndicators, 1)
        XCTAssertEqual(
            summary?.observedStableWithoutKnownDynamicIndicators,
            1
        )
        XCTAssertEqual(summary?.candidateLabels, ["1:origin:streak=2"])
    }
}
