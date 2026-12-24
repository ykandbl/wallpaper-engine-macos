//
//  PowerControlSettings.swift
//  Wallpaper Engine for macOS
//
//  Data-model layer for the Power Control Settings feature
//
//  This file holds the value types — `PowerControlSettings`, the
//  three quality / focus-behavior enums, the `FocusState` discriminator,
//  and the `EffectivePerformanceConfig` output shape — that the pure
//  policy layer (`PerformancePolicy.resolve(...)`, added in Task 3) and
//  the AppKit-flavoured dispatcher consume.
//
//  This file MUST stay Foundation-only so it can be linked into the
//  SPM test harness via a symbolic link under
//  `WallpaperEngineMacTests/Sources/WallpaperEngineMacSourcesUnderTest/`.
//  Do NOT add `import Cocoa` / `import SwiftUI` / `import Combine` here.
//

import Foundation

// MARK: - PowerControlSettings

/// User-facing power-control preferences edited on the Performance page
/// and persisted as a nested `powerControl` object inside the
/// `"GlobalSettings"` UserDefaults blob.
///
/// Validates: Requirements R1.1, R1.2, R1.7, R1.8.
public struct PowerControlSettings: Codable, Equatable {
    public static let minimumTargetFPS = 30
    public static let maximumTargetFPS = 60

    /// Target render frame rate (Hz). Range `[30, 60]`, integer steps.
    /// R1.2, R1.6, R1.8.
    public var targetFPS: Int

    public static func clampTargetFPS(_ raw: Int) -> Int {
        min(max(raw, minimumTargetFPS), maximumTargetFPS)
    }

    /// Render-quality preset. R1.3.
    public var renderQuality: RenderQuality

    /// Scene-effect execution policy. Energy-saving mode may conservatively
    /// crop supported mask-driven passes; pixel-exact mode preserves the
    /// historical full-target execution path.
    public var sceneOptimizationMode: SceneOptimizationMode

    /// Particle-quality preset (Scene-renderer-only consumer at this
    /// stage; persisted but not used to alter rendering — R5.5, R7.9).
    public var particleQuality: ParticleQuality

    /// What to do when another application takes the front-most focus.
    /// R1.5, R6.2.
    public var focusLostBehavior: FocusLostBehavior

    /// Enables thermal-state-driven auto-throttling (R8.1, R8.2).
    public var autoThrottleOnThermal: Bool

    /// Enables Low-Power-Mode-driven auto-throttling (R9.1, R9.2).
    public var autoThrottleOnLowPower: Bool

    /// Pauses active producers when AppKit reports that no part of the
    /// wallpaper window is visible. This mirrors the official Android
    /// visibility lifecycle while remaining user-configurable.
    public var pauseWhenOccluded: Bool

    /// User-configurable per-trigger cap values (R15). Default values
    /// reproduce the old hardcoded R8.4 / R8.5 / R8.6 / R9.3 caps
    /// bit-for-bit, so users who never touch this field see no
    /// behavioral change.
    public var caps: PerformanceCaps

    // MARK: New condition behaviors (power-control-behavior-fix spec)

    /// What to do when another app is fullscreen. Default: `.pause`.
    public var fullscreenBehavior: FocusLostBehavior

    /// Whether to mute wallpaper audio when another app is playing
    /// audio. Default: `false` (disabled).
    public var otherAudioMuteBehavior: Bool

    /// What to do when the display goes to sleep. Default: `.stop`.
    public var displaySleepBehavior: FocusLostBehavior

    /// Whether to continue running (override pause) when on external
    /// power. Default: `false` (disabled).
    public var onExternalPowerContinue: Bool

    /// What to do when mouse focus is lost to a non-fullscreen app
    /// (distinct from general focus-lost). Default: `.continueRunning`.
    public var mouseFocusLostBehavior: FocusLostBehavior

