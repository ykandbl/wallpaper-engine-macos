//
//  PowerControlBindings.swift
//  Wallpaper Engine for macOS
//
//  Foundation-only side-effect dispatch layer for the Power Control
//  Settings feature
//
//  This file translates a resolved `EffectivePerformanceConfig` plus the
//  current wallpaper type into a small set of mutator calls supplied by
//  the caller. Because the layer is closure-driven it carries no AppKit /
//  AVKit / SwiftUI dependency, which lets the SPM test harness link this
//  file via a symbolic link under
//  `WallpaperEngineMacTests/Sources/WallpaperEngineMacSourcesUnderTest/`
//  and verify R11.1–R11.8 with spy-driven unit tests. The AppKit
//  bridging — wiring the mutator closures to `WallpaperViewModel.playRate
//  / playVolume` and `ImageWallpaperViewModelCore.setOcclusionVisible` —
//  lives in `PowerControlDispatcher` (Task 10), which IS allowed to
//  import Cocoa / Combine.
//
//  Do NOT add `import Cocoa` / `import AVKit` / `import SwiftUI` /
//  `import Combine` here.
//

import Foundation

// MARK: - PowerControlBindings

/// Pure side-effect dispatch namespace. `apply(...)` is a static
/// function that maps a config + wallpaper type to mutator closure
/// calls. R11.1–R11.8.
public enum PowerControlBindings {

    /// Closure-typed mutator bundle injected by the caller. The
    /// dispatcher (`PowerControlDispatcher`) wires these to the live
    /// view models; tests substitute spies. Any mutator whose closure
    /// is `nil` is treated as "not supported by the current wallpaper
    /// type" and the corresponding branch silently skips the write —
    /// this is by design (e.g. image wallpapers have no audio, so
    /// `setPlayVolume == nil` is not an error).
    public struct Mutators {
        /// Sets the active video wallpaper's volume. R11.1 / R11.2.
        public var setPlayVolume: ((Float) -> Void)?
        /// Sets the active video wallpaper's playback rate. R11.3 / R11.4.
        public var setPlayRate: ((Float) -> Void)?
        /// Forwards `shouldRender` into `ImageWallpaperViewModelCore`.
        /// R11.5.
        public var setOcclusionVisible: ((Bool) -> Void)?
        /// Suspends/resumes media playback owned by the active WKWebView.
        public var setWebPaused: ((Bool) -> Void)?
        /// Reads the most-recently-known non-zero playback volume so
        /// the unmute branch can restore it. R11.2.
        public var lastPlayVolume: () -> Float
        /// Reads the most-recently-known non-zero playback rate so
        /// the resume branch can restore it. R11.4.
        public var lastPlayRate: () -> Float
        /// Verbose log sink for unsupported wallpaper types (R11.7,
        /// R11.8) and the defensive `default` branch.
        public var logVerbose: (String) -> Void
        /// Sets the scene renderer's target FPS. R11.7.
        public var setSceneTargetFPS: ((Int) -> Void)?
        /// Applies the resolved scene render-quality ceiling. R11.7.
        public var setSceneRenderQuality: ((RenderQuality) -> Void)?
        /// Sets the scene audio manager's mute state. scene-audio-playback R5.1/R5.2.
        public var setSceneAudioMuted: ((Bool) -> Void)?
        /// Tears down GPU resources (textures, buffers) when the
        /// display sleeps with `.stop` behavior. R2.3.
        public var teardownResources: (() -> Void)?
        /// Restores GPU resources after a teardown (display wake).
        /// R2.3.
        public var restoreResources: (() -> Void)?
        /// Pauses/resumes scene renderer (isPaused). R11.7.
        public var setScenePaused: ((Bool) -> Void)?

        public init(
            setPlayVolume: ((Float) -> Void)? = nil,
            setPlayRate: ((Float) -> Void)? = nil,
            setOcclusionVisible: ((Bool) -> Void)? = nil,
            setWebPaused: ((Bool) -> Void)? = nil,
            lastPlayVolume: @escaping () -> Float = { 1.0 },
            lastPlayRate: @escaping () -> Float = { 1.0 },
            logVerbose: @escaping (String) -> Void = { _ in },
            setSceneTargetFPS: ((Int) -> Void)? = nil,
            setSceneRenderQuality: ((RenderQuality) -> Void)? = nil,
            setSceneAudioMuted: ((Bool) -> Void)? = nil,
            teardownResources: (() -> Void)? = nil,
            restoreResources: (() -> Void)? = nil,
            setScenePaused: ((Bool) -> Void)? = nil
        ) {
            self.setPlayVolume = setPlayVolume
            self.setPlayRate = setPlayRate
            self.setOcclusionVisible = setOcclusionVisible
            self.setWebPaused = setWebPaused
            self.lastPlayVolume = lastPlayVolume
            self.lastPlayRate = lastPlayRate
            self.logVerbose = logVerbose
            self.setSceneTargetFPS = setSceneTargetFPS
            self.setSceneRenderQuality = setSceneRenderQuality
            self.setSceneAudioMuted = setSceneAudioMuted
            self.teardownResources = teardownResources
            self.restoreResources = restoreResources
            self.setScenePaused = setScenePaused
        }
    }

