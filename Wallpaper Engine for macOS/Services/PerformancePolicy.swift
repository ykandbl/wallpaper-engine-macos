
import Foundation

// MARK: - PerformancePolicy

/// Pure strategy layer. Stateless namespace; constructed only as a
/// type. R7.1, R7.3.
public enum PerformancePolicy {

    /// Backward-compatible overload: existing callers pass `focusState`
    /// only. This overload preserves the original behavior exactly —
    /// it uses `focusLostBehavior` for the `otherAppFocused` case,
    /// ignoring the new condition fields entirely.
    ///
    /// Note: this does NOT delegate to the extended overload because
    /// the extended overload uses `mouseFocusLostBehavior` for the
    /// mouse-focus-lost case, which would break backward compatibility
    /// (mouseFocusLostBehavior defaults to .continueRunning, different
    /// from focusLostBehavior's default of .pause).
    ///
    /// _Requirements: 3.1, 3.2, 3.5, 3.6_
    public static func resolve(
        settings: PowerControlSettings,
        thermalState: ProcessInfo.ThermalState,
        lowPowerMode: Bool,
        focusState: FocusState
    ) -> EffectivePerformanceConfig {

        // Steps 1-3: baseline + thermal + low-power (shared logic).
        let (fpsCap, qualityCap) = applyCaps(
            settings: settings,
            thermalState: thermalState,
            lowPowerMode: lowPowerMode
        )

        // Step 4 — Focus branch (R7.4–R7.8). Original behavior.
        let mute: Bool
        let pause: Bool
        let render: Bool
        switch focusState {
        case .appOrFinderFocused:
            // R7.8 — always full render.
            mute = false
            pause = false
            render = true
        case .otherAppFocused:
            (mute, pause, render) = behaviorTriple(settings.focusLostBehavior)
        }

        // Step 5 — Particle quality pass-through (R7.9).
        return EffectivePerformanceConfig(
            effectiveTargetFPS: fpsCap,
            effectiveRenderQuality: qualityCap,
            particleQuality: settings.particleQuality,
            shouldMute: mute,
            shouldPause: pause,
            shouldRender: render
        )
    }

