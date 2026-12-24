//
//  SystemSignalMonitor.swift
//  Wallpaper Engine for macOS
//
//  Monitors system-level signals (fullscreen apps, audio activity,
//  display sleep, power source) and publishes a unified
//  `SystemConditions` value for the dispatcher to consume.
//
//  Task 5: "Implement SystemSignalMonitor"
//
//  This file imports AppKit / CoreAudio / IOKit and lives in the
//  Xcode target ONLY (not SPM test harness).
//

import AppKit
import Combine
import CoreAudio
import IOKit.ps
import os

private struct WindowServerScreenGeometry: Sendable {
    let visibleFrame: CGRect
}

private struct WindowServerSnapshot: Sendable {
    let normalWindowFrames: [CGRect]
    let isOtherAppFullscreen: Bool
    let queryDurationMS: Double
}

/// Monitors discrete system signals and publishes a unified
/// `SystemConditions` snapshot. The `PowerControlDispatcher` subscribes
/// to `$conditions` and re-resolves the performance policy on each
/// change.
///
/// `@MainActor` because notification delivery is scheduled on `.main`
/// and the downstream Combine pipeline expects main-thread publishing.
@MainActor
final class SystemSignalMonitor {

    // MARK: - Published state

    @Published private(set) var conditions: SystemConditions

