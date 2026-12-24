import Foundation
import XCTest

final class AudioCaptureBackendPrivacyContractTests: XCTestCase {
    private var repositoryRoot: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return root
    }

    func testProviderUsesAudioOnlyBackendWithoutScreenCaptureKit() throws {
        let provider = try source(
            "Wallpaper Engine for macOS/Services/Scene/Audio/WEAudioSpectrumProvider.swift"
        )

        XCTAssertTrue(provider.contains("#available(macOS 14.2, *)"))
        XCTAssertTrue(provider.contains("WECoreAudioTapCaptureBackend("))
        XCTAssertTrue(provider.contains("backend=CoreAudioTap"))
        XCTAssertFalse(provider.contains("import ScreenCaptureKit"))
        XCTAssertFalse(provider.contains("SCShareableContent"))
        XCTAssertFalse(provider.contains("SCContentFilter"))
        XCTAssertFalse(provider.contains("SCStream("))
    }

    func testCoreAudioTapIsPrivateUnmutedGlobalMix() throws {
        let backend = try source(
            "Wallpaper Engine for macOS/Services/Scene/Audio/WECoreAudioTapCaptureBackend.swift"
        )

        XCTAssertTrue(
            backend.contains(
                "CATapDescription(\n            stereoGlobalTapButExcludeProcesses: []"
            )
        )
        XCTAssertTrue(backend.contains("description.isPrivate = true"))
        XCTAssertTrue(backend.contains("description.muteBehavior = .unmuted"))
        XCTAssertTrue(backend.contains("kAudioAggregateDeviceIsPrivateKey: true"))
        XCTAssertTrue(backend.contains("kAudioAggregateDeviceTapListKey"))
        XCTAssertTrue(backend.contains("kAudioSubTapUIDKey"))
        XCTAssertFalse(
            backend.contains("kAudioAggregateDeviceTapAutoStartKey: true")
        )
    }

    func testTeardownFollowsReverseDependencyOrder() throws {
        let backend = try source(
            "Wallpaper Engine for macOS/Services/Scene/Audio/WECoreAudioTapCaptureBackend.swift"
        )
        let stopStart = try XCTUnwrap(backend.range(of: "func stop()"))
        let configureStart = try XCTUnwrap(
            backend.range(of: "private func configure(", range: stopStart.upperBound..<backend.endIndex)
        )
        let stopBody = backend[stopStart.lowerBound..<configureStart.lowerBound]

        let stopDevice = try XCTUnwrap(stopBody.range(of: "AudioDeviceStop"))
        let destroyIO = try XCTUnwrap(
            stopBody.range(of: "AudioDeviceDestroyIOProcID")
        )
        let destroyAggregate = try XCTUnwrap(
            stopBody.range(of: "AudioHardwareDestroyAggregateDevice")
        )
        let destroyTap = try XCTUnwrap(
            stopBody.range(of: "AudioHardwareDestroyProcessTap")
        )

        XCTAssertLessThan(stopDevice.lowerBound, destroyIO.lowerBound)
        XCTAssertLessThan(destroyIO.lowerBound, destroyAggregate.lowerBound)
        XCTAssertLessThan(destroyAggregate.lowerBound, destroyTap.lowerBound)
    }

    func testInfoPlistRequestsSystemAudioButNotScreenCapture() throws {
        let data = try Data(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Wallpaper-Engine-for-macOS-Info.plist"
            )
        )
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) as? [String: Any]
        )

        XCTAssertNotNil(plist["NSAudioCaptureUsageDescription"])
        XCTAssertNil(plist["NSScreenCaptureUsageDescription"])
    }

    func testSignedTargetDeclaresAudioInputCapabilityOnly() throws {
        let data = try Data(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Wallpaper Engine for macOS/Wallpaper_Engine_for_macOS.entitlements"
            )
        )
        let entitlements = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) as? [String: Any]
        )

        XCTAssertEqual(
            entitlements["com.apple.security.device.audio-input"] as? Bool,
            true
        )
        XCTAssertNil(entitlements["com.apple.security.device.screen-capture"])
    }

    private func source(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
