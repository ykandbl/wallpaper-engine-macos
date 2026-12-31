//
//  WEParticleInitializerParser.swift
//  Wallpaper Engine for macOS
//
//  Parses raw WEParticleInitializer (loose dictionary) into strongly-typed
//  LoadedInitializer enum cases.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 5.1, 5.5, 5.6, 5.7, 5.8, 5.9
//

import Foundation
import simd

// MARK: - LoadedInitializer

public enum LoadedInitializer: Equatable, Sendable {
    case lifetimeRandom(min: Float, max: Float)
    case sizeRandom(min: Float, max: Float, exponent: Float)
    case velocityRandom(min: SIMD3<Float>, max: SIMD3<Float>)
    case colorList([SIMD3<Float>])
    case colorRandom(min: SIMD3<Float>, max: SIMD3<Float>)  // normalized 0-1
    case rotationRandom(min: SIMD3<Float>, max: SIMD3<Float>)
    case angularVelocityRandom(min: SIMD3<Float>, max: SIMD3<Float>)
    case alphaRandom(min: Float, max: Float)
    case turbulentVelocityRandom(TurbulentVelocityConfig)
    case mapSequenceAroundControlPoint(MapSequenceAroundControlPointConfig)
}

/// Configuration for mapsequencearoundcontrolpoint initializer.
/// Distributes particles in a circular pattern around a control point.
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
/// createMapSequenceAroundControlPointInitializer.
public struct MapSequenceAroundControlPointConfig: Equatable, Sendable {
    public var controlPoint: Int
    public var count: Int
    public var speedMin: SIMD3<Float>
    public var speedMax: SIMD3<Float>

    public init(controlPoint: Int = 0, count: Int = 5, speedMin: SIMD3<Float> = .zero, speedMax: SIMD3<Float> = .zero) {
        self.controlPoint = controlPoint
        self.count = count
        self.speedMin = speedMin
        self.speedMax = speedMax
    }
}

/// Configuration for turbulentvelocityrandom — adds noise-driven velocity
/// perturbation that gives organic motion (e.g. cherry blossom drift).
public struct TurbulentVelocityConfig: Equatable, Sendable {
    public var speedMin: Float
    public var speedMax: Float
    public var offset: Float        // tilt around right axis (radians)
    public var scale: Float         // 0 = full random direction, 2 = aligned with forward
    public var forward: SIMD3<Float>
    public var right: SIMD3<Float>
    public var timeScale: Float     // shifts noise field over time
    public var phaseMin: Float
    public var phaseMax: Float

    public init(
        speedMin: Float = 0,
        speedMax: Float = 0,
        offset: Float = 0,
        scale: Float = 2,            // default: no direction clamping
        forward: SIMD3<Float> = SIMD3<Float>(0, 1, 0),
        right: SIMD3<Float> = SIMD3<Float>(1, 0, 0),
        timeScale: Float = 0,
        phaseMin: Float = 0,
        phaseMax: Float = 0
    ) {
        self.speedMin = speedMin
        self.speedMax = speedMax
        self.offset = offset
        self.scale = scale
        self.forward = forward
        self.right = right
        self.timeScale = timeScale
        self.phaseMin = phaseMin
        self.phaseMax = phaseMax
    }
}

// MARK: - Parser

public enum WEParticleInitializerParser {

    /// Parse a list of raw initializers into typed LoadedInitializer values.
    /// Unrecognized initializer names are skipped with a warning log.
    /// Returns a tuple: (parsed initializers, hasLifetimeRandom flag).
    public static func parse(_ initializers: [WEParticleInitializer]) -> (result: [LoadedInitializer], hasLifetimeRandom: Bool) {
        var result: [LoadedInitializer] = []
        var hasLifetimeRandom = false

        for initializer in initializers {
            if let loaded = parseSingle(initializer) {
                if case .lifetimeRandom = loaded {
                    hasLifetimeRandom = true
                }
                result.append(loaded)
            }
        }

        // R5.5: Log warning when no lifetimeRandom present
        if !hasLifetimeRandom {
            print("[WEParticleInitializerParser] Warning: No lifetimeRandom initializer found, particles will use default lifetime=1.0s")
        }

        return (result, hasLifetimeRandom)
    }

