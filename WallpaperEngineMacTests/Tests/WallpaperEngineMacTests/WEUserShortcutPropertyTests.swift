import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WEUserShortcutPropertyTests: XCTestCase {
    func testParserPreservesOfficialShortcutShape() throws {
        let project: [String: Any] = [
            "general": [
                "properties": [
                    "launcher1": [
                        "type": "usershortcut",
                        "text": "Launch app",
                        "value": [
                            "isbound": true,
                            "commandtype": "application",
                            "file": "/Applications/Preview.app",
                        ],
                    ],
                    "launcher2": [
                        "type": "usershortcut",
                        "text": "Empty shortcut",
                        "value": "",
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: project)
        let descriptors = Dictionary(
            uniqueKeysWithValues: WEPropertyParser.parse(projectData: data).map {
                ($0.id, $0)
            }
        )

        XCTAssertEqual(descriptors["launcher1"]?.type, .usershortcut)
        XCTAssertEqual(
            descriptors["launcher1"]?.defaultValue,
            .userShortcut(
                isBound: true,
                commandType: "application",
                file: "/Applications/Preview.app"
            )
        )
        XCTAssertEqual(
            descriptors["launcher2"]?.defaultValue,
            .userShortcut(isBound: false, commandType: "", file: "")
        )
    }
}
