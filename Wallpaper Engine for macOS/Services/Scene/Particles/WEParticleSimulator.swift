//
//  WEParticleSimulator.swift
//  Wallpaper Engine for macOS
//
//  CPU-side particle simulation engine. Manages emission, initialization,
//  operator application, aging, and compaction. Zero per-frame allocation.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 4.1-4.8, 5.2-5.10, 6.3-6.11, 7.1-7.8, 10.7, 12.4
//

import Foundation
import simd
import os.log

// MARK: - ParticleControlPoint

/// Runtime control point for particle systems (max 8 per system).
/// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:171-191.
public struct ParticleControlPoint: Sendable {
    public var position: SIMD3<Float> = .zero
    public var offset: SIMD3<Float> = .zero
    public var linkMouse: Bool = false
    public var worldSpace: Bool = false

    public init() {}
}

// MARK: - Instance Overrides

/// Runtime user-adjustable multipliers applied to all particle systems.
/// Mirrors linux ref `instanceOverride` mechanism.
public struct WEParticleInstanceOverrides: Equatable, Sendable {
    /// Multiplier on authored particle alpha.
    public var alpha: Float = 1.0
    /// Multiplier on rate / active count cap (0.0 ... 2.0, default 1.0).
    public var count: Float = 1.0
    /// Multiplier on particle size (0.1 ... 4.0, default 1.0).
    public var size: Float = 1.0
    /// Multiplier on particle lifetime (0.1 ... 4.0, default 1.0).
    public var lifetime: Float = 1.0
    /// Multiplier on particle speed / velocity / gravity (0.1 ... 4.0, default 1.0).
    public var speed: Float = 1.0
    /// Multiplier on emitter time only.
    public var rate: Float = 1.0
    /// Multiplier applied after authored or overridden particle color.
    public var brightness: Float = 1.0
    /// Absolute normalized color from `instanceoverride.colorn` / `color`.
    public var color: SIMD3<Float>?

    public init(
        count: Float = 1.0,
        size: Float = 1.0,
        lifetime: Float = 1.0,
        speed: Float = 1.0,
        alpha: Float = 1.0,
        rate: Float = 1.0,
        brightness: Float = 1.0,
        color: SIMD3<Float>? = nil
    ) {
        self.alpha = alpha
        self.count = count
        self.size = size
        self.lifetime = lifetime
        self.speed = speed
        self.rate = rate
        self.brightness = brightness
        self.color = color
    }

    public static let identity = WEParticleInstanceOverrides()

    /// Combines a scene object's authored instance override with the app-level
    /// quality controls. Multipliers compose; authored absolute color remains
    /// local to its particle system.
    public func combined(with global: WEParticleInstanceOverrides) -> Self {
        Self(
            count: count * global.count,
            size: size * global.size,
            lifetime: lifetime * global.lifetime,
            speed: speed * global.speed,
            alpha: alpha * global.alpha,
            rate: rate * global.rate,
            brightness: brightness * global.brightness,
            color: color ?? global.color
        )
    }
}

// MARK: - Particle

public struct Particle: Sendable {
    public var position: SIMD3<Float> = .zero
    public var movementPosition: SIMD3<Float> = .zero  // for oscillatePosition
    public var velocity: SIMD3<Float> = .zero
    public var color: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    public var initialColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    public var alpha: Float = 1.0
    public var initialAlpha: Float = 1.0
    /// Default base size before any sizerandom initializer.
    /// Linux ref uses 20.0 (CParticle.cpp:519). Note: WE shader interprets size
    /// as half-width, so a "20" particle is ~40 pixels wide.
    public var size: Float = 20.0
    public var initialSize: Float = 20.0
    public var rotation: SIMD3<Float> = .zero
    public var angularVelocity: SIMD3<Float> = .zero
    public var age: Float = 0
    public var lifetime: Float = 1.0
    public var frame: Float = -1.0  // -1 = uninitialized (random-frame mode picks on first update)

    // Per-particle oscillator state (mirrors ref CParticle.h OscillatorState)
    public var oscillateAlphaState: OscillatorState = OscillatorState()
    public var oscillateSizeState: OscillatorState = OscillatorState()
    public var oscillatePositionState: OscillatorPositionState = OscillatorPositionState()
    // Travel with the particle when dead slots are compacted.
    fileprivate var turbulenceSample: SIMD2<Float> = .zero

    public init() {}
}

/// Per-particle oscillator state for oscillateAlpha/Size operators.
/// Mirrors ref CParticle.h OscillatorState struct.
public struct OscillatorState: Sendable {
    public var frequency: Float = 0
    public var scale: Float = 0
    public var phase: Float = 0
    public var base: Float = 0
    public var initialized: Bool = false

    public init() {}
}

/// Per-particle oscillator state for oscillatePosition (per-axis).
/// Mirrors ref CParticle.h OscillatorPositionState.
public struct OscillatorPositionState: Sendable {
    public var frequency: SIMD3<Float> = .zero
    public var scale: SIMD3<Float> = .zero
    public var phase: SIMD3<Float> = .zero
    public var initialized: Bool = false

    public init() {}
}

// MARK: - WEParticleSimulator

public final class WEParticleSimulator: @unchecked Sendable {

    // MARK: - Configuration

    public let maxCount: Int
    public let emitters: [LoadedEmitter]
    public let initializers: [LoadedInitializer]
    public let operators: [LoadedOperator]
    public let origin: SIMD3<Float>
    /// Object-level scale applied to local positions (emitter offsets, spawn radii).
    /// From WESceneObject.scale. Default (1,1,1).
    public let objectScale: SIMD3<Float>
    public let spritesheet: WESpritesheetMetadata?
    /// Particle root flags: bit 2 (value 4) means perspective/3D mode for sphere emitter.
    public let particleFlags: UInt32
    /// Rope geometry connects adjacent particles in emission order. Regular
    /// sprite systems retain O(1) swap compaction; rope systems opt into
    /// order-preserving compaction.
    public let preservesParticleOrder: Bool

    // MARK: - EventFollow state (particle-eventfollow-children C2)

    /// Parent **simulator** weak reference for eventfollow children.
    /// `nil` for non-eventfollow systems (parents, static / nil children,
    /// L4 fallback children). Set by `Particle_EventFollow_Linker` at
    /// scene-load end. Read each frame in `runEventFollowEmits` (C3) to
    /// resolve the parent's particle positions.
    ///
    /// Type is `WEParticleSimulator?` rather than
    /// `WELoadedParticleSystem?` so this struct stays Metal-free for
    /// the SPM test target. The Linker has access to both — it stores
    /// the simulator ref here and the system ref on
    /// `WELoadedParticleSystem.eventFollow` (which lives outside SPM).
    /// _Validates: Requirements 1.1, 1.5, 9.2_
    public weak var eventFollowParentSystem: WEParticleSimulator?

    /// Per-parent-particle emit accumulator (seconds), child-side state.
    /// Capacity = `parent.maxCount` after linker allocation; nil for
    /// non-eventfollow systems. Each entry advances by `dt` per frame
    /// and triggers a child emit when crossing `1 / child_rate`.
    /// _Validates: Requirements 3.1, 3.2, 3.4_
    public var eventFollowAccumulator: [Float]?

    /// Per-parent-particle generation snapshot, child-side state. The
    /// child compares this against the parent's `particleSpawnGeneration`
    /// each frame to detect slot reuse and reset the accumulator. Same
    /// capacity as `eventFollowAccumulator`.
    /// _Validates: Requirements 3.3, 5.2_
    public var eventFollowLastSeenGeneration: [UInt32]?

    /// Per-particle spawn generation counter, parent-side state. Allocated
    /// by the linker only when at least one eventfollow child references
    /// this system as a parent (lazy — no allocation otherwise). Each
    /// emit path increments the slot's counter via `&+=` (wrap-safe).
    /// Children read this to detect parent slot reuse.
    /// _Validates: Requirements 3.3, 5.2_
    public var particleSpawnGeneration: [UInt32]?

    /// Spike-clamp warning cooldown timer (seconds). Decrements by `dt`
    /// each frame; emits one `[EventFollowDiag]` warning per second per
    /// system when the per-parent emit step exceeds the spike bound.
    /// _Validates: Requirements 3.5, 12.4_
    public var eventFollowSpikeWarnCooldown: Float = 0

    public var eventFollowHeartbeatCooldown: Float = 0

    // MARK: - EventSpawn state

    /// Parent simulator weak reference for `type == "eventspawn"` children.
    /// When non-nil, the child suppresses continuous self-emission and instead
    /// emits its burst at each newly spawned parent particle's world position.
    public weak var eventSpawnParentSystem: WEParticleSimulator?

    /// Next parent spawn sequence index to consume on the child side.
    public var eventSpawnCursor: UInt64 = 0

    /// Pre-allocated ring buffer of recent spawn world positions on the parent
    /// side (nil unless at least one `eventspawn` child links to this parent).
    public var eventSpawnRing: [SIMD3<Float>]?

    /// Monotonically increasing total spawn count recorded into `eventSpawnRing`.
    public private(set) var totalEventSpawns: UInt64 = 0

