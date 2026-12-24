//
//  PowerControlDispatcher.swift
//  Wallpaper Engine for macOS
//
//  AppKit + Combine glue layer for the Power Control Settings feature
//
//  This is the only AppKit-flavoured component in the Power Control
//  subsystem. It does four things and only four things
//  (design.md → "Architecture → Layering"):
//
//    1. Listen for the AppKit / Combine signals that imply a
//       re-resolve is needed (R10.2, R10.3, R10.5).
//    2. Read `GlobalSettings.powerControl`, `ProcessInfo`, and the
//       system conditions from `SystemSignalMonitor` (R10.4).
//    3. Call the pure `PerformancePolicy.resolve(...)` strategy
//       layer to obtain an `EffectivePerformanceConfig`.
//    4. Idempotently fan the result out to the active wallpaper view
//       models via `PowerControlBindings.apply(...)` (R10.7, R11.x).
//
//  Because this file imports `Cocoa` + `Combine`, it is intentionally
//  NOT linked into the SPM test harness (no symlink under
//  `WallpaperEngineMacTests/Sources/WallpaperEngineMacSourcesUnderTest/`,
//  no entry in `WallpaperEngineMacTests/Package.swift`). All the
//  decision logic that this dispatcher delegates to lives in
//  Foundation-only files (`PerformancePolicy.swift`,
//  `PowerControlBindings.swift`) and is property-tested through the
//  SPM harness instead.
//

import Cocoa
import Combine
import os

/// Observes the system signals that affect Power Control resolution
/// (focus changes, thermal state changes, low-power-mode toggles,
/// settings mutations, wallpaper switches), invokes the pure policy
/// layer, and routes the resulting `EffectivePerformanceConfig` to
/// `PowerControlBindings.apply(...)`.
///
/// `@MainActor` because Combine sinks scheduled on `.main` and AppKit
/// notification delivery already land on the main runloop, and the
/// downstream side-effects mutate `@Published` properties on
/// `WallpaperViewModel` which itself expects main-actor isolation.
@MainActor
final class PowerControlDispatcher {

    // MARK: - Stored properties

    /// Source of the user's preference values (R10.4).
    private weak var globalSettings: GlobalSettingsViewModel?

    /// Active wallpaper view model. Holds `playRate` / `playVolume`
    /// (R11.1–R11.4 mutators) and `currentWallpaper` (drives the
    /// type-specific dispatch in `PowerControlBindings.apply`).
    private weak var wallpaperVM: WallpaperViewModel?

    /// Per-wallpaper image core. Set by the AppDelegate when the
    /// active wallpaper transitions to an image and torn down on the
    /// next switch. Left `nil` for non-image types — the bindings
    /// layer treats `setOcclusionVisible == nil` as a no-op which is
    /// the correct R11.5 / R11.6 behaviour for non-image dispatch.
    weak var imageCore: ImageWallpaperViewModelCore?

    /// Most recently applied `EffectivePerformanceConfig`. Used by
    /// `reresolveAndApply()` to skip redundant downstream writes when
    /// the resolved config is structurally equal to the one in flight
    /// (R10.7).
    private var lastApplied: EffectivePerformanceConfig?

    /// Monitors fullscreen apps, audio activity, display sleep, and
    /// power source. Publishes `SystemConditions` that subsumes the
    /// old `currentFocusState()` helper.
    private let systemSignalMonitor: SystemSignalMonitor

    /// Diagnostic logger for [PowerCtrlDiag] tag (verifies that picker
    /// values reach resolve() and that resolve() output matches user
    /// intent). Visible via `log show --info --predicate 'subsystem ==
    /// "org.openwallpaperengine.mac"'` filtered on `[PowerCtrlDiag]`.
    private static let diagLogger = Logger(
        subsystem: "org.openwallpaperengine.mac",
        category: "PowerControlDispatcher"
    )

    // MARK: - Subscription tokens / cancellables

