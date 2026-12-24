//
//  WESceneTime.swift
//  Wallpaper Engine for macOS
//
//  Manages the g_Time and g_Daytime uniforms for WE scene shaders.
//  g_Time accumulates seconds since scene activation (pauses when
//  isPaused). g_Daytime reflects real wall-clock time of day [0,1).
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 7.1, 7.3, 7.4, 7.5
//

import Foundation

/// Monotonic frame clock used by the renderer to turn presentation times into
/// a real elapsed duration. The first sample only establishes a baseline so a
/// scene switch or resume never injects the time spent while it was inactive.
public struct WEFrameClock: Equatable, Sendable {
    private var lastTimestamp: TimeInterval?

    public init() {}

    public mutating func reset() {
        lastTimestamp = nil
    }

    /// Returns wall-clock seconds since the previous sample.
    ///
    /// Invalid or backwards timestamps rebase the clock and return zero. This
    /// keeps a clock discontinuity from moving simulations backwards.
    public mutating func sample(at timestamp: TimeInterval) -> Float {
        guard timestamp.isFinite else {
            reset()
            return 0
        }

        guard let previous = lastTimestamp else {
            lastTimestamp = timestamp
            return 0
        }

        lastTimestamp = timestamp
        let elapsed = timestamp - previous
        guard elapsed.isFinite, elapsed >= 0 else { return 0 }
        return Float(elapsed)
    }
}

public struct WESceneTime: Equatable, Sendable {
    /// Accumulated scene time in seconds. Never resets on resize.
    public private(set) var time: Float = 0

    /// Target frames per second. Retained for the legacy fixed-step helpers;
    /// production rendering advances with measured wall-clock deltas.
    public var targetFPS: Int = 60

    /// Whether time accumulation is paused.
    public var isPaused: Bool = false

    public init(targetFPS: Int = 60) {
        self.targetFPS = max(targetFPS, 1)
    }

    /// Converts the measured scene delta into the FPS value exposed to scene
    /// scripts. The first frame has no prior timestamp, so it reports the
    /// configured target instead of infinity.
    public static func framesPerSecond(
        deltaTime: Float,
        fallbackTargetFPS: Int
    ) -> Double {
        guard deltaTime.isFinite, deltaTime > 0.000_001 else {
            return Double(max(fallbackTargetFPS, 1))
        }
        return 1.0 / Double(deltaTime)
    }

    /// Advances scene time by a measured real-time delta and returns the
    /// playback-speed-scaled duration for other per-frame simulations.
    @discardableResult
    public mutating func advance(deltaTime: Float, speed: Float = 1) -> Float {
        guard !isPaused,
              deltaTime.isFinite,
              speed.isFinite,
              deltaTime >= 0,
              speed >= 0
        else { return 0 }

        let scaledDelta = deltaTime * speed
        time += scaledDelta
        return scaledDelta
    }

    /// Legacy fixed-step helper for deterministic callers outside the render
    /// loop. Production rendering must use `advance(deltaTime:speed:)`.
    public mutating func tick() {
        guard !isPaused, targetFPS > 0 else { return }
        advance(deltaTime: 1.0 / Float(targetFPS))
    }

    /// Legacy fixed-step helper with a speed multiplier.
    public mutating func tick(speed: Float) {
        guard !isPaused, targetFPS > 0 else { return }
        advance(deltaTime: 1.0 / Float(targetFPS), speed: speed)
    }

    /// Computes g_Daytime from the current wall-clock hour.
    /// Returns a value in [0, 1) representing time of day.
    public static func daytime(hour: Float) -> Float {
        let normalized = hour.truncatingRemainder(dividingBy: 24.0)
        return normalized / 24.0
    }

    /// Computes g_Daytime from the current system time.
    public static func currentDaytime() -> Float {
        let calendar = Calendar.current
        let now = Date()
        let hour = Float(calendar.component(.hour, from: now))
        let minute = Float(calendar.component(.minute, from: now))
        let second = Float(calendar.component(.second, from: now))
        return (hour + minute / 60.0 + second / 3600.0) / 24.0
    }
}