    public func enableEventSpawnTracking() {
        guard eventSpawnRing == nil else { return }
        let capacity = max(64, maxCount * 2)
        eventSpawnRing = Array(repeating: .zero, count: capacity)
        totalEventSpawns = 0
    }

    @inline(__always)
    private func recordEventSpawn(at position: SIMD3<Float>) {
        guard eventSpawnRing != nil else { return }
        let capacity = eventSpawnRing!.count
        guard capacity > 0 else { return }
        let slot = Int(totalEventSpawns % UInt64(capacity))
        eventSpawnRing![slot] = position
        totalEventSpawns &+= 1
    }

    // MARK: - State

    public private(set) var particles: [Particle]
    public private(set) var activeCount: Int = 0
    public private(set) var systemAge: Float = 0
    public var paused: Bool = false

    /// User-adjustable multipliers applied at runtime (count cap, size, lifetime, speed).
    public var overrides: WEParticleInstanceOverrides = .identity

    /// When true, emitters are skipped but operators/aging/compaction continue.
    /// Used by SceneRenderer to suppress emission when mouse is stationary.
    /// No ref equivalent — custom behavior for mouse particle trail.
    public var emissionSuppressed: Bool = false

    /// Control points (max 8 slots). Updated by SceneRenderer before update(dt:).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:171-191.
    public var controlPoints: [ParticleControlPoint]

    // Per-emitter accumulators for fractional emission
    private var emitterAccumulators: [Float]
    private var emitterInstantaneousFired: [Bool]
    private var emitterDelayTimers: [Float]
    private var emitterDurationTimers: [Float]

    // Per-initializer sequence counters for mapSequenceAroundControlPoint.
    // Mirrors linux ref's shared sequenceIndex counter per initializer instance.
    private var sequenceCounters: [Int]

    // Deterministic PRNG
    private var rng: WEParticleRNG
    // Keep the emission, color and oscillator random streams unchanged.
    private var turbulenceRNG: WEParticleRNG?

    // MARK: - Init

    public init(
        maxCount: Int,
        emitters: [LoadedEmitter],
        initializers: [LoadedInitializer],
        operators: [LoadedOperator],
        origin: SIMD3<Float>,
        objectScale: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        spritesheet: WESpritesheetMetadata?,
        seed: UInt64,
        particleFlags: UInt32 = 0,
        controlPointDefs: [WEParticleControlPoint] = [],
        preservesParticleOrder: Bool = false
    ) {
        self.maxCount = max(1, maxCount)
        self.emitters = emitters
        self.initializers = initializers
        self.operators = operators
        self.origin = origin
        self.objectScale = objectScale
        self.spritesheet = spritesheet
        self.particleFlags = particleFlags
        self.preservesParticleOrder = preservesParticleOrder
        self.particles = [Particle](repeating: Particle(), count: self.maxCount)
        self.emitterAccumulators = [Float](repeating: 0, count: emitters.count)
        self.emitterInstantaneousFired = [Bool](repeating: false, count: emitters.count)
        self.emitterDelayTimers = emitters.map { emitter in
            switch emitter {
            case .boxRandom(let c): return c.delay
            case .sphereRandom(let c): return c.delay
            }
        }
        self.emitterDurationTimers = [Float](repeating: 0, count: emitters.count)
        // One sequence counter per initializer (only used by mapSequenceAroundControlPoint).
        self.sequenceCounters = [Int](repeating: 0, count: initializers.count)
        self.rng = WEParticleRNG(seed: seed)
        if operators.contains(where: { if case .turbulence = $0 { return true }; return false }) {
            turbulenceRNG = WEParticleRNG(seed: seed ^ 0x7475_7262)
        }

        // Initialize control points (max 8 slots).
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:171-191.
        var cps = [ParticleControlPoint](repeating: ParticleControlPoint(), count: 8)
        for cpDef in controlPointDefs {
            let id = cpDef.index
            guard id >= 0 && id < 8 else { continue }
            cps[id].offset = cpDef.offset ?? .zero
            cps[id].linkMouse = (cpDef.flags & 1) != 0
            cps[id].worldSpace = (cpDef.flags & 2) != 0
            // Initialize position for non-mouse-linked CPs
            if !cps[id].linkMouse {
                if cps[id].worldSpace {
                    // World space: offset is in screen-centered coords, convert to particle local space
                    cps[id].position = (cpDef.offset ?? .zero) - origin
                } else {
                    // Local space: offset is already relative to particle system center
                    cps[id].position = cpDef.offset ?? .zero
                }
            }
        }
        self.controlPoints = cps
    }

    // MARK: - Per-Frame Update

    /// Advance simulation by dt seconds. dt is clamped to [0, 0.1].
    public func update(dt rawDt: Float) {
        // R10.7: When paused, skip simulation
        guard !paused else { return }

        // R7.7: Clamp dt
        let dt = min(max(rawDt, 0), 0.1)
        guard dt > 0 else { return }

        // Step 1: Update system age
        systemAge += dt

        // Step 2: Run emitters (unless suppressed for mouse-stationary behavior).
        // EventFollow children take a different emit path: per-parent
        // accumulator step driven by the parent simulator's particle
        // positions, instead of the standard rate-based emitters loop.
        // Non-eventfollow systems (`eventFollowParentSystem == nil`)
        // route to the byte-identical original `runEmitters` path
        // (Property P15 regression guard).
        // _Validates: Requirements 6.4, 11.2, 11.3
        //  (particle-eventfollow-children)._
        if !emissionSuppressed {
            if eventFollowParentSystem != nil {
                runEventFollowEmits(dt: dt)
            } else if eventSpawnParentSystem != nil {
                runEventSpawnEmits()
            } else {
                runEmitters(dt: dt)
            }
        }

        // Step 3: Age particles + apply operators
        for i in 0..<activeCount {
            particles[i].age += dt
        }

        // Step 5: Apply operators in JSON order
        for op in operators {
            applyOperator(op, dt: dt)
        }

        // Step 6: Update spritesheet frame
        if let ss = spritesheet, ss.hasAnimation {
            for i in 0..<activeCount {
                let age = particles[i].age
                let lifetime = particles[i].lifetime
                let lifetimePos = lifetime > 0 ? age / lifetime : 0
                let animSpeed = max(ss.sequenceMultiplier, 1.0)

                switch ss.animationMode {
                case "randomframe":
                    // Random frame: pick once on first update (frame == -1 means uninitialized)
                    if particles[i].frame < 0 {
                        let frameIdx = rng.randomFloat(min: 0, max: Float(ss.framecount))
                        particles[i].frame = floor(frameIdx)
                    }
                case "once":
                    let raw = lifetimePos * Float(ss.framecount) * animSpeed
                    particles[i].frame = min(raw, Float(ss.framecount - 1))
                default:
                    // sequence (default): cycle through frames over lifetime
                    let raw = lifetimePos * Float(ss.framecount) * animSpeed
                    particles[i].frame = raw.truncatingRemainder(dividingBy: Float(ss.framecount))
                    if particles[i].frame < 0 {
                        particles[i].frame += Float(ss.framecount)
                    }
                }
            }
        }

        // Step 7: Compact dead particles. Rope systems preserve spawn order
        // because adjacent slots define the connected ribbon segments.
        var i = 0
        while i < activeCount {
            if particles[i].age >= particles[i].lifetime {
                removeParticle(at: i)
                // Don't increment i: either a swapped or shifted particle now
                // occupies this slot and still needs its lifetime checked.
            } else {
                i += 1
            }
        }
    }

    private func removeParticle(at index: Int) {
        guard index >= 0 && index < activeCount else { return }
        activeCount -= 1
        guard index < activeCount else { return }

        if preservesParticleOrder {
            for source in (index + 1)...activeCount {
                let destination = source - 1
                particles[destination] = particles[source]
                // EventFollow observes slot occupancy, not particle identity.
                // A shift puts a new occupant in every destination slot.
                if particleSpawnGeneration != nil {
                    particleSpawnGeneration![destination] &+= 1
                }
            }
        } else {
            particles[index] = particles[activeCount]
        }
    }

    /// Read-only access to active particles.
    public var activeParticles: UnsafeBufferPointer<Particle> {
        particles.withUnsafeBufferPointer { buf in
            UnsafeBufferPointer(start: buf.baseAddress, count: activeCount)
        }
    }

    // MARK: - ControlPoint Update

    /// Update mouse-linked control points. Called by SceneRenderer before update(dt:).
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:261-279.
    public func updateControlPoints(
        mousePositionNormalized: SIMD2<Float>,
        screenWidth: Float,
        screenHeight: Float
    ) {
        for i in 0..<controlPoints.count {
            guard controlPoints[i].linkMouse else { continue }

            // Convert mouse position from normalized [0,1] to centered screen space
            var position = SIMD3<Float>(
                (mousePositionNormalized.x * screenWidth) - (screenWidth / 2.0),
                (screenHeight / 2.0) - (mousePositionNormalized.y * screenHeight),
                0.0
            )

            // Apply control point offset
            position += controlPoints[i].offset

            // NOTE: No origin subtraction here.
            // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:275-278.
            // In the ref, cp.position = centeredMouse + offset - m_transformedOrigin, because the ref's
            // emitter does NOT add the particle system origin to spawnOrigin (the model matrix handles it).
            // In our architecture, the emitter DOES add origin to spawnOrigin
            // (emitFromBox/Sphere: spawnOrigin = origin + scaledEmitterOrigin).
            // Therefore CP.position must be just centeredMouse + offset (no origin subtraction),
            // so that frameSpawnOrigin = origin + CP.position places particles at origin + centeredMouse,
            // which is the correct world-space position for the mouse cursor in our coordinate system.

            controlPoints[i].position = position
        }
    }