    /// Memberwise initialiser with the defaults defined in R1.2 (and
    /// R15 for `caps`).
    public init(
        targetFPS: Int = 30,
        renderQuality: RenderQuality = .high,
        sceneOptimizationMode: SceneOptimizationMode = .energySaving,
        particleQuality: ParticleQuality = .high,
        focusLostBehavior: FocusLostBehavior = .pause,
        autoThrottleOnThermal: Bool = false,
        autoThrottleOnLowPower: Bool = true,
        pauseWhenOccluded: Bool = true,
        caps: PerformanceCaps = PerformanceCaps(),
        fullscreenBehavior: FocusLostBehavior = .pause,
        otherAudioMuteBehavior: Bool = false,
        displaySleepBehavior: FocusLostBehavior = .stop,
        onExternalPowerContinue: Bool = false,
        mouseFocusLostBehavior: FocusLostBehavior = .continueRunning
    ) {
        self.targetFPS = Self.clampTargetFPS(targetFPS)
        self.renderQuality = renderQuality
        self.sceneOptimizationMode = sceneOptimizationMode
        self.particleQuality = particleQuality
        self.focusLostBehavior = focusLostBehavior
        self.autoThrottleOnThermal = autoThrottleOnThermal
        self.autoThrottleOnLowPower = autoThrottleOnLowPower
        self.pauseWhenOccluded = pauseWhenOccluded
        self.caps = caps
        self.fullscreenBehavior = fullscreenBehavior
        self.otherAudioMuteBehavior = otherAudioMuteBehavior
        self.displaySleepBehavior = displaySleepBehavior
        self.onExternalPowerContinue = onExternalPowerContinue
        self.mouseFocusLostBehavior = mouseFocusLostBehavior
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let rawFPS = try container.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 30
        self.targetFPS = Self.clampTargetFPS(rawFPS)

        self.renderQuality = try container.decodeIfPresent(
            RenderQuality.self, forKey: .renderQuality
        ) ?? .high
        self.sceneOptimizationMode = try container.decodeIfPresent(
            SceneOptimizationMode.self, forKey: .sceneOptimizationMode
        ) ?? .energySaving
        self.particleQuality = try container.decodeIfPresent(
            ParticleQuality.self, forKey: .particleQuality
        ) ?? .high
        self.focusLostBehavior = try container.decodeIfPresent(
            FocusLostBehavior.self, forKey: .focusLostBehavior
        ) ?? .pause
        self.autoThrottleOnThermal = try container.decodeIfPresent(
            Bool.self, forKey: .autoThrottleOnThermal
        ) ?? false
        self.autoThrottleOnLowPower = try container.decodeIfPresent(
            Bool.self, forKey: .autoThrottleOnLowPower
        ) ?? true
        self.pauseWhenOccluded = try container.decodeIfPresent(
            Bool.self, forKey: .pauseWhenOccluded
        ) ?? true
        // R15.3 — old persisted blobs lacking `caps` decode to defaults
        // (R15.2's `PerformanceCaps()`), preserving pre-R15 behavior.
        self.caps = try container.decodeIfPresent(
            PerformanceCaps.self, forKey: .caps
        ) ?? PerformanceCaps()

        // New condition behaviors (power-control-behavior-fix spec).
        // All use decodeIfPresent with defaults for backward compat —
        // older persisted blobs lacking these keys get safe defaults.
        self.fullscreenBehavior = try container.decodeIfPresent(
            FocusLostBehavior.self, forKey: .fullscreenBehavior
        ) ?? .pause
        self.otherAudioMuteBehavior = try container.decodeIfPresent(
            Bool.self, forKey: .otherAudioMuteBehavior
        ) ?? false
        self.displaySleepBehavior = try container.decodeIfPresent(
            FocusLostBehavior.self, forKey: .displaySleepBehavior
        ) ?? .stop
        self.onExternalPowerContinue = try container.decodeIfPresent(
            Bool.self, forKey: .onExternalPowerContinue
        ) ?? false
        self.mouseFocusLostBehavior = try container.decodeIfPresent(
            FocusLostBehavior.self, forKey: .mouseFocusLostBehavior
        ) ?? .continueRunning
    }

    /// Synthesised `encode(to:)` is sufficient — no custom encoder.

    private enum CodingKeys: String, CodingKey {
        case targetFPS, renderQuality, sceneOptimizationMode,
             particleQuality, focusLostBehavior,
             autoThrottleOnThermal, autoThrottleOnLowPower,
             pauseWhenOccluded, caps,
             fullscreenBehavior, otherAudioMuteBehavior,
             displaySleepBehavior, onExternalPowerContinue,
             mouseFocusLostBehavior
    }
}

// MARK: - SceneOptimizationMode

