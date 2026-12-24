import Foundation

// MARK: - RenderStage

/// Rendering stage identifiers for profiling.
public enum RenderStage: String, CaseIterable {
    case materialPass = "Material Pass"
    case effectChain = "Effect Chain"
    case particleSim = "Particle Sim"
    case textRasterize = "Text Rasterize"
    case composite = "Composite"
}

// MARK: - StageSnapshot

/// Aggregated profiling data for one completed measurement window.
public struct StageSnapshot {
    /// Per-stage percentage of total render time, sorted descending.
    let stages: [(stage: RenderStage, percentage: Double)]
    /// Average frame time in milliseconds over the window.
    let avgFrameTimeMs: Double
    /// Number of frames in the window.
    let frameCount: Int
}

// MARK: - StageProfiler

/// Lightweight per-stage timer embedded in SceneRenderer's draw loop.
/// Thread model: called only on the render thread (@MainActor), no locks needed.
public final class StageProfiler {

    // MARK: - Configuration

    /// Duration of the aggregation window in seconds.
    private let windowDuration: CFAbsoluteTime = 1.0

    // MARK: - Per-frame temporary state

    private var currentStageStart: CFAbsoluteTime = 0
    private var currentStage: RenderStage?

    // MARK: - Window aggregation state

    private var accumulators: [RenderStage: Double] = [:]
    private var frameCount: Int = 0
    private var windowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    /// The most recent completed window snapshot (read by PerformanceMonitor).
    private(set) var lastSnapshot: StageSnapshot?

    /// Increments each time a new snapshot is produced. PerformanceMonitor
    /// compares this to detect stale data (renderer stopped drawing).
    private(set) var snapshotGeneration: Int = 0

    /// When false, beginStage/endStage are no-ops to minimize overhead.
    /// Gated by whether any performance UI is visible.
    var enabled: Bool = true

    // MARK: - Init

    init() {
        resetAccumulators()
    }

    // MARK: - Public API

    /// Mark the beginning of a rendering stage.
    func beginStage(_ stage: RenderStage) {
        guard enabled else { return }
        currentStage = stage
        currentStageStart = CFAbsoluteTimeGetCurrent()
    }

    /// Mark the end of the current rendering stage, accumulating its duration.
    func endStage(_ stage: RenderStage) {
        guard enabled else { return }
        guard currentStage == stage else { return }
        let elapsed = CFAbsoluteTimeGetCurrent() - currentStageStart
        accumulators[stage, default: 0] += elapsed
        currentStage = nil
    }

    /// Called at the end of each frame. Increments frame count and flips the
    /// window if the duration threshold has been reached.
    func endFrame() {
        guard enabled else { return }
        frameCount += 1

        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - windowStart
        guard elapsed >= windowDuration else { return }

        // Compute snapshot
        let totalTime = accumulators.values.reduce(0, +)

        let stagePercentages: [(stage: RenderStage, percentage: Double)]
        if totalTime > 0 {
            stagePercentages = RenderStage.allCases.map { stage in
                let pct = (accumulators[stage, default: 0] / totalTime) * 100.0
                return (stage: stage, percentage: pct)
            }.sorted { $0.percentage > $1.percentage }
        } else {
            // No time recorded — distribute 0% to all stages
            stagePercentages = RenderStage.allCases.map { stage in
                (stage: stage, percentage: 0.0)
            }
        }

        let avgFrameTimeMs = frameCount > 0
            ? (totalTime / Double(frameCount)) * 1000.0
            : 0.0

        lastSnapshot = StageSnapshot(
            stages: stagePercentages,
            avgFrameTimeMs: avgFrameTimeMs,
            frameCount: frameCount
        )
        snapshotGeneration += 1

        // Reset for next window
        resetAccumulators()
        frameCount = 0
        windowStart = now
    }

    // MARK: - Private

    private func resetAccumulators() {
        accumulators = [:]
        for stage in RenderStage.allCases {
            accumulators[stage] = 0
        }
    }
}
