import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneScriptHostRuntimeTests: XCTestCase {
    func testIdenticalPropertySourceSharesFactoryButKeepsInstanceStateIsolated() {
        let engine = ScriptEngine()
        let source = #"""
        let calls = 0;
        export var scriptProperties = createScriptProperties()
            .addSlider({name: 'offset', value: 0})
            .finish();
        export function update(value) {
            calls += 1;
            return value + calls + scriptProperties.offset;
        }
        """#
        let first = engine.createPropertyScript(
            source: source,
            scriptProperties: ["offset": 2.0],
            initialValue: 1.0,
            layerSeed: layer(id: 1, name: "First"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        let second = engine.createPropertyScript(
            source: source,
            scriptProperties: ["offset": 20.0],
            initialValue: 10.0,
            layerSeed: layer(id: 2, name: "Second"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        XCTAssertEqual(engine.cachedPropertyScriptFactoryCount, 1)

        engine.tickLayer(
            handle: first,
            time: 0,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        engine.tickLayer(
            handle: second,
            time: 0,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(
            engine.propertyValue(handle: first, property: .alpha),
            .double(4)
        )
        XCTAssertEqual(
            engine.propertyValue(handle: second, property: .alpha),
            .double(31)
        )

        engine.tickLayer(
            handle: first,
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        engine.tickLayer(
            handle: second,
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(
            engine.propertyValue(handle: first, property: .alpha),
            .double(8)
        )
        XCTAssertEqual(
            engine.propertyValue(handle: second, property: .alpha),
            .double(53)
        )
    }

    func testScriptsShareConfiguredSceneLayers() {
        let engine = ScriptEngine()
        engine.configureSceneLayers(
            [
                layer(id: 1, name: "Controller"),
                layer(id: 2, name: "Target"),
            ],
            canvasSize: SIMD2<Float>(1920, 1080)
        )

        let controller = engine.createPropertyScript(
            source: #"""
            export function init() {
                thisScene.getLayer('Target').visible = false;
            }
            """#,
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 1, name: "Controller"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        let target = engine.createPropertyScript(
            source: "export function update(value) { return thisLayer.visible; }",
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 2, name: "Target"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )

        engine.tickLayer(handle: controller, time: 0, deltaTime: 1.0 / 60, fps: 60)
        engine.tickLayer(handle: target, time: 0, deltaTime: 1.0 / 60, fps: 60)

        XCTAssertEqual(engine.propertyValue(handle: target, property: .visible), .bool(false))
    }

    func testCrossLayerMutationIsExportedWithoutTargetPropertyScript() {
        let engine = ScriptEngine()
        engine.configureSceneLayers(
            [
                layer(id: 1, name: "Controller"),
                layer(id: 2, name: "Target"),
            ],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        let controller = engine.createPropertyScript(
            source: #"""
            export function init() {
                const target = thisScene.getLayer('Target');
                target.origin = new Vec3(40, 50, 0);
                target.visible = false;
            }
            """#,
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 1, name: "Controller"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        _ = engine.drainLayerMutations()

        engine.tickLayer(handle: controller, time: 0, deltaTime: 0, fps: 60)

        let mutations = engine.drainLayerMutations()
        XCTAssertEqual(mutations[2]?[.origin], .array([
            .double(40), .double(50), .double(0),
        ]))
        XCTAssertEqual(mutations[2]?[.visible], .bool(false))
    }

    func testRuntimeReadbackAcknowledgesOnlyItsExactOwnMutation() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                return value.add(new Vec3(1, 2, 3));
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Owned Origin"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )

        _ = engine.tickRuntimePropertyValue(
            handle: handle,
            property: .origin,
            time: 0,
            deltaTime: 0,
            fps: 60
        )
        _ = engine.drainLayerMutations()

        XCTAssertEqual(
            engine.tickRuntimePropertyValue(
                handle: handle,
                property: .origin,
                time: 1,
                deltaTime: 1.0 / 60,
                fps: 60
            ),
            .string("2.0 4.0 6.0")
        )
        XCTAssertEqual(engine.drainLayerMutations(), [:])
    }

    func testRuntimeAcknowledgementKeepsDirtyStateVisibleUntilDrain() {
        let engine = ScriptEngine()
        engine.configureSceneLayers(
            [
                layer(id: 1, name: "Target"),
                layer(id: 2, name: "Observer"),
            ],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        let target = engine.createPropertyScript(
            source: "export function update() { return new Vec3(1, 2, 3); }",
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Target"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let observer = engine.createPropertyScript(
            source: #"""
            export function update() {
                return thisScene.getLayer('Target').__dirtyFields.origin
                    ? 1
                    : 0;
            }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 2, name: "Observer"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        _ = engine.tickRuntimePropertyValue(
            handle: target,
            property: .origin,
            time: 0,
            deltaTime: 0,
            fps: 60
        )
        _ = engine.tickRuntimePropertyValue(
            handle: observer,
            property: .alpha,
            time: 0,
            deltaTime: 0,
            fps: 60
        )
        _ = engine.drainLayerMutations()

        _ = engine.tickRuntimePropertyValue(
            handle: target,
            property: .origin,
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(
            engine.tickRuntimePropertyValue(
                handle: observer,
                property: .alpha,
                time: 1,
                deltaTime: 1.0 / 60,
                fps: 60
            ),
            .double(1)
        )
        XCTAssertEqual(engine.drainLayerMutations(), [:])
    }

    func testLaterCrossWriteSupersedesAcknowledgementIncludingSignedZero() {
        let engine = ScriptEngine()
        engine.configureSceneLayers(
            [
                layer(id: 1, name: "Target"),
                layer(id: 2, name: "Controller"),
            ],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        let target = engine.createPropertyScript(
            source: "export function update() { return new Vec3(-0, 2, 3); }",
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Target"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let controller = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                thisScene.getLayer('Target').origin = new Vec3(0, 2, 3);
                return value;
            }
            """#,
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 2, name: "Controller"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        _ = engine.tickRuntimePropertyValue(
            handle: target,
            property: .origin,
            time: 0,
            deltaTime: 0,
            fps: 60
        )
        _ = engine.tickRuntimePropertyValue(
            handle: controller,
            property: .alpha,
            time: 0,
            deltaTime: 0,
            fps: 60
        )
        _ = engine.drainLayerMutations()

        XCTAssertEqual(
            engine.tickRuntimePropertyValue(
                handle: target,
                property: .origin,
                time: 1,
                deltaTime: 1.0 / 60,
                fps: 60
            ),
            .string("-0.0 2.0 3.0")
        )
        _ = engine.tickRuntimePropertyValue(
            handle: controller,
            property: .alpha,
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )

        XCTAssertEqual(
            engine.drainLayerMutations()[1]?[.origin],
            .array([.double(0), .double(2), .double(3)])
        )
    }

    func testRuntimePropertyBatchPreservesOrderValuesAndOwnAcknowledgement() {
        let engine = ScriptEngine()
        let origin = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                return value.add(new Vec3(1, 2, 3));
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Origin"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let visible = engine.createPropertyScript(
            source: "export function update(value) { return !value; }",
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 2, name: "Visible"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )
        let alpha = engine.createPropertyScript(
            source: "export function update(value) { return value + 0.5; }",
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 3, name: "Alpha"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        let entries = [
            SceneScriptRuntimePropertyBatchEntry(
                handle: origin,
                property: .origin
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: visible,
                property: .visible
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: alpha,
                property: .alpha
            ),
        ]

        XCTAssertTrue(engine.prepareRuntimePropertyBatch(entries))
        XCTAssertNil(engine.tickRuntimePropertyBatch(
            time: 0,
            deltaTime: 0,
            fps: 60
        ))
        for entry in entries {
            _ = engine.tickRuntimePropertyValue(
                handle: entry.handle,
                property: entry.property,
                time: 0,
                deltaTime: 0,
                fps: 60
            )
        }
        _ = engine.drainLayerMutations()

        let values = engine.tickRuntimePropertyBatch(
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(values?[0], .array([
            .double(2), .double(4), .double(6),
        ]))
        XCTAssertEqual(values?[1], .bool(true))
        XCTAssertEqual(values?[2], .double(2))
        XCTAssertEqual(engine.drainLayerMutations(), [:])
    }

    func testRuntimePropertyBatchKeepsCrossLayerWriteOrder() {
        let engine = ScriptEngine()
        engine.configureSceneLayers(
            [
                layer(id: 1, name: "Target"),
                layer(id: 2, name: "Controller"),
                layer(id: 3, name: "Observer"),
            ],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        let target = engine.createPropertyScript(
            source: "export function update() { return new Vec3(1, 2, 3); }",
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Target"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let controller = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                thisScene.getLayer('Target').origin = new Vec3(4, 5, 6);
                return value;
            }
            """#,
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 2, name: "Controller"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        let observer = engine.createPropertyScript(
            source: #"""
            export function update() {
                return thisScene.getLayer('Target').origin.x === 4;
            }
            """#,
            scriptProperties: [:],
            initialValue: false,
            layerSeed: layer(id: 3, name: "Observer"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )
        let entries = [
            SceneScriptRuntimePropertyBatchEntry(
                handle: target,
                property: .origin
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: controller,
                property: .alpha
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: observer,
                property: .visible
            ),
        ]
        XCTAssertTrue(engine.prepareRuntimePropertyBatch(entries))
        for entry in entries {
            _ = engine.tickRuntimePropertyValue(
                handle: entry.handle,
                property: entry.property,
                time: 0,
                deltaTime: 0,
                fps: 60
            )
        }
        _ = engine.drainLayerMutations()

        let values = engine.tickRuntimePropertyBatch(
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(values?[0], .array([
            .double(1), .double(2), .double(3),
        ]))
        XCTAssertEqual(values?[2], .bool(true))
        XCTAssertEqual(
            engine.drainLayerMutations()[1]?[.origin],
            .array([.double(4), .double(5), .double(6)])
        )
    }

    func testRuntimeTextBatchPreservesOrderTimingResetAndText() {
        let engine = ScriptEngine()
        let first = engine.createLayerScript(
            source: #"""
            export function update() {
                globalThis.__textSequence =
                    (globalThis.__textSequence || '') + 'A';
                globalThis.__sceneCtx.time = 999;
                thisLayer.text = globalThis.__textSequence;
            }
            """#,
            scriptProperties: [:],
            initialText: "first"
        )
        let second = engine.createLayerScript(
            source: #"""
            export function update() {
                globalThis.__textSequence =
                    (globalThis.__textSequence || '') + 'B';
                thisLayer.text = [
                    globalThis.__textSequence,
                    engine.runtime
                ].join('|');
            }
            """#,
            scriptProperties: [:],
            initialText: "second"
        )

        XCTAssertTrue(engine.prepareRuntimeTextBatch([first, second]))
        XCTAssertNil(engine.tickRuntimeTextBatch(
            time: 0,
            deltaTime: 0,
            fps: 60
        ))
        XCTAssertEqual(
            engine.tickLayerText(
                handle: first,
                time: 0,
                deltaTime: 0,
                fps: 60
            ),
            "A"
        )
        XCTAssertEqual(
            engine.tickLayerText(
                handle: second,
                time: 0,
                deltaTime: 0,
                fps: 60
            ),
            "AB|0"
        )

        XCTAssertEqual(
            engine.tickRuntimeTextBatch(
                time: 1,
                deltaTime: 1.0 / 60,
                fps: 60
            ),
            ["ABA", "ABAB|1"]
        )
    }

    func testRuntimeTextBatchTickFailureReadsOnceAndContinues() {
        let engine = ScriptEngine()
        let first = engine.createLayerScript(
            source: #"""
            export function update() {
                globalThis.__textFirstCalls =
                    (globalThis.__textFirstCalls || 0) + 1;
                thisLayer.text = 'first-' + globalThis.__textFirstCalls;
            }
            """#,
            scriptProperties: [:],
            initialText: "first"
        )
        let throwing = engine.createLayerScript(
            source: #"""
            export function update() {
                globalThis.__textThrowCalls =
                    (globalThis.__textThrowCalls || 0) + 1;
                thisLayer.text = 'throw-' + globalThis.__textThrowCalls;
                throw new Error('expected text batch tick failure');
            }
            """#,
            scriptProperties: [:],
            initialText: "throw"
        )
        let last = engine.createLayerScript(
            source: #"""
            export function update() {
                thisLayer.text = [
                    globalThis.__textFirstCalls,
                    globalThis.__textThrowCalls
                ].join('|');
            }
            """#,
            scriptProperties: [:],
            initialText: "last"
        )
        let handles = [first, throwing, last]

        XCTAssertTrue(engine.prepareRuntimeTextBatch(handles))
        for handle in handles {
            _ = engine.tickLayerText(
                handle: handle,
                time: 0,
                deltaTime: 0,
                fps: 60
            )
        }

        XCTAssertEqual(
            engine.tickRuntimeTextBatch(
                time: 1,
                deltaTime: 1.0 / 60,
                fps: 60
            ),
            ["first-2", "throw-2", "2|2"]
        )
    }

    func testRuntimeTextBatchReadbackFailureDoesNotRetick() {
        let engine = ScriptEngine()
        let throwingReadback = engine.createLayerScript(
            source: #"""
            let calls = 0;
            export function update() {
                calls += 1;
                globalThis.__textReadbackCalls = calls;
                if (calls === 2) {
                    Object.defineProperty(thisLayer, 'text', {
                        configurable: true,
                        get: function() {
                            throw new Error(
                                'expected text batch readback failure'
                            );
                        },
                        set: function() {}
                    });
                }
            }
            """#,
            scriptProperties: [:],
            initialText: "throwing"
        )
        let observer = engine.createLayerScript(
            source: #"""
            export function update() {
                thisLayer.text = String(globalThis.__textReadbackCalls);
            }
            """#,
            scriptProperties: [:],
            initialText: "observer"
        )
        let handles = [throwingReadback, observer]

        XCTAssertTrue(engine.prepareRuntimeTextBatch(handles))
        for handle in handles {
            _ = engine.tickLayerText(
                handle: handle,
                time: 0,
                deltaTime: 0,
                fps: 60
            )
        }

        XCTAssertEqual(
            engine.tickRuntimeTextBatch(
                time: 1,
                deltaTime: 1.0 / 60,
                fps: 60
            ),
            ["", "2"]
        )
    }

    func testRuntimePropertyBatchResumesAfterTickExceptionWithoutRetick() {
        let engine = ScriptEngine()
        let first = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                return value.add(new Vec3(1, 0, 0));
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "First"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let throwing = engine.createPropertyScript(
            source: #"""
            export function update() {
                throw new Error('batch boom');
            }
            """#,
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 2, name: "Throwing"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        let last = engine.createPropertyScript(
            source: "export function update(value) { return !value; }",
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 3, name: "Last"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )
        let entries = [
            SceneScriptRuntimePropertyBatchEntry(
                handle: first,
                property: .origin
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: throwing,
                property: .alpha
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: last,
                property: .visible
            ),
        ]
        XCTAssertTrue(engine.prepareRuntimePropertyBatch(entries))
        for entry in entries {
            _ = engine.tickRuntimePropertyValue(
                handle: entry.handle,
                property: entry.property,
                time: 0,
                deltaTime: 0,
                fps: 60
            )
        }
        _ = engine.drainLayerMutations()

        let values = engine.tickRuntimePropertyBatch(
            time: 1,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(values?[0], .array([
            .double(2), .double(0), .double(0),
        ]))
        XCTAssertEqual(values?[1], .double(1))
        XCTAssertEqual(values?[2], .bool(true))
    }

    func testRuntimePropertyBatchReadbackFailureContinuesWithoutSecondRead() {
        let engine = ScriptEngine()
        let throwingReadback = engine.createPropertyScript(
            source: #"""
            let calls = 0;
            let reads = 0;
            export function update() {
                calls += 1;
                if (calls === 2) {
                    globalThis.__layers[1]._value = function() {
                        reads += 1;
                        throw new Error('expected batch readback failure');
                    };
                } else {
                    globalThis.__layers[1]._value = function() {
                        return new Vec3(calls, reads, 0);
                    };
                }
                return new Vec3(calls, reads, 0);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Throwing Readback"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let last = engine.createPropertyScript(
            source: "export function update(value) { return !value; }",
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 2, name: "Last"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )
        let entries = [
            SceneScriptRuntimePropertyBatchEntry(
                handle: throwingReadback,
                property: .origin
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: last,
                property: .visible
            ),
        ]
        XCTAssertTrue(engine.prepareRuntimePropertyBatch(entries))
        for entry in entries {
            _ = engine.tickRuntimePropertyValue(
                handle: entry.handle,
                property: entry.property,
                time: 1,
                deltaTime: 0.25,
                fps: 4
            )
        }

        let failed = engine.tickRuntimePropertyBatch(
            time: 2,
            deltaTime: 0.25,
            fps: 4
        )
        XCTAssertNil(failed?[0])
        XCTAssertEqual(failed?[1], .bool(true))

        let recovered = engine.tickRuntimePropertyBatch(
            time: 3,
            deltaTime: 0.25,
            fps: 4
        )
        XCTAssertEqual(recovered?[0], .array([
            .double(3), .double(1), .double(0),
        ]))
        XCTAssertEqual(recovered?[1], .bool(false))
    }

    func testRuntimePropertyBatchResetsTimingBeforeEveryOrderedScript() {
        let engine = ScriptEngine()
        let first = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                globalThis.__sceneCtx.time = 999;
                return new Vec3(value.x + 1, engine.frametime, 0);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "First"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let second = engine.createPropertyScript(
            source: #"""
            export function update() {
                return new Vec3(
                    engine.runtime,
                    engine.frametime,
                    globalThis.__sceneCtx.fps
                );
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 2, name: "Second"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let entries = [
            SceneScriptRuntimePropertyBatchEntry(
                handle: first,
                property: .origin
            ),
            SceneScriptRuntimePropertyBatchEntry(
                handle: second,
                property: .origin
            ),
        ]
        XCTAssertTrue(engine.prepareRuntimePropertyBatch(entries))
        for entry in entries {
            _ = engine.tickRuntimePropertyValue(
                handle: entry.handle,
                property: entry.property,
                time: 1,
                deltaTime: 0.25,
                fps: 4
            )
        }

        let values = engine.tickRuntimePropertyBatch(
            time: 2,
            deltaTime: 0.5,
            fps: 8
        )
        XCTAssertEqual(values?[0], .array([
            .double(2), .double(0.5), .double(0),
        ]))
        XCTAssertEqual(values?[1], .array([
            .double(2), .double(0.5), .double(8),
        ]))
    }

    func testLayerAnglesAreExposedToSceneScriptsInDegrees() {
        let engine = ScriptEngine()
        let seed = layer(
            id: 1,
            name: "Rotated",
            angles: SIMD3<Float>(0, 0, .pi / 6)
        )
        let handle = engine.createPropertyScript(
            source: "export function update() { return thisLayer.angles.z; }",
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: seed,
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        let value = engine.propertyValue(handle: handle, property: .alpha)?
            .resolvedDoubleValue
        XCTAssertEqual(value ?? .nan, 30, accuracy: 0.00001)
    }

    func testAnglePropertyConvertsInitialAndReturnedValuesAtScriptBoundary() {
        let engine = ScriptEngine()
        let initial = Float.pi / 6
        let handle = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                return value.add(new Vec3(0, 0, 15));
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 \(initial)",
            layerSeed: layer(id: 1, name: "Animated Angle"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .angles
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        let value = engine.propertyValue(handle: handle, property: .angles)?
            .resolvedVector3Value
        XCTAssertEqual(value?.z ?? .nan, .pi / 4, accuracy: 0.00001)
    }

    func testCrossLayerAngleMutationReturnsInternalRadians() {
        let engine = ScriptEngine()
        engine.configureSceneLayers(
            [
                layer(id: 1, name: "Controller"),
                layer(
                    id: 2,
                    name: "Target",
                    angles: SIMD3<Float>(0, 0, .pi / 6)
                ),
            ],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        let controller = engine.createPropertyScript(
            source: #"""
            export function init() {
                const target = thisScene.getLayer('Target');
                target.angles = target.angles.add(new Vec3(0, 0, 15));
            }
            """#,
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: layer(id: 1, name: "Controller"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )
        _ = engine.drainLayerMutations()

        engine.tickLayer(handle: controller, time: 0, deltaTime: 0, fps: 60)

        let value = engine.drainLayerMutations()[2]?[.angles]?
            .resolvedVector3Value
        XCTAssertEqual(value?.z ?? .nan, .pi / 4, accuracy: 0.00001)
    }

    func testParentTransformInputCanvasAndRuntimeAreAvailable() {
        let engine = ScriptEngine()
        let parent = layer(
            id: 1,
            name: "Parent",
            origin: SIMD3<Float>(10, 20, 0)
        )
        let child = layer(id: 2, name: "Child", parent: 1)
        engine.configureSceneLayers(
            [parent, child],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        engine.setCursorState(worldPosition: SIMD3<Float>(5, 7, 0))
        let handle = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                const matrix = thisLayer.getTransformMatrix();
                return new Vec3(
                    matrix.m[12] + input.cursorWorldPosition.x,
                    engine.canvasSize.y,
                    engine.runtime
                );
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: child,
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )

        engine.tickLayer(handle: handle, time: 2, deltaTime: 0.25, fps: 4)

        XCTAssertEqual(
            engine.propertyValue(handle: handle, property: .origin),
            .string("15.0 1080.0 2.0")
        )
    }

    func testVectorPropertyScalarUpdateBroadcastsLikeOfficialVec3() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let initialValue;
            export function init(value) {
                initialValue = (typeof value === 'number') ? value : value.x;
            }
            export function update() {
                return initialValue * 0.8;
            }
            """#,
            scriptProperties: [:],
            initialValue: "0.3684 0.3684 0.614",
            layerSeed: layer(id: 1, name: "Uniform Scale"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .scale
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 1.0 / 60, fps: 60)

        let value = engine.propertyValue(handle: handle, property: .scale)?
            .resolvedVector3Value
        XCTAssertEqual(value?.x ?? .nan, 0.29472, accuracy: 0.000001)
        XCTAssertEqual(value?.y ?? .nan, 0.29472, accuracy: 0.000001)
        XCTAssertEqual(value?.z ?? .nan, 0.29472, accuracy: 0.000001)
    }

    func testCancelableTimerAndLocalStoragePersistAcrossTicks() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            export function init() {
                const canceled = setTimeout(function(){ localStorage.set('value', 99); }, 10);
                canceled();
                setTimeout(function(){ localStorage.set('value', 42); }, 10);
            }
            export function update(value) {
                return localStorage.get('value') || 0;
            }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Timer"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0))

        engine.tickLayer(handle: handle, time: 0.02, deltaTime: 0.02, fps: 50)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(42))
    }

    func testMediaEventUsesOfficialPlaybackConstants() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            export function mediaPlaybackChanged(event) {
                if (event.state === MediaPlaybackEvent.PLAYBACK_PLAYING) {
                    thisLayer.visible = false;
                }
            }
            """#,
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 1, name: "Media"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )

        XCTAssertTrue(engine.hasEvent(handle: handle, name: "mediaPlaybackChanged"))
        engine.dispatchEvent(
            handle: handle,
            name: "mediaPlaybackChanged",
            payload: ["state": 1]
        )

        XCTAssertEqual(engine.propertyValue(handle: handle, property: .visible), .bool(false))
    }

    func testOpenUserShortcutProducesHostAction() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: "export function init(){ engine.openUserShortcut('LaunchApp'); }",
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 1, name: "Launcher"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        XCTAssertEqual(engine.drainHostActions(), [.openUserShortcut("LaunchApp")])
    }

    func testArbitrarySettingScriptSupportsVectorsAndSharedState() {
        let engine = ScriptEngine()
        let seed = layer(id: 1, name: "Dock")
        engine.configureSceneLayers(
            [seed],
            canvasSize: SIMD2<Float>(1920, 1080)
        )
        let sharedWriter = engine.createPropertyScript(
            source: "export function init(value){ shared.dockAlpha = 0.4; }",
            scriptProperties: [:],
            initialValue: true,
            layerSeed: seed,
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .visible
        )
        let setting = engine.createValueScript(
            source: #"""
            export function update(value) {
                return new Vec2(shared.dockAlpha, shared.dockAlpha);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0",
            valueKind: .vec2,
            propertyName: "insideAlpha",
            layerSeed: seed,
            canvasSize: SIMD2<Float>(1920, 1080)
        )

        engine.tickLayer(handle: sharedWriter, time: 0, deltaTime: 0, fps: 60)
        engine.tickLayer(handle: setting, time: 0, deltaTime: 0, fps: 60)

        XCTAssertEqual(
            engine.valueScriptValue(handle: setting, kind: .vec2),
            .string("0.4 0.4")
        )
    }

    func testArbitraryVisibleSettingTracksThisObjectMutation() {
        let engine = ScriptEngine()
        let handle = engine.createValueScript(
            source: #"""
            export function mediaThumbnailChanged(event) {
                thisObject.visible = event.hasThumbnail;
            }
            """#,
            scriptProperties: [:],
            initialValue: false,
            valueKind: .bool,
            propertyName: "visible",
            layerSeed: layer(id: 1, name: "Media Effect"),
            canvasSize: SIMD2<Float>(1920, 1080)
        )

        engine.dispatchEvent(
            handle: handle,
            name: "mediaThumbnailChanged",
            payload: ["hasThumbnail": true]
        )

        XCTAssertEqual(
            engine.valueScriptValue(handle: handle, kind: .bool),
            .bool(true)
        )
    }

    func testCachedTickEntrypointsPreserveTimingSharedStateAndText() {
        let engine = ScriptEngine()
        let handle = engine.createLayerScript(
            source: #"""
            let ticks = 0;
            export function init() {
                shared.startedAt = engine.runtime;
            }
            export function update() {
                ticks += 1;
                thisLayer.text = [
                    shared.startedAt,
                    engine.runtime,
                    engine.frametime,
                    ticks
                ].join('|');
            }
            """#,
            scriptProperties: [:],
            initialText: "seed"
        )

        XCTAssertEqual(
            engine.tickLayerText(
                handle: handle,
                time: 1.5,
                deltaTime: 0.25,
                fps: 4
            ),
            "1.5|1.5|0.25|1"
        )

        XCTAssertEqual(
            engine.tickLayerText(
                handle: handle,
                time: 2.0,
                deltaTime: 0.5,
                fps: 2
            ),
            "1.5|2|0.5|2"
        )
    }

    func testFusedTickReadbackResetsTimingAndExecutesEachScriptOnce() {
        let engine = ScriptEngine()
        let first = engine.createPropertyScript(
            source: #"""
            export function update(value) {
                globalThis.__fusedTickCount =
                    (globalThis.__fusedTickCount || 0) + 1;
                globalThis.__sceneCtx.time = 999;
                return new Vec3(
                    value.x + 1,
                    engine.frametime,
                    globalThis.__sceneCtx.fps
                );
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "First"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        let second = engine.createPropertyScript(
            source: #"""
            export function update() {
                globalThis.__fusedTickCount =
                    (globalThis.__fusedTickCount || 0) + 1;
                return new Vec3(
                    engine.runtime,
                    engine.frametime,
                    globalThis.__fusedTickCount
                );
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 2, name: "Second"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )

        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: first,
                property: .origin,
                time: 2,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("1.0 0.25 4.0")
        )
        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: second,
                property: .origin,
                time: 2,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("2.0 0.25 2.0")
        )
        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: first,
                property: .origin,
                time: 3,
                deltaTime: 0.5,
                fps: 8
            ),
            .string("2.0 0.5 8.0")
        )
        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: second,
                property: .origin,
                time: 3,
                deltaTime: 0.5,
                fps: 8
            ),
            .string("3.0 0.5 4.0")
        )
    }

    func testFusedTickExceptionStillReadsLastValueAndContinues() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let calls = 0;
            export function update() {
                calls += 1;
                if (calls === 2) throw new Error('expected fused tick failure');
                return new Vec3(calls, engine.runtime, 0);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Throwing"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )

        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: handle,
                property: .origin,
                time: 1,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("1.0 1.0 0.0")
        )
        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: handle,
                property: .origin,
                time: 2,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("1.0 1.0 0.0")
        )
        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: handle,
                property: .origin,
                time: 3,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("3.0 3.0 0.0")
        )
    }

    func testFusedReadbackExceptionDoesNotExecuteGetterTwice() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let calls = 0;
            let reads = 0;
            export function update() {
                calls += 1;
                if (calls === 2) {
                    globalThis.__layers[1]._value = function() {
                        reads += 1;
                        throw new Error('expected readback failure');
                    };
                } else {
                    globalThis.__layers[1]._value = function() {
                        return new Vec3(calls, reads, 0);
                    };
                }
                return new Vec3(calls, reads, 0);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Throwing Readback"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )

        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: handle,
                property: .origin,
                time: 1,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("1.0 0.0 0.0")
        )
        XCTAssertNil(
            engine.tickPropertyValue(
                handle: handle,
                property: .origin,
                time: 2,
                deltaTime: 0.25,
                fps: 4
            )
        )
        XCTAssertEqual(
            engine.tickPropertyValue(
                handle: handle,
                property: .origin,
                time: 3,
                deltaTime: 0.25,
                fps: 4
            ),
            .string("3.0 1.0 0.0")
        )
    }

    func testCachedAudioEntrypointPreservesRegisteredBufferValues() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let buffers;
            export function init() {
                buffers = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_64);
            }
            export function update() {
                return buffers.average[5];
            }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Audio"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0))

        var spectrum = WEAudioSpectrumData.zero
        spectrum.audio16[5] = 0.125
        spectrum.audio32[5] = 0.25
        spectrum.audio64[5] = 0.5
        engine.setAudioSpectrum(spectrum)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)

        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0.5))

        spectrum.audio64[5] = 0.75
        engine.setAudioSpectrum(spectrum)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 2)
        engine.tickLayer(handle: handle, time: 2, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0.75))
    }

    func testDirectAudioUpdatePreservesNonFiniteMissingAndNegativeZeroSemantics() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let buffers;
            export function init() {
                buffers = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16);
            }
            export function update() {
                const allZero = buffers.average[0] === 0
                    && buffers.average[1] === 0
                    && buffers.average[2] === 0
                    && buffers.average[15] === 0;
                return allZero && !Object.is(buffers.average[2], -0) ? 1 : -1;
            }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Audio Edge Values"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)
        var spectrum = WEAudioSpectrumData.zero
        spectrum.audio16 = [.nan, .infinity, -0.0]
        engine.setAudioSpectrum(spectrum)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)

        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(1))
    }

    func testDirectAudioUpdateFallsBackWhenSetterChangesAfterPlanCreation() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let buffers;
            export function init() {
                buffers = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_64);
                globalThis.__setAudioBuffers = function(resolution) {
                    const target = globalThis.__registerAudioBuffers(resolution);
                    target.average[5] = 0.875;
                };
            }
            export function update() { return buffers.average[5]; }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Audio Setter Mutation"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)
        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)
        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0.875))
    }

    func testDirectAudioUpdateFallsBackWhenSetterBuiltinsAreReplaced() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            globalThis.Number = function() { return 0.375; };
            let buffers;
            export function init() {
                buffers = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_64);
            }
            export function update() { return buffers.average[9]; }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Audio Number Mutation"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 0)
        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)
        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0.375))
    }

    func testDirectAudioUpdateFallsBackWhenRegistryEntryChangesAfterPlanCreation() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let replacement;
            export function init() {
                replacement = {
                    left: new Float32Array(64),
                    right: new Float32Array(64),
                    average: new Float32Array(64)
                };
                globalThis.__audioBuffersByResolution[64] = replacement;
            }
            export function update() { return replacement.average[7]; }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Audio Registry Mutation"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)
        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        var spectrum = WEAudioSpectrumData.zero
        spectrum.audio64[7] = 0.625
        engine.setAudioSpectrum(spectrum)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)
        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(0.625))
    }

    func testDirectAudioPlanDoesNotInvokeAccessorBeforeLegacyFallback() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let buffers;
            let getterCalls = 0;
            export function init() {
                buffers = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16);
                const original = buffers.left;
                Object.defineProperty(buffers, 'left', {
                    configurable: true,
                    get() { getterCalls += 1; return original; }
                });
            }
            export function update() { return getterCalls; }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Audio Accessor Mutation"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)
        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 0)
        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(16))
    }

    func testAudioFallbackPreservesThrowingSetterCallOrder() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            let calls = 0;
            export function init() {
                globalThis.__setAudioBuffers = function() {
                    calls += 1;
                    throw new Error('audio setter failure');
                };
            }
            export function update() { return calls; }
            """#,
            scriptProperties: [:],
            initialValue: 0.0,
            layerSeed: layer(id: 1, name: "Throwing Audio Setter"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .alpha
        )

        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)
        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        engine.setAudioSpectrum(.zero)
        XCTAssertEqual(engine.directAudioBufferUpdateCount, 1)
        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30.0, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .alpha), .double(1))
    }

    func testCachedReadbackAndDrainEntrypointsPreserveOneShotState() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            export function init(value) {
                engine.openUserShortcut('CachedReadback');
                return value;
            }
            export function update(value) {
                return new Vec3(value.x + 1, engine.runtime, engine.frametime);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Cached Readback"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )
        _ = engine.drainLayerMutations()

        engine.tickLayer(handle: handle, time: 2, deltaTime: 0.25, fps: 4)

        let expected = WESceneSettingValue.string("1.0 2.0 0.25")
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .origin), expected)
        XCTAssertEqual(engine.propertyValue(handle: handle, property: .origin), expected)
        XCTAssertEqual(
            engine.drainHostActions(),
            [.openUserShortcut("CachedReadback")]
        )
        XCTAssertEqual(engine.drainHostActions(), [])
        XCTAssertEqual(
            engine.drainLayerMutations()[1]?[.origin],
            .array([.double(1), .double(2), .double(0.25)])
        )
        XCTAssertEqual(engine.drainLayerMutations(), [:])
    }

    func testCachedVectorReadbackRejectsNonFiniteComponents() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: "export function update() { return new Vec3(1, Infinity, 3); }",
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 1, name: "Nonfinite"),
            canvasSize: SIMD2<Float>(1920, 1080),
            property: .origin
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 0, fps: 60)

        XCTAssertNil(engine.propertyValue(handle: handle, property: .origin))
    }

    private func layer(
        id: Int,
        name: String,
        parent: Int? = nil,
        origin: SIMD3<Float> = .zero,
        angles: SIMD3<Float> = .zero
    ) -> [String: Any] {
        var result: [String: Any] = [
            "id": id,
            "name": name,
            "origin": vector(origin),
            "scale": vector(SIMD3<Float>(repeating: 1)),
            "angles": vector(angles),
            "size": vector(SIMD3<Float>(256, 256, 0)),
            "visible": true,
            "alpha": 1.0,
            "color": vector(SIMD3<Float>(repeating: 1)),
        ]
        if let parent {
            result["parent"] = parent
        }
        return result
    }

    private func vector(_ value: SIMD3<Float>) -> [String: Double] {
        ["x": Double(value.x), "y": Double(value.y), "z": Double(value.z)]
    }
}