    // MARK: - Reset

    /// Reset simulator to initial state (clean start).
    /// Called when mouse particle system is re-activated after being disabled.
    public func reset() {
        activeCount = 0
        systemAge = 0
        for i in 0..<emitterAccumulators.count {
            emitterAccumulators[i] = 0
            emitterInstantaneousFired[i] = false
            // Reset delay timers to initial emitter delay values
            switch emitters[i] {
            case .boxRandom(let c): emitterDelayTimers[i] = c.delay
            case .sphereRandom(let c): emitterDelayTimers[i] = c.delay
            }
            emitterDurationTimers[i] = 0
        }
        for i in 0..<sequenceCounters.count {
            sequenceCounters[i] = 0
        }
        totalEventSpawns = 0
        eventSpawnCursor = 0
    }


    /// Test-only: inject N alive particles at the given positions.
    /// Used by eventfollow PBT to set up parent state. Bumps each slot's
    /// `particleSpawnGeneration` so child slot-reuse detection observes
    /// the spawn.
    internal func _testInjectParticles(at positions: [SIMD3<Float>], lifetime: Float = 10) {
        for pos in positions {
            guard activeCount < maxCount else { break }
            var p = Particle()
            p.position = pos
            p.lifetime = lifetime
            p.age = 0
            particleSpawnGeneration?[activeCount] &+= 1
            recordEventSpawn(at: p.position)
            particles[activeCount] = p
            activeCount += 1
        }
    }

    /// Test-only: kill the slot at index `i` using the configured compaction
    /// strategy. Used to simulate parent death between frames in P5 / P10
    /// tests and to lock rope spawn-order preservation.
    internal func _testKillSlot(_ i: Int) {
        removeParticle(at: i)
    }

    /// Test-only: drive a single emit at the given anchor (skips the
    /// per-parent accumulator + spike clamp logic). Used by P2 to
    /// directly inspect the spawn anchor formula.
    internal func _testEmitOneEventFollowChild(at anchor: SIMD3<Float>) {
        guard let emitter = emitters.first else { return }
        emitEventChild(at: anchor, emitter: emitter)
    }

    /// Test-only: read-only view of `particleSpawnGeneration` for
    /// assertions in P10 (per-slot generation increments).
    internal var _testParticleSpawnGeneration: [UInt32]? {
        return particleSpawnGeneration
    }

    /// Test-only: read-only view of child-side `eventFollowAccumulator`
    /// for assertions in P10 (accumulator state isolation + reset).
    internal var _testEventFollowAccumulator: [Float]? {
        return eventFollowAccumulator
    }

    /// Test-only: read-only view of child-side `eventFollowLastSeenGeneration`
    /// for P10 generation-tracking assertions.
    internal var _testEventFollowLastSeenGeneration: [UInt32]? {
        return eventFollowLastSeenGeneration
    }

    // MARK: - Emission

    private func runEmitters(dt: Float) {
        for (idx, emitter) in emitters.enumerated() {
            switch emitter {
            case .boxRandom(let config):
                emitFromBox(config: config, emitterIndex: idx, dt: dt)
            case .sphereRandom(let config):
                emitFromSphere(config: config, emitterIndex: idx, dt: dt)
            }
        }
    }

    /// Emit one eventfollow or eventspawn child at a world-space anchor.
    /// Bypasses the rate / delay / duration accounting (the per-parent
    /// accumulator already gates the call site) and skips the controlPoint
    /// resolution (eventfollow children don't use control points — the
    /// anchor IS the control point). Mirrors `runEmitters` in spawn
    /// initialization but with a fixed anchor.
    /// _Validates: Requirements 2.1, 2.2, 2.3, 2.4
    ///  (particle-eventfollow-children)._
    private func emitEventChild(at anchor: SIMD3<Float>, emitter: LoadedEmitter) {
        guard activeCount < maxCount else { return }

        var p = Particle()

        // Compute child emitter offset relative to the anchor:
        //   final spawn = anchor + child_origin_offset + child_distance_distribution
        // The child's `origin` field is layered on top of the parent
        // particle position (Requirement 2.3); for rain_screen_fast_child
        // (origin = (0,0,0), distancemax = 0) this collapses to spawn ==
        // anchor exactly, which is the chronograph trail behaviour.
        let randomPos: SIMD3<Float>
        let scaledEmitterOrigin: SIMD3<Float>
        var emitterSpeedMin: Float = 0
        var emitterSpeedMax: Float = 0

        switch emitter {
        case .boxRandom(let config):
            emitterSpeedMin = config.speedmin
            emitterSpeedMax = config.speedmax
            scaledEmitterOrigin = SIMD3<Float>(
                config.origin.x * objectScale.x,
                -config.origin.y * objectScale.y,
                config.origin.z * objectScale.z
            )
            // Same axis-by-axis random-then-flip distribution as emitFromBox.
            var rp = SIMD3<Float>.zero
            for axis in 0..<3 {
                let minDist = config.distancemin[axis]
                let maxDist = config.distancemax[axis]
                var dist = rng.randomFloat(min: minDist, max: maxDist)
                if rng.randomFloat(min: 0, max: 1) < 0.5 {
                    dist = -dist
                }
                rp[axis] = dist
            }
            rp *= config.directions
            rp *= objectScale
            for axis in 0..<3 {
                if config.sign[axis] == 1 {
                    rp[axis] = abs(rp[axis])
                } else if config.sign[axis] == -1 {
                    rp[axis] = -abs(rp[axis])
                }
            }
            randomPos = rp

        case .sphereRandom(let config):
            emitterSpeedMin = config.speedmin
            emitterSpeedMax = config.speedmax
            scaledEmitterOrigin = SIMD3<Float>(
                config.origin.x * objectScale.x,
                -config.origin.y * objectScale.y,
                config.origin.z * objectScale.z
            )
            let perspectiveMode = (particleFlags & 4) != 0
            var rp: SIMD3<Float>
            if !perspectiveMode {
                let twoPi = Float.pi * 2
                let angle = rng.randomFloat(min: 0, max: twoPi)
                let minRadius = config.distancemin.x
                let maxRadius = config.distancemax.x
                let minRadiusSq = minRadius * minRadius
                let maxRadiusSq = maxRadius * maxRadius
                let radiusXY = sqrt(rng.randomFloat(min: minRadiusSq, max: maxRadiusSq))
                rp = SIMD3<Float>(
                    radiusXY * cos(angle),
                    radiusXY * sin(angle),
                    rng.randomFloat(min: -maxRadius, max: maxRadius)
                )
                rp *= config.directions
            } else {
                let twoPi = Float.pi * 2
                let theta = rng.randomFloat(min: 0, max: twoPi)
                let cosTheta = rng.randomFloat(min: -1, max: 1)
                let sinTheta = sqrt(max(0, 1 - cosTheta * cosTheta))
                rp = SIMD3<Float>(sinTheta * cos(theta), sinTheta * sin(theta), cosTheta)
                let minRadius = config.distancemin.x
                let maxRadius = config.distancemax.x
                let minRadiusCubed = minRadius * minRadius * minRadius
                let maxRadiusCubed = maxRadius * maxRadius * maxRadius
                let r3 = rng.randomFloat(min: minRadiusCubed, max: maxRadiusCubed)
                let radius = r3 >= 0 ? pow(r3, 1.0/3.0) : -pow(-r3, 1.0/3.0)
                rp *= radius
                rp *= config.directions
            }
            rp *= objectScale
            for axis in 0..<3 {
                if config.sign[axis] == 1 {
                    rp[axis] = abs(rp[axis])
                } else if config.sign[axis] == -1 {
                    rp[axis] = -abs(rp[axis])
                }
            }
            randomPos = rp
        }

        p.position = anchor + scaledEmitterOrigin + randomPos

        // Velocity / lifetime / size / color come from initializers, NOT
        // from the parent (Requirement 2.4 — only the spawn position is
        // inherited).
        if emitterSpeedMax > 0 || emitterSpeedMin != 0 {
            let len = simd_length(randomPos)
            let direction = len > 0 ? (randomPos / len) : SIMD3<Float>(0, -1, 0)
            let speed = rng.randomFloat(min: emitterSpeedMin, max: emitterSpeedMax)
            p.velocity = direction * speed
        } else {
            p.velocity = .zero
        }
        applyInitializers(to: &p)
        p.velocity *= objectScale

        particleSpawnGeneration?[activeCount] &+= 1
        recordEventSpawn(at: p.position)
        particles[activeCount] = p
        activeCount += 1
    }

