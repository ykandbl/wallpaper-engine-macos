import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WallpaperTransitionStateTests: XCTestCase {
    func testVisibleWallpaperContinuesThroughPendingLoadUntilFirstFrame() {
        var state = WallpaperTransitionState()
        let a = present("/wallpapers/A", in: &state)

        let b = state.begin(identity: "/wallpapers/B").token
        XCTAssertEqual(state.visibleToken, a)
        XCTAssertEqual(state.pending, .init(token: b, phase: .loading))

        XCTAssertTrue(state.didLoad(b))
        XCTAssertEqual(state.visibleToken, a)
        XCTAssertEqual(state.pending?.phase, .awaitingFirstFrame)

        let commit = state.didPresentFirstFrame(b)
        XCTAssertEqual(commit, .init(presented: b, retiredVisible: a))
        XCTAssertEqual(state.visibleToken, b)
        XCTAssertNil(state.pending)
    }

    func testPendingFailurePreservesVisibleWallpaper() {
        var state = WallpaperTransitionState()
        let a = present("/wallpapers/A", in: &state)
        let b = state.begin(identity: "/wallpapers/B").token

        XCTAssertEqual(state.didFail(b), b)
        XCTAssertEqual(state.visibleToken, a)
        XCTAssertNil(state.pending)
        XCTAssertFalse(state.didLoad(b))
        XCTAssertNil(state.didPresentFirstFrame(b))
        XCTAssertNil(state.didFail(b))
    }

    func testRapidAToBToCOnlyNewestFirstFrameCommits() {
        var state = WallpaperTransitionState()
        let a = present("A", in: &state)
        let b = state.begin(identity: "B").token
        XCTAssertTrue(state.didLoad(b))

        let beginC = state.begin(identity: "C")
        let c = beginC.token
        XCTAssertEqual(beginC.supersededPending, b)
        XCTAssertEqual(state.visibleToken, a)
        XCTAssertNil(state.didPresentFirstFrame(b))

        XCTAssertTrue(state.didLoad(c))
        XCTAssertEqual(
            state.didPresentFirstFrame(c),
            .init(presented: c, retiredVisible: a)
        )
        XCTAssertEqual(state.visibleToken, c)
    }

    func testMatchingLoadedFirstFrameIsRequiredForCommit() {
        var state = WallpaperTransitionState()
        let a = present("A", in: &state)
        let b = state.begin(identity: "B").token

        XCTAssertNil(state.didPresentFirstFrame(b))
        XCTAssertNil(state.didPresentFirstFrame(a))
        XCTAssertTrue(state.didLoad(b))
        XCTAssertNil(state.didPresentFirstFrame(a))
        XCTAssertNotNil(state.didPresentFirstFrame(b))
    }

    func testFirstFrameCommitsAtMostOnce() {
        var state = WallpaperTransitionState()
        _ = present("A", in: &state)
        let b = state.begin(identity: "B").token
        XCTAssertTrue(state.didLoad(b))

        XCTAssertNotNil(state.didPresentFirstFrame(b))
        XCTAssertNil(state.didPresentFirstFrame(b))
    }

    func testBeginReturnsOnlySupersededPending() {
        var state = WallpaperTransitionState()
        let a = present("A", in: &state)
        let b = state.begin(identity: "B").token
        let beginC = state.begin(identity: "C")

        XCTAssertEqual(beginC.supersededPending, b)
        XCTAssertNotEqual(beginC.supersededPending, a)
        XCTAssertEqual(state.visibleToken, a)
    }

    func testInvalidateReturnsVisibleAndPendingExactlyOnce() {
        var state = WallpaperTransitionState()
        let a = present("A", in: &state)
        let b = state.begin(identity: "B").token

        XCTAssertEqual(Set(state.invalidate()), Set([a, b]))
        XCTAssertTrue(state.invalidate().isEmpty)
        XCTAssertFalse(state.hasVisibleWallpaper)
        XCTAssertFalse(state.didLoad(b))
        XCTAssertNil(state.didPresentFirstFrame(a))
    }

    func testFailureWithoutVisibleWallpaperRequiresFallback() {
        var state = WallpaperTransitionState()
        let b = state.begin(identity: "B").token

        XCTAssertFalse(state.hasVisibleWallpaper)
        XCTAssertEqual(state.didFail(b), b)
        XCTAssertFalse(state.hasVisibleWallpaper)
        XCTAssertNil(state.pending)
    }

    func testGenerationIncreasesAcrossTransitionsAndInvalidation() {
        var state = WallpaperTransitionState()
        let first = state.begin(identity: "A").token
        _ = state.invalidate()
        let second = state.begin(identity: "B").token

        XCTAssertGreaterThan(second.generation, first.generation)
        XCTAssertNotEqual(first, second)
    }

    @discardableResult
    private func present(
        _ identity: String,
        in state: inout WallpaperTransitionState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> WallpaperTransitionToken {
        let token = state.begin(identity: identity).token
        XCTAssertTrue(state.didLoad(token), file: file, line: line)
        XCTAssertNotNil(
            state.didPresentFirstFrame(token),
            file: file,
            line: line
        )
        return token
    }
}
