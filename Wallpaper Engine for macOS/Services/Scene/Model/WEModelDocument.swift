//
//  WEModelDocument.swift
//  Wallpaper Engine for macOS
//
//  Represents a Wallpaper Engine model JSON file (e.g.
//  "models/Splash.json"). Contains a material reference and
//  optional model flags.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.5
//

import Foundation

public struct WEModelDocument: Codable, Equatable, Sendable {
    /// Path to the material JSON (e.g. "materials/Splash.json").
    public var material: String
    /// Whether the model auto-sizes to the texture dimensions.
    public var autosize: Bool?
    /// Present on cutouts exported from a larger source canvas.
    public var cropoffset: WESceneSettingValue?
    /// Whether this is a fullscreen layer (skips parallax displacement).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Model/Model.h:18.
    public var fullscreen: Bool?
    /// Whether this model reads from the current framebuffer and only becomes
    /// visible through its effect chain.
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Model/Model.h:20.
    public var passthrough: Bool?
    /// Optional puppet mesh used to reconstruct atlas-based character layers.
    public var puppet: String?

    public init(
        material: String,
        autosize: Bool? = nil,
        fullscreen: Bool? = nil,
        passthrough: Bool? = nil,
        puppet: String? = nil
    ) {
        self.material = material
        self.autosize = autosize
        self.fullscreen = fullscreen
        self.passthrough = passthrough
        self.puppet = puppet
    }
}