    private func runEventSpawnEmits() {
        guard let parentSim = eventSpawnParentSystem,
              let ring = parentSim.eventSpawnRing,
              !ring.isEmpty else {
            return
        }
        let latest = parentSim.totalEventSpawns
        if eventSpawnCursor > latest {
            eventSpawnCursor = 0
        }
        guard latest > eventSpawnCursor else { return }
        let capacity = UInt64(ring.count)
        let oldestAvailable = latest > capacity ? (latest - capacity) : 0
        var seq = max(eventSpawnCursor, oldestAvailable)
        while seq < latest && activeCount < maxCount {
            let anchor = ring[Int(seq % capacity)]
            for emitter in emitters {
                let remaining = maxCount - activeCount
                guard remaining > 0 else { break }
                let count = eventSpawnBurstCount(for: emitter, limit: remaining)
                for _ in 0..<count {
                    emitEventChild(at: anchor, emitter: emitter)
                }
            }
            seq &+= 1
        }
        eventSpawnCursor = latest
    }

    private func eventSpawnBurstCount(for emitter: LoadedEmitter, limit: Int) -> Int {
        let burst: Int
        let rate: Float
        switch emitter {
        case .boxRandom(let c):
            (burst, rate) = (c.instantaneousCount, c.rate)
        case .sphereRandom(let c):
            (burst, rate) = (c.instantaneousCount, c.rate)
        }
        if burst > 0 { return min(burst, limit) }
        guard rate.isFinite, rate > 1 else { return 1 }
        return rate >= Float(limit) ? limit : Int(rate)
    }

    private func runEventFollowEmits(dt: Float) {
        // Cooldown timers tick down (used for spike-warn + heartbeat throttle).
        eventFollowSpikeWarnCooldown = max(0, eventFollowSpikeWarnCooldown - dt)
        eventFollowHeartbeatCooldown = max(0, eventFollowHeartbeatCooldown - dt)

        // Resolve parent simulator. If weak ref dropped (race during
        // scene teardown) → L4 runtime fallback: skip this frame's emits
        // and log a rate-limited warning.
        guard let parentSim = eventFollowParentSystem,
              eventFollowAccumulator != nil,
              eventFollowLastSeenGeneration != nil else {
            if eventFollowSpikeWarnCooldown <= 0 {
                let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "EventFollow")
                logger.warning("[EventFollowDiag] L4 runtime fallback — parent simulator weak ref nil; skipping emits this frame")
                eventFollowSpikeWarnCooldown = 1.0
            }
            return
        }

        // R3.7 — parent zero alive → child zero emit. Cheap early-out.
        guard parentSim.activeCount > 0 else { return }

        // Child rate from first emitter.
        guard let firstEmitter = emitters.first else { return }
        let childRate: Float = {
            switch firstEmitter {
            case .boxRandom(let c): return c.rate
            case .sphereRandom(let c): return c.rate
            }
        }()
        guard childRate > 0 else { return }

        let stepDuration: Float = 1.0 / childRate
        // R3.5 — spike bound = ceil(dt × rate × 2). At 60fps + rate=15
        // this is ceil(0.5)=1 normally; at dt=0.1s + rate=15 → bound=3.
        let spikeBound: Int = max(1, Int((dt * childRate * 2).rounded(.up)))

        var spikeTriggered = false
        var totalEmitsThisFrame = 0

        for i in 0..<parentSim.activeCount {
            // R3.3 / 5.2 — slot reuse detection via parent-side generation.
            // If this slot's generation differs from our last snapshot,
            // the parent particle was respawned — reset the accumulator.
            let parentGen = parentSim.particleSpawnGeneration?[i] ?? 0
            if parentGen != eventFollowLastSeenGeneration![i] {
                eventFollowAccumulator![i] = 0
                eventFollowLastSeenGeneration![i] = parentGen
            }

            eventFollowAccumulator![i] += dt
            var emitsThisStep = 0
            while eventFollowAccumulator![i] >= stepDuration && emitsThisStep < spikeBound {
                emitEventChild(at: parentSim.particles[i].position, emitter: firstEmitter)
                eventFollowAccumulator![i] -= stepDuration
                emitsThisStep += 1
                totalEmitsThisFrame += 1
            }
            // R3.5 — clamp accumulator after spike to avoid backlog.
            if eventFollowAccumulator![i] >= stepDuration {
                eventFollowAccumulator![i] = stepDuration
                spikeTriggered = true
            }
        }

