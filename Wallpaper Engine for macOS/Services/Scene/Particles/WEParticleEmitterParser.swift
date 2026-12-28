//
//  WEParticleEmitterParser.swift
//  Wallpaper Engine for macOS
//
//  Parses raw WEParticleEmitter (loose dictionary) into strongly-typed
//  LoadedEmitter enum cases for hot-path simulation without dictionary lookups.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7
//

import Foundation
import simd

// MARK: - LoadedEmitter

public enum LoadedEmitter: Equatable, Sendable {
    case boxRandom(BoxRandomConfig)
    case sphereRandom(SphereRandomConfig)
}

// MARK: - BoxRandomConfig

public struct BoxRandomConfig: Equatable, Sendable {
    public var origin: SIMD3<Float>
    /// Per-axis multiplier applied to randomPos (linux ref: emitter.directions, with Y flipped).
    public var directions: SIMD3<Float>
    public var distancemin: SIMD3<Float>
    public var distancemax: SIMD3<Float>
    public var rate: Float
    public var speedmin: Float
    public var speedmax: Float
    public var instantaneous: Bool
    public var instantaneousCount: Int
    public var sign: SIMD3<Int32>
    public var delay: Float
    public var duration: Float
    public var flags: UInt32  // bit 1 = limitOnePerFrame, bit 2 = randomPeriodicEmission (box only)
    /// ControlPoint index for spawn origin offset (-1 = use fallback logic).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:401-407.
    public var controlPoint: Int

    public init(
        origin: SIMD3<Float> = .zero,
        directions: SIMD3<Float> = SIMD3<Float>(1, -1, 0),  // Y already flipped
        distancemin: SIMD3<Float> = .zero,
        distancemax: SIMD3<Float> = SIMD3<Float>(256, 256, 0),
        rate: Float = 10,
        speedmin: Float = 0,
        speedmax: Float = 0,
        instantaneous: Bool = false,
        instantaneousCount: Int = 0,
        sign: SIMD3<Int32> = .zero,
        delay: Float = 0,
        duration: Float = 0,
        flags: UInt32 = 0,
        controlPoint: Int = -1
    ) {
        self.origin = origin
        self.directions = directions
        self.distancemin = distancemin
        self.distancemax = distancemax
        self.rate = rate
        self.speedmin = speedmin
        self.speedmax = speedmax
        self.instantaneous = instantaneous
        self.instantaneousCount = instantaneousCount
        self.sign = sign
        self.delay = delay
        self.duration = duration
        self.flags = flags
        self.controlPoint = controlPoint
    }
}

// MARK: - SphereRandomConfig

public struct SphereRandomConfig: Equatable, Sendable {
    public var origin: SIMD3<Float>
    /// Per-axis scale applied to the random ellipsoid position (linux ref: emitter.directions).
    public var directions: SIMD3<Float>
    /// Distance bounds (vec3 in JSON, but linux ref uses only .x for radius in both 2D/3D modes).
    public var distancemin: SIMD3<Float>
    public var distancemax: SIMD3<Float>
    public var rate: Float
    public var speedmin: Float
    public var speedmax: Float
    public var instantaneous: Bool
    public var instantaneousCount: Int
    /// Per-axis sign forcing (1 = positive only, -1 = negative only, 0 = both).
    public var sign: SIMD3<Int32>
    public var delay: Float
    public var duration: Float
    public var flags: UInt32  // bit 1 = limitOnePerFrame
    /// ControlPoint index for spawn origin offset (-1 = use fallback logic).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:401-407.
    public var controlPoint: Int

    public init(
        origin: SIMD3<Float> = .zero,
        directions: SIMD3<Float> = SIMD3<Float>(1, 1, 0),
        distancemin: SIMD3<Float> = .zero,
        distancemax: SIMD3<Float> = SIMD3<Float>(256, 256, 0),
        rate: Float = 10,
        speedmin: Float = 0,
        speedmax: Float = 0,
        instantaneous: Bool = false,
        instantaneousCount: Int = 0,
        sign: SIMD3<Int32> = .zero,
        delay: Float = 0,
        duration: Float = 0,
        flags: UInt32 = 0,
        controlPoint: Int = -1
    ) {
        self.origin = origin
        self.directions = directions
        self.distancemin = distancemin
        self.distancemax = distancemax
        self.rate = rate
        self.speedmin = speedmin
        self.speedmax = speedmax
        self.instantaneous = instantaneous
        self.instantaneousCount = instantaneousCount
        self.sign = sign
        self.delay = delay
        self.duration = duration
        self.flags = flags
        self.controlPoint = controlPoint
    }
}

// MARK: - Parser

public enum WEParticleEmitterParser {

    /// Parse a list of raw emitters into typed LoadedEmitter values.
    /// Unrecognized emitter names are skipped with a warning log.
    public static func parse(_ emitters: [WEParticleEmitter]) -> [LoadedEmitter] {
        var result: [LoadedEmitter] = []
        for emitter in emitters {
            if let loaded = parseSingle(emitter) {
                result.append(loaded)
            }
        }
        return result
    }

    private static func parseSingle(_ emitter: WEParticleEmitter) -> LoadedEmitter? {
        let name = emitter.name.lowercased()
        let props = emitter.properties

        switch name {
        case "boxrandom":
            return .boxRandom(parseBoxRandom(props))
        case "sphererandom":
            return .sphereRandom(parseSphereRandom(props))
        default:
            // R3.4: Skip unrecognized emitter names
            return nil
        }
    }

