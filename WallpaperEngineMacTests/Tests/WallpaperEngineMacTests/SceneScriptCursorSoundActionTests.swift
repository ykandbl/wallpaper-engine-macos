import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneScriptCursorSoundActionTests: XCTestCase {
    private let clickSoundScript = #"""
    export var scriptProperties = createScriptProperties()
        .addText({name:'count1', value:'1'})
        .addText({name:'voice1', value:'Voice1'})
        .addText({name:'count2', value:'2'})
        .addText({name:'voice2', value:'Voice2'})
        .addText({name:'waitingtime', value:'1.0'})
        .finish();

    var count = 0;
    var waitingtime = 0;

    export function cursorClick(event) {
        waitingtime = 0;
        count++;
        if (count == scriptProperties.count1)
            thisScene.getLayer(scriptProperties.voice1).play();
        if (count == scriptProperties.count2)
            thisScene.getLayer(scriptProperties.voice2).play();
    }

    export function update(value) {
        if (count != 0) waitingtime += engine.frametime;
        if (waitingtime > scriptProperties.waitingtime) {
            waitingtime = 0;
            count = 0;
        }
    }
    """#

    func testStartSilentVoiceOnlyProducesActionsAtConfiguredClickCount() {
        let engine = ScriptEngine()
        let handle = makeScript(
            engine: engine,
            properties: [
                "count1": "2",
                "count2": "2",
                "voice1": "voice",
                "voice2": "voice",
                "waitingtime": "1.0",
            ]
        )

        XCTAssertNotEqual(handle, kInvalidLayerHandle)
        XCTAssertTrue(engine.hasCursorEvent(handle: handle, name: "cursorClick"))
        engine.tickLayer(handle: handle, time: 0, deltaTime: 1.0 / 60.0, fps: 60)
        XCTAssertEqual(engine.drainHostActions(), [])

        engine.dispatchCursorEvent(
            handle: handle,
            name: "cursorClick",
            worldPosition: SIMD3<Float>(100, 200, 0)
        )
        XCTAssertEqual(engine.drainHostActions(), [])

        engine.dispatchCursorEvent(
            handle: handle,
            name: "cursorClick",
            worldPosition: SIMD3<Float>(100, 200, 0)
        )
        XCTAssertEqual(
            engine.drainHostActions(),
            [.playSound("voice"), .playSound("voice")]
        )
    }

    func testClickCountResetsAfterAuthoredWaitingTime() {
        let engine = ScriptEngine()
        let handle = makeScript(
            engine: engine,
            properties: [
                "count1": "2",
                "count2": "2",
                "voice1": "voice",
                "voice2": "voice",
                "waitingtime": "1.0",
            ]
        )

        engine.tickLayer(handle: handle, time: 0, deltaTime: 1.0 / 60.0, fps: 60)
        engine.dispatchCursorEvent(
            handle: handle,
            name: "cursorClick",
            worldPosition: .zero
        )
        engine.tickLayer(handle: handle, time: 1.1, deltaTime: 1.1, fps: 60)
        engine.dispatchCursorEvent(
            handle: handle,
            name: "cursorClick",
            worldPosition: .zero
        )

        XCTAssertEqual(engine.drainHostActions(), [])
    }

    func testThisObjectAnimationActionCarriesOwningProperty() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: "export function init(){ thisObject.getAnimation().play(); }",
            scriptProperties: [:],
            initialValue: 1.0,
            layerSeed: ["name": "Clock", "alpha": 1.0],
            canvasSize: SIMD2<Float>(3840, 2160),
            property: .alpha
        )

        engine.tickLayer(
            handle: handle,
            time: 0,
            deltaTime: 1.0 / 60.0,
            fps: 60
        )

        XCTAssertEqual(
            engine.drainHostActions(),
            [
                .playAnimation(
                    layer: "Clock",
                    animation: "",
                    property: .alpha
                ),
            ]
        )
    }

    func testNamedLayerAnimationActionDoesNotCaptureScriptProperty() {
        let engine = ScriptEngine()
        let handle = engine.createPropertyScript(
            source: #"""
            export function init(){
                thisScene.getLayer("18-人2").getAnimation("947").play();
            }
            """#,
            scriptProperties: [:],
            initialValue: true,
            layerSeed: ["name": "toggle", "visible": true],
            canvasSize: SIMD2<Float>(3840, 2160),
            property: .visible
        )

        engine.tickLayer(
            handle: handle,
            time: 0,
            deltaTime: 1.0 / 60.0,
            fps: 60
        )

        XCTAssertEqual(
            engine.drainHostActions(),
            [
                .playAnimation(
                    layer: "18-人2",
                    animation: "947",
                    property: nil
                ),
            ]
        )
    }

    private func makeScript(
        engine: ScriptEngine,
        properties: [String: Any]
    ) -> ScriptLayerHandle {
        engine.createPropertyScript(
            source: clickSoundScript,
            scriptProperties: properties,
            initialValue: true,
            layerSeed: [
                "name": "hitbox",
                "origin": ["x": 0, "y": 0, "z": 0],
                "size": ["x": 256, "y": 256, "z": 0],
                "visible": true,
            ],
            canvasSize: SIMD2<Float>(3840, 2160),
            property: .visible
        )
    }
}