    private var thermalToken: NSObjectProtocol?
    private var powerStateToken: NSObjectProtocol?
    private var settingsCancellable: AnyCancellable?
    private var playbackFieldsCancellable: AnyCancellable?
    private var currentWallpaperCancellable: AnyCancellable?
    private var sceneLoadedCancellable: AnyCancellable?
    private var conditionsCancellable: AnyCancellable?

    // MARK: - Lifecycle

    /// Wires up subscriptions and immediately runs one
    /// `reresolveAndApply()` so the persisted / default configuration
    /// is projected to the active wallpaper at launch (R10.4).
    init(
        globalSettings: GlobalSettingsViewModel,
        wallpaperVM: WallpaperViewModel,
        wallpaperWindow: NSWindow?
    ) {
        self.globalSettings = globalSettings
        self.wallpaperVM = wallpaperVM
        self.systemSignalMonitor = SystemSignalMonitor(
            wallpaperWindow: wallpaperWindow
        )
        subscribe()
        reresolveAndApply()
    }

    deinit {
        // Notification observers must be removed manually — they are
        // strong references owned by `NotificationCenter`. AnyCancellable
        // cancels itself on deinit but explicit cancel is harmless and
        // documents intent.
        if let token = thermalToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = powerStateToken {
            NotificationCenter.default.removeObserver(token)
        }
        settingsCancellable?.cancel()
        playbackFieldsCancellable?.cancel()
        currentWallpaperCancellable?.cancel()
        sceneLoadedCancellable?.cancel()
        conditionsCancellable?.cancel()
    }

    // MARK: - Subscription wiring

    private func subscribe() {
        // Subscribe to SystemSignalMonitor's $conditions — this
        // replaces the old didActivateApplicationNotification observer.
        // SystemSignalMonitor handles focus detection, fullscreen detection,
        // audio activity, display sleep, and power source monitoring. Low
        // Power Mode itself still has a direct notification below because it
        // can toggle without changing the monitor's Equatable conditions.
        // The mouse-focus-lost distinction is handled automatically:
        // when focusState == .otherAppFocused && !isOtherAppFullscreen,
        // the conditions are passed to resolve() which applies
        // mouseFocusLostBehavior.
        conditionsCancellable = systemSignalMonitor.$conditions
            .dropFirst()  // skip initial value (already handled by init's reresolveAndApply)
            .receive(on: RunLoop.main)  // ensures stored property is updated before we read it
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.reresolveAndApply()
            }