    // MARK: - Private state

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.openwe",
        category: "SystemSignalMonitor"
    )

    /// Notification observer tokens (removed in `stop()` / `deinit`).
    private var didActivateAppToken: NSObjectProtocol?
    private var activeSpaceToken: NSObjectProtocol?
    private var screensDidSleepToken: NSObjectProtocol?
    private var screensDidWakeToken: NSObjectProtocol?
    private var powerStateToken: NSObjectProtocol?
    private var wallpaperOcclusionToken: NSObjectProtocol?

    /// Desktop-level window whose actual AppKit visibility drives the
    /// no-work-when-hidden policy.
    private weak var wallpaperWindow: NSWindow?

    /// CoreAudio property listener block address (for removal).
    private var audioListenerBlock: AudioObjectPropertyListenerBlock?
    private var audioDeviceID: AudioDeviceID = kAudioObjectUnknown

    /// IOKit power source run loop source.
    private var powerSourceRunLoopSource: CFRunLoopSource?

    /// Periodic poll timer for fullscreen detection. NSWorkspace
    /// notifications (`didActivateApplicationNotification`,
    /// `activeSpaceDidChangeNotification`) don't reliably fire when
    /// an app enters fullscreen via the green window button or when Show
    /// Desktop moves all normal windows off screen, so a low-frequency
    /// fallback is still required.
    private var pollTimer: Timer?

    /// At most one WindowServer snapshot is in flight. The query runs at
    /// utility priority because it can briefly exceed a frame budget while
    /// WindowServer is animating app windows.
    private var windowStateRefreshTask: Task<Void, Never>?

    /// Our own PID — used to exclude self from "audio playing" check.
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    // MARK: - Lifecycle

    init(wallpaperWindow: NSWindow? = nil) {
        self.wallpaperWindow = wallpaperWindow
        let isWallpaperVisible = wallpaperWindow.map {
            $0.isVisible && $0.occlusionState.contains(.visible)
        } ?? true
        // Start with a neutral state — focusState will be resolved
        // immediately by the first `didActivateApplication` or by the
        // dispatcher setting it.
        self.conditions = SystemConditions(
            focusState: .appOrFinderFocused,
            isWallpaperVisible: isWallpaperVisible
        )
        startMonitoring()
    }

    deinit {
        // deinit is nonisolated in Swift 6, but in Swift 5 mode with
        // @MainActor classes, stored property access in deinit is
        // allowed. We inline the cleanup here to avoid calling an
        // actor-isolated method.
        pollTimer?.invalidate()
        if let token = didActivateAppToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        if let token = activeSpaceToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        if let token = screensDidSleepToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        if let token = screensDidWakeToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        if let token = powerStateToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = wallpaperOcclusionToken {
            NotificationCenter.default.removeObserver(token)
        }
        if audioDeviceID != kAudioObjectUnknown, let block = audioListenerBlock {
            var runningAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                audioDeviceID,
                &runningAddress,
                DispatchQueue.main,
                block
            )
        }
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        windowStateRefreshTask?.cancel()
    }

    // MARK: - Public API

    /// Tears down all observers and listeners. Idempotent.
    /// Call from the main actor context when you want to stop
    /// monitoring before deallocation.
    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        windowStateRefreshTask?.cancel()
        windowStateRefreshTask = nil

        // Fullscreen / focus observer
        if let token = didActivateAppToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            didActivateAppToken = nil
        }
        if let token = activeSpaceToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            activeSpaceToken = nil
        }

        // Display sleep observers
        if let token = screensDidSleepToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            screensDidSleepToken = nil
        }
        if let token = screensDidWakeToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            screensDidWakeToken = nil
        }

        // Power state observer
        if let token = powerStateToken {
            NotificationCenter.default.removeObserver(token)
            powerStateToken = nil
        }

        if let token = wallpaperOcclusionToken {
            NotificationCenter.default.removeObserver(token)
        }
        wallpaperOcclusionToken = nil

        // CoreAudio listener
        removeAudioListener()

        // IOKit power source run loop source
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = nil
        }
    }

    // MARK: - Monitoring setup

    private func startMonitoring() {
        subscribeToAppActivation()
        subscribeToDisplaySleep()
        subscribeToWallpaperVisibility()
        subscribeToAudioActivity()
        subscribeToPowerSource()

        // Resolve initial state synchronously.
        updateFocusState()
        updateAudioPlaying()
        updatePowerSource()
        requestWindowStateRefresh(reason: "initial")

        // Show Desktop exposes the wallpaper without changing either the
        // frontmost application or the desktop-level window's AppKit
        // occlusion state. A 0.5 s utility-priority snapshot bounds recovery
        // latency without placing WindowServer waits on the main thread.
        pollTimer = Timer.scheduledTimer(
            withTimeInterval: 0.5, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.requestWindowStateRefresh(reason: "poll")
            }
        }
    }

    // MARK: - Fullscreen + Focus detection

    private func subscribeToAppActivation() {
        didActivateAppToken = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.cancelInteractiveWindowTransitionSnapshot()
                    self.updateFocusState(
                        preserveInteractiveContinuity: true
                    )
                }
            }

        // Also listen for space changes — entering / exiting native
        // macOS fullscreen creates a new space, but does NOT fire
        // `didActivateApplicationNotification` if the same app stays
        // frontmost. Without this, the user's "go fullscreen" action
        // would not be detected and the wallpaper wouldn't apply
        // `fullscreenBehavior`.
        activeSpaceToken = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // Delay 0.7s after space change: macOS fullscreen
                // transition animation takes ~0.5s, during which
                // CGWindowListCopyWindowInfo may not yet reflect the
                // final window bounds. Without this delay, detection
                // fires too early and misses the fullscreen state.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    self?.updateFocusState()
                    self?.requestWindowStateRefresh(reason: "activeSpace")
                }
            }
    }

    private func updateFocusState(
        preserveInteractiveContinuity: Bool = false
    ) {
        let bundleId = NSWorkspace.shared.frontmostApplication?
            .bundleIdentifier

        // Use the running bundle so forks can select a distinct identity.
        let ownBundleId = WallpaperLibrary.namespace

        let isOurAppOrFinder: Bool
        if bundleId == ownBundleId
            || bundleId == "com.apple.finder" {
            isOurAppOrFinder = true
        } else {
            isOurAppOrFinder = false
        }

        let focusState: FocusState = isOurAppOrFinder
            ? .appOrFinderFocused
            : .otherAppFocused

        var updated = conditions
        updated.focusState = focusState
        if preserveInteractiveContinuity {
            let optimisticState =
                DesktopOcclusionGeometry.optimisticWindowState(
                    currentVisibility: updated.isWallpaperVisible,
                    currentFullscreen: updated.isOtherAppFullscreen,
                    focusState: focusState,
                    appKitVisible: wallpaperWindow?.occlusionState
                        .contains(.visible) ?? false
                )
            updated.isWallpaperVisible =
                optimisticState.isWallpaperVisible
            updated.isOtherAppFullscreen =
                optimisticState.isOtherAppFullscreen
        }

        guard updated != conditions else { return }
        conditions = updated
        Self.logger.info(
            "Focus updated: state=\(String(describing: focusState), privacy: .public) visible=\(updated.isWallpaperVisible) fullscreen=\(updated.isOtherAppFullscreen)"
        )
    }

    /// An activation/occlusion edge arrives while WindowManager is moving
    /// windows. Ignore any older in-flight geometry result; the next 0.5 s
    /// poll observes the stable placement instead.
    private func cancelInteractiveWindowTransitionSnapshot() {
        windowStateRefreshTask?.cancel()
    }

    private func requestWindowStateRefresh(reason: String) {
        guard windowStateRefreshTask == nil,
              let wallpaperWindow,
              wallpaperWindow.isVisible else {
            return
        }

        let screenGeometries = currentScreenGeometries()
        guard !screenGeometries.isEmpty else { return }
        let wallpaperScreenRect = wallpaperScreenVisibleRect(
            in: screenGeometries
        )
        let ownPID = self.ownPID
        let finderPID = NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == "com.apple.finder" })?
            .processIdentifier ?? -1
        let requestedAt = ProcessInfo.processInfo.systemUptime

        windowStateRefreshTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                Self.captureWindowServerSnapshot(
                    screenGeometries: screenGeometries,
                    ownPID: ownPID,
                    finderPID: finderPID
                )
            }.value
            guard let self else { return }
            self.windowStateRefreshTask = nil
            guard !Task.isCancelled else { return }
            self.applyWindowServerSnapshot(
                snapshot,
                wallpaperScreenRect: wallpaperScreenRect,
                reason: reason,
                requestedAt: requestedAt
            )
        }
    }

    private func currentScreenGeometries() -> [WindowServerScreenGeometry] {
        guard let primaryScreen = NSScreen.screens.first else { return [] }
        let primaryTop = primaryScreen.frame.maxY
        return NSScreen.screens.map { screen in
            WindowServerScreenGeometry(
                visibleFrame: Self.cgWindowRect(
                    from: screen.visibleFrame,
                    primaryTop: primaryTop
                )
            )
        }
    }

    private func wallpaperScreenVisibleRect(
        in screenGeometries: [WindowServerScreenGeometry]
    ) -> CGRect {
        guard let wallpaperWindow,
              let primaryScreen = NSScreen.screens.first else {
            return screenGeometries.first?.visibleFrame ?? .zero
        }
        let targetScreen = wallpaperWindow.screen
            ?? NSScreen.screens.max { lhs, rhs in
                let lhsIntersection = lhs.frame.intersection(
                    wallpaperWindow.frame
                )
                let rhsIntersection = rhs.frame.intersection(
                    wallpaperWindow.frame
                )
                return lhsIntersection.width * lhsIntersection.height
                    < rhsIntersection.width * rhsIntersection.height
            }
            ?? primaryScreen
        return Self.cgWindowRect(
            from: targetScreen.visibleFrame,
            primaryTop: primaryScreen.frame.maxY
        )
    }

    private func applyWindowServerSnapshot(
        _ snapshot: WindowServerSnapshot,
        wallpaperScreenRect: CGRect,
        reason: String,
        requestedAt: TimeInterval
    ) {
        guard let wallpaperWindow else { return }
        let coverage = DesktopOcclusionGeometry.coverageRatio(
            of: wallpaperScreenRect,
            by: snapshot.normalWindowFrames
        )
        let isVisible = wallpaperWindow.isVisible
            && coverage < DesktopOcclusionGeometry.defaultCoverageThreshold
        let appKitVisible = wallpaperWindow.occlusionState.contains(.visible)
        let visibilityChanged =
            conditions.isWallpaperVisible != isVisible
        let fullscreenChanged =
            conditions.isOtherAppFullscreen != snapshot.isOtherAppFullscreen
        guard visibilityChanged || fullscreenChanged else { return }

        var updated = conditions
        updated.isWallpaperVisible = isVisible
        updated.isOtherAppFullscreen = snapshot.isOtherAppFullscreen
        conditions = updated

        let deliveryMS = (
            ProcessInfo.processInfo.systemUptime - requestedAt
        ) * 1_000
        Self.logger.info(
            "[WallpaperVisibilityDiag] reason=\(reason, privacy: .public) visible=\(isVisible) appKitVisible=\(appKitVisible) coverage=\(String(format: "%.4f", coverage), privacy: .public) fullscreen=\(snapshot.isOtherAppFullscreen) queryMS=\(String(format: "%.3f", snapshot.queryDurationMS), privacy: .public) deliveryMS=\(String(format: "%.3f", deliveryMS), privacy: .public)"
        )
    }

    nonisolated private static func captureWindowServerSnapshot(
        screenGeometries: [WindowServerScreenGeometry],
        ownPID: pid_t,
        finderPID: pid_t
    ) -> WindowServerSnapshot {
        let startedAt = ProcessInfo.processInfo.systemUptime
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[CFString: Any]] else {
            return WindowServerSnapshot(
                normalWindowFrames: [],
                isOtherAppFullscreen: false,
                queryDurationMS: (
                    ProcessInfo.processInfo.systemUptime - startedAt
                ) * 1_000
            )
        }

        var normalWindowFrames: [CGRect] = []
        var isOtherAppFullscreen = false

        for windowInfo in windowList {
            guard let layer = windowInfo[kCGWindowLayer] as? Int,
                  layer == 0,
                  let ownerPID = windowInfo[kCGWindowOwnerPID] as? pid_t,
                  ownerPID != ownPID,
                  let alpha = windowInfo[kCGWindowAlpha] as? Double,
                  alpha > 0.01,
                  let windowFrame = windowRect(from: windowInfo)
            else { continue }

            normalWindowFrames.append(windowFrame)
            if ownerPID != finderPID,
               screenGeometries.contains(where: {
                   DesktopOcclusionGeometry.coverageRatio(
                       of: $0.visibleFrame,
                       by: [windowFrame]
                   ) >= DesktopOcclusionGeometry.defaultCoverageThreshold
               }) {
                isOtherAppFullscreen = true
            }
        }

        return WindowServerSnapshot(
            normalWindowFrames: normalWindowFrames,
            isOtherAppFullscreen: isOtherAppFullscreen,
            queryDurationMS: (
                ProcessInfo.processInfo.systemUptime - startedAt
            ) * 1_000
        )
    }

    nonisolated private static func windowRect(
        from windowInfo: [CFString: Any]
    ) -> CGRect? {
        guard let bounds =
                windowInfo[kCGWindowBounds] as? [String: Any],
              let x = (bounds["X"] as? NSNumber)?.doubleValue,
              let y = (bounds["Y"] as? NSNumber)?.doubleValue,
              let width = (bounds["Width"] as? NSNumber)?.doubleValue,
              let height = (bounds["Height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else {
            return nil
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    nonisolated private static func cgWindowRect(
        from appKitRect: CGRect,
        primaryTop: CGFloat
    ) -> CGRect {
        CGRect(
            x: appKitRect.minX,
            y: primaryTop - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    // MARK: - Wallpaper window visibility

    /// Mirrors the official Android lifecycle in
    /// and `:853-877`: visibility changes feed the shared paused state.
    private func subscribeToWallpaperVisibility() {
        guard let wallpaperWindow else { return }
        wallpaperOcclusionToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: wallpaperWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.cancelInteractiveWindowTransitionSnapshot()
                self.updateFocusState(
                    preserveInteractiveContinuity: true
                )
            }
        }
    }

    // MARK: - Display sleep detection

    private func subscribeToDisplaySleep() {
        screensDidSleepToken = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.conditions.isDisplayAsleep = true
                    Self.logger.info("Display went to sleep")
                }
            }

        screensDidWakeToken = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.conditions.isDisplayAsleep = false
                    Self.logger.info("Display woke up")
                }
            }
    }

    // MARK: - Audio activity detection

    private func subscribeToAudioActivity() {
        // Get the default output device.
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0, nil,
            &size, &deviceID
        )

        guard status == noErr, deviceID != kAudioObjectUnknown else {
            Self.logger.error(
                "Failed to get default output device: \(status)"
            )
            return
        }

        audioDeviceID = deviceID

        // Listen for changes to "device is running somewhere".
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let listenerBlock: AudioObjectPropertyListenerBlock = {
            [weak self] _, _ in
            Task { @MainActor in
                self?.updateAudioPlaying()
            }
        }
        audioListenerBlock = listenerBlock

        let addStatus = AudioObjectAddPropertyListenerBlock(
            deviceID,
            &runningAddress,
            DispatchQueue.main,
            listenerBlock
        )

        if addStatus != noErr {
            Self.logger.error(
                "Failed to add audio listener: \(addStatus)"
            )
        }
    }

    private func updateAudioPlaying() {
        // DISABLED: macOS does not provide a public API to reliably
        // distinguish "wallpaper itself is playing audio" from
        // "another app is playing audio". The CoreAudio
        // `kAudioDevicePropertyDeviceIsRunningSomewhere` flag is
        // true whenever ANY process is using the device — including
        // ourselves. Without a per-PID running list, this signal
        // produces a self-mute loop: wallpaper plays BGM → device
        // running → isOtherAppPlayingAudio=true → shouldMute=true
        // → wallpaper mutes itself, and any focus change triggers
        // a reresolve that re-applies the mute.
        //
        // Until we have a reliable source-of-audio attribution,
        // hard-pin this signal to false. The user-visible setting
        // ("当其他应用程序播放音频时 = 静音") will silently no-op,
        // which is preferable to the wallpaper randomly muting
        // itself whenever the user clicks anywhere.
        if conditions.isOtherAppPlayingAudio {
            conditions.isOtherAppPlayingAudio = false
            Self.logger.info(
                "Audio detection disabled — see SystemSignalMonitor.updateAudioPlaying()"
            )
        }
    }

    private func removeAudioListener() {
        guard audioDeviceID != kAudioObjectUnknown,
              let block = audioListenerBlock else { return }

        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        AudioObjectRemovePropertyListenerBlock(
            audioDeviceID,
            &runningAddress,
            DispatchQueue.main,
            block
        )

        audioListenerBlock = nil
        audioDeviceID = kAudioObjectUnknown
    }

    // MARK: - Power source detection

    private func subscribeToPowerSource() {
        // Use IOKit power source notifications for AC/battery changes.
        let context = Unmanaged.passUnretained(self).toOpaque()

        if let source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let ctx = context else { return }
                let monitor = Unmanaged<SystemSignalMonitor>
                    .fromOpaque(ctx)
                    .takeUnretainedValue()
                Task { @MainActor in
                    monitor.updatePowerSource()
                }
            },
            context
        )?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = source
        }

        // Also listen for NSProcessInfoPowerStateDidChange for
        // Low Power Mode changes (complementary signal).
        powerStateToken = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updatePowerSource()
            }
        }
    }

    private func updatePowerSource() {
        let isOnExternalPower = checkExternalPower()

        if conditions.isOnExternalPower != isOnExternalPower {
            conditions.isOnExternalPower = isOnExternalPower
            Self.logger.info(
                "Power source changed: external=\(isOnExternalPower)"
            )
        }
    }

    /// Checks whether the Mac is currently on external (AC) power
    /// using IOKit power source APIs.
    private func checkExternalPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [Any]
        else {
            // No battery info available — assume desktop Mac on AC.
            return true
        }

        // If there are no power sources (desktop Mac), treat as
        // external power.
        if sources.isEmpty {
            return true
        }

        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(
                snapshot, source as CFTypeRef
            )?.takeUnretainedValue() as? [String: Any] else {
                continue
            }

            if let powerSource = desc[kIOPSPowerSourceStateKey] as? String {
                if powerSource == kIOPSACPowerValue {
                    return true
                }
            }
        }

        return false
    }
}
