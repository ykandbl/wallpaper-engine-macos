//
//  SceneFrameWorkloadDiagnostics.swift
//  Wallpaper Engine for macOS
//
//  Low-overhead aggregation for visible Scene frame workload diagnostics.
//

import Foundation

public struct SceneFrameWorkloadObservation: Equatable, Sendable {
    public var timestamp: TimeInterval?
    public var videoTexturePlayers: Int
    public var videoTextureUpdates: Int
    public var materialPasses: Int
    public var directMaterialPasses: Int
    public var effectPasses: Int
    public var compositePasses: Int
    public var particleSystems: Int
    public var scriptedTextLayers: Int
    public var staticPrefixEligibleObjects: Int
    public var staticPrefixHits: Int
    public var staticPrefixSavedEncoders: Int
    public var syntheticColorBlendSnapshots: Int
    public var syntheticColorBlendSnapshotPixels: Int64
    public var hasAudioProvider: Bool
    public var hasPointerDrivenWork: Bool
    public var hasScriptDrivenWork: Bool
    public var hasAnimationDrivenWork: Bool
    public var hasVideoDrivenWork: Bool

    public init(
        timestamp: TimeInterval? = nil,
        videoTexturePlayers: Int = 0,
        videoTextureUpdates: Int = 0,
        materialPasses: Int = 0,
        directMaterialPasses: Int = 0,
        effectPasses: Int = 0,
        compositePasses: Int = 0,
        particleSystems: Int = 0,
        scriptedTextLayers: Int = 0,
        staticPrefixEligibleObjects: Int = 0,
        staticPrefixHits: Int = 0,
        staticPrefixSavedEncoders: Int = 0,
        syntheticColorBlendSnapshots: Int = 0,
        syntheticColorBlendSnapshotPixels: Int64 = 0,
        hasAudioProvider: Bool = false,
        hasPointerDrivenWork: Bool = false,
        hasScriptDrivenWork: Bool = false,
        hasAnimationDrivenWork: Bool = false,
        hasVideoDrivenWork: Bool = false
    ) {
        self.timestamp = timestamp
        self.videoTexturePlayers = videoTexturePlayers
        self.videoTextureUpdates = videoTextureUpdates
        self.materialPasses = materialPasses
        self.directMaterialPasses = directMaterialPasses
        self.effectPasses = effectPasses
        self.compositePasses = compositePasses
        self.particleSystems = particleSystems
        self.scriptedTextLayers = scriptedTextLayers
        self.staticPrefixEligibleObjects = staticPrefixEligibleObjects
        self.staticPrefixHits = staticPrefixHits
        self.staticPrefixSavedEncoders = staticPrefixSavedEncoders
        self.syntheticColorBlendSnapshots = syntheticColorBlendSnapshots
        self.syntheticColorBlendSnapshotPixels = syntheticColorBlendSnapshotPixels
        self.hasAudioProvider = hasAudioProvider
        self.hasPointerDrivenWork = hasPointerDrivenWork
        self.hasScriptDrivenWork = hasScriptDrivenWork
        self.hasAnimationDrivenWork = hasAnimationDrivenWork
        self.hasVideoDrivenWork = hasVideoDrivenWork
    }
}

public struct SceneFrameWorkloadSummary: Equatable, Sendable {
    public var frames: Int
    public var commandBufferSubmissionsPerSecond: Double
    public var frameIntervalCount: Int
    public var avgFrameIntervalMS: Double
    public var frameIntervalP95MS: Double
    public var frameIntervalP99MS: Double
    public var maxFrameIntervalMS: Double
    public var frameIntervalsOver50MS: Int
    public var frameIntervalsOver100MS: Int
    public var avgMaterialPasses: Double
    public var avgDirectMaterialPasses: Double
    public var avgEffectPasses: Double
    public var avgCompositePasses: Double
    public var avgParticleSystems: Double
    public var avgScriptedTextLayers: Double
    public var avgVideoTexturePlayers: Double
    public var videoUpdateRatio: Double
    public var staticPrefixEligibleObjects: Int
    public var staticPrefixHitRatio: Double
    public var avgStaticPrefixSavedEncoders: Double
    public var avgSyntheticColorBlendSnapshots: Double
    public var avgSyntheticColorBlendSnapshotPixels: Double
    public var frameReasonFlags: Set<SceneFrameReason>
}

