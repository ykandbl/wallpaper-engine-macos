
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PowerControlBindingsTests: XCTestCase {

    // MARK: - Spy + helpers

    /// Reference-type spy that captures every mutator invocation in
    /// arrival order. Reference semantics matter — closures capture the
    /// instance and the test reads its arrays after `apply(...)` returns.
    private final class Spy {
        var volumes: [Float] = []
        var rates: [Float] = []
        var occlusions: [Bool] = []
        var webPaused: [Bool] = []
        var logs: [String] = []
        var sceneFPS: [Int] = []
        var sceneQualities: [RenderQuality] = []
        var sceneMuted: [Bool] = []
        var scenePaused: [Bool] = []
        var teardownCount = 0
        var restoreCount = 0
    }

    /// Builds a `Mutators` bundle whose closures append into `spy`.
    /// `lastVolume` / `lastRate` configure the unmute / resume restore
    /// values that `apply(...)` reads (R11.2 / R11.4).
    private func makeMutators(
        _ spy: Spy,
        lastVolume: Float = 1.0,
        lastRate: Float = 1.0
    ) -> PowerControlBindings.Mutators {
        PowerControlBindings.Mutators(
            setPlayVolume: { spy.volumes.append($0) },
            setPlayRate: { spy.rates.append($0) },
            setOcclusionVisible: { spy.occlusions.append($0) },
            setWebPaused: { spy.webPaused.append($0) },
            lastPlayVolume: { lastVolume },
            lastPlayRate: { lastRate },
            logVerbose: { spy.logs.append($0) },
            setSceneTargetFPS: { spy.sceneFPS.append($0) },
            setSceneRenderQuality: { spy.sceneQualities.append($0) },
            setSceneAudioMuted: { spy.sceneMuted.append($0) },
            teardownResources: { spy.teardownCount += 1 },
            restoreResources: { spy.restoreCount += 1 },
            setScenePaused: { spy.scenePaused.append($0) }
        )
    }

    /// Builds an `EffectivePerformanceConfig` with sensible defaults so
    /// each test only varies the fields it exercises.
    private func makeConfig(
        shouldMute: Bool = false,
        shouldPause: Bool = false,
        shouldRender: Bool = true,
        fps: Int = 60,
        quality: RenderQuality = .high,
        particle: ParticleQuality = .high,
        shouldFreeMemory: Bool = false
    ) -> EffectivePerformanceConfig {
        EffectivePerformanceConfig(
            effectiveTargetFPS: fps,
            effectiveRenderQuality: quality,
            particleQuality: particle,
            shouldMute: shouldMute,
            shouldPause: shouldPause,
            shouldRender: shouldRender,
            shouldFreeMemory: shouldFreeMemory
        )
    }

    func test_freeMemoryTransitionTearsDownExactlyOnce() {
        let spy = Spy()
        let config = makeConfig(
            shouldPause: true,
            shouldRender: false,
            shouldFreeMemory: true
        )

        PowerControlBindings.apply(
            config: config,
            wallpaperType: "scene",
            mutators: makeMutators(spy),
            previousShouldFreeMemory: false
        )
        PowerControlBindings.apply(
            config: config,
            wallpaperType: "scene",
            mutators: makeMutators(spy),
            previousShouldFreeMemory: true
        )

        XCTAssertEqual(spy.teardownCount, 1)
        XCTAssertEqual(spy.restoreCount, 0)
    }

    func test_freeMemoryExitRestoresExactlyOnce() {
        let spy = Spy()

        PowerControlBindings.apply(
            config: makeConfig(),
            wallpaperType: "video",
            mutators: makeMutators(spy),
            previousShouldFreeMemory: true
        )

        XCTAssertEqual(spy.teardownCount, 0)
        XCTAssertEqual(spy.restoreCount, 1)
    }

    // MARK: - R11.1 — video mute

    /// Validates: R11.1
    ///
    /// `shouldMute = true` on a video wallpaper drops the volume to 0.0.
    func test_R11_1_videoMuteSetsVolumeZero() {
        let spy = Spy()
        let mutators = makeMutators(spy, lastVolume: 0.7, lastRate: 1.0)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: true, shouldPause: false),
            wallpaperType: "video",
            mutators: mutators
        )

        XCTAssertEqual(spy.volumes, [0.0])
        // Rate branch still runs (shouldPause=false → resume to 1.0).
        XCTAssertEqual(spy.rates, [1.0])
        XCTAssertTrue(spy.occlusions.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    // MARK: - R11.2 — video unmute restore

    /// Validates: R11.2
    ///
    /// `shouldMute = false` with a non-zero `lastPlayVolume` restores
    /// the user's previous volume verbatim.
    func test_R11_2_videoUnmuteRestoresLastVolumeWhenNonZero() {
        let spy = Spy()
        let mutators = makeMutators(spy, lastVolume: 0.6, lastRate: 1.0)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: false, shouldPause: false),
            wallpaperType: "video",
            mutators: mutators
        )

        XCTAssertEqual(spy.volumes, [0.6])
        XCTAssertEqual(spy.rates, [1.0])
        XCTAssertTrue(spy.occlusions.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    /// Validates: R11.2
    ///
    /// `shouldMute = false` with a zero `lastPlayVolume` (the user
    /// previously muted via the menu bar, then is being unmuted by the
    /// dispatcher) falls back to 1.0 so the user gets audible audio.
    func test_R11_2_videoUnmuteFallbackToOneWhenLastZero() {
        let spy = Spy()
        let mutators = makeMutators(spy, lastVolume: 0.0, lastRate: 1.0)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: false, shouldPause: false),
            wallpaperType: "video",
            mutators: mutators
        )

        XCTAssertEqual(spy.volumes, [1.0])
        XCTAssertEqual(spy.rates, [1.0])
        XCTAssertTrue(spy.occlusions.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    // MARK: - R11.3 — video pause

    /// Validates: R11.3
    ///
    /// `shouldPause = true` on a video wallpaper sets the AVPlayer rate
    /// to 0.0.
    func test_R11_3_videoPauseSetsRateZero() {
        let spy = Spy()
        let mutators = makeMutators(spy, lastVolume: 1.0, lastRate: 0.5)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: false, shouldPause: true),
            wallpaperType: "video",
            mutators: mutators
        )

        // Volume branch still runs (shouldMute=false → restore 1.0).
        XCTAssertEqual(spy.volumes, [1.0])
        XCTAssertEqual(spy.rates, [0.0])
        XCTAssertTrue(spy.occlusions.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    // MARK: - R11.4 — video resume restore

    /// Validates: R11.4
    ///
    /// `shouldPause = false` with a non-zero `lastPlayRate` restores
    /// the user's previous rate verbatim.
    func test_R11_4_videoResumeRestoresLastRateWhenNonZero() {
        let spy = Spy()
        let mutators = makeMutators(spy, lastVolume: 1.0, lastRate: 0.5)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: false, shouldPause: false),
            wallpaperType: "video",
            mutators: mutators
        )

        XCTAssertEqual(spy.volumes, [1.0])
        XCTAssertEqual(spy.rates, [0.5])
        XCTAssertTrue(spy.occlusions.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    /// Validates: R11.4
    ///
    /// `shouldPause = false` with a zero `lastPlayRate` (paused before
    /// the dispatcher saw it) falls back to 1.0 so playback actually
    /// resumes.
    func test_R11_4_videoResumeFallbackToOneWhenLastZero() {
        let spy = Spy()
        let mutators = makeMutators(spy, lastVolume: 1.0, lastRate: 0.0)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: false, shouldPause: false),
            wallpaperType: "video",
            mutators: mutators
        )

        XCTAssertEqual(spy.volumes, [1.0])
        XCTAssertEqual(spy.rates, [1.0])
        XCTAssertTrue(spy.occlusions.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    // MARK: - R11.5 — image forwards shouldRender

    /// Validates: R11.5
    ///
    /// On image wallpapers, `shouldRender = true` is forwarded as
    /// `setOcclusionVisible(true)` and audio mutators are skipped.
    func test_R11_5_imageForwardsShouldRenderTrue() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: false, shouldPause: false, shouldRender: true),
            wallpaperType: "image",
            mutators: mutators
        )

        XCTAssertEqual(spy.occlusions, [true])
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    /// Validates: R11.5
    ///
    /// On image wallpapers, `shouldRender = false` is forwarded as
    /// `setOcclusionVisible(false)` and audio mutators are skipped.
    func test_R11_5_imageForwardsShouldRenderFalse() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(shouldMute: true, shouldPause: true, shouldRender: false),
            wallpaperType: "image",
            mutators: mutators
        )

        XCTAssertEqual(spy.occlusions, [false])
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    // MARK: - R11.6 — image ignores FPS / quality

    /// Validates: R11.6
    ///
    /// `effectiveTargetFPS` and `effectiveRenderQuality` are ignored on
    /// image wallpapers — the only mutator that fires is
    /// `setOcclusionVisible`.
    func test_R11_6_imageIgnoresFPSAndQuality() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(
                shouldMute: false,
                shouldPause: false,
                shouldRender: true,
                fps: 120,
                quality: .ultra,
                particle: .ultra
            ),
            wallpaperType: "image",
            mutators: mutators
        )

        XCTAssertEqual(spy.occlusions, [true])
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.logs.isEmpty)
    }

    // MARK: - R11.7 — scene renderer controls

    /// Validates: R11.7
    ///
    /// Scene wallpapers receive target FPS, audio mute and pause state.
    func test_R11_7_sceneAppliesRendererControls() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(),
            wallpaperType: "scene",
            mutators: mutators
        )

        XCTAssertEqual(spy.sceneFPS, [60])
        XCTAssertEqual(spy.sceneQualities, [.high])
        XCTAssertEqual(spy.sceneMuted, [false])
        XCTAssertEqual(spy.scenePaused, [false])
        XCTAssertTrue(spy.logs.isEmpty)
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.occlusions.isEmpty)
    }

    // MARK: - R11.8 — web / application log only

    /// Validates: R11.8
    ///
    /// Web wallpapers receive the resolved producer pause state.
    func test_R11_8_webLogsNoMutators() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(),
            wallpaperType: "web",
            mutators: mutators
        )

        XCTAssertEqual(spy.webPaused, [false])
        XCTAssertTrue(spy.logs.isEmpty)
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.occlusions.isEmpty)
    }

    func test_webPauseForwardsTrue() {
        let spy = Spy()

        PowerControlBindings.apply(
            config: makeConfig(shouldPause: true),
            wallpaperType: "web",
            mutators: makeMutators(spy)
        )

        XCTAssertEqual(spy.webPaused, [true])
        XCTAssertTrue(spy.logs.isEmpty)
    }

    /// Validates: R11.8
    ///
    /// Application wallpapers emit a single verbose log starting with
    /// `[PowerControl] type=application` and no mutators fire.
    func test_R11_8_applicationLogsNoMutators() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(),
            wallpaperType: "application",
            mutators: mutators
        )

        XCTAssertEqual(spy.logs.count, 1)
        XCTAssertTrue(
            spy.logs.first?.hasPrefix("[PowerControl] type=application") ?? false,
            "Expected application log prefix, got: \(spy.logs)"
        )
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.occlusions.isEmpty)
    }

    /// Validates: R11.8
    ///
    /// Mixed-case input ("WeB") is normalised via `.lowercased()` and
    /// resolves to the web branch — exercises the case-insensitive
    /// match documented in `apply(...)`.
    func test_R11_8_caseInsensitiveLowercased() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(),
            wallpaperType: "WeB",
            mutators: mutators
        )

        XCTAssertEqual(spy.webPaused, [false])
        XCTAssertTrue(spy.logs.isEmpty)
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.occlusions.isEmpty)
    }

    // MARK: - Defensive `default` branch

    /// Defensive coverage: an unknown wallpaper type emits exactly one
    /// verbose log and no mutators fire. Not a numbered requirement —
    /// guards the `default:` arm of `apply(...)`.
    func test_unknownTypeLogPath() {
        let spy = Spy()
        let mutators = makeMutators(spy)

        PowerControlBindings.apply(
            config: makeConfig(),
            wallpaperType: "madeup",
            mutators: mutators
        )

        XCTAssertEqual(spy.logs.count, 1)
        XCTAssertTrue(
            spy.logs.first?.contains("unknown wallpaper type=madeup") ?? false,
            "Expected unknown-type log, got: \(spy.logs)"
        )
        XCTAssertTrue(spy.volumes.isEmpty)
        XCTAssertTrue(spy.rates.isEmpty)
        XCTAssertTrue(spy.occlusions.isEmpty)
    }
}
