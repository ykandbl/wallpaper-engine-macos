//
//  PlaylistScheduler.swift
//  Wallpaper Engine for macOS
//
//  @MainActor scheduler that drives Wallpaper_Playlist tick-based
//  rotation. Owns timer state, currentIndex/history, and the pause
//  state machine (R5.1 / R5.2). Reads (never writes) PowerControl /
//  GlobalSettings signals; writes wallpaperViewModel.nextCurrentWallpaper
//  on tick (R5.5). Imports `Combine` and `AppKit`, therefore NOT
//  linked into the SPM property-test harness.
//
//  Validates: Requirements 5.1, 5.2, 5.3, 5.4, 5.5, 5.6, 5.7, 5.8, 5.9,
//             5.10, 5.11, 5.12, 5.13, 6.1, 6.3, 6.4, 6.5, 6.6, 6.7,
//             7.1, 7.2, 7.3, 7.4, 7.5, 8.1, 8.2, 9.1, 9.2, 9.3, 9.4,
//             9.5, 10.1, 10.2, 10.3, 10.4, 11.2, 11.4, 11.5, 12.1,
//             12.3, 12.5, 14.1, 14.3, 14.4, 14.8, 14.9, 16.1, 16.2,
//             16.3, 16.4
//

import Foundation
import Combine
import AppKit

@MainActor
final class PlaylistScheduler: ObservableObject {

    // MARK: - Published state

    @Published private(set) var activeState: SchedulerActiveState = .idle

    /// R4.11 — countdown source consumed by the status indicator.
    /// `nil` while paused / idle.
    @Published private(set) var nextTickFireDate: Date?

    // MARK: - Tick state

    private var currentIndex: Int?
    private var history: Set<Int> = []

    private var timer: Timer?
    private var armedAt: Date?
    private var armedInterval: TimeInterval = 0
    private var remainingInterval: TimeInterval = 0

    /// R7.4 — distinguishes scheduler-self writes from external manual
    /// overrides. Asserted around the single `nextCurrentWallpaper`
    /// assignment in `tick()` so the override observer can ignore it.
    private var isApplyingPlaylistTick: Bool = false

    // MARK: - Dependencies

    private weak var wallpaperViewModel: WallpaperViewModel?
    private weak var playlistLibraryViewModel: PlaylistLibraryViewModel?
    private weak var powerControlDispatcher: PowerControlDispatcher?
    private weak var globalSettingsViewModel: GlobalSettingsViewModel?
    private let rngFactory: () -> any RandomNumberGenerator
    private let alertSink: @MainActor (WPImportError) -> Void

    // MARK: - Subscriptions

    private var settingsCancellable: AnyCancellable?
    private var libraryCancellable: AnyCancellable?
    private var currentWallpaperCancellable: AnyCancellable?
    private var thermalToken: NSObjectProtocol?
    private var powerStateToken: NSObjectProtocol?
    private var willSleepToken: NSObjectProtocol?
    private var didWakeToken: NSObjectProtocol?
    private var focusToken: NSObjectProtocol?

    // MARK: - Init / deinit

    init(
        wallpaperViewModel: WallpaperViewModel,
        playlistLibraryViewModel: PlaylistLibraryViewModel,
        powerControlDispatcher: PowerControlDispatcher,
        globalSettingsViewModel: GlobalSettingsViewModel,
        rngFactory: @escaping () -> any RandomNumberGenerator = { SystemRandomNumberGenerator() },
        alertSink: @MainActor @escaping (WPImportError) -> Void = { error in
            AppDelegate.shared.contentViewModel.alertImportModal(which: error)
        }
    ) {
        self.wallpaperViewModel = wallpaperViewModel
        self.playlistLibraryViewModel = playlistLibraryViewModel
        self.powerControlDispatcher = powerControlDispatcher
        self.globalSettingsViewModel = globalSettingsViewModel
        self.rngFactory = rngFactory
        self.alertSink = alertSink
        subscribe()
    }