public enum SceneOptimizationMode: String, Codable, CaseIterable, Equatable, Sendable {
    case energySaving
    case pixelExact
}

// MARK: - Scene full-frame target sizing

public struct SceneRenderTargetDimensions: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
    }
}

/// Pure sizing policy for `_rt_FullFrameBuffer`.
///
/// `pixelExact` preserves the historical authored-projection calculation.
/// `energySaving` may remove invisible supersampling, but it always chooses an
/// integer multiple of the authored aspect ratio. Width and height therefore
/// use one uniform scale — the wallpaper can be cropped by aspect-fill, never
/// stretched.
public enum SceneRenderTargetSizing {
    public static func fullFrameDimensions(
        projectionWidth: Int,
        projectionHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int,
        resolutionScale: Float,
        optimizationMode: SceneOptimizationMode
    ) -> SceneRenderTargetDimensions {
        let projectionWidth = max(1, projectionWidth)
        let projectionHeight = max(1, projectionHeight)
        let safeScale = resolutionScale.isFinite && resolutionScale > 0
            ? resolutionScale
            : 1

        // Preserve the exact pre-energy-saving behaviour, including Int's
        // truncation, for the reference path.
        let authored = SceneRenderTargetDimensions(
            width: Int(Float(projectionWidth) * safeScale),
            height: Int(Float(projectionHeight) * safeScale)
        )
        guard optimizationMode == .energySaving,
              drawableWidth > 0,
              drawableHeight > 0 else {
            return authored
        }

        let coverScale = max(
            Float(drawableWidth) / Float(projectionWidth),
            Float(drawableHeight) / Float(projectionHeight)
        )
        // Never exceed the user's selected render quality and never allocate
        // above the authored target merely because the display is larger.
        let uniformScale = min(safeScale, min(coverScale, 1))
        guard uniformScale < safeScale else { return authored }

        let minimumWidth = max(
            1,
            Int(ceil(Double(projectionWidth) * Double(uniformScale)))
        )
        let minimumHeight = max(
            1,
            Int(ceil(Double(projectionHeight) * Double(uniformScale)))
        )

        // Reduce W:H, then choose one common integer multiplier. This avoids
        // independent rounding changing the aspect ratio by even one pixel.
        let divisor = greatestCommonDivisor(projectionWidth, projectionHeight)
        let aspectWidth = projectionWidth / divisor
        let aspectHeight = projectionHeight / divisor
        let multiplier = min(
            divisor,
            max(
                1,
                max(
                    ceilingDivide(minimumWidth, by: aspectWidth),
                    ceilingDivide(minimumHeight, by: aspectHeight)
                )
            )
        )

        let candidate = SceneRenderTargetDimensions(
            width: aspectWidth * multiplier,
            height: aspectHeight * multiplier
        )
        guard candidate.width <= authored.width,
              candidate.height <= authored.height else {
            // A coprime or nearly-coprime projection may have no smaller
            // integer texture with the exact same ratio. Prefer the user's
            // quality ceiling over silently allocating more pixels.
            return authored
        }
        return candidate
    }

    private static func ceilingDivide(_ value: Int, by divisor: Int) -> Int {
        (value + divisor - 1) / divisor
    }

    private static func greatestCommonDivisor(_ lhs: Int, _ rhs: Int) -> Int {
        var a = max(1, lhs)
        var b = max(1, rhs)
        while b != 0 {
            (a, b) = (b, a % b)
        }
        return a
    }
}

// MARK: - RenderQuality

/// Render-quality preset consumed by `PerformancePolicy.resolve(...)`.
/// String-backed so it is human-readable in JSON. R1.3, R8.7.
public enum RenderQuality: String, Codable, CaseIterable, Equatable {
    case low, medium, high, ultra
}

extension RenderQuality {
    /// Total order rank: `low(0) < medium(1) < high(2) < ultra(3)`.
    /// Used by `cappedAt(_:)` and by R13.3 property tests. Kept
    /// `fileprivate` so external callers go through `cappedAt(_:)`.
    fileprivate var rank: Int {
        switch self {
        case .low:    return 0
        case .medium: return 1
        case .high:   return 2
        case .ultra:  return 3
        }
    }