    /// Extended overload accepting the full `SystemConditions` signal
    /// model. Applies user-configured behaviors for new system
    /// conditions (fullscreen, audio, display sleep, external power,
    /// mouse-focus-lost) in addition to the existing thermal,
    /// low-power, and focus-lost logic.
    ///
    /// Resolution order (design.md → "Priority / Condition Precedence"):
    ///
    ///   1. Baseline (no caps applied).
    ///   2. Thermal step, gated on `settings.autoThrottleOnThermal`.
    ///   3. Low-power step, gated on
    ///      `settings.autoThrottleOnLowPower && lowPowerMode`.
    ///   4. New condition resolution in precedence order:
    ///      4a. Display sleep → apply displaySleepBehavior (highest)
    ///      4b. External power override → cancel pause/mute
    ///      4c. Fullscreen app → apply fullscreenBehavior
    ///      4d. Other-app audio → additive mute
    ///      4e. Mouse focus lost → apply mouseFocusLostBehavior
    ///      4f. General focus lost → existing focusLostBehavior (fallback)
    ///   5. `particleQuality` pass-through.
    ///
    /// Key invariant: `appOrFinderFocused` + no display-sleep → always
    /// `(false, false, true)` for mute/pause/render.
    ///
    /// _Requirements: 2.1, 2.2, 2.3, 2.4, 2.5, 3.1, 3.2, 3.3, 3.4_
    public static func resolve(
        settings: PowerControlSettings,
        thermalState: ProcessInfo.ThermalState,
        lowPowerMode: Bool,
        conditions: SystemConditions
    ) -> EffectivePerformanceConfig {

        // Steps 1-3: baseline + thermal + low-power (shared logic).
        let (fpsCap, qualityCap) = applyCaps(
            settings: settings,
            thermalState: thermalState,
            lowPowerMode: lowPowerMode
        )

        // Step 4 — New condition resolution in precedence order.
        var mute: Bool
        var pause: Bool
        var render: Bool
        var freeMemory = false

        // 4a: Display sleep — highest priority. Overrides everything
        // including the appOrFinderFocused invariant (if display is
        // asleep, there's nothing to show regardless of focus).
        if conditions.isDisplayAsleep {
            let behavior = settings.displaySleepBehavior
            (mute, pause, render) = behaviorTriple(behavior)
        }
        // 4c: Fullscreen app — apply fullscreenBehavior.
        else if conditions.isOtherAppFullscreen {
            (mute, pause, render) = behaviorTriple(settings.fullscreenBehavior)
        }
        // 4e/4f: Focus-based conditions (only when not handled above).
        else {
            switch conditions.focusState {
            case .appOrFinderFocused:
                // R7.8 invariant — always full render when app/Finder focused.
                mute = false
                pause = false
                render = true
            case .otherAppFocused:
                // 4e: Mouse focus lost (other app focused, not fullscreen).
                // The new overload always uses mouseFocusLostBehavior here.
                // The backward-compat overload (which uses focusLostBehavior)
                // is a separate function that preserves old behavior.
                (mute, pause, render) = behaviorTriple(settings.mouseFocusLostBehavior)
            }
        }

        // 4d: Other-app audio — additive mute. Only applies when no
        // higher-priority condition (display sleep, fullscreen) has
        // already determined the state.
        if !conditions.isDisplayAsleep
            && !conditions.isOtherAppFullscreen
            && conditions.isOtherAppPlayingAudio
            && settings.otherAudioMuteBehavior {
            mute = true
        }

        // AppKit can report the desktop-level wallpaper window as fully
        // occluded even when no single foreground window qualifies as
        // fullscreen. An explicit "continue running" focus policy must win
        // over that heuristic; otherwise an ordinary focus change pauses the
        // renderer until the next WindowServer poll and looks like a freeze.
        // The occlusion optimization remains available for every policy that
        // permits visual producers to stop while another app has focus.
        if settings.pauseWhenOccluded
            && settings.mouseFocusLostBehavior != .continueRunning
            && !conditions.isWallpaperVisible
            && !conditions.isDisplayAsleep
            && !conditions.isOtherAppFullscreen
            && render {
            pause = true
        }

        // 4b: External power "continue running" — DESIGN NOTE:
        // Originally placed as a HARD override above 4c/4e (fullscreen /
        // focus), causing user-configured fullscreen=pause and focus=mute
        // to be silently ignored on desktop Macs (which always report
        // isOnExternalPower=true). The user's explicit picker choice is
        // a stronger signal than "stay running on AC". The setting is
        // currently a no-op until we wire it as a thermal/low-power
        // throttle modifier (its real purpose).
        // _ = (conditions.isOnExternalPower, settings.onExternalPowerContinue)

        // `.stop` has one meaning regardless of which user-configured
        // condition selected it: stop producers and release the active
        // renderer's resources. Keeping this derived from `render` avoids
        // display-sleep being the only picker whose "Stop and Free Memory"
        // label is truthful.
        freeMemory = !render

        // Step 5 — Particle quality pass-through (R7.9).
        return EffectivePerformanceConfig(
            effectiveTargetFPS: fpsCap,
            effectiveRenderQuality: qualityCap,
            particleQuality: settings.particleQuality,
            shouldMute: mute,
            shouldPause: pause,
            shouldRender: render,
            shouldFreeMemory: freeMemory
        )
    }

    // MARK: - Private Helpers

    /// Shared steps 1-3: baseline + thermal caps + low-power caps.
    /// Returns `(effectiveFPS, effectiveQuality)` after applying all
    /// cap reductions.
    private static func applyCaps(
        settings: PowerControlSettings,
        thermalState: ProcessInfo.ThermalState,
        lowPowerMode: Bool
    ) -> (Int, RenderQuality) {
        // Step 1 — baseline.
        // Public settings are mutable, so enforce the product-wide ceiling
        // again at the final policy boundary as well as during decode/UI input.
        var fpsCap = PowerControlSettings.clampTargetFPS(settings.targetFPS)
        var qualityCap = settings.renderQuality

        // Step 2 — Thermal auto-throttle (R8.2–R8.6, R15.4).
        if settings.autoThrottleOnThermal {
            switch thermalState {
            case .nominal:
                break
            case .fair:
                fpsCap = min(fpsCap, settings.caps.thermalFair.fpsCap)
                qualityCap = qualityCap.cappedAt(settings.caps.thermalFair.qualityCap)
            case .serious:
                fpsCap = min(fpsCap, settings.caps.thermalSerious.fpsCap)
                qualityCap = qualityCap.cappedAt(settings.caps.thermalSerious.qualityCap)
            case .critical:
                fpsCap = min(fpsCap, settings.caps.thermalCritical.fpsCap)
                qualityCap = qualityCap.cappedAt(settings.caps.thermalCritical.qualityCap)
            @unknown default:
                fpsCap = min(fpsCap, settings.caps.thermalCritical.fpsCap)
                qualityCap = qualityCap.cappedAt(settings.caps.thermalCritical.qualityCap)
            }
        }

        // Step 3 — Low-Power-Mode auto-throttle (R9.2–R9.5, R15.4).
        if settings.autoThrottleOnLowPower, lowPowerMode {
            fpsCap = min(fpsCap, settings.caps.lowPower.fpsCap)
            qualityCap = qualityCap.cappedAt(settings.caps.lowPower.qualityCap)
        }

        return (fpsCap, qualityCap)
    }

