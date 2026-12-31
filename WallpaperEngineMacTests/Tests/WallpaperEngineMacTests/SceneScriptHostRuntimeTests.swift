import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneScriptHostRuntimeTests: XCTestCase {
    func testMaterialWritesKeepPassIndexAndSnapshotVectorValues() throws {
        let engine = ScriptEngine()
        let canvas = SIMD2<Float>(640, 480)
        let trigger = layer(id: 7, name: "Trigger")
        var source = layer(id: 9, name: "Buffer")
        source["effects"] = [["name": "Field", "visible": true,
                              "materials": [["point", "level"], ["point", "ink"]]] as [String: Any]]
        engine.configureSceneLayers([trigger, source], canvasSize: canvas)
        let handle = engine.createPropertyScript(
            source: """
            export function init() {
                const fx = thisScene.getLayer('Buffer').getEffect(0);
                if (fx.getMaterial(2) !== null || fx.getMaterial(-1) !== null) return;
                const a = fx.getMaterial(0), b = fx.getMaterial(1);
                if (a !== fx.getMaterial(0) || a === b) return;
                const v = new Vec4(2, 3, 4, 5);
                a.point = v;
                v.w = 7;
                b.point = v;
                b.ink = new Vec2(0.5, -1);
                a.level = 0.25;
                a.level = NaN;
                b.undeclared = 1;
                b.ink = new Vec2(Infinity, 0);
            }
            """, scriptProperties: [:], initialValue: true, layerSeed: trigger, canvasSize: canvas, property: .visible
        )
        engine.initializeLayerIfNeeded(handle: handle, time: 0, deltaTime: 0.02, fps: 50)
        let writes = engine.drainPassWrites()
        XCTAssertEqual(writes.map { $0.0 }, [9, 9, 9, 9])
        XCTAssertEqual(writes.map { $0.1 }, [0, 0, 0, 0])
        XCTAssertEqual(writes.map { $0.2 }, [0, 1, 1, 0])
        XCTAssertEqual(writes.map { $0.3 }, ["point", "point", "ink", "level"])
        XCTAssertEqual(writes.map { $0.4 }, [
            .string("2.0 3.0 4.0 5.0"), .string("2.0 3.0 4.0 7.0"), .string("0.5 -1.0"), .double(0.25)
        ])
        XCTAssertTrue(engine.drainPassWrites().isEmpty)
        XCTAssertTrue(engine.drainEffectWrites().isEmpty)
    }

    func testHiddenLayerRequiresExplicitUseAndSupportedGraph() {
        let size = SIMD2<Float>(512, 256)
        let hidden = WESceneObject(id: 3, size: size, visible: false, image: "source",
                                   effects: [.init(id: 4, file: "field")])
        func sources(_ ref: Int, _ texture: String, source: WESceneObject, accept: Bool = true) -> Set<Int> {
            let consumer = WESceneObject(
                id: 5, image: "consumer",
                effects: [.init(id: 6, file: "sample", passes: [.init(textures: [nil, texture])])],
                extras: ["dependencies": .array([.int(ref)])]
            )
            return WEEffectDocument.compositeSourceIDs(in: [source, consumer]) { accept && $0 == "field" }
        }
        let name = "_rt_imageLayerComposite_3_a"
        XCTAssertEqual(sources(3, name, source: hidden), [3])
        XCTAssertTrue(sources(3, name, source: hidden, accept: false).isEmpty)
        XCTAssertTrue(sources(3, "_rt_imageLayerComposite_3_b", source: hidden).isEmpty)
        XCTAssertTrue(sources(4, name, source: hidden).isEmpty)
        var other = hidden
        other.visible = true
        XCTAssertTrue(sources(3, name, source: other).isEmpty)
        other = hidden
        other.effects = []
        XCTAssertTrue(sources(3, name, source: other).isEmpty)
        other = hidden
        other.size.x = 8192
        XCTAssertTrue(sources(3, name, source: other).isEmpty)
    }

    func testRetainedCompositeRejectsAliasingAndUnsupportedTargets() {
        let graph = WEEffectDocument(passes: [
            .init(material: "generate", target: "low"),
            .init(material: "resample", target: "sheet", bind: [.init(name: "low", index: 0)]),
            .init(material: "copy", bind: [.init(name: "sheet", index: 0)])
        ], fbos: [
            .init(name: "sheet", scale: 1, format: "rgba8888", unique: true),
            .init(name: "low", scale: 2, format: "rgba16161616f", unique: true)
        ])
        XCTAssertTrue(graph.supportsRetainedComposite)
        var other = graph
        other.passes?[1].bind = [.init(name: "sheet", index: 0)]
        XCTAssertFalse(other.supportsRetainedComposite)
        other = graph
        other.passes?[2].target = "sheet"
        XCTAssertFalse(other.supportsRetainedComposite)
        other = graph
        other.fbos?[1].format = "unknown"
        XCTAssertFalse(other.supportsRetainedComposite)
        other = graph
        other.fbos?[0].unique = false
        XCTAssertFalse(other.supportsRetainedComposite)
        other = graph
        other.fbos?[0].name = "low"
        XCTAssertFalse(other.supportsRetainedComposite)
    }

    func testNamedEffectWritesFollowCursorAndKeepMaterialPropertiesSeparate() throws {
        let engine = ScriptEngine()
        let canvas = SIMD2<Float>(640, 480)
        let trigger = layer(id: 7, name: "Trigger")
        var target = layer(id: 9, name: "108")
        target["effects"] = [["name": "", "visible": true], ["name": "光晕", "visible": false]]
        engine.configureSceneLayers([trigger, target], canvasSize: canvas)
        let handle = engine.createPropertyScript(
            source: """
            let fx;
            export function init() {
                const target = thisScene.getLayer('108');
                if (target.getEffect('missing') !== null) return;
                fx = target.getEffect('光晕');
                if (fx.visible || fx !== target.getEffect(1)) fx = null;
            }
            export function cursorEnter() { fx.visible = true; fx.setMaterialProperty('visible', 0.5); }
            export function cursorLeave() { if (fx.visible) fx.visible = false; }
            """, scriptProperties: [:], initialValue: true, layerSeed: trigger, canvasSize: canvas, property: .visible
        )
        engine.initializeLayerIfNeeded(handle: handle, time: 0, deltaTime: 0.02, fps: 50)
        engine.dispatchCursorEvent(handle: handle, name: "cursorEnter", worldPosition: .zero)
        let writes = engine.drainEffectWrites()
        let show = try XCTUnwrap(writes.first)
        XCTAssertEqual(show.0, 9)
        XCTAssertEqual(show.1, 1)
        XCTAssertNil(show.2)
        XCTAssertEqual(show.3, 1)
        XCTAssertEqual(writes.last?.2, "visible")
        XCTAssertEqual(writes.last?.3, 0.5)
        engine.dispatchCursorEvent(handle: handle, name: "cursorLeave", worldPosition: .zero)
        let hide = try XCTUnwrap(engine.drainEffectWrites().first)
        XCTAssertNil(hide.2)
        XCTAssertEqual(hide.3, 0)
        XCTAssertTrue(engine.drainEffectWrites().isEmpty)
    }

    func testBooleanBindingReseedsPassThroughScriptOnlyWhenRequested() {
        let engine = ScriptEngine()
        let canvas = SIMD2<Float>(640, 480)
        let root = layer(id: 7, name: "Root")
        engine.configureSceneLayers([root], canvasSize: canvas)
        let handle = engine.createPropertyScript(
            source: "export function init(v) { return v; } export function update(v) { return v; }",
            scriptProperties: [:], initialValue: true, layerSeed: root, canvasSize: canvas, property: .visible
        )
        for (i, value) in [false, true, nil, false].enumerated() {
            engine.setPropertyScriptProperties(handle: handle, values: [:], visibility: value)
            engine.tickLayer(handle: handle, time: Double(i), deltaTime: 0.02, fps: 50)
            XCTAssertEqual(engine.propertyValue(handle: handle, property: .visible), .bool(i == 1 || i == 2))
        }
    }

    func testModelLayerStreamsFollowUpdatesAndDestroy() throws {
        let engine = ScriptEngine()
        let canvas = SIMD2<Float>(640, 480)
        let root = layer(id: 7, name: "Root")
        engine.configureSceneLayers([root], canvasSize: canvas)
        let handle = engine.createPropertyScript(
            source: #"""
            let model, child, frame = 0;
            export function init() {
                const input = new Float32Array(26);
                input[2] = 7;
                model = thisScene.createModelData({shapes:[{
                    vertexFormat:[IModelData.POSITION,IModelData.NORMAL,IModelData.UV],
                    vertexBuffer:input.subarray(2), material:engine.registerAsset("materials/mesh.json",true)
                }]});
                child = thisScene.createLayer({model:model});
                child.setParent(thisScene.getLayerByID("7"), false);
                thisLayer.getEffect(0).setMaterialProperty("mix", 0.5);
            }
            export function update(value) {
                if (++frame === 1) {
                    const data = new Float32Array(24);
                    data[0] = 19;
                    model.applyData({vertexBuffer:data});
                } else thisScene.destroyLayer(child);
                return value;
            }
            """#, scriptProperties: [:], initialValue: true, layerSeed: root,
            canvasSize: canvas, property: .visible
        )
        engine.initializeLayerIfNeeded(handle: handle, time: 0, deltaTime: 0.02, fps: 50)
        let first = engine.drainStructuralChanges()
        let mesh = try XCTUnwrap(first.liveCreations.first)
        XCTAssertEqual(mesh.meshStride, 8)
        XCTAssertEqual(mesh.asset, "materials/mesh.json")
        XCTAssertEqual(first.parents[mesh.id], 7)
        XCTAssertEqual(engine.drainEffectWrites().first?.3, 0.5)
        XCTAssertTrue(engine.drainEffectWrites().isEmpty)
        func initialX() -> Float? {
            engine.withModelVertices(id: mesh.id, stride: 8) { $0.load(as: Float.self) }
        }
        XCTAssertEqual(initialX(), 7)
        engine.tickLayer(handle: handle, time: 1, deltaTime: 0.02, fps: 50)
        XCTAssertEqual(initialX(), 19)
        engine.tickLayer(handle: handle, time: 2, deltaTime: 0.02, fps: 50)
        XCTAssertNil(initialX())
        XCTAssertTrue(engine.drainStructuralChanges().destroyedLayerIDs.contains(mesh.id))
    }

    func testLocalModelPreferencesRoundTripInSeparateVM() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let url = tmp.appendingPathComponent("state.json")
        let source = layer(id: 2, name: "Control")
        let canvas = SIMD2<Float>(100, 100)
        for iteration in 0...1 {
            let engine = ScriptEngine()
            engine.configureSceneLayers([source], canvasSize: canvas)
            engine.configureLocalStorage(at: url)
            let handle = engine.createPropertyScript(
                source: #"""
                export function init() {
                    const previous = localStorage.get("setup");
                    thisScene.createLayer(previous && previous.active ? "restored" : "first");
                    localStorage.set("setup", {active:true});
                }
                """#, scriptProperties: [:], initialValue: true, layerSeed: source,
                canvasSize: canvas, property: .visible
            )
            engine.initializeLayerIfNeeded(handle: handle, time: 0, deltaTime: 0.02, fps: 50)
            XCTAssertEqual(engine.drainStructuralChanges().createdLayers.first?.asset, iteration == 0 ? "first" : "restored")
            if iteration == 0 { engine.saveLocalStorageIfNeeded() }
        }
    }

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
        let journal = SceneDiagnostics()
        engine.diagnostics = journal
        engine.identify(throwing, object: 2)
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
        XCTAssertEqual(journal.snapshot.issues.map(\.code), [.scriptTick])
        XCTAssertEqual(journal.snapshot.issues.first?.object, 2)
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
        let journal = SceneDiagnostics()
        engine.diagnostics = journal
        engine.identify(throwingReadback, object: 1)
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
        XCTAssertEqual(journal.snapshot.issues.map(\.code), [.scriptRead])
        XCTAssertEqual(journal.snapshot.issues.first?.object, 1)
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

        let journal = SceneDiagnostics()
        engine.diagnostics = journal
        engine.identify(handle, object: 1)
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
        XCTAssertEqual(journal.snapshot.issues.map(\.code), [.scriptRead])
        XCTAssertEqual(journal.snapshot.issues.first?.object, 1)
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

extension SceneScriptHostRuntimeTests {
    func testDiagnosticSessionRequiresPresentationAndIsolatesLateFailures() {
        let first = SceneDiagnostics(), second = SceneDiagnostics()
        first.presented()
        XCTAssertEqual(first.snapshot.phase, .loading)
        first.prepared(layers: 1, effects: 0, particles: 0)
        XCTAssertEqual(first.snapshot.phase, .waitingForFrame)
        first.presented()
        XCTAssertEqual(first.snapshot.phase, .playing)
        XCTAssertEqual(first.snapshot.issues, [])
        second.prepared(layers: 0, effects: 0, particles: 0)
        second.failed(timeout: true)
        second.presented()
        first.record(.gpuCommand)
        XCTAssertEqual(second.snapshot.phase, .failed)
        XCTAssertEqual(second.snapshot.issues.map(\.code), [.firstFrameTimeout])
        XCTAssertEqual(first.snapshot.issues.map(\.code), [.gpuCommand])
    }

    func testDiagnosticDeduplicationAndBoundedConcurrentUpdates() {
        let journal = SceneDiagnostics()
        DispatchQueue.concurrentPerform(iterations: 500) { n in
            journal.record(.textureInput, object: n % 100)
        }
        XCTAssertEqual(journal.snapshot.issues.count, 64)
        XCTAssertTrue(journal.snapshot.truncated)
        XCTAssertFalse(journal.snapshot.hasErrors)
        journal.record(.scriptTick, object: 88)
        journal.record(.scriptTick, object: 88)
        journal.record(.audioCapture)
        journal.failed(reason: .parse)
        XCTAssertEqual(journal.snapshot.issues.suffix(3).map(\.code), [.scriptTick, .audioCapture, .sceneLoad])
        XCTAssertTrue(journal.snapshot.hasErrors)
    }

    func testDiagnosticAudioIsIndependentAndCanRecover() {
        let journal = SceneDiagnostics()
        journal.record(.audioCapture)
        XCTAssertTrue(journal.snapshot.hasAudioIssue)
        XCTAssertFalse(journal.snapshot.hasWarnings || journal.snapshot.hasErrors)
        journal.record(.particleMode, object: 9)
        journal.audioRecovered()
        XCTAssertEqual(journal.snapshot.issues.map(\.code), [.particleMode])
        XCTAssertFalse(journal.snapshot.hasAudioIssue)
        XCTAssertTrue(journal.snapshot.hasWarnings)
        journal.record(.audioCapture)
        XCTAssertTrue(journal.snapshot.hasAudioIssue)
    }

    func testDiagnosticRealScriptFailureIsAttributedAndPrivate() {
        let journal = SceneDiagnostics(), engine = ScriptEngine()
        engine.diagnostics = journal
        let handle = engine.createPropertyScript(
            source: "export function update(v) { throw new TypeError('secret-example'); }",
            scriptProperties: [:], initialValue: 1.0,
            layerSeed: layer(id: 7, name: "secret-example"),
            canvasSize: SIMD2<Float>(1920, 1080), property: .alpha
        )
        engine.identify(handle, object: 7)
        for i in 0..<8 {
            _ = engine.tickRuntimePropertyValue(handle: handle, property: .alpha,
                                                time: Double(i), deltaTime: 0.016, fps: 60)
        }
        XCTAssertEqual(journal.snapshot.issues.map(\.code), [.scriptTick])
        XCTAssertEqual(journal.snapshot.issues.first?.object, 7)
        XCTAssertEqual(journal.snapshot.issues.first?.reason, .typeError)
        let report = journal.snapshot.report(workshopID: "/Users/secret-example", energySaving: false)
        XCTAssertFalse(report.contains("secret") || report.contains("Workshop:") || report.contains("/Users/"))
        XCTAssertTrue(report.contains("pixel-exact"))
        XCTAssertTrue(journal.snapshot.report(workshopID: "123", energySaving: true).contains("Workshop: 123"))
    }
}

extension SceneScriptHostRuntimeTests {
    private func projectControls() -> [WEPropertyDescriptor] {
        WEPropertyParser.parse(projectData: Data(#"""
        {"general":{"properties":{
          "hair":{"type":"bool","value":true},
          "clocklight":{"type":"slider","value":88},
          "mode":{"type":"combo","value":"2"},
          "tint":{"type":"color","value":"0.25 0.5 1"},
          "title":{"type":"textinput","value":"x"},
          "secret":{"type":"usershortcut","value":"do-not-export"},
          "__proto__":{"type":"slider","value":5},
          "constructor":{"type":"slider","value":7}
        }}}
        """#.utf8))
    }

    func testSceneControlsAreTypedIsolatedCopiesAndResetOnEmptyOverrides() {
        let engine = ScriptEngine()
        let controls = projectControls()
        engine.setSceneUserProperties(controls, overrides: [:])
        let h = engine.createPropertyScript(
            source: #"""
            export function update() {
              const p = engine.userProperties;
              if (typeof p.hair !== 'boolean' || typeof p.clocklight !== 'number'
                  || typeof p.mode !== 'string' || p.title !== 'x'
                  || p.secret !== undefined || p.stale !== undefined
                  || p.hasOwnProperty('__proto__') || p.hasOwnProperty('constructor')
                  || !(p.tint instanceof Vec3)) return -10;
              const x = p.tint.x;
              p.tint.x = 9;
              p.clocklight = -10;
              if (engine.userProperties.tint.x !== x) return -11;
              return p.hair ? engine.userProperties.clocklight + x : 0;
            }
            """#,
            scriptProperties: [:], initialValue: 1.0,
            layerSeed: layer(id: 1, name: "Controls"),
            canvasSize: SIMD2<Float>(960, 540), property: .alpha
        )
        func tick(_ time: Double) -> WESceneSettingValue? {
            engine.tickRuntimePropertyValue(handle: h, property: .alpha, time: time, deltaTime: 0.03, fps: 30)
        }
        XCTAssertEqual(tick(1), .double(88.25))
        engine.setSceneUserProperties(controls, overrides: ["hair": .double(0), "stale": .int(2)])
        XCTAssertEqual(tick(2), .double(0))
        engine.setSceneUserProperties(controls, overrides: ["clocklight": .double(15), "tint": .string("0.5 0 1")])
        XCTAssertEqual(tick(3), .double(15.5))
        engine.setSceneUserProperties(controls, overrides: [:])
        XCTAssertEqual(tick(4), .double(88.25))
    }

    func testSceneControlsApplyToReadersWithoutChangingLocalBindings() {
        let engine = ScriptEngine()
        engine.setSceneUserProperties(projectControls(), overrides: ["clocklight": .double(44)])
        func make(_ source: String, id: Int) -> ScriptLayerHandle {
            engine.createPropertyScript(source: source, scriptProperties: ["local": 5], initialValue: 1.0,
                layerSeed: layer(id: id, name: "Script"), canvasSize: SIMD2<Float>(960, 540), property: .alpha)
        }
        let h = make(#"""
        let brightness = 0;
        export function init() { brightness = engine.userProperties.clocklight; }
        export function applyUserProperties(changed) {
            if (changed.clocklight !== undefined) brightness = changed.clocklight;
        }
        export function update() { return brightness; }
        """#, id: 1)
        let legacy = make(#"""
        let local = 0;
        export function applyUserProperties(p) { local = p.clocklight === undefined ? p.local : -1; }
        export function update() { return local; }
        """#, id: 2)
        for (i, expected) in [44.0, 77.0].enumerated() {
            if i > 0 {
                engine.setSceneUserProperties(projectControls(), overrides: ["clocklight": .double(expected)])
                for handle in [h, legacy] { engine.setPropertyScriptProperties(handle: handle, values: ["local": 5]) }
            }
            for (handle, value) in [(h, expected), (legacy, 5.0)] {
                XCTAssertEqual(engine.tickRuntimePropertyValue(handle: handle, property: .alpha,
                    time: Double(i), deltaTime: 0.03, fps: 30), .double(value))
            }
        }
    }

    func testSoundStopIsDistinctFromPause() {
        let engine = ScriptEngine()
        let seed = layer(id: 3, name: "Track")
        engine.configureSceneLayers([seed], canvasSize: SIMD2<Float>(960, 540))
        let h = engine.createPropertyScript(source: #"""
        export function update() {
            const layer = thisScene.getLayer('Track');
            layer.play(); layer.stop();
            return layer.isPlaying() ? 0 : 1;
        }
        """#, scriptProperties: [:], initialValue: 1.0, layerSeed: seed,
        canvasSize: SIMD2<Float>(960, 540), property: .alpha)
        _ = engine.tickRuntimePropertyValue(handle: h, property: .alpha, time: 0, deltaTime: 0.03, fps: 30)
        XCTAssertEqual(engine.drainHostActions(), [.playSound("Track"), .stopSound("Track")])
    }

    func testInitializeLayerIfNeededPopulatesSharedStateBeforeFirstUpdate() {
        let engine = ScriptEngine()
        let diagnostics = SceneDiagnostics()
        engine.diagnostics = diagnostics
        let canvas = SIMD2<Float>(1920, 1080)

        let consumer = engine.createPropertyScript(
            source: #"""
            export function init() {
                shared.primary = new Vec3(1, 0, 0);
            }
            export function update() {
                return shared.primary.mix(shared.background, 0.5);
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 0",
            layerSeed: layer(id: 680, name: "Rounded Corners"),
            canvasSize: canvas,
            property: .color
        )
        let producer = engine.createValueScript(
            source: #"""
            export function init(value) {
                shared.background = new Vec3(0, 0, 1);
                return value;
            }
            export function update(value) {
                return value;
            }
            """#,
            scriptProperties: [:],
            initialValue: "0 0 1",
            valueKind: .vec3,
            propertyName: "color",
            layerSeed: layer(id: 671, name: "Background"),
            canvasSize: canvas
        )
        engine.identify(consumer, object: 680)
        engine.identify(producer, object: 671)

        XCTAssertTrue(engine.hasUninitializedLayers)
        engine.initializeLayerIfNeeded(handle: consumer, time: 0, deltaTime: 1.0 / 60, fps: 60)
        engine.initializeLayerIfNeeded(handle: producer, time: 0, deltaTime: 1.0 / 60, fps: 60)
        XCTAssertFalse(engine.hasUninitializedLayers)

        let mixed = engine.tickRuntimePropertyValue(
            handle: consumer,
            property: .color,
            time: 0,
            deltaTime: 1.0 / 60,
            fps: 60
        )
        XCTAssertEqual(mixed?.resolvedVector3Value, SIMD3<Float>(0.5, 0, 0.5))
        XCTAssertTrue(diagnostics.snapshot.issues.isEmpty)
    }

    func testDynamicLayerCreationSortingAndExtraMutations() {
        let engine = ScriptEngine()
        let diagnostics = SceneDiagnostics()
        engine.diagnostics = diagnostics
        let canvas = SIMD2<Float>(3840, 2160)
        engine.configureSceneLayers(
            [
                layer(id: 10, name: "Background"),
                layer(id: 185, name: "Simple Visualizer"),
            ],
            canvasSize: canvas
        )

        let handle = engine.createPropertyScript(
            source: #"""
            export let __workshopId = '2652493753';
            var bars = [];
            export function init() {
                bars.push(thisLayer);
                let thisIndex = thisScene.getLayerIndex(thisLayer);
                for (var i = 1; i < 4; ++i) {
                    let bar = thisScene.createLayer('models/bar.json');
                    bar.alignment = 'bottom';
                    thisScene.sortLayer(bar, thisIndex);
                    bar.parallaxDepth = new Vec2(0.25, 0.5);
                    bar.angles = new Vec3(0, 0, -10);
                    bars.push(bar);
                }
            }
            export function update(value) {
                for (var i = 0; i < bars.length; ++i) {
                    bars[i].origin = new Vec3(30 * i, -10, 0);
                    bars[i].scale = new Vec3(2.5, 10 * (i + 1), 0);
                }
                return value;
            }
            """#,
            scriptProperties: [:],
            initialValue: true,
            layerSeed: layer(id: 185, name: "Simple Visualizer"),
            canvasSize: canvas,
            property: .visible
        )
        engine.identify(handle, object: 185)

        engine.initializeLayerIfNeeded(handle: handle, time: 0, deltaTime: 1.0 / 30, fps: 30)
        let structural = engine.drainStructuralChanges()
        XCTAssertEqual(structural.createdLayers.count, 3)
        XCTAssertTrue(structural.createdLayers.allSatisfy {
            $0.asset == "models/bar.json"
                && $0.workshopId == "2652493753"
                && $0.creatorId == 185
        })
        let c1 = structural.createdLayers[0].id
        let c2 = structural.createdLayers[1].id
        let c3 = structural.createdLayers[2].id
        XCTAssertEqual(structural.orderedLayerIDs, [10, c3, c2, c1, 185])

        _ = engine.tickRuntimePropertyValue(
            handle: handle,
            property: .visible,
            time: 0,
            deltaTime: 1.0 / 30,
            fps: 30
        )
        let mutations = engine.drainLayerMutations()
        let extras = engine.drainExtraLayerMutations()
        XCTAssertEqual(mutations[c1]?[.origin]?.resolvedVector3Value, SIMD3<Float>(30, -10, 0))
        XCTAssertEqual(mutations[c3]?[.scale]?.resolvedVector3Value, SIMD3<Float>(2.5, 40, 0))
        XCTAssertEqual(extras[c1]?.alignment, "bottom")
        XCTAssertEqual(extras[c1]?.parallaxDepth, SIMD2<Float>(0.25, 0.5))
        XCTAssertTrue(diagnostics.snapshot.issues.isEmpty)
    }

    func testFailedPropertyFactoryDoesNotOverrideAuthoredVisibility() {
        let engine = ScriptEngine()
        let journal = SceneDiagnostics()
        engine.diagnostics = journal
        let canvas = SIMD2<Float>(100, 100)
        let target = layer(id: 7, name: "Group")
        engine.configureSceneLayers([target], canvasSize: canvas)

        // The module fails after the host has installed its initial property.
        // Neither the dirty queue nor the shared layer should retain that seed.
        for _ in 0..<2 {
            let failed = engine.createPropertyScript(
                source: "missingHost.getLayer('Group');", scriptProperties: [:],
                initialValue: false, layerSeed: target, canvasSize: canvas, property: .visible
            )
            engine.identify(failed, object: 7)
            XCTAssertEqual(failed, kInvalidLayerHandle)
            XCTAssertNil(engine.drainLayerMutations()[7]?[.visible])
        }
        XCTAssertEqual(journal.snapshot.issues.map(\.code), [.scriptCreate])

        let observer = engine.createPropertyScript(
            source: "export function update() { return thisScene.getLayer('Group').visible; }",
            scriptProperties: [:], initialValue: false, layerSeed: layer(id: 9, name: "Observer"),
            canvasSize: canvas, property: .visible
        )
        engine.tickLayer(handle: observer, time: 0, deltaTime: 1.0 / 30, fps: 30)
        XCTAssertEqual(engine.propertyValue(handle: observer, property: .visible), .bool(true))
    }

    func testFailedFactoryPreservesPendingCrossLayerWrite() {
        let engine = ScriptEngine()
        let canvas = SIMD2<Float>(100, 100)
        let target = layer(id: 7, name: "Group")
        let writer = layer(id: 8, name: "Writer")
        engine.configureSceneLayers([target, writer], canvasSize: canvas)
        let ok = engine.createPropertyScript(
            source: "thisScene.getLayer('Group').visible = false;", scriptProperties: [:],
            initialValue: true, layerSeed: writer, canvasSize: canvas, property: .visible
        )
        XCTAssertNotEqual(ok, kInvalidLayerHandle)
        let failed = engine.createPropertyScript(
            source: "throw new Error('broken module');", scriptProperties: [:],
            initialValue: true, layerSeed: target, canvasSize: canvas, property: .visible
        )
        XCTAssertEqual(failed, kInvalidLayerHandle)
        XCTAssertEqual(engine.drainLayerMutations()[7]?[.visible], .bool(false))
        XCTAssertTrue(engine.drainLayerMutations().isEmpty)
    }

    func testDynamicLayerCreateDestroyInOneBatchOnlyLoadsSurvivors() {
        let engine = ScriptEngine()
        let canvas = SIMD2<Float>(100, 100)
        let root = layer(id: 7, name: "Root")
        engine.configureSceneLayers([root], canvasSize: canvas)
        let handle = engine.createPropertyScript(
            source: #"""
            let survivor;
            export function init() {
                let gone = thisScene.createLayer("models/transient.json");
                gone.visible = false;
                survivor = thisScene.createLayer("models/kept.json");
                thisScene.destroyLayer(gone);
                thisScene.sortLayer(survivor, 0);
            }
            export function update(value) {
                thisScene.destroyLayer(survivor);
                return value;
            }
            """#,
            scriptProperties: [:], initialValue: true, layerSeed: root,
            canvasSize: canvas, property: .visible
        )
        engine.initializeLayerIfNeeded(handle: handle, time: 0, deltaTime: 1.0 / 30, fps: 30)
        let first = engine.drainStructuralChanges()
        XCTAssertEqual(first.createdLayers.count, 2)
        XCTAssertEqual(first.liveCreations.map(\.asset), ["models/kept.json"])
        guard let kept = first.liveCreations.first, let gone = first.destroyedLayerIDs.first else {
            return XCTFail("Expected one surviving and one destroyed layer")
        }
        XCTAssertEqual(first.orderedLayerIDs, [kept.id, 7])
        XCTAssertNil(engine.drainLayerMutations()[gone])
        engine.tickLayer(handle: handle, time: 1, deltaTime: 1.0 / 30, fps: 30)
        let next = engine.drainStructuralChanges()
        XCTAssertEqual(next.destroyedLayerIDs, [kept.id])
        XCTAssertEqual(next.orderedLayerIDs, [7])
        XCTAssertTrue(next.liveCreations.isEmpty)
        XCTAssertTrue(engine.drainStructuralChanges().isEmpty)
    }
}