    /// Pure `min(self, ceiling)` under the `low < medium < high < ultra`
    /// total order. R8.7.
    public func cappedAt(_ ceiling: RenderQuality) -> RenderQuality {
        rank <= ceiling.rank ? self : ceiling
    }
}

// MARK: - ParticleQuality

/// Particle-quality preset. Persisted only at this stage; passed
/// through unchanged by `PerformancePolicy.resolve(...)` (R7.9).
/// R1.4.
public enum ParticleQuality: String, Codable, CaseIterable, Equatable {
    case low, medium, high, ultra
}

// MARK: - FocusLostBehavior

/// What the renderer should do when another (non-Finder) app takes
/// the front-most focus. R1.5, R6.2.
public enum FocusLostBehavior: String, Codable, CaseIterable, Equatable {
    case continueRunning, mute, pause, stop
}

// MARK: - FocusState

/// Discrete classification of `NSWorkspace.frontmostApplication` used
/// internally by the dispatcher (R10.1–R10.3). The dispatcher derives
/// this from AppKit signals; the policy layer treats it as a pure
/// input.
public enum FocusState: Equatable, CaseIterable {
    case appOrFinderFocused
    case otherAppFocused
}

// MARK: - SystemConditions

/// Richer signal model that extends the binary `FocusState` with
/// discrete system-condition flags. Used by the extended
/// `PerformancePolicy.resolve(..., conditions:)` overload to apply
/// user-configured behaviors for fullscreen apps, other-app audio,
/// display sleep, external power, and mouse-focus-lost.
///
public struct SystemConditions: Equatable {
    public var focusState: FocusState
    public var isOtherAppFullscreen: Bool
    public var isOtherAppPlayingAudio: Bool
    public var isDisplayAsleep: Bool
    public var isOnExternalPower: Bool
    public var isWallpaperVisible: Bool

    /// Full memberwise initializer. All new flags default to `false`
    /// for backward compatibility.
    public init(
        focusState: FocusState,
        isOtherAppFullscreen: Bool = false,
        isOtherAppPlayingAudio: Bool = false,
        isDisplayAsleep: Bool = false,
        isOnExternalPower: Bool = false,
        isWallpaperVisible: Bool = true
    ) {
        self.focusState = focusState
        self.isOtherAppFullscreen = isOtherAppFullscreen
        self.isOtherAppPlayingAudio = isOtherAppPlayingAudio
        self.isDisplayAsleep = isDisplayAsleep
        self.isOnExternalPower = isOnExternalPower
        self.isWallpaperVisible = isWallpaperVisible
    }

    /// Convenience initializer for backward compat: wraps a bare
    /// `FocusState` with all new condition flags set to `false`.
    public init(focusState: FocusState) {
        self.init(
            focusState: focusState,
            isOtherAppFullscreen: false,
            isOtherAppPlayingAudio: false,
            isDisplayAsleep: false,
            isOnExternalPower: false,
            isWallpaperVisible: true
        )
    }
}

// MARK: - EffectivePerformanceConfig

/// The pure output of `PerformancePolicy.resolve(...)`. `Equatable`
/// is load-bearing for R10.7 idempotent-skip filtering inside the
/// dispatcher. R7.2.
public struct EffectivePerformanceConfig: Equatable {
    public var effectiveTargetFPS: Int
    public var effectiveRenderQuality: RenderQuality
    public var particleQuality: ParticleQuality
    public var shouldMute: Bool
    public var shouldPause: Bool
    public var shouldRender: Bool
    /// When `true`, the bindings layer should tear down GPU resources
    /// (textures, buffers). Only set for display-sleep + stop behavior.
    public var shouldFreeMemory: Bool

    public init(
        effectiveTargetFPS: Int,
        effectiveRenderQuality: RenderQuality,
        particleQuality: ParticleQuality,
        shouldMute: Bool,
        shouldPause: Bool,
        shouldRender: Bool,
        shouldFreeMemory: Bool = false
    ) {
        self.effectiveTargetFPS = effectiveTargetFPS
        self.effectiveRenderQuality = effectiveRenderQuality
        self.particleQuality = particleQuality
        self.shouldMute = shouldMute
        self.shouldPause = shouldPause
        self.shouldRender = shouldRender
        self.shouldFreeMemory = shouldFreeMemory
    }
}


// MARK: - PerformanceCapSettings (R15.1)