    /// Maps a `FocusLostBehavior` to the `(shouldMute, shouldPause,
    /// shouldRender)` triple per R7.4–R7.7.
    private static func behaviorTriple(
        _ behavior: FocusLostBehavior
    ) -> (Bool, Bool, Bool) {
        switch behavior {
        case .continueRunning: return (false, false, true)
        case .mute:            return (true,  false, true)
        case .pause:           return (false, true,  true)
        case .stop:            return (true,  true,  false)
        }
    }
}

/// Pure geometry used by the AppKit signal monitor to decide whether normal
/// application windows cover the usable desktop.
///
/// Desktop-level `NSWindow.occlusionState` is not a reliable visibility
/// signal while another application is frontmost: Show Desktop moves those
/// windows off screen without changing the wallpaper window's occlusion
/// state. Computing the union here keeps that platform-specific workaround
/// deterministic and independently testable.
enum DesktopOcclusionGeometry {
    static let defaultCoverageThreshold = 0.95

    /// Keeps rendering continuous across an interactive app/desktop
    /// transition. WindowServer geometry captured during the transition can
    /// describe the old window placement and must not synchronously pause the
    /// newly exposed desktop. A later stable geometry snapshot is the only
    /// signal allowed to change visibility from true to false.
    static func optimisticWindowState(
        currentVisibility: Bool,
        currentFullscreen: Bool,
        focusState: FocusState,
        appKitVisible: Bool
    ) -> (isWallpaperVisible: Bool, isOtherAppFullscreen: Bool) {
        let desktopFacing = focusState == .appOrFinderFocused
        return (
            isWallpaperVisible: currentVisibility
                || desktopFacing
                || appKitVisible,
            isOtherAppFullscreen: desktopFacing
                ? false
                : currentFullscreen
        )
    }

    /// Returns true only when every supplied screen rectangle is covered at or
    /// above `coverageThreshold`. An empty screen list is treated as visible
    /// so a transient display reconfiguration never pauses indefinitely.
    static func isDesktopOccluded(
        screenRects: [CGRect],
        windowRects: [CGRect],
        coverageThreshold: Double = defaultCoverageThreshold
    ) -> Bool {
        guard !screenRects.isEmpty else { return false }
        let threshold = min(max(coverageThreshold, 0), 1)
        return screenRects.allSatisfy {
            coverageRatio(of: $0, by: windowRects) >= threshold
        }
    }

    /// Exact union coverage for axis-aligned rectangles, calculated with an
    /// x-axis sweep. Window counts are small, so this avoids both a coarse
    /// raster approximation and a full-screen allocation.
    static func coverageRatio(
        of screenRect: CGRect,
        by windowRects: [CGRect]
    ) -> Double {
        let screen = screenRect.standardized
        guard screen.width > 0, screen.height > 0,
              screen.width.isFinite, screen.height.isFinite else {
            return 0
        }

        let clipped = windowRects.compactMap { rect -> CGRect? in
            let candidate = rect.standardized
            guard candidate.width > 0, candidate.height > 0,
                  candidate.width.isFinite, candidate.height.isFinite,
                  candidate.origin.x.isFinite,
                  candidate.origin.y.isFinite else {
                return nil
            }
            let intersection = candidate.intersection(screen)
            return intersection.isNull || intersection.isEmpty
                ? nil
                : intersection
        }
        guard !clipped.isEmpty else { return 0 }

        let xEdges = Array(
            Set(
                [screen.minX, screen.maxX]
                    + clipped.flatMap { [$0.minX, $0.maxX] }
            )
        ).sorted()

        var coveredArea: CGFloat = 0
        for index in 0..<(xEdges.count - 1) {
            let minX = xEdges[index]
            let maxX = xEdges[index + 1]
            let width = maxX - minX
            guard width > 0 else { continue }

            var intervals: [(CGFloat, CGFloat)] = []
            for rect in clipped where rect.minX < maxX && rect.maxX > minX {
                intervals.append((rect.minY, rect.maxY))
            }
            intervals.sort { lhs, rhs in
                lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
            }
            guard var merged = intervals.first else { continue }

            var coveredHeight: CGFloat = 0
            for interval in intervals.dropFirst() {
                if interval.0 <= merged.1 {
                    merged.1 = max(merged.1, interval.1)
                } else {
                    coveredHeight += merged.1 - merged.0
                    merged = interval
                }
            }
            coveredHeight += merged.1 - merged.0
            coveredArea += width * coveredHeight
        }

        return min(
            1,
            max(0, Double(coveredArea / (screen.width * screen.height)))
        )
    }
}