        // R12.4 — spike warning, rate-limited 1/s/system.
        if spikeTriggered && eventFollowSpikeWarnCooldown <= 0 {
            let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "EventFollow")
            logger.warning("[EventFollowDiag] spike clamp triggered dt=\(dt) rate=\(childRate) bound=\(spikeBound)")
            eventFollowSpikeWarnCooldown = 1.0
        }

        // R12.5 — heartbeat info, rate-limited 1/s/system.
        if eventFollowHeartbeatCooldown <= 0 {
            let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "EventFollow")
            logger.info("[EventFollowDiag] heartbeat parent_alive=\(parentSim.activeCount) emits_this_step=\(totalEmitsThisFrame) child_alive=\(self.activeCount)")
            eventFollowHeartbeatCooldown = 1.0
        }
    }

    private func emitFromBox(config: BoxRandomConfig, emitterIndex: Int, dt: Float) {
        let count = computeEmitCount(
            rate: config.rate,
            instantaneous: config.instantaneous,
            instantaneousCount: config.instantaneousCount,
            emitterIndex: emitterIndex,
            dt: dt,
            delay: config.delay,
            duration: config.duration,
            flags: config.flags
        )
        guard count > 0 else { return }

        // Convert emitter origin from WE Y-UP 3D relative to render Y-DOWN, then scale.
        // emitter.origin.y is upward-positive in WE; our render world is Y-down, so negate Y.
        let scaledEmitterOrigin = SIMD3<Float>(
            config.origin.x * objectScale.x,
            -config.origin.y * objectScale.y,
            config.origin.z * objectScale.z
        )
        let spawnOrigin = origin + scaledEmitterOrigin

        // Resolve controlPoint for spawn origin offset.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:401-407.
        var controlPointIndex = config.controlPoint
        if controlPointIndex == -1 && controlPoints.contains(where: { $0.linkMouse }) {
            controlPointIndex = 0
        }

        for _ in 0..<count {
            guard activeCount < maxCount else { return }

            var p = Particle()

            // Apply CP position to spawn origin (evaluated per-particle for live mouse tracking).
            var frameSpawnOrigin = spawnOrigin
            if controlPointIndex >= 0 && controlPointIndex < controlPoints.count {
                frameSpawnOrigin += controlPoints[controlPointIndex].position
            }

            // Generate random position within box volume centered on origin.
            // Per axis: random in [minDist, maxDist], then 50% chance flip sign → centered box.
            var randomPos = SIMD3<Float>.zero
            for axis in 0..<3 {
                let minDist = config.distancemin[axis]
                let maxDist = config.distancemax[axis]
                var dist = rng.randomFloat(min: minDist, max: maxDist)
                if rng.randomFloat(min: 0, max: 1) < 0.5 {
                    dist = -dist
                }
                randomPos[axis] = dist
            }
            randomPos *= config.directions
            // Apply object scale to spawn radii (e.g. scale (3,2,1) makes the spawn box 3x wider).
            randomPos *= objectScale

            // Apply sign forcing
            for axis in 0..<3 {
                if config.sign[axis] == 1 {
                    randomPos[axis] = abs(randomPos[axis])
                } else if config.sign[axis] == -1 {
                    randomPos[axis] = -abs(randomPos[axis])
                }
            }

            p.position = frameSpawnOrigin + randomPos

            // box emitter does not set velocity — initializers handle it
            p.velocity = .zero

            applyInitializers(to: &p)
            // Apply object scale to velocity AFTER initializers (matches linux ref's
            // approach of applying scale via model matrix to all local-space quantities).
            p.velocity *= objectScale
            // Bump per-slot generation so eventfollow children can detect
            // slot reuse (no-op when `particleSpawnGeneration == nil`,
            // which is the case for systems without eventfollow children).
            // _Validates: Requirements 3.2, 3.3, 5.2
            //  (particle-eventfollow-children)._
            particleSpawnGeneration?[activeCount] &+= 1
            recordEventSpawn(at: p.position)
            particles[activeCount] = p
            activeCount += 1
        }
    }

    private func emitFromSphere(config: SphereRandomConfig, emitterIndex: Int, dt: Float) {
        let count = computeEmitCount(
            rate: config.rate,
            instantaneous: config.instantaneous,
            instantaneousCount: config.instantaneousCount,
            emitterIndex: emitterIndex,
            dt: dt,
            delay: config.delay,
            duration: config.duration,
            flags: config.flags
        )
        guard count > 0 else { return }

        let perspectiveMode = (particleFlags & 4) != 0

        // Convert emitter origin from WE Y-UP 3D relative to render Y-DOWN, then scale.
        let scaledEmitterOrigin = SIMD3<Float>(
            config.origin.x * objectScale.x,
            -config.origin.y * objectScale.y,
            config.origin.z * objectScale.z
        )
        let spawnOrigin = origin + scaledEmitterOrigin

        // Resolve controlPoint for spawn origin offset.
        // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp:401-407.
        var controlPointIndex = config.controlPoint
        if controlPointIndex == -1 && controlPoints.contains(where: { $0.linkMouse }) {
            controlPointIndex = 0
        }

        for _ in 0..<count {
            guard activeCount < maxCount else { return }

            var p = Particle()

            // Apply CP position to spawn origin (evaluated per-particle for live mouse tracking).
            var frameSpawnOrigin = spawnOrigin
            if controlPointIndex >= 0 && controlPointIndex < controlPoints.count {
                frameSpawnOrigin += controlPoints[controlPointIndex].position
            }

            var randomPos: SIMD3<Float>

            if !perspectiveMode {
                // Orthographic (flags & 4 == 0): 2D disk distribution in XY plane + random Z offset.
                let twoPi = Float.pi * 2
                let angle = rng.randomFloat(min: 0, max: twoPi)
                let minRadius = config.distancemin.x
                let maxRadius = config.distancemax.x
                let minRadiusSq = minRadius * minRadius
                let maxRadiusSq = maxRadius * maxRadius
                let radiusXY = sqrt(rng.randomFloat(min: minRadiusSq, max: maxRadiusSq))
                randomPos = SIMD3<Float>(
                    radiusXY * cos(angle),
                    radiusXY * sin(angle),
                    rng.randomFloat(min: -maxRadius, max: maxRadius)
                )
                randomPos *= config.directions
            } else {
                // Perspective (flags & 4 != 0): 3D spherical shell distribution.
                let twoPi = Float.pi * 2
                let theta = rng.randomFloat(min: 0, max: twoPi)
                let cosTheta = rng.randomFloat(min: -1, max: 1)
                let sinTheta = sqrt(max(0, 1 - cosTheta * cosTheta))
                randomPos = SIMD3<Float>(
                    sinTheta * cos(theta),
                    sinTheta * sin(theta),
                    cosTheta
                )

                // Cubed root for uniform volume distribution
                let minRadius = config.distancemin.x
                let maxRadius = config.distancemax.x
                let minRadiusCubed = minRadius * minRadius * minRadius
                let maxRadiusCubed = maxRadius * maxRadius * maxRadius
                let r3 = rng.randomFloat(min: minRadiusCubed, max: maxRadiusCubed)
                let radius = r3 >= 0 ? pow(r3, 1.0/3.0) : -pow(-r3, 1.0/3.0)

                randomPos *= radius
                randomPos *= config.directions
            }

            // Apply object scale to spawn region (turns sphere into ellipsoid for non-uniform scales).
            randomPos *= objectScale

            // Apply sign forcing
            for axis in 0..<3 {
                if config.sign[axis] == 1 {
                    randomPos[axis] = abs(randomPos[axis])
                } else if config.sign[axis] == -1 {
                    randomPos[axis] = -abs(randomPos[axis])
                }
            }

            p.position = frameSpawnOrigin + randomPos

            // Velocity from emitter only if speedmin/max specified
            // Mirrors CParticle.cpp:651-659. Degenerate direction (0,1,0) in ref is Y-UP="up";
            // in our Y-DOWN world, "up" = (0,-1,0).
            if config.speedmax > 0 || config.speedmin != 0 {
                let direction: SIMD3<Float>
                let len = simd_length(randomPos)
                if len > 0 {
                    direction = randomPos / len
                } else {
                    direction = SIMD3<Float>(0, -1, 0)
                }
                let speed = rng.randomFloat(min: config.speedmin, max: config.speedmax)
                p.velocity = direction * speed
            } else {
                p.velocity = .zero
            }

            applyInitializers(to: &p)
            // Apply object scale to velocity AFTER initializers.
            p.velocity *= objectScale
            // Bump per-slot generation for eventfollow slot reuse detection.
            // _Validates: Requirements 3.2, 3.3, 5.2
            //  (particle-eventfollow-children)._
            particleSpawnGeneration?[activeCount] &+= 1
            recordEventSpawn(at: p.position)
            particles[activeCount] = p
            activeCount += 1
        }
    }

    private func computeEmitCount(
        rate: Float,
        instantaneous: Bool,
        instantaneousCount: Int = 0,
        emitterIndex: Int,
        dt: Float,
        delay: Float,
        duration: Float,
        flags: UInt32
    ) -> Int {
        // Effective max count cap from user override (clamped to allocated maxCount)
        let effectiveMax = max(1, min(maxCount, Int(Float(maxCount) * overrides.count)))
        // If we're already at cap, emit nothing this frame
        guard activeCount < effectiveMax else { return 0 }
        let headroom = effectiveMax - activeCount

        // Handle delay (mirrors CParticle.cpp box/sphere emitter delay logic)
        if emitterDelayTimers[emitterIndex] > 0 {
            emitterDelayTimers[emitterIndex] -= dt
            return 0
        }

        // Handle duration (0 = infinite)
        if duration > 0 {
            emitterDurationTimers[emitterIndex] += dt
            if emitterDurationTimers[emitterIndex] >= duration {
                return 0
            }
        }

        var burstCount = 0
        if instantaneous {
            if !emitterInstantaneousFired[emitterIndex] {
                emitterInstantaneousFired[emitterIndex] = true
                burstCount = instantaneousCount > 0
                    ? instantaneousCount
                    : max(0, Int(rate))
                if instantaneousCount == 0 || rate <= 0 {
                    return min(headroom, burstCount)
                }
            } else if instantaneousCount == 0 || rate <= 0 {
                return 0
            }
        }

        // R3.6: rate <= 0 means inactive
        guard rate > 0 else { return min(headroom, burstCount) }

        // R4.1: Fractional accumulator (count multiplier scales emission rate too)
        emitterAccumulators[emitterIndex] += rate * overrides.count * overrides.rate * dt
        var count = Int(emitterAccumulators[emitterIndex])
        emitterAccumulators[emitterIndex] -= Float(count)

        // limitOnePerFrame (flags bit 1): cap at 1 to prevent rope artifacts
        let limitOnePerFrame = (flags & 2) != 0
        if limitOnePerFrame && count > 1 {
            count = 1
        }

        return min(headroom, burstCount + count)
    }

    // MARK: - Initializers

    private func applyInitializers(to p: inout Particle) {
        // R5.2: Apply all initializers in JSON order
        for (initIdx, initializer) in initializers.enumerated() {
            switch initializer {
            case .lifetimeRandom(let min, let max):
                p.lifetime = rng.randomFloat(min: min, max: max)

            case .sizeRandom(let min, let max, let exponent):
                // Mirrors CParticle.cpp:746-764. pow(t, exponent) for non-linear distribution,
                // then divide by 2 because WE shader treats size as half-width.
                let t = rng.randomFloat(min: 0, max: 1)
                let adjustedT = pow(t, exponent)
                p.size = (min + adjustedT * (max - min)) / 2.0

            case .velocityRandom(let min, let max):
                // R5.3: Additive to emitter velocity.
                // WE velocity uses Y-UP convention (negative Y in JSON = downward visually).
                // Our render world is Y-DOWN, so negate Y to convert.
                let vel = SIMD3<Float>(
                    rng.randomFloat(min: min.x, max: max.x),
                    -rng.randomFloat(min: min.y, max: max.y),
                    rng.randomFloat(min: min.z, max: max.z)
                )
                p.velocity += vel

            case .colorList(let colors):
                if !colors.isEmpty {
                    let index = Int(rng.randomFloat(min: 0, max: Float(colors.count)))
                    p.color = colors[min(index, colors.count - 1)]
                }

            case .colorRandom(let min, let max):
                p.color = SIMD3<Float>(
                    rng.randomFloat(min: min.x, max: max.x),
                    rng.randomFloat(min: min.y, max: max.y),
                    rng.randomFloat(min: min.z, max: max.z)
                )

            case .rotationRandom(let min, let max):
                p.rotation = SIMD3<Float>(
                    rng.randomFloat(min: min.x, max: max.x),
                    rng.randomFloat(min: min.y, max: max.y),
                    rng.randomFloat(min: min.z, max: max.z)
                )

            case .angularVelocityRandom(let min, let max):
                p.angularVelocity = SIMD3<Float>(
                    rng.randomFloat(min: min.x, max: max.x),
                    rng.randomFloat(min: min.y, max: max.y),
                    rng.randomFloat(min: min.z, max: max.z)
                )

            case .alphaRandom(let min, let max):
                p.alpha = rng.randomFloat(min: min, max: max)

            case .turbulentVelocityRandom(let cfg):
                applyTurbulentVelocity(cfg, to: &p)

            case .mapSequenceAroundControlPoint(let cfg):
                applyMapSequenceAroundControlPoint(cfg, initializerIndex: initIdx, to: &p)
            }
        }

        // R5.10: Snapshot initial fields
        // Apply user overrides on size/lifetime/speed AFTER initializers but BEFORE
        // snapshotting so subsequent operators (sizeChange, alphafade) interpolate
        // against the user-adjusted base.
        p.size *= overrides.size
        p.lifetime *= overrides.lifetime
        p.velocity *= overrides.speed
        p.alpha *= overrides.alpha
        if let color = overrides.color {
            p.color = color
        }
        p.color *= overrides.brightness

        if let bits = turbulenceRNG?.nextUInt64() {
            p.turbulenceSample = SIMD2(Float(bits & 0xffff), Float((bits >> 16) & 0xffff)) / 65535
        }
        p.initialAlpha = p.alpha
        p.initialSize = p.size
        p.initialColor = p.color
        p.movementPosition = p.position
    }

    /// Apply turbulentvelocityrandom — adds a noise-driven velocity perturbation
    /// that gives organic (non-straight-line) motion. Mirrors linux ref
    /// CParticle.cpp:835-934.
    private func applyTurbulentVelocity(_ cfg: TurbulentVelocityConfig, to p: inout Particle) {
        // Convert WE Y-UP forward/right to render Y-DOWN.
        var forward = SIMD3<Float>(cfg.forward.x, -cfg.forward.y, cfg.forward.z)
        var right = SIMD3<Float>(cfg.right.x, -cfg.right.y, cfg.right.z)
        let fLen = simd_length(forward)
        let rLen = simd_length(right)
        forward = fLen > 0.0001 ? forward / fLen : SIMD3<Float>(0, 1, 0)
        right = rLen > 0.0001 ? right / rLen : SIMD3<Float>(1, 0, 0)

        let speed = rng.randomFloat(min: cfg.speedMin, max: cfg.speedMax)

        // Sample noise at p.position * 0.1 + systemAge * timeScale (time-evolving field).
        var noisePos = p.position * 0.1
        noisePos += SIMD3<Float>(repeating: systemAge * cfg.timeScale)

        // Per-particle phase offset gives unique noise sample per particle
        let phase = rng.randomFloat(min: cfg.phaseMin, max: cfg.phaseMax)
        let samplePos = noisePos + SIMD3<Float>(phase, phase * 0.7, phase * 1.3)

        var result = WESimplexNoise.curlNoise(samplePos)
        let len = simd_length(result)
        if len < 0.0001 {
            result = forward
        } else {
            result /= len
        }

        // scale < 2 clamps direction within an angle from forward
        if cfg.scale < 2.0 {
            let cosAngle = simd_dot(result, forward)
            let angle = acos(max(-1, min(1, cosAngle))) / Float.pi
            let maxAngle = cfg.scale / 2
            if angle > maxAngle && maxAngle > 0.0001 {
                let axis = simd_cross(result, forward)
                let axisLen = simd_length(axis)
                if axisLen > 0.0001 {
                    let normAxis = axis / axisLen
                    let rotAngle = (angle - maxAngle) * Float.pi
                    result = rotateVector(result, axis: normAxis, angle: rotAngle)
                }
            }
        }

        // offset tilts result around the right axis
        if abs(cfg.offset) > 0.0001 {
            result = rotateVector(result, axis: right, angle: -cfg.offset)
        }

        // For 2D particles (flags & 4 == 0), project onto XY plane
        if (particleFlags & 4) == 0 {
            result.z = 0
            let len2d = simd_length(result)
            if len2d > 0.0001 {
                result /= len2d
            }
        }

        p.velocity += result * speed
    }

    /// Rodrigues' rotation formula: rotate `v` around `axis` (unit vector) by `angle` radians.
    @inline(__always)
    private func rotateVector(_ v: SIMD3<Float>, axis: SIMD3<Float>, angle: Float) -> SIMD3<Float> {
        let c = cos(angle)
        let s = sin(angle)
        return v * c + simd_cross(axis, v) * s + axis * simd_dot(axis, v) * (1 - c)
    }

    // MARK: - Operators

    private func applyOperator(_ op: LoadedOperator, dt: Float) {
        switch op {
        case .turbulence(let config):
            applyTurbulence(config, dt: dt)
        case .movement(let config):
            applyMovement(config, dt: dt)
        case .alphaFade(let fadeInTime, let fadeOutTime):
            applyAlphaFade(fadeInTime: fadeInTime, fadeOutTime: fadeOutTime)
        case .sizeChange(let startSize, let endSize, let startTime, let endTime):
            applySizeChange(startSize: startSize, endSize: endSize, startTime: startTime, endTime: endTime)
        case .colorChange(let startColor, let endColor, let startTime, let endTime):
            applyColorChange(startColor: startColor, endColor: endColor, startTime: startTime, endTime: endTime)
        case .angularMovement(let drag, let force):
            applyAngularMovement(drag: drag, force: force, dt: dt)
        case .oscillateAlpha(let freqMin, let freqMax, let scaleMin, let scaleMax, let phaseMin, let phaseMax):
            applyOscillateAlpha(freqMin: freqMin, freqMax: freqMax, scaleMin: scaleMin, scaleMax: scaleMax, phaseMin: phaseMin, phaseMax: phaseMax)
        case .oscillateSize(let freqMin, let freqMax, let scaleMin, let scaleMax, let phaseMin, let phaseMax):
            applyOscillateSize(freqMin: freqMin, freqMax: freqMax, scaleMin: scaleMin, scaleMax: scaleMax, phaseMin: phaseMin, phaseMax: phaseMax)
        case .oscillatePosition(let freqMin, let freqMax, let scaleMin, let scaleMax, let phaseMin, let phaseMax, let mask):
            applyOscillatePosition(freqMin: freqMin, freqMax: freqMax, scaleMin: scaleMin, scaleMax: scaleMax, phaseMin: phaseMin, phaseMax: phaseMax, mask: mask, dt: dt)
        case .controlPointAttract(let config):
            applyControlPointAttract(config, dt: dt)
        case .vortex(let config):
            applyVortex(config, dt: dt)
        case .remapValue(let config):
            applyRemapValue(config, dt: dt)
        }
    }

    // A force, not an extra position update: movement still controls when
    // velocity takes effect, including the order authored in the document.
    private func applyTurbulence(_ config: TurbulenceConfig, dt: Float) {
        let planar = particleFlags & 4 == 0
        let axes = config.mask * SIMD3<Float>(1, -1, planar ? 0 : 1)
        guard activeCount > 0, overrides.speed != 0, axes != .zero,
              config.speed != 0...0 else { return }
        let time = systemAge * config.timeScale
        for i in 0..<activeCount {
            let sample = particles[i].turbulenceSample
            let speed = config.speed.lowerBound + sample.x * (config.speed.upperBound - config.speed.lowerBound)
            let phase = config.phase.lowerBound + sample.y * (config.phase.upperBound - config.phase.lowerBound)
            var p = particles[i].position * SIMD3<Float>(1, -1, 1) * config.scale
            p.z += time + phase
            // Reject invalid/overflowed coordinates before indexing the noise table.
            guard abs(p.x) < 1e9, abs(p.y) < 1e9, abs(p.z) < 1e9 else { continue }
            let flow = planar ? WESimplexNoise.planarCurl(p) : WESimplexNoise.curlNoise(p)
            let length = simd_length(flow)
            guard length > 0.00001 else { continue }
            let velocity = particles[i].velocity + (flow / length) * axes * (speed * overrides.speed * dt)
            if velocity.x.isFinite && velocity.y.isFinite && velocity.z.isFinite {
                particles[i].velocity = velocity
            }
        }
    }

    // R6.4: movement operator
    // Mirrors CParticle.cpp:1031-1070 createMovementOperator.
    // Order: position += velocity * dt FIRST, then velocity += gravity * dt * speed, then drag.
    private func applyMovement(_ config: MovementConfig, dt: Float) {
        // WE gravity uses Y-UP convention (gravity "0 -1 0" = down on screen in WE).
        // Our render world is Y-DOWN, so negate Y on gravity.
        // Apply objectScale + speed override so gravity behaves consistently.
        let gravity = SIMD3<Float>(
            config.gravity.x * objectScale.x * overrides.speed,
            -config.gravity.y * objectScale.y * overrides.speed,
            config.gravity.z * objectScale.z * overrides.speed
        )
        for i in 0..<activeCount {
            // Update position FIRST using current velocity (ref line 1055)
            particles[i].position += particles[i].velocity * dt
            particles[i].movementPosition = particles[i].position
            // Then apply gravity to velocity for next frame (ref line 1058)
            particles[i].velocity += gravity * dt
            // Apply drag (ref lines 1061-1069)
            let dragFactor = Swift.max(0, 1 - config.drag * dt)
            particles[i].velocity *= dragFactor
        }
    }

    // R6.5: alphaFade operator
    // Mirrors CParticle.cpp:1120-1154 createAlphaFadeOperator.
    // fadeInTime/fadeOutTime are normalized lifetime fractions (0-1), NOT seconds.
    // life = age/lifetime (0-1). fadeValue(life, 0, fadeInTime, 0, 1) for fade-in,
    // 1 - fadeValue(life, fadeOutTime, 1, 0, 1) for fade-out.
    private func applyAlphaFade(fadeInTime: Float, fadeOutTime: Float) {
        for i in 0..<activeCount {
            let life = particles[i].lifetime > 0 ? particles[i].age / particles[i].lifetime : 1.0
            let initialAlpha = particles[i].initialAlpha

            if life <= fadeInTime {
                // fadeValue(life, 0, fadeInTime, 0, 1) = life / fadeInTime
                let fade = fadeInTime > 0 ? life / fadeInTime : 1.0
                particles[i].alpha = initialAlpha * fade
            } else if life > fadeOutTime {
                // fadeValue(life, fadeOutTime, 1, 0, 1) then 1 - that
                let fade: Float
                if fadeOutTime < 1.0 {
                    let t = (life - fadeOutTime) / (1.0 - fadeOutTime)
                    fade = 1.0 - t
                } else {
                    fade = 0.0
                }
                particles[i].alpha = initialAlpha * Swift.max(0, fade)
            } else {
                particles[i].alpha = initialAlpha
            }
            // Update oscillator base so oscillateAlpha combines properly (ref line 1150)
            particles[i].oscillateAlphaState.base = particles[i].alpha
        }
    }

    // R6.6: sizeChange operator
    private func applySizeChange(startSize: Float, endSize: Float, startTime: Float, endTime: Float) {
        for i in 0..<activeCount {
            let n = particles[i].lifetime > 0 ? particles[i].age / particles[i].lifetime : 0
            let initialSize = particles[i].initialSize

            if startTime >= endTime {
                particles[i].size = endSize * initialSize
            } else if n < startTime {
                particles[i].size = startSize * initialSize
            } else if n > endTime {
                particles[i].size = endSize * initialSize
            } else {
                let t = (n - startTime) / (endTime - startTime)
                particles[i].size = (startSize + (endSize - startSize) * t) * initialSize
            }
            // Update oscillator base so oscillateSize combines properly (ref line 1183)
            particles[i].oscillateSizeState.base = particles[i].size
        }
    }

    // R6.7: colorChange operator
    private func applyColorChange(startColor: SIMD3<Float>, endColor: SIMD3<Float>, startTime: Float, endTime: Float) {
        for i in 0..<activeCount {
            let n = particles[i].lifetime > 0 ? particles[i].age / particles[i].lifetime : 0
            let initialColor = particles[i].initialColor

            if startTime >= endTime {
                particles[i].color = endColor * initialColor
            } else if n < startTime {
                particles[i].color = startColor * initialColor
            } else if n > endTime {
                particles[i].color = endColor * initialColor
            } else {
                let t = (n - startTime) / (endTime - startTime)
                let interpolated = startColor + (endColor - startColor) * t
                particles[i].color = interpolated * initialColor
            }
        }
    }

    // R6.8: angularMovement operator
    // Mirrors CParticle.cpp:1071-1119 createAngularMovementOperator.
    // Order: rotation += angVel * dt * speed, angVel += force * dt * speed, drag, wrap to [-π, π].
    private func applyAngularMovement(drag: Float, force: SIMD3<Float>, dt: Float) {
        let speed = overrides.speed
        let pi = Float.pi
        let twoPi = Float.pi * 2

        for i in 0..<activeCount {
            // Update rotation using current angular velocity
            particles[i].rotation += particles[i].angularVelocity * dt * speed

            // Apply force (angular acceleration)
            particles[i].angularVelocity += force * dt * speed

            // Apply drag (angular velocity decay), clamp >= 0
            let dragFactor = Swift.max(0, 1 - drag * dt)
            particles[i].angularVelocity *= dragFactor

            // Wrap rotation to [-π, π] to prevent floating-point precision issues
            for axis in 0..<3 {
                while particles[i].rotation[axis] > pi {
                    particles[i].rotation[axis] -= twoPi
                }
                while particles[i].rotation[axis] < -pi {
                    particles[i].rotation[axis] += twoPi
                }
            }
        }
    }

    // R6.9: oscillateAlpha operator
    // Mirrors CParticle.cpp:1512-1554 createOscillateAlphaOperator.
    // Per-particle random frequency/phase, cosine wave, base tracking from alphaFade.
    private func applyOscillateAlpha(freqMin: Float, freqMax: Float, scaleMin: Float, scaleMax: Float, phaseMin: Float, phaseMax: Float) {
        let twoPi = Float.pi * 2
        for i in 0..<activeCount {
            // Initialize per-particle oscillator on first use
            if !particles[i].oscillateAlphaState.initialized {
                particles[i].oscillateAlphaState.frequency = rng.randomFloat(min: freqMin, max: freqMax)
                particles[i].oscillateAlphaState.scale = rng.randomFloat(min: scaleMin, max: scaleMax)
                particles[i].oscillateAlphaState.phase = rng.randomFloat(min: phaseMin, max: phaseMax + twoPi)
                particles[i].oscillateAlphaState.base = particles[i].alpha
                particles[i].oscillateAlphaState.initialized = true
            }

            let w = particles[i].oscillateAlphaState.frequency
            let t = particles[i].age
            let cosVal = (cos(w * t + particles[i].oscillateAlphaState.phase) + 1.0) * 0.5
            // mix(scaleMin, scaleMax, cosVal)
            let multiplier = scaleMin + (scaleMax - scaleMin) * cosVal
            particles[i].alpha = particles[i].oscillateAlphaState.base * multiplier
        }
    }

    // R6.10: oscillateSize operator
    // Mirrors CParticle.cpp:1555-1597 createOscillateSizeOperator.
    private func applyOscillateSize(freqMin: Float, freqMax: Float, scaleMin: Float, scaleMax: Float, phaseMin: Float, phaseMax: Float) {
        let twoPi = Float.pi * 2
        for i in 0..<activeCount {
            if !particles[i].oscillateSizeState.initialized {
                particles[i].oscillateSizeState.frequency = rng.randomFloat(min: freqMin, max: freqMax)
                particles[i].oscillateSizeState.scale = rng.randomFloat(min: scaleMin, max: scaleMax)
                particles[i].oscillateSizeState.phase = rng.randomFloat(min: phaseMin, max: phaseMax + twoPi)
                particles[i].oscillateSizeState.base = particles[i].size
                particles[i].oscillateSizeState.initialized = true
            }

            let w = particles[i].oscillateSizeState.frequency
            let t = particles[i].age
            let cosVal = (cos(w * t + particles[i].oscillateSizeState.phase) + 1.0) * 0.5
            let multiplier = scaleMin + (scaleMax - scaleMin) * cosVal
            particles[i].size = particles[i].oscillateSizeState.base * multiplier
        }
    }

    // R6.11: oscillatePosition operator
    // Mirrors CParticle.cpp:1598-1654 createOscillatePositionOperator.
    // Integrative: position += delta each frame (not direct set).
    // delta[axis] = -scale * w * sin(w*t + phase) * dt * mask * speedOverride
    private func applyOscillatePosition(freqMin: Float, freqMax: Float, scaleMin: Float, scaleMax: Float, phaseMin: Float, phaseMax: Float, mask: SIMD3<Float>, dt: Float) {
        let twoPi = Float.pi * 2
        for i in 0..<activeCount {
            // Initialize per-particle per-axis oscillator on first use
            if !particles[i].oscillatePositionState.initialized {
                for axis in 0..<3 {
                    particles[i].oscillatePositionState.frequency[axis] = rng.randomFloat(min: freqMin, max: freqMax)
                    particles[i].oscillatePositionState.scale[axis] = rng.randomFloat(min: scaleMin, max: scaleMax)
                    particles[i].oscillatePositionState.phase[axis] = rng.randomFloat(min: phaseMin, max: phaseMax + twoPi)
                }
                particles[i].oscillatePositionState.initialized = true
            }

            let t = particles[i].age
            var delta = SIMD3<Float>.zero

            for axis in 0..<3 {
                // ref: w = 2π * frequency / 2π = frequency (the 2π cancels)
                let w = particles[i].oscillatePositionState.frequency[axis]
                let move = -particles[i].oscillatePositionState.scale[axis] * w * sin(w * t + particles[i].oscillatePositionState.phase[axis]) * dt
                delta[axis] = move * mask[axis] * overrides.speed
            }

            particles[i].position += delta
        }
    }

    // controlpointattract operator
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
    // createControlPointAttractOperator.
    // For each particle within threshold distance of (controlPoint.position + origin):
    // velocity += normalize(direction) * scale * dt * speedOverride
    private func applyControlPointAttract(_ config: ControlPointAttractConfig, dt: Float) {
        let cpIdx = config.controlPoint
        guard cpIdx >= 0 && cpIdx < controlPoints.count else { return }

        // Target position = control point position + operator origin (Y-flipped for our Y-down world)
        let cpPos = controlPoints[cpIdx].position
        let target = cpPos + SIMD3<Float>(config.origin.x, -config.origin.y, config.origin.z)
        let threshold = config.threshold
        let speed = overrides.speed

        for i in 0..<activeCount {
            let direction = target - particles[i].position
            let distance = simd_length(direction)

            // Only attract if within threshold and not at the exact center
            guard distance > 0.001 && distance < threshold else { continue }

            let normalized = direction / distance
            particles[i].velocity += normalized * config.scale * dt * speed
        }
    }

    // vortex operator
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
    // createVortexOperator.
    // Applies tangential velocity around a control point axis.
    // Speed interpolates between speedInner and speedOuter based on distance.
    private func applyVortex(_ config: VortexConfig, dt: Float) {
        let cpIdx = config.controlPoint
        guard cpIdx >= 0 && cpIdx < controlPoints.count else { return }

        let cpPos = controlPoints[cpIdx].position
        let center = cpPos + SIMD3<Float>(config.offset.x, -config.offset.y, config.offset.z)
        // Normalize axis (ref: if length > 0, normalize; else default to Z)
        var axis = config.axis
        let axisLen = simd_length(axis)
        if axisLen > 0 {
            axis = axis / axisLen
        } else {
            axis = SIMD3<Float>(0, 0, 1)
        }
        let speed = overrides.speed

        for i in 0..<activeCount {
            let toParticle = particles[i].position - center

            // Ref: distance = length(radialVector) — full 3D distance
            let distance = simd_length(toParticle)

            // Compute tangent = normalize(cross(axis, toParticle))
            // Mirrors ref: glm::cross(axis, radialVector)
            let crossProduct = simd_cross(axis, toParticle)
            let crossLen = simd_length(crossProduct)
            guard crossLen > 0.001 else { continue }
            let tangent = crossProduct / crossLen

            // Interpolate speed based on distance
            // Mirrors ref standard vortex mode (no ring)
            let vortexSpeed: Float
            let disMid = config.distanceOuter - config.distanceInner + 0.1
            if disMid < 0 || distance < config.distanceInner {
                vortexSpeed = config.speedInner
            } else if distance > config.distanceOuter {
                vortexSpeed = config.speedOuter
            } else {
                let t = (distance - config.distanceInner) / disMid
                vortexSpeed = config.speedInner + (config.speedOuter - config.speedInner) * t
            }

            particles[i].velocity += tangent * vortexSpeed * dt * speed
        }
    }

    // remapvalue operator. **No reference implementation in either
    // linux-wallpaperengine-ref or kde-wallpaper-plugin-ref** — the
    // semantic is reverse-engineered from the JSON field names and
    // the resulting visual on wallpaper 3563908623's
    // `rain_screen_fast_4k` (water droplets fall on slightly curved
    // trajectories rather than dead-straight gravity lines). See
    // `RemapValueConfig` docstring for the full reasoning.
    //
    // Phase 1 only handles `output == "velocity"` +
    // `transformfunction == "simplexnoise"`; other branches are no-ops
    // (the operator silently leaves velocity unchanged).
    //
    // Per axis: `velocity[i] = lerp(rangeMin[i], rangeMax[i], (n + 1) * 0.5)`
    // where `n = simplexNoise(particle.position * 1/inputScale + age)`.
    // _Validates: visual nit identified during eventfollow visual
    //  validation — fast_4k droplets need slight curl per WPE PC visual._
    private func applyRemapValue(_ config: RemapValueConfig, dt: Float) {
        guard config.output == "velocity",
              config.transformFunction == "simplexnoise",
              config.inputScale > 0 else {
            return
        }
        // Per-axis offsets so each component samples a decorrelated
        // simplex field — otherwise all axes track the same noise value
        // and the velocity jumps along the diagonal `(min..max)` line
        // instead of behaving like an independent noise on each axis.
        // Constant offsets are arbitrary; values picked from
        // `applyTurbulentVelocity` (which uses the same trick) for
        // consistency.
        let phaseX: Float = 0
        let phaseY: Float = 100
        let phaseZ: Float = 200
        for i in 0..<activeCount {
            let p = particles[i]
            // Noise time axis. Frequency tuned via offline simulation
            //   * baseT = age × 0.5 (period ≈ 4s) gave only 0.4 sign-changes
            //     per particle over the 2s lifetime → visibly straight
            //     diagonal trajectories (mean |X drift| ≈ 165px).
            //   * baseT = age × 1.5 (period ≈ 1.3s) gives ~1.9 sign-changes
            //     per particle and mean |X drift| ≈ 45px → "subtle curl
            //     like real water droplets" (matches WPE PC reference
            //     visual on `rain_screen_fast_4k`).
            // inputScale (JSON field, =10 here) is recorded but Phase 1
            // does not honor its literal interpretation (which would
            // give either dead-straight at /10 or strobe jitter at ×10).
            // slotPhase decorrelates particles so adjacent slots don't
            // share trajectory shape (otherwise visible banding).
            let slotPhase = Float(i) * 17.0
            let baseT = p.age * 1.5
            let nx = WESimplexNoise.noise3D(baseT + phaseX + slotPhase, slotPhase, 0)
            let ny = WESimplexNoise.noise3D(slotPhase, baseT + phaseY + slotPhase, 0)
            let nz = WESimplexNoise.noise3D(slotPhase, 0, baseT + phaseZ + slotPhase)
            // Map noise from ~[-1, 1] to [0, 1] for lerp.
            let tx = (nx + 1) * 0.5
            let ty = (ny + 1) * 0.5
            let tz = (nz + 1) * 0.5
            let newX = config.outputRangeMin.x + (config.outputRangeMax.x - config.outputRangeMin.x) * tx
            // Y is flipped because WE uses Y-up (output negative Y =
            // downward fall in our screen-space coords).
            let newY = -(config.outputRangeMin.y + (config.outputRangeMax.y - config.outputRangeMin.y) * ty)
            let newZ = config.outputRangeMin.z + (config.outputRangeMax.z - config.outputRangeMin.z) * tz
            particles[i].velocity = SIMD3<Float>(newX, newY, newZ)
        }
    }

    // mapsequencearoundcontrolpoint initializer application
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CParticle.cpp
    // createMapSequenceAroundControlPointInitializer.
    // Distributes particles in a circular pattern: angle = (sequenceIndex / count) * 2π
    // Position = CP position, velocity = rotated random speed vector.
    private func applyMapSequenceAroundControlPoint(_ cfg: MapSequenceAroundControlPointConfig, initializerIndex: Int, to p: inout Particle) {
        let cpIdx = cfg.controlPoint
        guard cpIdx >= 0 && cpIdx < controlPoints.count else { return }

        let count = max(1, cfg.count)

        // Compute angle from sequence counter
        let angle = (Float(sequenceCounters[initializerIndex]) / Float(count)) * Float.pi * 2.0

        // Advance sequence counter (wraps around)
        sequenceCounters[initializerIndex] = (sequenceCounters[initializerIndex] + 1) % count

        // Set position to control point position (already in local space)
        p.position = controlPoints[cpIdx].position

        // Generate random velocity in [speedMin, speedMax] per axis
        // Ref flips Y on the random velocity before rotation
        var vel = SIMD3<Float>(
            rng.randomFloat(min: cfg.speedMin.x, max: cfg.speedMax.x),
            rng.randomFloat(min: cfg.speedMin.y, max: cfg.speedMax.y),
            rng.randomFloat(min: cfg.speedMin.z, max: cfg.speedMax.z)
        )
        // Y-flip: ref uses Y-UP, we use Y-DOWN
        vel.y = -vel.y

        // Rotate velocity around Z axis by angle
        let cosA = cos(angle)
        let sinA = sin(angle)
        let rotatedVel = SIMD3<Float>(
            vel.x * cosA - vel.y * sinA,
            vel.x * sinA + vel.y * cosA,
            vel.z
        )

        p.velocity = rotatedVel
    }
}

