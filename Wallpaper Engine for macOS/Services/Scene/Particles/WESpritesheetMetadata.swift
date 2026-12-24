//
//  WESpritesheetMetadata.swift
//  Wallpaper Engine for macOS
//
//  Spritesheet animation metadata parsed from particle material.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 12.1, 12.7
//

import Foundation

public struct WESpritesheetMetadata: Equatable, Sendable {
    public var framerate: Float    // frames/sec, 0 = no animation
    public var framecount: Int     // total frames
    public var gridx: Int          // columns in spritesheet grid
    public var gridy: Int          // rows in spritesheet grid
    public var loop: Bool          // whether animation loops
    /// Animation mode: "sequence" (default), "randomframe", "once".
    public var animationMode: String
    /// Multiplier on animation speed (from particle.sequenceMultiplier).
    public var sequenceMultiplier: Float

    public init(
        framerate: Float = 0,
        framecount: Int = 1,
        gridx: Int = 1,
        gridy: Int = 1,
        loop: Bool = true,
        animationMode: String = "sequence",
        sequenceMultiplier: Float = 1.0
    ) {
        self.framerate = framerate
        // R12.7: Clamp framecount to gridx * gridy when grid capacity insufficient
        let gridCapacity = max(1, gridx) * max(1, gridy)
        self.gridx = max(1, gridx)
        self.gridy = max(1, gridy)
        if framecount > gridCapacity {
            self.framecount = gridCapacity
        } else {
            self.framecount = max(1, framecount)
        }
        self.loop = loop
        self.animationMode = animationMode
        self.sequenceMultiplier = sequenceMultiplier
    }

    /// Whether this spritesheet has actual animation (more than 1 frame).
    public var hasAnimation: Bool {
        framecount > 1
    }
}