public enum SceneFrameReason: String, CaseIterable, Sendable {
    case video
    case audio
    case pointer
    case script
    case animation
    case particle
    case effect
}

/// Hidden scene objects are not submitted to the renderer, so copying and
/// converting their latest video frames cannot affect the presented image.
/// Keep the underlying AVPlayer timeline running and only gate the per-frame
/// texture update; when an owner becomes visible, the next update fetches the
/// player's current frame instead of resuming from a stale playback time.
public enum SceneVideoTextureUpdatePolicy {
    public static func shouldUpdate<Visibilities: Sequence>(
        ownerVisibilities: Visibilities
    ) -> Bool where Visibilities.Element == Bool {
        ownerVisibilities.contains(true)
    }
}

public struct SceneFrameWorkloadDiagnostics: Sendable {
    public private(set) var frameWindow: Int
    public private(set) var lastFrameIntervalMS: Double?
    private var frames = 0
    private var videoTexturePlayers = 0
    private var videoTextureUpdates = 0
    private var materialPasses = 0
    private var directMaterialPasses = 0
    private var effectPasses = 0
    private var compositePasses = 0
    private var particleSystems = 0
    private var scriptedTextLayers = 0
    private var staticPrefixEligibleObjects = 0
    private var staticPrefixHits = 0
    private var staticPrefixSavedEncoders = 0
    private var syntheticColorBlendSnapshots = 0
    private var syntheticColorBlendSnapshotPixels: Int64 = 0
    private var reasonFlags: Set<SceneFrameReason> = []
    private var firstTimestamp: TimeInterval?
    private var lastTimestamp: TimeInterval?
    private var previousTimestamp: TimeInterval?
    private var frameIntervalsMS: [Double] = []

    public init(frameWindow: Int = 120) {
        self.frameWindow = max(1, frameWindow)
        frameIntervalsMS.reserveCapacity(self.frameWindow)
    }

    public mutating func reset() {
        resetWindow(preservingPreviousTimestamp: false)
    }

    private mutating func resetWindow(
        preservingPreviousTimestamp: Bool
    ) {
        if !preservingPreviousTimestamp {
            lastFrameIntervalMS = nil
        }
        frames = 0
        videoTexturePlayers = 0
        videoTextureUpdates = 0
        materialPasses = 0
        directMaterialPasses = 0
        effectPasses = 0
        compositePasses = 0
        particleSystems = 0
        scriptedTextLayers = 0
        staticPrefixEligibleObjects = 0
        staticPrefixHits = 0
        staticPrefixSavedEncoders = 0
        syntheticColorBlendSnapshots = 0
        syntheticColorBlendSnapshotPixels = 0
        reasonFlags.removeAll(keepingCapacity: true)
        firstTimestamp = nil
        lastTimestamp = nil
        if !preservingPreviousTimestamp {
            previousTimestamp = nil
        }
        frameIntervalsMS.removeAll(keepingCapacity: true)
    }

    public mutating func record(
        _ observation: SceneFrameWorkloadObservation
    ) -> SceneFrameWorkloadSummary? {
        lastFrameIntervalMS = nil
        frames += 1
        if let timestamp = observation.timestamp, timestamp.isFinite {
            if let previousTimestamp, timestamp > previousTimestamp {
                let intervalMS = (timestamp - previousTimestamp) * 1_000
                lastFrameIntervalMS = intervalMS
                frameIntervalsMS.append(intervalMS)
            }
            previousTimestamp = timestamp
            if firstTimestamp == nil {
                firstTimestamp = timestamp
            }
            lastTimestamp = timestamp
        }
        videoTexturePlayers += observation.videoTexturePlayers
        videoTextureUpdates += observation.videoTextureUpdates
        materialPasses += observation.materialPasses
        directMaterialPasses += observation.directMaterialPasses
        effectPasses += observation.effectPasses
        compositePasses += observation.compositePasses
        particleSystems += observation.particleSystems
        scriptedTextLayers += observation.scriptedTextLayers
        staticPrefixEligibleObjects = max(
            staticPrefixEligibleObjects,
            observation.staticPrefixEligibleObjects
        )
        staticPrefixHits += observation.staticPrefixHits
        staticPrefixSavedEncoders += observation.staticPrefixSavedEncoders
        syntheticColorBlendSnapshots += observation.syntheticColorBlendSnapshots
        syntheticColorBlendSnapshotPixels += observation.syntheticColorBlendSnapshotPixels

        if observation.hasVideoDrivenWork { reasonFlags.insert(.video) }
        if observation.hasAudioProvider { reasonFlags.insert(.audio) }
        if observation.hasPointerDrivenWork { reasonFlags.insert(.pointer) }
        if observation.hasScriptDrivenWork { reasonFlags.insert(.script) }
        if observation.hasAnimationDrivenWork { reasonFlags.insert(.animation) }
        if observation.particleSystems > 0 { reasonFlags.insert(.particle) }
        if observation.effectPasses > 0 { reasonFlags.insert(.effect) }

        guard frames >= frameWindow else { return nil }
        let summary = makeSummary()
        // Preserve the previous frame timestamp across adjacent windows so a
        // short stall cannot disappear merely because it straddled the
        // 120-frame reporting boundary. Explicit reset()/setScene still drops
        // the timestamp and therefore never mixes two wallpapers.
        resetWindow(preservingPreviousTimestamp: true)
        return summary
    }