    private static func parseSingle(_ initializer: WEParticleInitializer) -> LoadedInitializer? {
        let name = initializer.name.lowercased()
        let props = initializer.properties

        switch name {
        case "lifetimerandom":
            let min = extractFloat(props, key: "min") ?? 1.0
            let max = extractFloat(props, key: "max") ?? 1.0
            return .lifetimeRandom(min: min, max: max)

        case "sizerandom":
            // Mirrors CParticle.cpp:746-764 createSizeRandomInitializer.
            let min = extractFloat(props, key: "min") ?? 32.0
            let max = extractFloat(props, key: "max") ?? 32.0
            let exponent = extractFloat(props, key: "exponent") ?? 1.0
            return .sizeRandom(min: min, max: max, exponent: exponent)

        case "velocityrandom":
            let min = extractVec3(props, key: "min") ?? .zero
            let max = extractVec3(props, key: "max") ?? .zero
            return .velocityRandom(min: min, max: max)

        case "colorlist":
            // Unlike colorrandom, these are normalized triples. Draw a whole
            // swatch at spawn instead of sampling RGB channels independently.
            guard case .array(let values) = props["colors"] else { return nil }
            let colors = values.compactMap { WEParticleValueExtractor.vec3Value(from: $0) }
                .filter { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
            return colors.isEmpty ? nil : .colorList(colors)

        case "colorrandom":
            // R5.1: colorRandom min/max are in 0-255 range, normalize to 0-1
            let minRaw = extractVec3(props, key: "min") ?? SIMD3<Float>(255, 255, 255)
            let maxRaw = extractVec3(props, key: "max") ?? SIMD3<Float>(255, 255, 255)
            return .colorRandom(min: minRaw / 255.0, max: maxRaw / 255.0)

        case "rotationrandom":
            let min = extractVec3(props, key: "min") ?? .zero
            let max = extractVec3(props, key: "max") ?? .zero
            return .rotationRandom(min: min, max: max)

        case "angularvelocityrandom":
            let min = extractVec3(props, key: "min") ?? .zero
            let max = extractVec3(props, key: "max") ?? .zero
            return .angularVelocityRandom(min: min, max: max)

        case "alpharandom":
            let min = extractFloat(props, key: "min") ?? 1.0
            let max = extractFloat(props, key: "max") ?? 1.0
            return .alphaRandom(min: min, max: max)

        case "turbulentvelocityrandom":
            return .turbulentVelocityRandom(parseTurbulentVelocity(props))

        case "mapsequencearoundcontrolpoint":
            // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
            // createMapSequenceAroundControlPointInitializer.
            let controlPoint = extractInt(props, key: "controlpoint") ?? 0
            let count = extractInt(props, key: "count") ?? 5
            let speedMin = extractVec3(props, key: "speedmin") ?? .zero
            let speedMax = extractVec3(props, key: "speedmax") ?? .zero
            return .mapSequenceAroundControlPoint(MapSequenceAroundControlPointConfig(
                controlPoint: controlPoint,
                count: count,
                speedMin: speedMin,
                speedMax: speedMax
            ))

        default:
            // R5.9: Skip unrecognized initializer names with warning
            print("[WEParticleInitializerParser] Warning: Unrecognized initializer '\(initializer.name)', skipping")
            return nil
        }
    }

    // MARK: - Extraction Helpers

    private static func extractFloat(_ props: [String: WESceneSettingValue], key: String) -> Float? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.floatValue(from: val)
    }

    private static func extractInt(_ props: [String: WESceneSettingValue], key: String) -> Int? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.intValue(from: val)
    }

    private static func extractVec3(_ props: [String: WESceneSettingValue], key: String) -> SIMD3<Float>? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.vec3Value(from: val)
    }

    private static func parseTurbulentVelocity(_ props: [String: WESceneSettingValue]) -> TurbulentVelocityConfig {
        return TurbulentVelocityConfig(
            speedMin: extractFloat(props, key: "speedmin") ?? 0,
            speedMax: extractFloat(props, key: "speedmax") ?? 0,
            offset: extractFloat(props, key: "offset") ?? 0,
            scale: extractFloat(props, key: "scale") ?? 2,
            forward: extractVec3(props, key: "forward") ?? SIMD3<Float>(0, 1, 0),
            right: extractVec3(props, key: "right") ?? SIMD3<Float>(1, 0, 0),
            timeScale: extractFloat(props, key: "timescale") ?? 0,
            phaseMin: extractFloat(props, key: "phasemin") ?? 0,
            phaseMax: extractFloat(props, key: "phasemax") ?? 0
        )
    }
}