    deinit {
        if let t = thermalToken { NotificationCenter.default.removeObserver(t) }
        if let t = powerStateToken { NotificationCenter.default.removeObserver(t) }
        if let t = willSleepToken { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        if let t = didWakeToken { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        if let t = focusToken { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        settingsCancellable?.cancel()
        libraryCancellable?.cancel()
        currentWallpaperCancellable?.cancel()
        timer?.invalidate()
    }

    // MARK: - Subscriptions

    private func subscribe() {
        // R6.1 — settings.powerControl mutations.
        settingsCancellable = globalSettingsViewModel?.$settings
            .map(\.powerControl)
            .removeDuplicates()
            // @Published emits in willSet. Wait one main-runloop turn before
            // evaluatePauseSignals rereads the owning settings snapshot.
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.evaluatePauseSignals() }

        // R6.1 — thermal state changes.
        thermalToken = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluatePauseSignals() }
        }

        // R6.1 — Low Power Mode toggles.
        powerStateToken = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluatePauseSignals() }
        }

        // R10.2 — sleep.
        willSleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWillSleep() }
        }

        // R10.3 — wake.
        didWakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleDidWake() }
        }

        // R9 — focus changes.
        focusToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluatePauseSignals() }
        }

        // R5.8 / R5.9 / R5.11 / R5.12 — library mutations.
        libraryCancellable = playlistLibraryViewModel?.$library
            .removeDuplicates()
            .sink { [weak self] _ in self?.handleLibraryChange() }

        // R7.4 — manual override detection. `dropFirst()` skips the
        // initial replay that Combine emits on subscription.
        currentWallpaperCancellable = wallpaperViewModel?.$currentWallpaper
            .dropFirst()
            .sink { [weak self] _ in self?.handleManualOverride() }
    }

    // MARK: - Public API

    /// R5.3 / R6.6 / R14.1 — toggle "Activate".
    func activate() {
        guard let lib = playlistLibraryViewModel?.library,
              let active = lib.activePlaylist,
              !active.entries.isEmpty
        else {
            // R14.1 — empty active or no active playlist: stay idle.
            return
        }

        let power = currentPowerSignal()
        let focus = currentFocusSignal(for: active)
        let priority = active.advanced.pausePriority
        let resolved = PlaylistPauseResolution.resolve(
            power: power, focus: focus, priority: priority
        )

        if let pauseSubstate = resolved {
            // R6.6 — user activates while a signal is asserted: jump
            // straight into the resolved pause substate, seed
            // remainingInterval to the full interval so a subsequent
            // resume starts a fresh cycle.
            activeState = pauseSubstate
            remainingInterval = active.interval
            timer?.invalidate()
            timer = nil
            armedAt = nil
            armedInterval = 0
            nextTickFireDate = nil
        } else {
            // No pause signal: enter .running, arm a fresh timer.
            activeState = .running
            armTimer(interval: active.interval)
        }
    }

    /// R5.10 — toggle "Deactivate".
    func deactivate() {
        activeState = .idle
        timer?.invalidate()
        timer = nil
        armedAt = nil
        armedInterval = 0
        remainingInterval = 0
        nextTickFireDate = nil
        // R5.10 — wallpaperViewModel.currentWallpaper is left unchanged.
    }

    /// R11.2 / R16.2 — invoked once at app launch from AppDelegate. If
    /// the active playlist's `autoResumeOnLaunch` is `true` and entries
    /// is non-empty, transition directly to `.running` (or the
    /// priority-resolved pause substate when a pause signal is already
    /// asserted). Otherwise stay `.idle` (default behaviour).
    func applyLaunchAutoResumeIfNeeded() {
        guard let lib = playlistLibraryViewModel?.library,
              let active = lib.activePlaylist,
              active.advanced.autoResumeOnLaunch,
              !active.entries.isEmpty
        else { return }

        let power = currentPowerSignal()
        let focus = currentFocusSignal(for: active)
        let priority = active.advanced.pausePriority
        let resolved = PlaylistPauseResolution.resolve(
            power: power, focus: focus, priority: priority
        )

        if let pauseSubstate = resolved {
            activeState = pauseSubstate
            remainingInterval = active.interval
        } else {
            activeState = .running
            armTimer(interval: active.interval)
        }
    }

    // MARK: - Pause-signal handling

    /// Returns the current `Should_Pause_Scheduler` signal.
    private func currentPowerSignal() -> Bool {
        guard let gs = globalSettingsViewModel?.settings.powerControl else {
            return false
        }
        return PlaylistPowerSignal.shouldPauseScheduler(
            autoThermal: gs.autoThrottleOnThermal,
            autoLowPower: gs.autoThrottleOnLowPower,
            thermalState: ProcessInfo.processInfo.thermalState,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    /// Returns the current focus-pause signal for the given active
    /// playlist. Resolves the per-playlist override against the global
    /// `focusLostBehavior` setting (R9).
    private func currentFocusSignal(for active: Playlist) -> Bool {
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let isOtherAppFront = (frontmost != Bundle.main.bundleIdentifier)
            && (frontmost != "com.apple.finder")
        guard isOtherAppFront else { return false }

        let effectivePauseOnFocus: Bool
        switch active.pauseOnFocusLost {
        case .forcePause:
            effectivePauseOnFocus = true
        case .forceContinue:
            effectivePauseOnFocus = false
        case .useGlobal:
            // R9 — defer to global focusLostBehavior. `.pause` is the
            // only behavior that asserts the focus pause signal for the
            // scheduler; `.mute`, `.stop`, and `.continueRunning` do not.
            effectivePauseOnFocus = (globalSettingsViewModel?.settings.powerControl.focusLostBehavior == .pause)
        }
        return effectivePauseOnFocus
    }

    /// R6.3 / R6.4 — central pause/resume reducer. Idempotent.
    private func evaluatePauseSignals() {
        guard let lib = playlistLibraryViewModel?.library,
              let active = lib.activePlaylist
        else { return }

        // No-op when not in a state that cares about signal changes.
        switch activeState {
        case .idle:
            return
        case .running, .pausedByPowerControl, .pausedByFocus:
            break
        }

        let power = currentPowerSignal()
        let focus = currentFocusSignal(for: active)
        let priority = active.advanced.pausePriority
        let resolved = PlaylistPauseResolution.resolve(
            power: power, focus: focus, priority: priority
        )

        switch (activeState, resolved) {
        case (.running, .some(let pauseSubstate)):
            // R6.3 — running → paused: capture remaining + invalidate timer.
            if let armedAt, armedInterval > 0 {
                remainingInterval = PlaylistTimerArithmetic.remainingAfterPause(
                    armedAt: armedAt,
                    armedInterval: armedInterval,
                    pausedAt: Date()
                )
            }
            timer?.invalidate()
            timer = nil
            self.armedAt = nil
            armedInterval = 0
            nextTickFireDate = nil
            activeState = pauseSubstate

        case (.pausedByPowerControl, .none),
             (.pausedByFocus, .none):
            // R6.4 — paused → running: re-arm with remainingInterval.
            activeState = .running
            armTimer(interval: max(0.001, remainingInterval))

        case (.pausedByPowerControl, .some(let newSubstate)),
             (.pausedByFocus, .some(let newSubstate)):
            // R6.4 — cross-pause-substate transitions: NO timer re-arm.
            if newSubstate != activeState {
                activeState = newSubstate
            }

        case (.running, .none):
            // No pause signal active and we're already running: no-op.
            return

        case (.idle, _):
            return
        }
    }

    // MARK: - Library mutation handling

    private func handleLibraryChange() {
        guard let lib = playlistLibraryViewModel?.library else { return }

        // R5.11 / R5.12 — active playlist removed or activeID changed:
        // deactivate. `lib.activePlaylist == nil` covers both cleared
        // activeID and a dangling activeID that no longer resolves.
        if lib.activePlaylist == nil, activeState != .idle {
            deactivate()
            return
        }

        // R5.8 — interval changed while running: re-arm fresh timer.
        // We compare the active playlist's interval against the timer's
        // armed interval; if they differ, the user mutated the interval
        // and the in-flight timer must be discarded (R5.8 says the
        // remaining time is discarded — a fresh timer counts from now).
        if activeState == .running, let active = lib.activePlaylist {
            if active.interval != armedInterval {
                armTimer(interval: active.interval)
            }
        }

        // R5.9 — cycleMode changed while running: clear history. We
        // can't easily diff against a previous library snapshot here,
        // but clearing on every library mutation while running is
        // idempotent and correct: a no-mode-change library mutation
        // (e.g. interval edit) just resets the no-repeat cycle one
        // tick early, which is harmless. The simplest faithful
        // behaviour is therefore to always clear history when the
        // library publishes any change while running.
        if activeState == .running {
            history = []
        }

        // Re-evaluate pause signals in case priority / pauseOnFocusLost
        // / advanced preferences changed.
        evaluatePauseSignals()
    }

    // MARK: - Manual override

    /// R7.x / R16.4 — handle external `currentWallpaper` writes.
    private func handleManualOverride() {
        // R7.4 — ignore our own writes.
        if isApplyingPlaylistTick { return }

        // Only running ticking-in-progress cares about manual overrides.
        guard activeState == .running,
              let active = playlistLibraryViewModel?.library.activePlaylist
        else { return }

        switch active.advanced.manualOverrideBehavior {
        case .keepRhythm:
            // R7.1 / R7.2 / R7.3 — sustain in-flight timer; no-op.
            return
        case .resetTimer:
            // R16.4 — re-arm the in-flight timer to a fresh interval.
            armTimer(interval: active.interval)
        case .deactivate:
            // R16.4 — drop to idle; do NOT touch currentWallpaper.
            deactivate()
        }
    }

    // MARK: - Sleep / wake

    private func handleWillSleep() {
        // R10.2 — when sleeping while .running, capture the remaining
        // slice and invalidate the timer so the in-flight tick does not
        // fire mid-sleep. Pause substates already have a frozen timer,
        // so they're a no-op here per R10.4.
        guard activeState == .running, let armedAt, armedInterval > 0 else {
            return
        }
        remainingInterval = PlaylistTimerArithmetic.remainingAfterPause(
            armedAt: armedAt,
            armedInterval: armedInterval,
            pausedAt: Date()
        )
        timer?.invalidate()
        timer = nil
        self.armedAt = nil
        armedInterval = 0
        nextTickFireDate = nil
    }

    private func handleDidWake() {
        // R10.3 — re-arm the timer with the stashed remaining slice
        // when we previously suspended a .running tick. For pause
        // substates, simply re-evaluate signals: the wake itself does
        // not clear the asserted pause signal (R10.4).
        if activeState == .running {
            armTimer(interval: max(0.001, remainingInterval))
        }
        evaluatePauseSignals()
    }

    // MARK: - Timer arming

    private func armTimer(interval: TimeInterval) {
        timer?.invalidate()
        let now = Date()
        armedAt = now
        armedInterval = interval
        nextTickFireDate = now.addingTimeInterval(interval)
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: - Tick

    private func tick() {
        guard activeState == .running,
              let lib = playlistLibraryViewModel?.library,
              let active = lib.activePlaylist,
              !active.entries.isEmpty,
              let wvm = wallpaperViewModel
        else { return }

        let n = active.entries.count

        // R5.7 / R16.3 — total attempt budget = 1 + additionalRetries.
        // Sentinel `-1` (auto) maps to `n - 1` additional retries (so
        // the full playlist is tried once).
        let additionalRetries: Int
        switch active.advanced.maxRetriesPerTick {
        case AdvancedPreferences.maxRetriesPerTickAuto:
            additionalRetries = max(0, n - 1)
        case let v where v >= 0:
            additionalRetries = max(0, min(v, n - 1))
        default:
            additionalRetries = max(0, n - 1)
        }
        let totalAttempts = 1 + additionalRetries

        var localCurrentIndex = currentIndex
        var attemptHistory = history
        var rng = rngFactory()

        for _ in 0..<totalAttempts {
            guard let pick = PlaylistSelection.nextEntry(
                entryCount: n,
                currentIndex: localCurrentIndex,
                history: attemptHistory,
                mode: active.cycleMode,
                using: &rng
            ) else { break }

            let entry = active.entries[pick.nextIndex]
            if let wallpaper = tryBuildWallpaper(from: entry) {
                // R5.5 — apply the picked wallpaper. The
                // `isApplyingPlaylistTick` flag suppresses the manual
                // override observer for this self-write (R7.4).
                isApplyingPlaylistTick = true
                wvm.nextCurrentWallpaper = wallpaper
                isApplyingPlaylistTick = false
                // R5.6 — commit the pick to durable state and re-arm.
                currentIndex = pick.nextIndex
                history = pick.newHistory
                armTimer(interval: active.interval)
                return
            } else {
                // R5.7 — skip missing; advance only the local copies of
                // currentIndex / history so the next attempt picks a
                // different entry without committing the failed one.
                localCurrentIndex = pick.nextIndex
                attemptHistory = pick.newHistory
            }
        }

        // R5.7 — exhausted budget; surface alert and deactivate.
        alertSink(.playlistAllMissing)
        deactivate()
    }

    /// Returns a fully-built `WEWallpaper` for the entry, or `nil` if
    /// the directory is missing, `project.json` is missing, or
    /// `project.json` fails to parse. The check uses the same path
    /// composition as `ContentViewModel`'s scanner so a missing entry
    /// here matches the red ⚠️ icon shown in the entry list (R8.3).
    private func tryBuildWallpaper(from entry: PlaylistEntry) -> WEWallpaper? {
        let url = WallpaperLibrary.directoryURL.appending(path: entry.wallpaperDirectoryPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue
        else { return nil }
        let projectURL = url.appending(path: "project.json")
        guard let data = try? Data(contentsOf: projectURL),
              let project = try? JSONDecoder().decode(WEProject.self, from: data)
        else { return nil }
        return WEWallpaper(using: project, where: url)
    }
}
