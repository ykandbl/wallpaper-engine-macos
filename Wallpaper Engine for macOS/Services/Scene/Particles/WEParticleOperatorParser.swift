//
//  WEParticleOperatorParser.swift
//  Wallpaper Engine for macOS
//
//  Parses raw WEParticleOperator (loose dictionary) into strongly-typed
//  LoadedOperator enum cases.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 6.1, 6.2, 6.12
//

import Foundation
import simd

// MARK: - LoadedOperator

public enum LoadedOperator: Equatable, Sendable {
    case movement(MovementConfig)
    case turbulence(TurbulenceConfig)
    case alphaFade(fadeInTime: Float, fadeOutTime: Float)
    case sizeChange(startSize: Float, endSize: Float, startTime: Float, endTime: Float)
    case colorChange(startColor: SIMD3<Float>, endColor: SIMD3<Float>, startTime: Float, endTime: Float)
    case angularMovement(drag: Float, force: SIMD3<Float>)
    case oscillateAlpha(freqMin: Float, freqMax: Float, scaleMin: Float, scaleMax: Float, phaseMin: Float, phaseMax: Float)
    case oscillateSize(freqMin: Float, freqMax: Float, scaleMin: Float, scaleMax: Float, phaseMin: Float, phaseMax: Float)
    case oscillatePosition(freqMin: Float, freqMax: Float, scaleMin: Float, scaleMax: Float, phaseMin: Float, phaseMax: Float, mask: SIMD3<Float>)
    case controlPointAttract(ControlPointAttractConfig)
    case vortex(VortexConfig)
    case remapValue(RemapValueConfig)
}

/// Spatial frequency and elapsed-time rate of the flow field. Speed and
/// phase are sampled once per particle, not once per rendered frame.
public struct TurbulenceConfig: Equatable, Sendable {
    let scale: Float
    let timeScale: Float
    let speed: ClosedRange<Float>
    let phase: ClosedRange<Float>
    let mask: SIMD3<Float>
}

// MARK: - RemapValueConfig

/// Configuration for `remapvalue` operator. The operator overwrites the
/// particle's velocity per-axis with a value sampled from a transform
/// function (here: simplex noise) and remapped to a per-axis output
/// range. JSON example from
/// `3563908623/particles/presets/rain_screen_fast_4k.json`:
///
/// ```json
/// {
///   "id": 11, "name": "remapvalue", "operation": "remap",
///   "output": "velocity",
///   "outputrangemax": "200 -2400 1",
///   "outputrangemin": "-200 -400 0",
///   "transformfunction": "simplexnoise",
///   "transforminputscale": 10
/// }
/// ```
///
/// Both `linux-wallpaperengine-ref` and `kde-wallpaper-plugin-ref` lack
/// any implementation of this operator (`grep remapvalue` is 0-hit in
/// both repos), so the semantic is reverse-engineered from the field
/// names + the resulting visual on the reference wallpaper:
/// rain_screen_fast water droplets in WPE PC version fall on slightly
/// curved trajectories rather than dead-straight gravity lines.
///
/// Inferred semantic (Phase 1, only `output == "velocity"` +
/// `transformfunction == "simplexnoise"` supported — other branches log
/// a deferred warning and short-circuit without modifying velocity):
/// - sample 3D simplex noise at `(particle.position * 1/inputScale, age)`
/// - per-axis: `velocity.axis = lerp(rangeMin.axis, rangeMax.axis, n)`
///   where `n ∈ [0, 1]` from `(noise + 1) / 2`
/// - **replace** velocity (not additive) — matches WPE behaviour where
///   gravity acceleration accumulates on top in the next frame's
///   movement operator
public struct RemapValueConfig: Equatable, Sendable {
    public var output: String           // currently must be "velocity"
    public var transformFunction: String // currently must be "simplexnoise"
    public var inputScale: Float        // 1 / inputScale = world-space wavelength of the noise field
    public var outputRangeMin: SIMD3<Float>
    public var outputRangeMax: SIMD3<Float>