/// One cap group: an FPS ceiling + a render-quality ceiling. Used by
/// `PerformanceCaps` to describe what to throttle to under each trigger
/// condition (thermal-fair / thermal-serious / thermal-critical /
/// low-power-mode). R15.1.
public struct PerformanceCapSettings: Codable, Equatable {
    /// Maximum effective frame rate to allow under this trigger.
    /// Clamped into `[30, 60]` on decode and on memberwise init.
    public var fpsCap: Int

    /// Maximum effective render-quality preset to allow under this
    /// trigger. No clamping needed — `RenderQuality` enum is closed.
    public var qualityCap: RenderQuality

    public init(fpsCap: Int, qualityCap: RenderQuality) {
        self.fpsCap = PerformanceCapSettings.clampFPS(fpsCap)
        self.qualityCap = qualityCap
    }

    /// Clamp `fpsCap` into the same range as the main target-FPS control.
    public static func clampFPS(_ raw: Int) -> Int {
        PowerControlSettings.clampTargetFPS(raw)
    }

    private enum CodingKeys: String, CodingKey {
        case fpsCap, qualityCap
    }

    /// Decodes both fields with `decodeIfPresent`. When a field is
    /// absent the caller-supplied default is used; when present and
    /// out of range, the value is clamped (R15.6).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawFPS = try c.decodeIfPresent(Int.self, forKey: .fpsCap) ?? 60
        self.fpsCap = PerformanceCapSettings.clampFPS(rawFPS)
        self.qualityCap = try c.decodeIfPresent(
            RenderQuality.self, forKey: .qualityCap
        ) ?? .high
    }
}

// MARK: - PerformanceCaps (R15.2)

/// All four user-configurable cap groups bundled together. Embedded as
/// `PowerControlSettings.caps`. The default-constructed value
/// reproduces the pre-R15 hardcoded behavior bit-for-bit:
///
///   thermalFair     = (60, .high)        — was R8.4
///   thermalSerious  = (30, .medium)      — was R8.5
///   thermalCritical = (30, .low)         — was R8.6
///   lowPower        = (30, .medium)      — was R9.3
public struct PerformanceCaps: Codable, Equatable {
    public var thermalFair: PerformanceCapSettings
    public var thermalSerious: PerformanceCapSettings
    public var thermalCritical: PerformanceCapSettings
    public var lowPower: PerformanceCapSettings

    public init(
        thermalFair: PerformanceCapSettings = PerformanceCapSettings(
            fpsCap: 60, qualityCap: .high
        ),
        thermalSerious: PerformanceCapSettings = PerformanceCapSettings(
            fpsCap: 30, qualityCap: .medium
        ),
        thermalCritical: PerformanceCapSettings = PerformanceCapSettings(
            fpsCap: 30, qualityCap: .low
        ),
        lowPower: PerformanceCapSettings = PerformanceCapSettings(
            fpsCap: 30, qualityCap: .medium
        )
    ) {
        self.thermalFair = thermalFair
        self.thermalSerious = thermalSerious
        self.thermalCritical = thermalCritical
        self.lowPower = lowPower
    }

    private enum CodingKeys: String, CodingKey {
        case thermalFair, thermalSerious, thermalCritical, lowPower
    }

    /// R15.3 — every field decodes via `decodeIfPresent` with the
    /// pre-R15 hardcoded value as the fallback, so older persisted
    /// blobs that lack any of these keys round-trip into the default
    /// behavior verbatim.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.thermalFair = try c.decodeIfPresent(
            PerformanceCapSettings.self, forKey: .thermalFair
        ) ?? PerformanceCapSettings(fpsCap: 60, qualityCap: .high)
        self.thermalSerious = try c.decodeIfPresent(
            PerformanceCapSettings.self, forKey: .thermalSerious
        ) ?? PerformanceCapSettings(fpsCap: 30, qualityCap: .medium)
        self.thermalCritical = try c.decodeIfPresent(
            PerformanceCapSettings.self, forKey: .thermalCritical
        ) ?? PerformanceCapSettings(fpsCap: 30, qualityCap: .low)
        self.lowPower = try c.decodeIfPresent(
            PerformanceCapSettings.self, forKey: .lowPower
        ) ?? PerformanceCapSettings(fpsCap: 30, qualityCap: .medium)
    }
}