        // R10.5 — thermal state transitions.
        thermalToken = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reresolveAndApply() }
        }

        // Low Power Mode can change without changing AC/battery source, so
        // SystemSignalMonitor's SystemConditions may remain Equatable and
        // emit nothing. Observe the process power-state notification here as
        // the policy reads ProcessInfo.isLowPowerModeEnabled directly.
        powerStateToken = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reresolveAndApply() }
        }

        // R10.5 — user mutates `powerControl` through the
        // Performance Page. `removeDuplicates()` keeps Combine quiet
        // when an unrelated `GlobalSettings` field changes.
        settingsCancellable = globalSettings?.$settings
            .map(\.powerControl)
            .removeDuplicates()
            // @Published sends before the owning property finishes its write.
            // Defer to the next main-runloop turn so reresolveAndApply reads
            // the new settings rather than the previous snapshot.
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reresolveAndApply()
            }

        // Bridge subscription: the UI-bound GSPlayback fields
        // (otherApplicationFullscreen, otherApplicationPlayingAudio,
        // displayAsleep, laptopOnBattery) live on GlobalSettings
        // directly, not inside powerControl. When the user changes
        // these pickers, we must re-resolve so the bridge in
        // reresolveAndApply() picks up the new values.
        playbackFieldsCancellable = globalSettings?.$settings
            .map { s in
                PlaybackFieldsSnapshot(
                    fullscreen: s.otherApplicationFullscreen,
                    audio: s.otherApplicationPlayingAudio,
                    display: s.displayAsleep,
                    battery: s.laptopOnBattery
                )
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reresolveAndApply()
            }

        // Wallpaper switches must re-project the current effective
        // config to the new view model regardless of equality, so
        // `lastApplied` is reset before the re-resolve. Equality is
        // tracked on `(type, directory)` because `WEWallpaper` is not
        // `Equatable` itself.
        currentWallpaperCancellable = wallpaperVM?.$currentWallpaper
            .removeDuplicates(by: { lhs, rhs in
                lhs.project.type == rhs.project.type
                    && lhs.wallpaperDirectory == rhs.wallpaperDirectory
            })
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.lastApplied = nil
                self?.reresolveAndApply()
            }

        // A quality-triggered reload reuses the same currentWallpaper value,
        // so the subscription above does not fire. Re-project the resolved
        // policy after the new scene has finished installing; this preserves
        // active thermal/Low Power quality caps and the current target FPS.
        sceneLoadedCancellable = wallpaperVM?.sceneViewModel.$loadedScene
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] scene in
                guard scene != nil else { return }
                self?.reresolveAndApply(force: true)
            }
    }

    // MARK: - Resolve + apply

    /// Explicitly re-projects the current persisted/editing snapshot onto
    /// the active renderer. Used by the Settings OK action so applying a
    /// value never depends on a later focus, power, or wallpaper event.
    func applyCurrentSettings() {
        // Do not force an identical config: video restore mutators and the
        // scene pause setter are transition-sensitive. A not-yet-applied UI
        // edit differs from lastApplied and therefore still applies here.
        reresolveAndApply()
    }

    /// Re-resolves the effective configuration via the pure policy
    /// layer and routes the result through `PowerControlBindings.apply`.
    ///
    /// Uses the extended `PerformancePolicy.resolve(settings:thermalState:
    /// lowPowerMode:conditions:)` overload with the full
    /// `SystemConditions` from `SystemSignalMonitor`. This enables
    /// detection of fullscreen apps, other-app audio, display sleep,
    /// external power, and mouse-focus-lost (Task 6.2: when
    /// `focusState == .otherAppFocused && !isOtherAppFullscreen`,
    /// `resolve()` applies `mouseFocusLostBehavior`).
    ///
    /// Before calling `resolve()`, bridges the UI-bound `GSPlayback`
    /// fields from `GlobalSettings` (which the PerformancePage edits)
    /// into the corresponding `PowerControlSettings` fields that the
    /// strategy layer reads. This closes the gap where the UI writes
    /// to one field set and the policy reads from another.
    ///
    /// Skips the apply step when the freshly resolved config equals
    /// the most recently applied one (R10.7 idempotence).
    private func reresolveAndApply(force: Bool = false) {
        guard let gs = globalSettings, let wvm = wallpaperVM else {
            return
        }

        // Bridge UI-bound GSPlayback fields → PowerControlSettings fields.
        // The PerformancePage binds to GlobalSettings.otherApplicationFullscreen,
        // .otherApplicationPlayingAudio, .displayAsleep, .laptopOnBattery
        // (all GSPlayback). The strategy layer reads from
        // powerControl.fullscreenBehavior, .otherAudioMuteBehavior,
        // .displaySleepBehavior, .onExternalPowerContinue. Map them here.
        var powerControl = gs.settings.powerControl
        powerControl.fullscreenBehavior = mapGSPlayback(gs.settings.otherApplicationFullscreen)
        powerControl.displaySleepBehavior = mapGSPlayback(gs.settings.displayAsleep)
        powerControl.otherAudioMuteBehavior = gs.settings.otherApplicationPlayingAudio != .keepRunning
        powerControl.onExternalPowerContinue = gs.settings.laptopOnBattery == .keepRunning
        // PerformancePage's "When Another App Is Focused" picker writes to
        // powerControl.focusLostBehavior, but the resolve(conditions:)
        // overload's mouse-focus-lost branch (4e) reads
        // powerControl.mouseFocusLostBehavior. Mirror the user's choice
        // so the new code path honors the picker's value.
        powerControl.mouseFocusLostBehavior = powerControl.focusLostBehavior

        let config = PerformancePolicy.resolve(
            settings: powerControl,
            thermalState: ProcessInfo.processInfo.thermalState,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            conditions: systemSignalMonitor.conditions
        )

        // R10.7 — idempotent skip.
        if !force, config == lastApplied { return }
        let previousFreeMemory = lastApplied?.shouldFreeMemory ?? false
        lastApplied = config

        // [PowerCtrlDiag] — log only when config actually changes
        // (post idempotent skip), so the log isn't spammed by every
        // notification fire.
        Self.diagLogger.info(
            "[PowerCtrlDiag] focus=\(String(describing: self.systemSignalMonitor.conditions.focusState), privacy: .public) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "(nil)", privacy: .public) visible=\(self.systemSignalMonitor.conditions.isWallpaperVisible) mouseFL=\(String(describing: powerControl.mouseFocusLostBehavior), privacy: .public) fps=\(config.effectiveTargetFPS) mute=\(config.shouldMute) pause=\(config.shouldPause) render=\(config.shouldRender) freeMemory=\(config.shouldFreeMemory)"
        )

        let mutators = PowerControlBindings.Mutators(
            setPlayVolume: { [weak wvm] v in
                wvm?.playVolume = v
            },
            setPlayRate: { [weak wvm] r in
                wvm?.playRate = r
            },
            setOcclusionVisible: { [weak self] v in
                self?.imageCore?.setOcclusionVisible(v)
            },
            setWebPaused: { [weak wvm] paused in
                wvm?.webPlaybackSuspended = paused
            },
            lastPlayVolume: { [weak wvm] in
                wvm?.lastPlayVolume ?? 1.0
            },
            lastPlayRate: { [weak wvm] in
                wvm?.lastPlayRate ?? 1.0
            },
            logVerbose: { [weak gs] message in
                if gs?.settings.logLevel == .verbose {
                    Self.diagLogger.debug("\(message, privacy: .private)")
                }
            },
            setSceneTargetFPS: { [weak wvm] fps in
                wvm?.sceneViewModel.setTargetFPS(fps)
            },
            setSceneRenderQuality: { [weak wvm] quality in
                wvm?.sceneViewModel.setResolutionScale(quality.resolutionScale)
            },
            setSceneAudioMuted: { [weak wvm] muted in
                wvm?.sceneViewModel.setAudioMuted(muted)
            },
            teardownResources: { [weak wvm] in
                wvm?.suspendRendererResources()
            },
            restoreResources: { [weak wvm] in
                wvm?.restoreRendererResources()
            },
            setScenePaused: { [weak wvm] paused in
                wvm?.sceneViewModel.setPaused(paused)
            }
        )

        PowerControlBindings.apply(
            config: config,
            wallpaperType: wvm.currentWallpaper.project.type,
            mutators: mutators,
            previousShouldFreeMemory: previousFreeMemory
        )
    }

    // MARK: - GSPlayback → FocusLostBehavior bridge

    /// Maps the legacy `GSPlayback` enum (used by the PerformancePage UI
    /// pickers for fullscreen / display-sleep / audio / battery conditions)
    /// to the `FocusLostBehavior` enum consumed by `PerformancePolicy.resolve()`.
    ///
    /// Mapping:
    ///   .keepRunning → .continueRunning
    ///   .mute        → .mute
    ///   .pause       → .pause
    ///   .stop        → .stop
    private func mapGSPlayback(_ gsp: GSPlayback) -> FocusLostBehavior {
        switch gsp {
        case .keepRunning: return .continueRunning
        case .mute:        return .mute
        case .pause:       return .pause
        case .stop:        return .stop
        }
    }
}

// MARK: - PlaybackFieldsSnapshot (private helper for Combine dedup)

/// Groups the four UI-bound `GSPlayback` fields into a single
/// `Equatable` value so `removeDuplicates()` can suppress redundant
/// re-resolves when unrelated `GlobalSettings` fields change.
private struct PlaybackFieldsSnapshot: Equatable {
    let fullscreen: GSPlayback
    let audio: GSPlayback
    let display: GSPlayback
    let battery: GSPlayback
}