    private static func parseBoxRandom(_ props: [String: WESceneSettingValue]) -> BoxRandomConfig {
        // No Y flips: WE convention is Y-up.
        let origin = extractVec3(props, key: "origin") ?? .zero
        let directions = extractVec3(props, key: "directions") ?? SIMD3<Float>(1, 1, 0)
        var distancemin = extractVec3(props, key: "distancemin") ?? .zero
        let distancemax = extractVec3(props, key: "distancemax") ?? SIMD3<Float>(256, 256, 0)

        // R3.7: Clamp distancemin to distancemax when inverted
        for i in 0..<3 {
            if distancemin[i] > distancemax[i] {
                distancemin[i] = distancemax[i]
            }
        }

        let rate = extractFloat(props, key: "rate") ?? 10
        let speedmin = extractFloat(props, key: "speedmin") ?? 0
        let speedmax = extractFloat(props, key: "speedmax") ?? 0
        let rawInstantaneousCount = max(0, props["instantaneous"].flatMap(WEParticleValueExtractor.intValue) ?? 0)
        let instantaneous = (extractBool(props, key: "instantaneous") ?? false) || rawInstantaneousCount > 0
        let sign = parseSign(props)
        let delay = extractFloat(props, key: "delay") ?? 0
        let duration = extractFloat(props, key: "duration") ?? 0
        let flags = UInt32(extractFloat(props, key: "flags") ?? 0)

        return BoxRandomConfig(
            origin: origin,
            directions: directions,
            distancemin: distancemin,
            distancemax: distancemax,
            rate: rate,
            speedmin: speedmin,
            speedmax: speedmax,
            instantaneous: instantaneous,
            instantaneousCount: rawInstantaneousCount,
            sign: sign,
            delay: delay,
            duration: duration,
            flags: flags,
            controlPoint: Int(extractFloat(props, key: "controlpoint") ?? -1)
        )
    }

    private static func parseSphereRandom(_ props: [String: WESceneSettingValue]) -> SphereRandomConfig {
        // Note: emitter.origin is in WE relative coords. We do NOT flip Y because
        // WE convention for particles is Y-down (matches scene object origins) and
        // our system origin already uses h/2 - y conversion. Adding emitter.origin
        // directly preserves the Y-down semantics: positive Y = down on screen.
        let origin = extractVec3(props, key: "origin") ?? .zero
        let directions = extractVec3(props, key: "directions") ?? SIMD3<Float>(1, 1, 0)
        var distancemin = extractVec3(props, key: "distancemin") ?? .zero
        let distancemax = extractVec3(props, key: "distancemax") ?? SIMD3<Float>(256, 256, 0)

        // R3.7: Clamp distancemin to distancemax when inverted (per axis)
        for i in 0..<3 {
            if distancemin[i] > distancemax[i] {
                distancemin[i] = distancemax[i]
            }
        }

        let rate = extractFloat(props, key: "rate") ?? 10
        let speedmin = extractFloat(props, key: "speedmin") ?? 0
        let speedmax = extractFloat(props, key: "speedmax") ?? 0
        let rawInstantaneousCount = max(0, props["instantaneous"].flatMap(WEParticleValueExtractor.intValue) ?? 0)
        let instantaneous = (extractBool(props, key: "instantaneous") ?? false) || rawInstantaneousCount > 0
        let sign = parseSign(props)
        let delay = extractFloat(props, key: "delay") ?? 0
        let duration = extractFloat(props, key: "duration") ?? 0
        let flags = UInt32(extractFloat(props, key: "flags") ?? 0)

        return SphereRandomConfig(
            origin: origin,
            directions: directions,
            distancemin: distancemin,
            distancemax: distancemax,
            rate: rate,
            speedmin: speedmin,
            speedmax: speedmax,
            instantaneous: instantaneous,
            instantaneousCount: rawInstantaneousCount,
            sign: sign,
            delay: delay,
            duration: duration,
            flags: flags,
            controlPoint: Int(extractFloat(props, key: "controlpoint") ?? -1)
        )
    }

    /// Parse the `sign` field (per-axis sign forcing).
    private static func parseSign(_ props: [String: WESceneSettingValue]) -> SIMD3<Int32> {
        guard let val = props["sign"] else { return .zero }
        if case .array(let arr) = val, arr.count >= 3 {
            return SIMD3<Int32>(
                Int32(WEParticleValueExtractor.intValue(from: arr[0]) ?? 0),
                Int32(WEParticleValueExtractor.intValue(from: arr[1]) ?? 0),
                Int32(WEParticleValueExtractor.intValue(from: arr[2]) ?? 0)
            )
        }
        return .zero
    }

    // MARK: - Extraction Helpers

    private static func extractFloat(_ props: [String: WESceneSettingValue], key: String) -> Float? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.floatValue(from: val)
    }

    private static func extractVec3(_ props: [String: WESceneSettingValue], key: String) -> SIMD3<Float>? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.vec3Value(from: val)
    }

    private static func extractBool(_ props: [String: WESceneSettingValue], key: String) -> Bool? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.boolValue(from: val)
    }
}
