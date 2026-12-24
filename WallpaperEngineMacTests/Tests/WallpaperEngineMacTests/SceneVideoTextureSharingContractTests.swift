import Foundation
import XCTest

final class SceneVideoTextureSharingContractTests: XCTestCase {
    func testSceneLoaderSharesDuplicateVideoAssetsWithinOneLoadOnly() throws {
        var repositoryRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { repositoryRoot.deleteLastPathComponent() }

        let loaderURL = repositoryRoot
            .appendingPathComponent("Wallpaper Engine for macOS/Services/Scene/SceneLoader.swift")
        let loader = try String(contentsOf: loaderURL, encoding: .utf8)

        XCTAssertTrue(loader.contains(
            "private var videoTexturePlayersByAssetPath: [String: WEVideoTexturePlayer] = [:]"
        ))
        XCTAssertTrue(loader.contains(
            "videoTexturePlayersByAssetPath.removeAll(keepingCapacity: true)"
        ))
        XCTAssertTrue(loader.contains(
            "-disableSharedSceneVideoTexturePlayers"
        ))
        XCTAssertEqual(
            loader.components(separatedBy: "let videoPlayer = videoTexturePlayer(").count - 1,
            2,
            "Both video texture loading paths must use the scene-local cache"
        )
        XCTAssertEqual(
            loader.components(separatedBy: "let player = WEVideoTexturePlayer(").count - 1,
            1,
            "Player construction must remain centralized in the cache helper"
        )
    }
}
