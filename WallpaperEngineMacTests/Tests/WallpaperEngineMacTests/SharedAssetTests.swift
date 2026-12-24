import Foundation
import XCTest
import WallpaperEngineMacSourcesUnderTest

final class SharedAssetTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var library: URL { root.appendingPathComponent("assets") }
    private var scene: URL { root.appendingPathComponent("scene") }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for folder in [library, scene] {
            try fm.createDirectory(at: folder.appendingPathComponent("shaders"), withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let root { try fm.removeItem(at: root) }
    }

    private func resolver(shared: Bool = true) throws -> AssetResolver {
        AssetResolver(wallpaperReader: try WEFolderReader(root: scene),
                      engineAssetsURL: shared ? library : nil)
    }

    func testFolderPickerRecognizesRootOrItsParentButNotShaders() {
        for choice in [root!, library] {
            XCTAssertEqual(AssetResolver.sharedRoot(in: choice)?.path, library.standardizedFileURL.path)
        }
        XCTAssertNil(AssetResolver.sharedRoot(in: library.appendingPathComponent("shaders")))
        XCTAssertNil(AssetResolver.sharedRoot(in: root.appendingPathComponent("missing")))
    }

    func testProjectOverridesSharedFileAndWorksWithoutLibrary() throws {
        let key = "shaders/sample"
        try Data([1]).write(to: scene.appendingPathComponent(key))
        try Data([2]).write(to: library.appendingPathComponent(key))
        for enabled in [true, false] {
            let reader = try resolver(shared: enabled)
            XCTAssertTrue(reader.contains(key))
            XCTAssertEqual(try reader.read(key), Data([1]))
        }
    }

    func testSharedFallbackAndResetAfterMissingFile() throws {
        let key = "shaders/fallback"
        let reader = try resolver()
        XCTAssertThrowsError(try reader.read(key))
        try Data([3]).write(to: library.appendingPathComponent(key))
        XCTAssertFalse(reader.contains(key))
        reader.resetMissCache()
        XCTAssertTrue(reader.contains(key))
        XCTAssertEqual(try reader.read(key), Data([3]))
        XCTAssertThrowsError(try resolver(shared: false).read(key))
    }

    func testReaderRejectsPathsAndSymlinksOutsideEitherRoot() throws {
        let outside = root.appendingPathComponent("private")
        try Data([4]).write(to: outside)
        for dir in [library, scene] {
            try fm.createSymbolicLink(at: dir.appendingPathComponent("alias"), withDestinationURL: outside)
        }
        let reader = try resolver()
        for key in ["../private", "shaders/../../private", outside.path, "alias", "shaders"] {
            XCTAssertFalse(reader.contains(key))
            XCTAssertThrowsError(try reader.read(key))
        }
    }
}
