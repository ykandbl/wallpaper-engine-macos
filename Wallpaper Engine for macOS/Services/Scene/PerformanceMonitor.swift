//
//  PerformanceMonitor.swift
//  Wallpaper Engine for macOS
//
//  Core performance data sampler and distribution hub.
//  Periodically samples system metrics (memory, CPU, GPU, FPS) and
//  reads StageProfiler snapshots, exposing results as @Published
//  properties for SwiftUI binding.
//
//  Thread model: @MainActor — timer fires on main RunLoop, all
//  @Published writes happen on main thread. No locks needed since
//  StageProfiler is also written on main (render) thread.
//
//  Validates: Requirements 1.1, 1.6, 6.1, 6.4
//

import Foundation
import Metal

@MainActor
public final class PerformanceMonitor: ObservableObject {

    // MARK: - Published Metrics

    @Published public private(set) var residentMemoryMB: Double = 0
    @Published public private(set) var cpuUsagePercent: Double = 0
    @Published public private(set) var gpuMemoryMB: Double = 0
    @Published public private(set) var gpuFrameAverageMS: Double = 0
    @Published public private(set) var gpuFrameP95MS: Double = 0
    @Published public private(set) var commandBuffersPerSecond: Double = 0
    @Published public private(set) var fps: Int = 0
    @Published public private(set) var stageBreakdown: [(stage: RenderStage, percentage: Double)] = []

    // MARK: - Dependencies

    private weak var renderer: SceneRenderer?
    private let device: MTLDevice
    private var stageProfiler: StageProfiler

    // MARK: - Sampling State

    private var timer: Timer?
    private var lastCPUSampleTime: CFAbsoluteTime = 0
    private var lastUserTime: Double = 0
    private var lastSystemTime: Double = 0
    /// Last sampled renderedFrameCount from SceneRenderer (for FPS delta calculation).
    private var lastRenderedFrameCount: Int = 0
    /// Wall-clock time of last FPS sample.
    private var lastFPSSampleTime: CFAbsoluteTime = 0
    private var lastGPUTimingSampleTime: CFAbsoluteTime = 0
    /// Last observed StageProfiler snapshot generation (for staleness detection).
    private var lastSnapshotGeneration: Int = 0

    /// Whether any performance UI is visible (panel / floating window).
    /// When all hidden, pauses StageProfiler to reduce overhead.
    @Published var settingsVisible = false { didSet { updateStageSampling() } }
    @Published var floatingVisible = false { didSet { updateStageSampling() } }
    var menuVisible = false { didSet { updateStageSampling() } }

    private func updateStageSampling() {
        hasVisibleUI = settingsVisible || floatingVisible || menuVisible
    }

    public private(set) var hasVisibleUI: Bool = false {
        didSet {
            stageProfiler.enabled = hasVisibleUI
        }
    }

    // MARK: - Init

    /// Creates a PerformanceMonitor.
    /// - Parameters:
    ///   - renderer: Weak reference to the scene renderer (for FPS reads).
    ///   - device: The active Metal device (for GPU memory reads).
    ///   - stageProfiler: The stage profiler instance embedded in the renderer.
    public init(renderer: SceneRenderer?, device: MTLDevice, stageProfiler: StageProfiler) {
        self.renderer = renderer
        self.device = device
        self.stageProfiler = stageProfiler
        stageProfiler.enabled = hasVisibleUI
    }

    /// Rebinds sampling after a live scene handoff replaces the active
    /// renderer. The monitor object itself stays stable for menu/UI observers.
    func attach(renderer: SceneRenderer) {
        stageProfiler.enabled = false
        self.renderer = renderer
        stageProfiler = renderer.stageProfiler
        stageProfiler.enabled = hasVisibleUI
        lastRenderedFrameCount = renderer.renderedFrameCount
        lastFPSSampleTime = CFAbsoluteTimeGetCurrent()
        lastGPUTimingSampleTime = lastFPSSampleTime
        lastSnapshotGeneration = stageProfiler.snapshotGeneration
        fps = 0
        stageBreakdown = []
    }

    // MARK: - Lifecycle

