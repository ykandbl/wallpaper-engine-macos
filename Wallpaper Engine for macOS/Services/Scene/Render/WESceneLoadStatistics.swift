//
//  WESceneLoadStatistics.swift
//  Wallpaper Engine for macOS
//
//  Tracks loading statistics for a scene: object counts, effect counts,
//  shader compilation stats, and total load duration. Logged at info
//  level after scene loading completes.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 12.4
//

import Foundation

public struct WESceneLoadStatistics: Equatable, Sendable {
    public var totalObjects: Int = 0
    public var successfulObjects: Int = 0
    public var totalEffects: Int = 0
    public var successfulEffects: Int = 0
    public var totalShaderCompilations: Int = 0
    public var shaderCacheHits: Int = 0
    public var loadDuration: TimeInterval = 0

    public var failedObjects: Int { totalObjects - successfulObjects }
    public var failedEffects: Int { totalEffects - successfulEffects }
    public var compiledShaders: Int { totalShaderCompilations - shaderCacheHits }

    public init() {}

    /// Formatted summary string for logging.
    public var summary: String {
        let effectStr = totalEffects > 0 ? ", \(successfulEffects)/\(totalEffects) effects" : ""
        let cacheStr = totalShaderCompilations > 0 ? ", \(totalShaderCompilations) shaders (\(shaderCacheHits) cache hits)" : ""
        let timeStr = String(format: "%.1fs", loadDuration)
        return "Loaded: \(successfulObjects)/\(totalObjects) objects\(effectStr)\(cacheStr), \(timeStr)"
    }
}
