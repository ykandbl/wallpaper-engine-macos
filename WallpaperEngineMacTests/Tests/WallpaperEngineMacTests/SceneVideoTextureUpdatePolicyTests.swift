import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneVideoTextureUpdatePolicyTests: XCTestCase {
    func testVisibleOwnerRequiresTextureUpdate() {
        XCTAssertTrue(SceneVideoTextureUpdatePolicy.shouldUpdate(
            ownerVisibilities: [true]
        ))
    }

    func testEveryHiddenOwnerSkipsTextureUpdate() {
        XCTAssertFalse(SceneVideoTextureUpdatePolicy.shouldUpdate(
            ownerVisibilities: [false, false, false, false]
        ))
    }

    func testSharedTextureUpdatesWhenAnyOwnerIsVisible() {
        XCTAssertTrue(SceneVideoTextureUpdatePolicy.shouldUpdate(
            ownerVisibilities: [false, true, false]
        ))
    }

    func testOwnerlessTextureIsNotUpdated() {
        XCTAssertFalse(SceneVideoTextureUpdatePolicy.shouldUpdate(
            ownerVisibilities: []
        ))
    }
}