    public init(
        output: String = "velocity",
        transformFunction: String = "simplexnoise",
        inputScale: Float = 1,
        outputRangeMin: SIMD3<Float> = .zero,
        outputRangeMax: SIMD3<Float> = .zero
    ) {
        self.output = output
        self.transformFunction = transformFunction
        self.inputScale = inputScale
        self.outputRangeMin = outputRangeMin
        self.outputRangeMax = outputRangeMax
    }
}

// MARK: - ControlPointAttractConfig

/// Configuration for controlpointattract operator.
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
/// createControlPointAttractOperator.
public struct ControlPointAttractConfig: Equatable, Sendable {
    public var controlPoint: Int
    public var origin: SIMD3<Float>
    public var scale: Float
    public var threshold: Float  // halved from JSON value

    public init(controlPoint: Int = 0, origin: SIMD3<Float> = .zero, scale: Float = 1.0, threshold: Float = 100.0) {
        self.controlPoint = controlPoint
        self.origin = origin
        self.scale = scale
        self.threshold = threshold
    }
}

// MARK: - VortexConfig

/// Configuration for vortex operator.
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
/// createVortexOperator.
public struct VortexConfig: Equatable, Sendable {
    public var controlPoint: Int
    public var flags: UInt32
    public var axis: SIMD3<Float>
    public var offset: SIMD3<Float>
    public var distanceInner: Float
    public var distanceOuter: Float
    public var speedInner: Float
    public var speedOuter: Float

    public init(
        controlPoint: Int = 0,
        flags: UInt32 = 0,
        axis: SIMD3<Float> = SIMD3<Float>(0, 0, 1),
        offset: SIMD3<Float> = .zero,
        distanceInner: Float = 0,
        distanceOuter: Float = 50,
        speedInner: Float = 300,
        speedOuter: Float = 0
    ) {
        self.controlPoint = controlPoint
        self.flags = flags
        self.axis = axis
        self.offset = offset
        self.distanceInner = distanceInner
        self.distanceOuter = distanceOuter
        self.speedInner = speedInner
        self.speedOuter = speedOuter
    }
}

// MARK: - MovementConfig

public struct MovementConfig: Equatable, Sendable {
    public var drag: Float       // 1/sec, default 0
    public var gravity: SIMD3<Float> // pixels/sec², default zero

    public init(drag: Float = 0, gravity: SIMD3<Float> = .zero) {
        self.drag = drag
        self.gravity = gravity
    }
}

// MARK: - Parser

public enum WEParticleOperatorParser {

    /// Parse a list of raw operators into typed LoadedOperator values.
    /// The loader reports skipped operators without passing authored strings
    /// (which could contain arbitrary paths or private text) to diagnostics.
    public static func parse(
        _ operators: [WEParticleOperator],
        onUnsupported: () -> Void = {}
    ) -> [LoadedOperator] {
        var result: [LoadedOperator] = []
        for op in operators {
            if let loaded = parseSingle(op) {
                result.append(loaded)
            } else {
                onUnsupported()
            }
        }
        return result
    }

