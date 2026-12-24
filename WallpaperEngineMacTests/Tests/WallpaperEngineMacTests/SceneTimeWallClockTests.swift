//
//  SceneTimeWallClockTests.swift
//  WallpaperEngineMacTests
//
//  Regression coverage for real-time scene and particle advancement.
//

import Foundation
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneTimeWallClockTests: XCTestCase {

    func test_frameClock_firstSampleRebases_thenReturnsRealElapsedTime() {
        var clock = WEFrameClock()

        XCTAssertEqual(clock.sample(at: 100), 0)
        XCTAssertEqual(clock.sample(at: 100 + 1.0 / 30.0), 1.0 / 30.0, accuracy: 0.000_001)
    }

    func test_sceneTime_realDeltaDoesNotDependOnTargetFPS() {
        let deltas: [Float] = [1.0 / 60.0, 1.0 / 30.0, 0.0125, 0.025]
        var at30 = WESceneTime(targetFPS: 30)
        // Deliberately outside the product UI range: the renderer clock must
        // remain physically correct even if an internal caller supplies it.
        var at120 = WESceneTime(targetFPS: 120)

        for delta in deltas {
            at30.advance(deltaTime: delta)
            at120.advance(deltaTime: delta)
        }

        XCTAssertEqual(at30.time, deltas.reduce(0, +), accuracy: 0.000_001)
        XCTAssertEqual(at120.time, at30.time, accuracy: 0.000_001)
    }

    func test_sceneTime_appliesPlaybackSpeedToSharedDelta() {
        // Deliberately outside the product UI range; target FPS must not leak
        // back into wall-clock animation speed.
        var time = WESceneTime(targetFPS: 120)

        let scaledDelta = time.advance(deltaTime: 0.04, speed: 1.5)

        XCTAssertEqual(scaledDelta, 0.06, accuracy: 0.000_001)
        XCTAssertEqual(time.time, 0.06, accuracy: 0.000_001)
    }

    func test_scriptTimingReportsMeasuredFPSWithFirstFrameFallback() {
        XCTAssertEqual(
            WESceneTime.framesPerSecond(
                deltaTime: 1.0 / 60.0,
                fallbackTargetFPS: 30
            ),
            60,
            accuracy: 0.000_01
        )
        XCTAssertEqual(
            WESceneTime.framesPerSecond(
                deltaTime: 1.0 / 30.0,
                fallbackTargetFPS: 60
            ),
            30,
            accuracy: 0.000_01
        )
        XCTAssertEqual(
            WESceneTime.framesPerSecond(
                deltaTime: 0,
                fallbackTargetFPS: 45
            ),
            45
        )
    }

    func test_textScriptReceivesPerFrameDelta() {
        let engine = ScriptEngine()
        let handle = engine.createLayerScript(
            source: "export function update(value) { return String(Math.round(1 / engine.frametime)); }",
            scriptProperties: [:],
            initialText: ""
        )

        XCTAssertNotEqual(handle, kInvalidLayerHandle)
        engine.tickLayer(
            handle: handle,
            time: 1.0 / 60.0,
            deltaTime: 1.0 / 60.0,
            fps: 60
        )
        XCTAssertEqual(engine.layerText(handle: handle), "60")

        engine.tickLayer(
            handle: handle,
            time: 1.0 / 60.0 + 1.0 / 30.0,
            deltaTime: 1.0 / 30.0,
            fps: 30
        )
        XCTAssertEqual(engine.layerText(handle: handle), "30")
    }

    func test_frameClock_resetExcludesInactiveGap() {
        var clock = WEFrameClock()
        XCTAssertEqual(clock.sample(at: 10), 0)
        XCTAssertEqual(clock.sample(at: 10.02), 0.02, accuracy: 0.000_001)

        clock.reset()
        XCTAssertEqual(clock.sample(at: 500), 0)
        XCTAssertEqual(clock.sample(at: 500.01), 0.01, accuracy: 0.000_001)
    }

    func test_frameClock_rejectsBackwardsAndInvalidTimestamps() {
        var clock = WEFrameClock()
        XCTAssertEqual(clock.sample(at: 5), 0)
        XCTAssertEqual(clock.sample(at: 4), 0)
        XCTAssertEqual(clock.sample(at: 4.25), 0.25, accuracy: 0.000_001)
        XCTAssertEqual(clock.sample(at: .nan), 0)
        XCTAssertEqual(clock.sample(at: 100), 0)
    }

    /// SceneRenderer is app-only and cannot compile in this pure SPM harness,
    /// so lock its integration contract by inspecting the production source.
    func test_rendererUsesOneMeasuredDeltaForSceneAndParticles() throws {
        var repositoryRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { repositoryRoot.deleteLastPathComponent() }
        let rendererURL = repositoryRoot.appendingPathComponent(
            "Wallpaper Engine for macOS/Services/Scene/SceneRenderer.swift"
        )
        let particleRendererURL = repositoryRoot.appendingPathComponent(
            "Wallpaper Engine for macOS/Services/Scene/Particles/SceneRenderer+Particles.swift"
        )
        let source = try String(contentsOf: rendererURL, encoding: .utf8)
        let particleSource = try String(contentsOf: particleRendererURL, encoding: .utf8)

        XCTAssertTrue(source.contains("frameClock.sample("))
        XCTAssertTrue(source.contains("sceneTime.advance("))
        XCTAssertTrue(source.contains("deltaTime: rawFrameDelta"))
        XCTAssertFalse(source.contains("let dt = (1.0 / Float(max(targetFPS, 1)))"))
        XCTAssertTrue(particleSource.contains("ps.simulator.update(dt: dt)"))
    }

    func test_rendererTicksScriptedTextEveryFrameWithoutOneSecondGate() throws {
        var repositoryRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { repositoryRoot.deleteLastPathComponent() }
        let rendererURL = repositoryRoot.appendingPathComponent(
            "Wallpaper Engine for macOS/Services/Scene/SceneRenderer.swift"
        )
        let source = try String(contentsOf: rendererURL, encoding: .utf8)

        XCTAssertTrue(source.contains("let scriptFPS = WESceneTime.framesPerSecond("))
        XCTAssertTrue(source.contains("tickScriptedTextLayers(\n            scene: scene,\n            deltaTime: Double(dt),\n            fps: scriptFPS"))
        XCTAssertTrue(source.contains("tickRuntimeTextBatch(\n            time: elapsed,\n            deltaTime: deltaTime,\n            fps: fps"))
        XCTAssertTrue(source.contains("tickLayerText(\n                    handle: handle,\n                    time: elapsed,\n                    deltaTime: deltaTime,\n                    fps: fps"))
        XCTAssertFalse(source.contains("lastScriptTickTime"))
        XCTAssertFalse(source.contains("deltaTime: 1.0,\n                fps:"))
    }
}
