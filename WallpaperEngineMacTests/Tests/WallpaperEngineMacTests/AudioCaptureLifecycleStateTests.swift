import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class AudioCaptureLifecycleStateTests: XCTestCase {
    func testStopBeforeQueuedStartMakesProviderTerminal() {
        var lifecycle = WEAudioCaptureLifecycle()

        XCTAssertEqual(lifecycle.desiredState, .idle)
        lifecycle.requestStop()

        XCTAssertEqual(lifecycle.desiredState, .stopped)
        XCTAssertNil(lifecycle.requestStart())
        XCTAssertNil(lifecycle.requestResume())
    }

    func testStopInvalidatesAnInFlightStartGeneration() {
        var lifecycle = WEAudioCaptureLifecycle()

        let startGeneration = lifecycle.requestStart()!
        XCTAssertEqual(lifecycle.desiredState, .capturing)

        lifecycle.requestStop()

        XCTAssertEqual(lifecycle.desiredState, .stopped)
        XCTAssertFalse(
            lifecycle.acceptsCaptureResult(generation: startGeneration)
        )
    }

    func testPauseThenResumeInvalidatesOldStartAndOwnsFreshGeneration() {
        var lifecycle = WEAudioCaptureLifecycle()
        let initialGeneration = lifecycle.requestStart()!

        lifecycle.requestPause()
        let resumedGeneration = lifecycle.requestResume()!

        XCTAssertNotEqual(initialGeneration, resumedGeneration)
        XCTAssertFalse(
            lifecycle.acceptsCaptureResult(generation: initialGeneration)
        )
        XCTAssertTrue(
            lifecycle.acceptsCaptureResult(generation: resumedGeneration)
        )
    }

    func testPausedBeforeInitialStartCannotBeOverriddenByQueuedStart() {
        var lifecycle = WEAudioCaptureLifecycle()

        lifecycle.requestPause()

        XCTAssertEqual(lifecycle.desiredState, .paused)
        XCTAssertNil(lifecycle.requestStart())

        let resumeGeneration = lifecycle.requestResume()!
        XCTAssertTrue(
            lifecycle.acceptsCaptureResult(generation: resumeGeneration)
        )
    }

    func testDuplicateRequestsDoNotCreateCompetingCaptureGenerations() {
        var lifecycle = WEAudioCaptureLifecycle()

        let startGeneration = lifecycle.requestStart()!
        XCTAssertNil(lifecycle.requestStart())
        XCTAssertEqual(lifecycle.generation, startGeneration)

        lifecycle.requestPause()
        let pausedGeneration = lifecycle.generation
        lifecycle.requestPause()
        XCTAssertEqual(lifecycle.generation, pausedGeneration)

        let resumeGeneration = lifecycle.requestResume()!
        XCTAssertNil(lifecycle.requestResume())
        XCTAssertEqual(lifecycle.generation, resumeGeneration)
    }

    func testStopAfterResumeRejectsBothRetiredGenerations() {
        var lifecycle = WEAudioCaptureLifecycle()
        let initialGeneration = lifecycle.requestStart()!
        lifecycle.requestPause()
        let resumedGeneration = lifecycle.requestResume()!

        lifecycle.requestStop()

        XCTAssertEqual(lifecycle.desiredState, .stopped)
        XCTAssertFalse(
            lifecycle.acceptsCaptureResult(generation: initialGeneration)
        )
        XCTAssertFalse(
            lifecycle.acceptsCaptureResult(generation: resumedGeneration)
        )
    }
}