    /// Start periodic sampling at the given interval.
    /// Timer is scheduled on the main RunLoop to stay on @MainActor.
    func startSampling(interval: TimeInterval = 1.5) {
        stopSampling()
        lastGPUTimingSampleTime = CFAbsoluteTimeGetCurrent()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sample()
            }
        }
        // Ensure timer fires during UI tracking (e.g. scroll, drag).
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// Stop periodic sampling and invalidate the timer.
    func stopSampling() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Sampling Implementation

    /// Perform one sampling pass: read all metrics and update @Published properties.
    private func sample() {
        residentMemoryMB = sampleResidentMemory()
        let rawCpu = sampleCPUUsage()
        // Convert per-core percentage to total CPU percentage.
        // e.g. 40% on a 10-core machine = 4% total CPU.
        let coreCount = Double(ProcessInfo.processInfo.activeProcessorCount)
        cpuUsagePercent = coreCount > 0 ? rawCpu / coreCount : rawCpu
        gpuMemoryMB = sampleGPUMemory()
        sampleGPUFrameTiming()

        // FPS from StageProfiler snapshot (primary source).
        // Since the StageProfiler window is 1 second, snapshot.frameCount = FPS.
        // Detect stale snapshot: if generation hasn't changed since last sample,
        // the renderer is not drawing (e.g. switched to video wallpaper).
        let currentGen = stageProfiler.snapshotGeneration
        if let snapshot = stageProfiler.lastSnapshot, currentGen != lastSnapshotGeneration {
            fps = snapshot.frameCount
            stageBreakdown = snapshot.stages
            lastSnapshotGeneration = currentGen
        } else if currentGen == lastSnapshotGeneration, lastSnapshotGeneration > 0 {
            // Stale — renderer stopped drawing. Clear stage data.
            fps = 0
            stageBreakdown = []
        } else if let renderer = renderer {
            // Fallback: compute FPS from SceneRenderer.renderedFrameCount delta.
            // Used when StageProfiler is disabled (hasVisibleUI == false).
            let now = CFAbsoluteTimeGetCurrent()
            let deltaTime = now - lastFPSSampleTime
            let deltaFrames = renderer.renderedFrameCount - lastRenderedFrameCount
            if deltaTime > 0 && lastFPSSampleTime > 0 {
                fps = Int(Double(deltaFrames) / deltaTime)
            }
            lastRenderedFrameCount = renderer.renderedFrameCount
            lastFPSSampleTime = now
            stageBreakdown = []
        } else {
            fps = 0
            stageBreakdown = []
        }
    }

    /// Sample process memory footprint in MB using task_vm_info.
    /// Uses phys_footprint which matches Activity Monitor's "Memory" column.
    /// Returns last valid value on failure (silent degradation).
    private func sampleResidentMemory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rawPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rawPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return residentMemoryMB }
        return Double(info.phys_footprint) / 1024.0 / 1024.0
    }

    /// Sample process CPU usage as percentage via TASK_THREAD_TIMES_INFO.
    /// Computes delta user+system time / delta wall time × 100.
    /// Returns last valid value on failure (silent degradation).
    private func sampleCPUUsage() -> Double {
        var threadTimesInfo = task_thread_times_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_thread_times_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &threadTimesInfo) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rawPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), rawPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return cpuUsagePercent }

        let userSec = Double(threadTimesInfo.user_time.seconds)
            + Double(threadTimesInfo.user_time.microseconds) / 1_000_000.0
        let systemSec = Double(threadTimesInfo.system_time.seconds)
            + Double(threadTimesInfo.system_time.microseconds) / 1_000_000.0
        let now = CFAbsoluteTimeGetCurrent()

        let deltaWall = now - lastCPUSampleTime
        guard deltaWall > 0, lastCPUSampleTime > 0 else {
            // First sample — record baseline, return 0
            lastCPUSampleTime = now
            lastUserTime = userSec
            lastSystemTime = systemSec
            return 0
        }

        let deltaCPU = (userSec - lastUserTime) + (systemSec - lastSystemTime)
        let cpuPercent = (deltaCPU / deltaWall) * 100.0

        lastCPUSampleTime = now
        lastUserTime = userSec
        lastSystemTime = systemSec

        return max(0, cpuPercent)
    }

    /// Sample Metal GPU memory allocation in MB.
    private func sampleGPUMemory() -> Double {
        return Double(device.currentAllocatedSize) / 1024.0 / 1024.0
    }

    private func sampleGPUFrameTiming() {
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastGPUTimingSampleTime
        lastGPUTimingSampleTime = now
        guard let renderer else {
            gpuFrameAverageMS = 0
            gpuFrameP95MS = 0
            commandBuffersPerSecond = 0
            return
        }

        let timing = renderer.drainGPUFrameTiming()
        guard timing.count > 0 else {
            gpuFrameAverageMS = 0
            gpuFrameP95MS = 0
            commandBuffersPerSecond = 0
            return
        }
        gpuFrameAverageMS = timing.averageMS
        gpuFrameP95MS = timing.p95MS
        commandBuffersPerSecond = elapsed > 0
            ? Double(timing.count) / elapsed
            : 0
    }
}