    private func makeSummary() -> SceneFrameWorkloadSummary {
        let frameCount = max(frames, 1)
        let sortedFrameIntervals = frameIntervalsMS.sorted()
        let measuredInterval = (lastTimestamp ?? 0) - (firstTimestamp ?? 0)
        let submissionsPerSecond = frames > 1 && measuredInterval > 0
            ? Double(frames - 1) / measuredInterval
            : 0
        return SceneFrameWorkloadSummary(
            frames: frames,
            commandBufferSubmissionsPerSecond: submissionsPerSecond,
            frameIntervalCount: frameIntervalsMS.count,
            avgFrameIntervalMS: frameIntervalsMS.isEmpty
                ? 0
                : frameIntervalsMS.reduce(0, +)
                    / Double(frameIntervalsMS.count),
            frameIntervalP95MS: percentile(
                0.95,
                sortedValues: sortedFrameIntervals
            ),
            frameIntervalP99MS: percentile(
                0.99,
                sortedValues: sortedFrameIntervals
            ),
            maxFrameIntervalMS: sortedFrameIntervals.last ?? 0,
            frameIntervalsOver50MS: frameIntervalsMS.reduce(into: 0) {
                if $1 > 50.000_001 { $0 += 1 }
            },
            frameIntervalsOver100MS: frameIntervalsMS.reduce(into: 0) {
                if $1 > 100.000_001 { $0 += 1 }
            },
            avgMaterialPasses: Double(materialPasses) / Double(frameCount),
            avgDirectMaterialPasses: Double(directMaterialPasses) / Double(frameCount),
            avgEffectPasses: Double(effectPasses) / Double(frameCount),
            avgCompositePasses: Double(compositePasses) / Double(frameCount),
            avgParticleSystems: Double(particleSystems) / Double(frameCount),
            avgScriptedTextLayers: Double(scriptedTextLayers) / Double(frameCount),
            avgVideoTexturePlayers: Double(videoTexturePlayers) / Double(frameCount),
            videoUpdateRatio: videoTexturePlayers > 0
                ? Double(videoTextureUpdates) / Double(videoTexturePlayers)
                : 0,
            staticPrefixEligibleObjects: staticPrefixEligibleObjects,
            staticPrefixHitRatio: staticPrefixEligibleObjects > 0
                ? Double(staticPrefixHits) / Double(frameCount * staticPrefixEligibleObjects)
                : 0,
            avgStaticPrefixSavedEncoders: Double(staticPrefixSavedEncoders)
                / Double(frameCount),
            avgSyntheticColorBlendSnapshots: Double(syntheticColorBlendSnapshots)
                / Double(frameCount),
            avgSyntheticColorBlendSnapshotPixels: Double(syntheticColorBlendSnapshotPixels)
                / Double(frameCount),
            frameReasonFlags: reasonFlags
        )
    }

    private func percentile(
        _ percentile: Double,
        sortedValues: [Double]
    ) -> Double {
        guard !sortedValues.isEmpty else { return 0 }
        let rank = Int(ceil(Double(sortedValues.count) * percentile))
        return sortedValues[max(0, min(sortedValues.count - 1, rank - 1))]
    }
}
