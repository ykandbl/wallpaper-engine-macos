//
//  WEParticleChildDocument.swift
//  Wallpaper Engine for macOS
//
//  Reference to a child particle system declared inside the parent
//  `WEParticleDocument.children` array. The render layer treats every
//  child as an independent `WELoadedParticleSystem`; this struct only
//  carries the metadata needed to find + interpret the child JSON.
//
//  Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/
//      ObjectParser.cpp:958-1009 — `parseParticleChild` builds the
//      `ParticleChild` POD with `id`, `name`, `type` and an
//      `instanceoverride` block. Ref's render layer (CParticle) does
//      not consume `ParticleChild`; our load-side recursive loader is
//      original (see particle-children-and-spritetrail design.md
//      §"前置管线对账表").
//
//  `instanceoverride` is intentionally **not** part of CodingKeys for
//  this Phase 1 — see Requirement 1.6 (deferred). The
//  `Particle_Children_Loader` issues a one-shot `[ParticleChildrenDiag]`
//  info log when it observes the field via secondary JSON inspection.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  _Validates: Requirements 1.1, 1.2, 1.6, 1.7
//   (particle-children-and-spritetrail)._
//

import Foundation

public struct WEParticleChildDocument: Codable, Equatable, Sendable {

    /// Numeric child id from the parent's `children[i].id` field. Recorded
    /// only — the loader does not key off this value.
    public let id: Int

    /// Path of the referenced particle JSON, relative to the scene
    /// package root (e.g. `"particles/presets/rain_screen_static_4k.json"`).
    public let name: String

    public let type: String?

    public init(id: Int, name: String, type: String? = nil) {
        self.id = id
        self.name = name
        self.type = type
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        // `instanceoverride` is intentionally omitted (Requirement 1.6).
        // The loader handles its presence/absence via secondary JSON
        // inspection rather than exposing the deferred field here.
    }
}
