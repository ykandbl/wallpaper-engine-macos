import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneSoundObjectSemanticsTests: XCTestCase {
    func testDecodesStartSilentSingleAndVolumeBinding() throws {
        let data = Data(#"""
        {
          "id": 222,
          "name": "voice",
          "sound": ["sounds/voice.mp3"],
          "playbackmode": "single",
          "startsilent": true,
          "volume": {"user":"voice_volume","value":0.75}
        }
        """#.utf8)

        let object = try JSONDecoder().decode(WESceneObject.self, from: data)

        XCTAssertEqual(object.playbackmode, "single")
        XCTAssertTrue(object.startSilent)
        XCTAssertEqual(object.soundVolume, 0.75)
        XCTAssertEqual(object.soundVolumeUserPropertyName, "voice_volume")
    }

    func testSoundSemanticsRoundTrip() throws {
        let object = WESceneObject(
            id: 7,
            name: "voice",
            sound: ["sounds/voice.mp3"],
            playbackmode: "single",
            startSilent: true,
            soundVolume: 0.5,
            soundVolumeUserPropertyName: "voice_volume"
        )

        let decoded = try JSONDecoder().decode(
            WESceneObject.self,
            from: JSONEncoder().encode(object)
        )

        XCTAssertEqual(decoded, object)
    }
}