    /// Applies `config` to the active wallpaper of the given `type`
    /// by invoking the mutator closures. R11.1–R11.8.
    ///
    /// `wallpaperType` is matched case-insensitively (lowercased) so
    /// callers can pass `project.type` verbatim — the spec talks about
    /// `project.type.lowercased() == "video" / "image" / ...` (see
    /// R11.1). This function performs no `lastApplied` filtering;
    /// idempotence is the dispatcher's responsibility (R10.7).
    ///
    /// `previousShouldFreeMemory` enables transition detection for
    /// teardown/restore: when transitioning from `true` to `false`,
    /// `restoreResources` is invoked. The dispatcher passes the
    /// previous config's `shouldFreeMemory` value here.
    public static func apply(
        config: EffectivePerformanceConfig,
        wallpaperType: String,
        mutators: Mutators,
        previousShouldFreeMemory: Bool = false
    ) {
        // Handle shouldFreeMemory transitions (R2.3).
        // This is type-agnostic — teardown/restore applies regardless
        // of wallpaper type.
        if config.shouldFreeMemory && !previousShouldFreeMemory {
            mutators.teardownResources?()
        } else if !config.shouldFreeMemory && previousShouldFreeMemory {
            // Transitioning from freeMemory=true to false → restore.
            mutators.restoreResources?()
        }

        let type = wallpaperType.lowercased()

        switch type {
        case "video":
            // R11.1 / R11.2 — volume.
            if config.shouldMute {
                // R11.1 — mute: drop volume to 0.0.
                mutators.setPlayVolume?(0.0)
            } else {
                // R11.2 — unmute: restore the last-known non-zero
                // volume; if it was 0.0 (stale spy / defensive),
                // fall back to 1.0 so the user gets audible audio.
                let last = mutators.lastPlayVolume()
                mutators.setPlayVolume?(last == 0.0 ? 1.0 : last)
            }

            // R11.3 / R11.4 — rate.
            if config.shouldPause {
                // R11.3 — pause: AVPlayer.rate = 0.0.
                mutators.setPlayRate?(0.0)
            } else {
                // R11.4 — resume: restore the last-known non-zero
                // rate, fall back to 1.0 if it was 0.0.
                let last = mutators.lastPlayRate()
                mutators.setPlayRate?(last == 0.0 ? 1.0 : last)
            }

            // Note: `effectiveTargetFPS` and `effectiveRenderQuality`
            // are intentionally ignored for video — frame rate is
            // determined by the source asset and there is no render
            // quality knob to drive on AVPlayer. The fields exist for
            // Scene wallpapers (R11.7).

        case "image":
            // R11.5 — image has no audio; ignore `shouldMute` and
            // `shouldPause`. Forward `shouldRender` into the image
            // core so pending redraws are coalesced when the wallpaper
            // is occluded.
            //
            // R11.6 — `effectiveTargetFPS` and `effectiveRenderQuality`
            // are ignored; image wallpapers do not animate.
            mutators.setOcclusionVisible?(config.shouldRender)

        case "scene":
            // R11.7 — Apply the resolved FPS and render-quality ceilings to
            // the live scene renderer.
            mutators.setSceneTargetFPS?(config.effectiveTargetFPS)
            mutators.setSceneRenderQuality?(config.effectiveRenderQuality)

            // scene-audio-playback R5.1/R5.2 — mute/unmute scene audio.
            mutators.setSceneAudioMuted?(config.shouldMute)

            // Pause scene rendering when shouldPause OR !shouldRender.
            // shouldPause = user chose "pause" (freeze animation + mute)
            // !shouldRender = user chose "stop" (freeze + mute + free memory)
            if config.shouldPause || !config.shouldRender {
                mutators.setScenePaused?(true)
                // Also mute audio when pausing (pause = freeze + silence)
                mutators.setSceneAudioMuted?(true)
            } else {
                mutators.setScenePaused?(false)
            }

        case "web":
            mutators.setWebPaused?(
                config.shouldPause || !config.shouldRender
            )

        case "application":
            // Executable wallpaper support has no runtime host in this build.
            mutators.logVerbose(
                "[PowerControl] type=\(type) is not driven by Power Control in this build (config=\(config))"
            )

        default:
            // Defensive `default` branch for wallpaper types the spec
            // does not enumerate. Logged at verbose level only; no
            // side effects.
            mutators.logVerbose(
                "[PowerControl] unknown wallpaper type=\(type); skipping"
            )
        }
    }
}
