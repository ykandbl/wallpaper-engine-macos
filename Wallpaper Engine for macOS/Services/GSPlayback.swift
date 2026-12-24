//
//  GSPlayback.swift
//  Wallpaper Engine for macOS
//
//  Extracted from GlobalSettingsService.swift by the
//  power-control-settings spec (Task 1) so the enum can be linked
//  into the Foundation-only SPM test harness at
//  WallpaperEngineMacTests/Sources/WallpaperEngineMacSourcesUnderTest/
//  via a symbolic link. GlobalSettingsService.swift imports
//  Cocoa / Combine / SwiftUI and therefore cannot live in that target.
//
//  This file MUST stay Foundation-only.
//

import Foundation

enum GSPlayback: String, CaseIterable, Identifiable, Codable {
    var id: Self { self }
    case keepRunning, mute, pause, stop
}