    private static func parseSingle(_ op: WEParticleOperator) -> LoadedOperator? {
        let name = op.name.lowercased()
        let props = op.properties

        switch name {
        case "turbulence":
            // Missing settings use defaults; invalid numeric input must not
            // reach the noise lattice's float-to-integer conversions.
            func number(_ key: String, _ fallback: Float) -> Float {
                guard props[key] != nil else { return fallback }
                return extractFloat(props, key: key) ?? .nan
            }
            let scale = number("scale", 0.01)
            let timeScale = number("timescale", 1)
            let lo = number("speedmin", 0)
            let hi = number("speedmax", lo)
            let a = number("phasemin", 0)
            let b = number("phasemax", a)
            let mask = props["mask"] == nil ? SIMD3<Float>(repeating: 1) : extractVec3(props, key: "mask")
            guard let mask, [scale, timeScale, lo, hi, hi - lo, a, b, b - a,
                             mask.x, mask.y, mask.z].allSatisfy({ $0.isFinite }) else { return nil }
            return .turbulence(TurbulenceConfig(
                scale: scale, timeScale: timeScale, speed: min(lo, hi)...max(lo, hi),
                phase: min(a, b)...max(a, b), mask: mask
            ))

        case "movement":
            let drag = extractFloat(props, key: "drag") ?? 0
            let gravity = extractVec3(props, key: "gravity") ?? .zero
            return .movement(MovementConfig(drag: drag, gravity: gravity))

        case "alphafade":
            let fadeInTime = extractFloat(props, key: "fadeintime") ?? 0
            let fadeOutTime = extractFloat(props, key: "fadeouttime") ?? 0
            return .alphaFade(fadeInTime: fadeInTime, fadeOutTime: fadeOutTime)

        case "sizechange":
            let startSize = extractFloat(props, key: "startvalue") ?? 1
            let endSize = extractFloat(props, key: "endvalue") ?? 0
            let startTime = extractFloat(props, key: "starttime") ?? 0
            let endTime = extractFloat(props, key: "endtime") ?? 1
            return .sizeChange(startSize: startSize, endSize: endSize, startTime: startTime, endTime: endTime)

        case "colorchange":
            // colorChange startColor/endColor are in 0-255 range, normalize to 0-1
            let startColorRaw = extractVec3(props, key: "startcolor") ?? SIMD3<Float>(255, 255, 255)
            let endColorRaw = extractVec3(props, key: "endcolor") ?? SIMD3<Float>(255, 255, 255)
            let startTime = extractFloat(props, key: "starttime") ?? 0
            let endTime = extractFloat(props, key: "endtime") ?? 1
            return .colorChange(
                startColor: startColorRaw / 255.0,
                endColor: endColorRaw / 255.0,
                startTime: startTime,
                endTime: endTime
            )

        case "angularmovement":
            // Mirrors CParticle.cpp:1071-1119 createAngularMovementOperator.
            let drag = extractFloat(props, key: "drag") ?? 0
            let force = extractVec3(props, key: "force") ?? .zero
            return .angularMovement(drag: drag, force: force)

        case "oscillatealpha":
            // Mirrors CParticle.cpp:1512-1554 createOscillateAlphaOperator.
            // Ref uses frequencymin/max, scalemin/max (= multiplier range), phasemin/max.
            // Legacy single-value fields map to min=max for backward compat.
            let freqMin = extractFloat(props, key: "frequencymin") ?? extractFloat(props, key: "frequency") ?? 1
            let freqMax = extractFloat(props, key: "frequencymax") ?? freqMin
            let scaleMin = extractFloat(props, key: "scalemin") ?? extractFloat(props, key: "min") ?? 0
            let scaleMax = extractFloat(props, key: "scalemax") ?? extractFloat(props, key: "max") ?? 1
            let phaseMin = extractFloat(props, key: "phasemin") ?? extractFloat(props, key: "phase") ?? 0
            let phaseMax = extractFloat(props, key: "phasemax") ?? phaseMin
            return .oscillateAlpha(freqMin: freqMin, freqMax: freqMax, scaleMin: scaleMin, scaleMax: scaleMax, phaseMin: phaseMin, phaseMax: phaseMax)

        case "oscillatesize":
            // Mirrors CParticle.cpp:1555-1597 createOscillateSizeOperator.
            let freqMin = extractFloat(props, key: "frequencymin") ?? extractFloat(props, key: "frequency") ?? 1
            let freqMax = extractFloat(props, key: "frequencymax") ?? freqMin
            let scaleMin = extractFloat(props, key: "scalemin") ?? extractFloat(props, key: "min") ?? 0
            let scaleMax = extractFloat(props, key: "scalemax") ?? extractFloat(props, key: "max") ?? 1
            let phaseMin = extractFloat(props, key: "phasemin") ?? extractFloat(props, key: "phase") ?? 0
            let phaseMax = extractFloat(props, key: "phasemax") ?? phaseMin
            return .oscillateSize(freqMin: freqMin, freqMax: freqMax, scaleMin: scaleMin, scaleMax: scaleMax, phaseMin: phaseMin, phaseMax: phaseMax)

        case "oscillateposition":
            // Mirrors CParticle.cpp:1598-1654 createOscillatePositionOperator.
            let freqMin = extractFloat(props, key: "frequencymin") ?? extractFloat(props, key: "frequency") ?? 1
            let freqMax = extractFloat(props, key: "frequencymax") ?? freqMin
            let scaleMin = extractFloat(props, key: "scalemin") ?? extractFloat(props, key: "amplitude") ?? 0
            let scaleMax = extractFloat(props, key: "scalemax") ?? scaleMin
            let phaseMin = extractFloat(props, key: "phasemin") ?? extractFloat(props, key: "phase") ?? 0
            let phaseMax = extractFloat(props, key: "phasemax") ?? phaseMin
            let mask = extractVec3(props, key: "mask") ?? SIMD3<Float>(1, 1, 1)
            return .oscillatePosition(freqMin: freqMin, freqMax: freqMax, scaleMin: scaleMin, scaleMax: scaleMax, phaseMin: phaseMin, phaseMax: phaseMax, mask: mask)

        case "controlpointattract":
            // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
            // createControlPointAttractOperator.
            let controlPoint = extractInt(props, key: "controlpoint") ?? 0
            let origin = extractVec3(props, key: "origin") ?? .zero
            let scale = extractFloat(props, key: "scale") ?? 1.0
            let rawThreshold = extractFloat(props, key: "threshold") ?? 200.0
            // Ref halves the threshold: threshold = configThreshold / 2.0
            return .controlPointAttract(ControlPointAttractConfig(
                controlPoint: controlPoint,
                origin: origin,
                scale: scale,
                threshold: rawThreshold / 2.0
            ))

        case "vortex":
            // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
            // createVortexOperator.
            let controlPoint = extractInt(props, key: "controlpoint") ?? 0
            let flags = UInt32(extractInt(props, key: "flags") ?? 0)
            let axis = extractVec3(props, key: "axis") ?? SIMD3<Float>(0, 0, 1)
            let offset = extractVec3(props, key: "offset") ?? .zero
            let distanceInner = extractFloat(props, key: "distanceinner") ?? 0
            let distanceOuter = extractFloat(props, key: "distanceouter") ?? 50
            let speedInner = extractFloat(props, key: "speedinner") ?? 300
            let speedOuter = extractFloat(props, key: "speedouter") ?? 0
            return .vortex(VortexConfig(
                controlPoint: controlPoint,
                flags: flags,
                axis: axis,
                offset: offset,
                distanceInner: distanceInner,
                distanceOuter: distanceOuter,
                speedInner: speedInner,
                speedOuter: speedOuter
            ))

        case "remapvalue":
            // No ref implementation — see RemapValueConfig docstring for
            // the inferred semantic. Only `output=velocity` +
            // `transformfunction=simplexnoise` supported in Phase 1.
            let output = extractString(props, key: "output") ?? "velocity"
            let transformFunction = extractString(props, key: "transformfunction") ?? "simplexnoise"
            let inputScale = extractFloat(props, key: "transforminputscale") ?? 1
            let outMin = extractVec3(props, key: "outputrangemin") ?? .zero
            let outMax = extractVec3(props, key: "outputrangemax") ?? .zero
            return .remapValue(RemapValueConfig(
                output: output,
                transformFunction: transformFunction,
                inputScale: inputScale,
                outputRangeMin: outMin,
                outputRangeMax: outMax
            ))

        default:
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

    private static func extractString(_ props: [String: WESceneSettingValue], key: String) -> String? {
        guard let val = props[key] else { return nil }
        return WEParticleValueExtractor.stringValue(from: val)
    }
}
