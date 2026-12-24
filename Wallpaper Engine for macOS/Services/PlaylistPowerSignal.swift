//
//  PlaylistPowerSignal.swift
//  Wallpaper Engine for macOS
//
//  Pure helper computing the `Should_Pause_Scheduler` signal for the
//  Wallpaper_Playlist scheduler. Given the two `PowerControlSettings`
//  toggles (`autoThrottleOnThermal`, `autoThrottleOnLowPower`) and the
//  two live system signals (`ProcessInfo.thermalState`,
//  `ProcessInfo.isLowPowerModeEnabled`), return whether the scheduler
//  should be paused for power-saving reasons.
//
//  Truth table (R6.2 / R13.8):
//
//      shouldPause = (autoThermal && thermalState ∈ {.serious, .critical})
//                  || (autoLowPower && lowPowerMode == true)
//
//  The function is stateless and has no side effects; callers (the
//  scheduler) own the inputs and consume the boolean result.
//
//  - `autoThermal == false && autoLowPower == false` ⇒ `false` for
//    every `(thermalState, lowPowerMode)`.
//  - `autoThermal == true && thermalState ∈ {.serious, .critical}`
//    ⇒ `true` for every `(autoLowPower, lowPowerMode)`.
//  - `autoLowPower == true && lowPowerMode == true`
//    ⇒ `true` for every `(autoThermal, thermalState)`.
//
//  Pure Foundation type — safe to compile into the SPM property-test
//  harness alongside the other Pure-layer modules.
//
//  Validates: Requirements 6.2, 6.8, 13.8
//

import Foundation

public enum PlaylistPowerSignal {
    /// Compute the scheduler power-pause signal from the two user
    /// toggles and the two live system signals.
    ///
    /// - Parameters:
    ///   - autoThermal: Mirrors `globalSettings.powerControl.autoThrottleOnThermal`.
    ///   - autoLowPower: Mirrors `globalSettings.powerControl.autoThrottleOnLowPower`.
    ///   - thermalState: The current `ProcessInfo.processInfo.thermalState`.
    ///   - lowPowerMode: The current `ProcessInfo.processInfo.isLowPowerModeEnabled`.
    /// - Returns: `true` when the scheduler should pause for
    ///   power-saving reasons, `false` otherwise.
    public static func shouldPauseScheduler(
        autoThermal: Bool,
        autoLowPower: Bool,
        thermalState: ProcessInfo.ThermalState,
        lowPowerMode: Bool
    ) -> Bool {
        let thermalTrigger = autoThermal
            && (thermalState == .serious || thermalState == .critical)
        let lowPowerTrigger = autoLowPower && lowPowerMode
        return thermalTrigger || lowPowerTrigger
    }
}