// MARK: - Deterministic PRNG

/// Simple xoshiro256** PRNG for deterministic particle simulation.
public struct WEParticleRNG: Sendable {
    private var state: (UInt64, UInt64, UInt64, UInt64)

    public init(seed: UInt64) {
        // SplitMix64 to initialize state from a single seed
        var s = seed
        func next() -> UInt64 {
            s &+= 0x9e3779b97f4a7c15
            var z = s
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        state = (next(), next(), next(), next())
    }

    public mutating func nextUInt64() -> UInt64 {
        let result = rotl(state.1 &* 5, 7) &* 9
        let t = state.1 << 17
        state.2 ^= state.0
        state.3 ^= state.1
        state.1 ^= state.2
        state.0 ^= state.3
        state.2 ^= t
        state.3 = rotl(state.3, 45)
        return result
    }

    /// Generate a random Float in [min, max]. Handles min > max gracefully (swaps).
    public mutating func randomFloat(in range: ClosedRange<Float>) -> Float {
        var lower = range.lowerBound
        var upper = range.upperBound
        if lower > upper { swap(&lower, &upper) }
        if lower >= upper { return lower }
        let fraction = Float(nextUInt64() >> 11) / Float(1 << 53)
        return lower + (upper - lower) * fraction
    }

    /// Generate a random Float between min and max. Safe when min > max.
    public mutating func randomFloat(min: Float, max: Float) -> Float {
        var lo = min
        var hi = max
        if lo > hi { swap(&lo, &hi) }
        if lo >= hi { return lo }
        let fraction = Float(nextUInt64() >> 11) / Float(1 << 53)
        return lo + (hi - lo) * fraction
    }

    /// Generate a random Float in [min, max], handling min > max gracefully.
    public mutating func randomFloatSafe(min: Float, max: Float) -> Float {
        randomFloat(min: min, max: max)
    }

    /// Generate a random unit vector on the unit sphere (Marsaglia method).
    public mutating func randomUnitVector() -> SIMD3<Float> {
        // Marsaglia method: generate two uniform values in [-1,1],
        // reject if x²+y² >= 1, then compute z from the remaining.
        while true {
            let x = randomFloat(in: -1...1)
            let y = randomFloat(in: -1...1)
            let s = x * x + y * y
            if s < 1 {
                let factor = 2 * sqrt(1 - s)
                return SIMD3<Float>(x * factor, y * factor, 1 - 2 * s)
            }
        }
    }

    private func rotl(_ x: UInt64, _ k: Int) -> UInt64 {
        (x << k) | (x >> (64 - k))
    }
}
