import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class SceneFrameWorkloadDiagnosticsTests: XCTestCase {
    func testAggregatesWindowAndResetsAfterSummary() {
        var diagnostics = SceneFrameWorkloadDiagnostics(frameWindow: 2)

        XCTAssertNil(diagnostics.record(SceneFrameWorkloadObservation(
            timestamp: 10,
            videoTexturePlayers: 1,
            videoTextureUpdates: 1,
            materialPasses: 2,
            directMaterialPasses: 1,
            effectPasses: 1,
            compositePasses: 1,
            particleSystems: 1,
            scriptedTextLayers: 1,
            staticPrefixEligibleObjects: 1,
            staticPrefixHits: 1,
            staticPrefixSavedEncoders: 3,
            syntheticColorBlendSnapshots: 2,
            syntheticColorBlendSnapshotPixels: 16_000_000,
            hasAudioProvider: true,
            hasPointerDrivenWork: true,
            hasScriptDrivenWork: true,
            hasAnimationDrivenWork: false,
            hasVideoDrivenWork: true
        )))

        let summary = diagnostics.record(SceneFrameWorkloadObservation(
            timestamp: 10.05,
            videoTexturePlayers: 1,
            videoTextureUpdates: 0,
            materialPasses: 4,
            effectPasses: 3,
            compositePasses: 2,
            particleSystems: 0,
            scriptedTextLayers: 1,
            staticPrefixEligibleObjects: 1,
            staticPrefixHits: 0,
            staticPrefixSavedEncoders: 0,
            syntheticColorBlendSnapshots: 1,
            syntheticColorBlendSnapshotPixels: 8_000_000,
            hasAudioProvider: false,
            hasPointerDrivenWork: false,
            hasScriptDrivenWork: true,
            hasAnimationDrivenWork: true,
            hasVideoDrivenWork: true
        ))

        XCTAssertEqual(summary?.frames, 2)
        XCTAssertEqual(
            summary?.commandBufferSubmissionsPerSecond ?? 0,
            20,
            accuracy: 0.000_001
        )
        XCTAssertEqual(summary?.frameIntervalCount, 1)
        XCTAssertEqual(summary?.avgFrameIntervalMS ?? 0, 50, accuracy: 0.000_001)
        XCTAssertEqual(summary?.frameIntervalP95MS ?? 0, 50, accuracy: 0.000_001)
        XCTAssertEqual(summary?.frameIntervalP99MS ?? 0, 50, accuracy: 0.000_001)
        XCTAssertEqual(summary?.maxFrameIntervalMS ?? 0, 50, accuracy: 0.000_001)
        XCTAssertEqual(summary?.frameIntervalsOver50MS, 0)
        XCTAssertEqual(summary?.frameIntervalsOver100MS, 0)
        XCTAssertEqual(summary?.avgMaterialPasses, 3)
        XCTAssertEqual(summary?.avgDirectMaterialPasses, 0.5)
        XCTAssertEqual(summary?.avgEffectPasses, 2)
        XCTAssertEqual(summary?.avgCompositePasses, 1.5)
        XCTAssertEqual(summary?.avgParticleSystems, 0.5)
        XCTAssertEqual(summary?.avgScriptedTextLayers, 1)
        XCTAssertEqual(summary?.videoUpdateRatio, 0.5)
        XCTAssertEqual(summary?.staticPrefixHitRatio, 0.5)
        XCTAssertEqual(summary?.avgStaticPrefixSavedEncoders, 1.5)
        XCTAssertEqual(summary?.avgSyntheticColorBlendSnapshots, 1.5)
        XCTAssertEqual(summary?.avgSyntheticColorBlendSnapshotPixels, 12_000_000)
        XCTAssertEqual(summary?.frameReasonFlags, [
            .video, .audio, .pointer, .script, .animation, .particle, .effect,
        ])

        XCTAssertNil(diagnostics.record(SceneFrameWorkloadObservation()))
    }

    func testNoVideoOrStaticPrefixAvoidsDivisionByZero() {
        var diagnostics = SceneFrameWorkloadDiagnostics(frameWindow: 1)
        let summary = diagnostics.record(SceneFrameWorkloadObservation())

        XCTAssertEqual(summary?.videoUpdateRatio, 0)
        XCTAssertEqual(summary?.commandBufferSubmissionsPerSecond, 0)
        XCTAssertEqual(summary?.frameIntervalCount, 0)
        XCTAssertEqual(summary?.avgFrameIntervalMS, 0)
        XCTAssertEqual(summary?.frameIntervalP95MS, 0)
        XCTAssertEqual(summary?.frameIntervalP99MS, 0)
        XCTAssertEqual(summary?.maxFrameIntervalMS, 0)
        XCTAssertEqual(summary?.frameIntervalsOver50MS, 0)
        XCTAssertEqual(summary?.frameIntervalsOver100MS, 0)
        XCTAssertEqual(summary?.avgDirectMaterialPasses, 0)
        XCTAssertEqual(summary?.staticPrefixHitRatio, 0)
        XCTAssertEqual(summary?.avgSyntheticColorBlendSnapshots, 0)
        XCTAssertEqual(summary?.avgSyntheticColorBlendSnapshotPixels, 0)
        XCTAssertEqual(summary?.frameReasonFlags, [])
    }

    func testReportsFrameIntervalTailAndStallBuckets() {
        var diagnostics = SceneFrameWorkloadDiagnostics(frameWindow: 5)

        XCTAssertNil(diagnostics.record(.init(timestamp: 1.000)))
        XCTAssertNil(diagnostics.lastFrameIntervalMS)
        XCTAssertNil(diagnostics.record(.init(timestamp: 1.033)))
        XCTAssertEqual(
            diagnostics.lastFrameIntervalMS ?? 0,
            33,
            accuracy: 0.000_001
        )
        XCTAssertNil(diagnostics.record(.init(timestamp: 1.067)))
        XCTAssertNil(diagnostics.record(.init(timestamp: 1.127)))
        let summary = diagnostics.record(.init(timestamp: 1.247))

        XCTAssertEqual(summary?.frameIntervalCount, 4)
        XCTAssertEqual(
            summary?.avgFrameIntervalMS ?? 0,
            61.75,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            summary?.frameIntervalP95MS ?? 0,
            120,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            summary?.frameIntervalP99MS ?? 0,
            120,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            summary?.maxFrameIntervalMS ?? 0,
            120,
            accuracy: 0.000_001
        )
        XCTAssertEqual(summary?.frameIntervalsOver50MS, 2)
        XCTAssertEqual(summary?.frameIntervalsOver100MS, 1)
        XCTAssertEqual(
            diagnostics.lastFrameIntervalMS ?? 0,
            120,
            accuracy: 0.000_001
        )
    }

    func testKeepsBoundaryIntervalAcrossAdjacentWindows() {
        var diagnostics = SceneFrameWorkloadDiagnostics(frameWindow: 2)

        XCTAssertNil(diagnostics.record(.init(timestamp: 1.00)))
        XCTAssertNotNil(diagnostics.record(.init(timestamp: 1.03)))
        XCTAssertNil(diagnostics.record(.init(timestamp: 1.20)))
        let summary = diagnostics.record(.init(timestamp: 1.23))

        XCTAssertEqual(summary?.frameIntervalCount, 2)
        XCTAssertEqual(
            summary?.maxFrameIntervalMS ?? 0,
            170,
            accuracy: 0.000_001
        )
        XCTAssertEqual(summary?.frameIntervalsOver50MS, 1)
        XCTAssertEqual(summary?.frameIntervalsOver100MS, 1)
    }
}
