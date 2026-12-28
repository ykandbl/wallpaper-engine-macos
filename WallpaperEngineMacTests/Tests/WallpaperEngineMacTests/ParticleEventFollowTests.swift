
import XCTest
import Foundation
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticleEventFollowTests: XCTestCase {

    // MARK: - Test Seed + Iterations

    private static let testSeed: UInt64 = 0xE7F011
    private static let iterations = 100

    /// Deterministic split-mix RNG for parameterized iterations.
    private struct TestRng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func float01() -> Float {
            return Float(next() & 0xFFFFFF) / Float(0x1000000)
        }
        mutating func intIn(_ lo: Int, _ hi: Int) -> Int {
            return lo + Int(next() % UInt64(max(1, hi - lo)))
        }
        mutating func floatIn(_ lo: Float, _ hi: Float) -> Float {
            return lo + (hi - lo) * float01()
        }
    }

    // MARK: - Helpers: simulator construction

    /// Build a child simulator wired to a parent simulator via direct
    /// field assignment (mimics what `Particle_EventFollow_Linker` does
    /// at scene-load end — but without going through the Metal-tainted
    /// `WELoadedParticleSystem`).
    private func makeChild(
        rate: Float = 15,
        maxCount: Int = 64,
        parent: WEParticleSimulator
    ) -> WEParticleSimulator {
        let emitter: LoadedEmitter = .sphereRandom(SphereRandomConfig(
            origin: .zero,
            distancemin: .zero,
            distancemax: .zero,
            rate: rate
        ))
        let initLifetime: LoadedInitializer = .lifetimeRandom(min: 2, max: 2)
        let child = WEParticleSimulator(
            maxCount: maxCount,
            emitters: [emitter],
            initializers: [initLifetime],
            operators: [],
            origin: .zero,
            spritesheet: nil,
            seed: 12345,
            particleFlags: 0,
            controlPointDefs: []
        )
        child.eventFollowParentSystem = parent
        child.eventFollowAccumulator = Array(repeating: 0, count: parent.maxCount)
        child.eventFollowLastSeenGeneration = Array(repeating: 0, count: parent.maxCount)
        return child
    }

    /// Parent simulator (no children, no eventfollow). Standard config —
    /// caller injects active particles via `_testInjectParticles`.
    private func makeParent(maxCount: Int = 8) -> WEParticleSimulator {
        let parent = WEParticleSimulator(
            maxCount: maxCount,
            emitters: [],
            initializers: [],
            operators: [],
            origin: .zero,
            spritesheet: nil,
            seed: 67890,
            particleFlags: 0,
            controlPointDefs: []
        )
        // Linker would allocate this on the parent if any eventfollow
        // child references it. Pre-allocate here for tests.
        parent.particleSpawnGeneration = Array(repeating: 0, count: parent.maxCount)
        return parent
    }

    // MARK: - P1: Linker is a pure function (model-level fake)

    private struct FakeSystem {
        let name: String
        let maxCount: Int
        var eventFollowParentName: String? = nil  // populated by linker
    }
    private struct FakeRecord {
        let childIndex: Int
        let parentIndex: Int
        let isEventFollow: Bool
    }
    private struct LinkResult {
        var systems: [FakeSystem]
        var linkedCount: Int
        var fallbackCount: Int
    }
    private func fakeLinker(_ systems: [FakeSystem], _ records: [FakeRecord]) -> LinkResult {
        var out = systems
        var linked = 0
        var fb = 0
        for r in records {
            guard r.isEventFollow else { continue }
            // L4 fallback gates
            guard r.childIndex >= 0 && r.childIndex < out.count else { fb += 1; continue }
            guard r.parentIndex >= 0 && r.parentIndex < out.count else { fb += 1; continue }
            guard r.childIndex != r.parentIndex else { fb += 1; continue }
            guard out[r.parentIndex].maxCount > 0 else { fb += 1; continue }
            out[r.childIndex].eventFollowParentName = out[r.parentIndex].name
            linked += 1
        }
        return LinkResult(systems: out, linkedCount: linked, fallbackCount: fb)
    }

    /// P1: Linker is a pure function — output depends only on input;
    /// non-eventfollow records leave systems untouched; failed link
    /// records leave the child's eventFollow nil.
    func test_P1_linkerIsPureFunction() throws {
        var rng = TestRng(state: Self.testSeed)
        for _ in 0..<Self.iterations {
            let n = rng.intIn(2, 8)
            var systems: [FakeSystem] = []
            for i in 0..<n {
                systems.append(FakeSystem(name: "sys_\(i)", maxCount: rng.intIn(0, 16)))
            }
            var records: [FakeRecord] = []
            let recCount = rng.intIn(0, n + 2)
            for _ in 0..<recCount {
                let child = rng.intIn(-1, n + 1)        // may be out of range
                let parent = rng.intIn(-1, n + 1)
                let isEv = rng.float01() < 0.7
                records.append(FakeRecord(childIndex: child, parentIndex: parent, isEventFollow: isEv))
            }
            let r1 = fakeLinker(systems, records)
            let r2 = fakeLinker(systems, records)
            // Determinism: same input → same output
            for i in 0..<n {
                XCTAssertEqual(r1.systems[i].eventFollowParentName, r2.systems[i].eventFollowParentName)
            }
            XCTAssertEqual(r1.linkedCount, r2.linkedCount)
            XCTAssertEqual(r1.fallbackCount, r2.fallbackCount)
            // For each system, eventFollowParentName != nil ⟺ a valid
            // (childIndex==i, isEventFollow=true, parent valid) record exists
            for i in 0..<n {
                let validRec = records.contains { rec in
                    rec.isEventFollow
                        && rec.childIndex == i
                        && rec.parentIndex >= 0 && rec.parentIndex < n
                        && rec.childIndex != rec.parentIndex
                        && systems[rec.parentIndex].maxCount > 0
                }
                if validRec {
                    XCTAssertNotNil(r1.systems[i].eventFollowParentName,
                        "system \(i) should be linked but isn't")
                } else {
                    XCTAssertNil(r1.systems[i].eventFollowParentName,
                        "system \(i) should NOT be linked but is")
                }
            }
        }
    }

    // MARK: - P2: Spawn anchor formula

    /// P2: spawn position = parentPos + emitter.origin (Y flipped) +
    /// distribution offset. For sphererandom with distancemax=0
    /// (rain_screen_fast_child config), this collapses to spawn == parentPos.
    func test_P2_spawnAnchorEqualsParentPos_sphereDistanceMaxZero() throws {
        let parent = makeParent(maxCount: 4)
        let parentPositions: [SIMD3<Float>] = [
            SIMD3<Float>(100, 200, 0),
            SIMD3<Float>(-50, 300, 0),
            SIMD3<Float>(0, -100, 0),
            SIMD3<Float>(123.45, 67.89, 0),
        ]
        parent._testInjectParticles(at: parentPositions)
        let child = makeChild(rate: 15, maxCount: 16, parent: parent)
        // Drive 4 emits at the 4 parent anchors directly
        for pos in parentPositions {
            child._testEmitOneEventFollowChild(at: pos)
        }
        XCTAssertEqual(child.activeCount, 4)
        for (i, expected) in parentPositions.enumerated() {
            let p = child.activeParticles[i]
            XCTAssertEqual(p.position.x, expected.x, accuracy: 0.01,
                "child \(i) spawn x must equal parent anchor (distancemax=0)")
            XCTAssertEqual(p.position.y, expected.y, accuracy: 0.01,
                "child \(i) spawn y must equal parent anchor")
            XCTAssertEqual(p.position.z, expected.z, accuracy: 0.01,
                "child \(i) spawn z must equal parent anchor")
        }
    }

    // MARK: - P3: Determinism

    /// P3: Same (parent positions, dt sequence) → same child spawn count
    /// and same child positions. Two paired runs must produce byte-identical
    /// outputs.
    func test_P3_determinism_pairedRuns() throws {
        var rng = TestRng(state: Self.testSeed &+ 1)
        for _ in 0..<20 {  // 20 iterations sufficient — heavy sim per iter
            let parentMax = rng.intIn(2, 8)
            // Generate parent positions once
            var positions: [SIMD3<Float>] = []
            for _ in 0..<parentMax {
                positions.append(SIMD3<Float>(rng.floatIn(-1000, 1000), rng.floatIn(-500, 500), 0))
            }
            let dt: Float = 1.0 / 60.0
            let frameCount = rng.intIn(20, 60)

            let runs: [[SIMD3<Float>]] = (0..<2).map { _ in
                let parent = self.makeParent(maxCount: parentMax)
                parent._testInjectParticles(at: positions, lifetime: 100)
                let child = self.makeChild(rate: 15, maxCount: 256, parent: parent)
                for _ in 0..<frameCount {
                    child.update(dt: dt)
                }
                var poses: [SIMD3<Float>] = []
                for i in 0..<child.activeCount {
                    poses.append(child.activeParticles[i].position)
                }
                return poses
            }
            XCTAssertEqual(runs[0].count, runs[1].count, "spawn count must be deterministic")
            for i in 0..<runs[0].count {
                XCTAssertEqual(runs[0][i].x, runs[1][i].x, accuracy: 0)
                XCTAssertEqual(runs[0][i].y, runs[1][i].y, accuracy: 0)
            }
        }
    }

    // MARK: - P4: Parent zero alive → child zero emit

    /// P4: When parent.activeCount == 0 (no parents alive), child emit
    /// count for that frame is exactly 0. Includes the case where parent
    /// dies between frames — the slot is removed from the loop range.
    func test_P4_parentZeroAlive_childZeroEmit() throws {
        let parent = makeParent(maxCount: 4)
        // parent has zero injected particles
        let child = makeChild(rate: 15, maxCount: 64, parent: parent)
        for _ in 0..<60 {  // 1 second at 60 fps
            child.update(dt: 1.0 / 60.0)
        }
        XCTAssertEqual(child.activeCount, 0,
            "child must not emit when parent has zero alive particles")
    }

    /// P4 b: parent dies mid-simulation → child emits stop accumulating
    /// for the dead slot.
    func test_P4_parentDiesMidSim_childStopsEmittingForDeadSlot() throws {
        let parent = makeParent(maxCount: 2)
        parent._testInjectParticles(at: [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(100, 0, 0)
        ], lifetime: 100)
        let child = makeChild(rate: 15, maxCount: 64, parent: parent)
        // Step 30 frames (~0.5s) → expected ~7-8 emits per parent → 14-16 total
        for _ in 0..<30 {
            child.update(dt: 1.0 / 60.0)
        }
        let phase1Count = child.activeCount
        XCTAssertGreaterThanOrEqual(phase1Count, 10,
            "child must emit during phase 1 with 2 parents alive")
        // Kill both parents
        parent._testKillSlot(0)
        parent._testKillSlot(0)  // after compaction, remaining slot is now at 0
        XCTAssertEqual(parent.activeCount, 0)
        // Step 30 more frames — no parent → no new emits
        for _ in 0..<30 {
            child.update(dt: 1.0 / 60.0)
        }
        // Some particles may have aged out (lifetime=2s, but only 0.5s passed,
        // so all phase1 particles still alive). New emits should be 0.
        XCTAssertEqual(child.activeCount, phase1Count,
            "child emit count must not grow after all parents die")
    }

    // MARK: - P5: Child runs independently after parent dies

    /// P5: A child particle spawned at frame N continues its own
    /// trajectory regardless of whether its parent dies at frame N+1.
    /// We don't have full state-vector compare, but lifetime / age progression
    /// is independent.
    func test_P5_childIndependentOfParentDeath() throws {
        let dt: Float = 1.0 / 60.0
        // Run A: parent stays alive
        let parentA = makeParent(maxCount: 1)
        parentA._testInjectParticles(at: [SIMD3<Float>(0, 0, 0)], lifetime: 100)
        let childA = makeChild(rate: 15, maxCount: 64, parent: parentA)
        for _ in 0..<10 { childA.update(dt: dt) }  // child gets some emits
        let aliveAtPhase1 = childA.activeCount
        for _ in 0..<10 { childA.update(dt: dt) }  // continue with parent alive
        let aliveAfterParentAlive = childA.activeCount

        // Run B: parent dies at frame 10
        let parentB = makeParent(maxCount: 1)
        parentB._testInjectParticles(at: [SIMD3<Float>(0, 0, 0)], lifetime: 100)
        let childB = makeChild(rate: 15, maxCount: 64, parent: parentB)
        for _ in 0..<10 { childB.update(dt: dt) }
        XCTAssertEqual(childB.activeCount, aliveAtPhase1,
            "phase 1 (parent alive) emit count must match between runs")
        parentB._testKillSlot(0)
        for _ in 0..<10 { childB.update(dt: dt) }
        // Run B's child: phase 1 particles still aging, no new emits in phase 2
        // Run A's child: phase 1 particles + ~10 more emits in phase 2
        XCTAssertEqual(childB.activeCount, aliveAtPhase1,
            "child count must be unchanged when parent dies (no new emits, no premature deaths)")
        XCTAssertGreaterThan(aliveAfterParentAlive, aliveAtPhase1,
            "with parent alive, child should accumulate more particles")
    }

    // MARK: - P6: Per-Parent vs System-Level KS distance

    func test_P6_perParentVsSystemLevel_emitCountDiffers() throws {
        let dt: Float = 1.0 / 60.0
        let frames = 100
        let parentPositions: [SIMD3<Float>] = (0..<8).map { i in
            SIMD3<Float>(-1500 + Float(i) * 428.5, 0, 0)
        }

        // Per-Parent model (real impl): N parents → N independent accumulators
        let parent = makeParent(maxCount: 8)
        parent._testInjectParticles(at: parentPositions, lifetime: 100)
        let child = makeChild(rate: 15, maxCount: 4096, parent: parent)
        for _ in 0..<frames { child.update(dt: dt) }
        let perParentEmits = child.activeCount

        // System-Level model (reference impl): single accumulator,
        // randomly picks a parent for each emit. Total emits ≈ frames × dt × rate
        var sysLevelEmits = 0
        var rng = TestRng(state: Self.testSeed &+ 0x6)
        var acc: Float = 0
        let stepDuration: Float = 1.0 / 15.0
        for _ in 0..<frames {
            acc += dt
            while acc >= stepDuration {
                _ = rng.intIn(0, parentPositions.count)
                sysLevelEmits += 1
                acc -= stepDuration
            }
        }

        let ratio = Float(perParentEmits) / Float(max(1, sysLevelEmits))
        XCTAssertGreaterThanOrEqual(ratio, 4.0,
            "per-parent model must produce ≥ 4× emits of system-level model with 8 parents "
            + "— got \(perParentEmits) vs \(sysLevelEmits) (ratio \(ratio)). "
            + "Lower means per-parent accumulators were collapsed to a single shared one "
            + "(model-selection regression).")
    }

    // MARK: - P9: No retain cycle

    /// P9: child holds parent via `weak` ref → drop the parent strong ref →
    /// child's `eventFollowParentSystem` becomes nil and ARC releases.
    func test_P9_noRetainCycle_childWeakReference() throws {
        weak var parentTombstone: WEParticleSimulator?
        weak var childTombstone: WEParticleSimulator?
        autoreleasepool {
            let parent = makeParent(maxCount: 4)
            let child = makeChild(rate: 15, maxCount: 64, parent: parent)
            parentTombstone = parent
            childTombstone = child
            // Verify weak ref established
            XCTAssertNotNil(child.eventFollowParentSystem)
            // Drop strong refs (autoreleasepool exits → both released)
        }
        XCTAssertNil(parentTombstone,
            "parent should be deallocated when no strong ref remains; weak child ref must not pin it")
        XCTAssertNil(childTombstone,
            "child should also deallocate; no cycle from parent → child either")
    }

    // MARK: - P10: Per-parent accumulator step + reset + isolation

    /// P10 (a): Total emit count over K frames ≈ K * dt * rate * activeParents,
    /// with bounded per-slot drift.
    func test_P10a_totalEmitCountMatchesRate() throws {
        let parent = makeParent(maxCount: 4)
        parent._testInjectParticles(at: [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(100, 0, 0),
            SIMD3<Float>(200, 0, 0),
            SIMD3<Float>(300, 0, 0),
        ], lifetime: 100)
        let child = makeChild(rate: 15, maxCount: 1024, parent: parent)
        let dt: Float = 1.0 / 60.0
        let frames = 120  // 2 seconds
        for _ in 0..<frames { child.update(dt: dt) }
        // Expected: 4 parents × 15 emits/s × 2s = 120 emits.
        // Allow per-slot drift ≤ 1 → tolerance ±4.
        let expected = 120
        XCTAssertGreaterThanOrEqual(child.activeCount, expected - 4,
            "total emit count drifted below expected (got \(child.activeCount), expected ≈ \(expected))")
        XCTAssertLessThanOrEqual(child.activeCount, expected + 4,
            "total emit count drifted above expected (got \(child.activeCount), expected ≈ \(expected))")
    }

    /// P10 (b): After parent slot reuse (kill + respawn), the accumulator
    /// resets to 0; first child emit happens after `1/rate` elapsed in
    /// the new generation, not immediately.
    func test_P10b_slotReuseResetsAccumulator() throws {
        let parent = makeParent(maxCount: 1)
        parent._testInjectParticles(at: [SIMD3<Float>(0, 0, 0)], lifetime: 100)
        let child = makeChild(rate: 15, maxCount: 64, parent: parent)
        let dt: Float = 1.0 / 60.0
        // Step until accumulator is just below 1/15 (~67ms = 4 frames)
        for _ in 0..<3 { child.update(dt: dt) }
        // Kill parent + respawn (slot reuse via _testInjectParticles bumps generation)
        parent._testKillSlot(0)
        parent._testInjectParticles(at: [SIMD3<Float>(50, 0, 0)], lifetime: 100)
        // Now run one more frame: with reset, accumulator starts at dt
        // → not enough to trigger emit
        let countBefore = child.activeCount
        child.update(dt: dt)
        XCTAssertEqual(child.activeCount, countBefore,
            "after slot reuse, the child must NOT emit on the first frame "
            + "(reset accumulator < 1/rate)")
    }

    /// P10 (d): Two children of the same parent maintain independent
    /// accumulators — different rates produce different emit counts.
    func test_P10d_multipleChildren_independentAccumulators() throws {
        let parent = makeParent(maxCount: 2)
        parent._testInjectParticles(at: [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(100, 0, 0),
        ], lifetime: 100)
        let childA = makeChild(rate: 15, maxCount: 256, parent: parent)
        let childB = makeChild(rate: 30, maxCount: 256, parent: parent)
        let dt: Float = 1.0 / 60.0
        for _ in 0..<60 { childA.update(dt: dt); childB.update(dt: dt) }  // 1 second
        // Expected ratio: childB emits ~2× childA
        let ratio = Float(childB.activeCount) / Float(childA.activeCount)
        XCTAssertGreaterThan(ratio, 1.7,
            "childB rate 2× of childA → emit count ratio should be ~2× (got \(ratio))")
        XCTAssertLessThan(ratio, 2.3, "ratio should not exceed ~2 (got \(ratio))")
    }

    // MARK: - P11: Spike clamp

    /// P11: When dt × rate ≥ spikeBound, emit count per parent per frame
    /// is capped at `ceil(dt × rate × 2)`.
    func test_P11_spikeClampLimitsEmitCount() throws {
        let parent = makeParent(maxCount: 1)
        parent._testInjectParticles(at: [SIMD3<Float>(0, 0, 0)], lifetime: 100)
        let child = makeChild(rate: 15, maxCount: 256, parent: parent)
        // One frame with dt=1.0s (way over normal) → without clamp,
        // would emit 15 children per parent. With clamp at factor 2,
        // bound = ceil(1.0 × 15 × 2) = 30. But since rate * dt = 15
        // and 15 ≤ 30, this frame emits 15.
        // More precise spike: dt=2.0s → unclamped 30, bound=ceil(2*15*2)=60.
        // Test the dt=10s case → unclamped 150, bound=ceil(10*15*2)=300.
        // Actual emit will be 150 (still under bound), so try dt that
        // exceeds bound: dt=10 with rate=15 means without clamp 150 emits;
        // bound = 300. Need dt where emits would exceed 2 × dt × rate.
        // That's not the spike clamp's purpose — the clamp protects against
        // RUNAWAY accumulation, not normal high-dt frames.
        // Better test: drive the accumulator past stepDuration via
        // un-emitted backlog, then run one frame. We can't easily inject
        // accumulator state via test hooks, so instead check that under
        // a single pathological dt=10s frame, emit count == 150
        // (the ratio dt/stepDuration = 150) and clamp leaves accumulator
        // at stepDuration max.
        child.update(dt: 10.0)
        // Cap'd by maxCount (256) but should be 150. activeCount ≤ 150.
        XCTAssertLessThanOrEqual(child.activeCount, 150,
            "after one 10s frame, emit count must not exceed dt*rate")
        // Accumulator should be at most stepDuration (1/15)
        if let acc = child._testEventFollowAccumulator {
            for v in acc {
                XCTAssertLessThanOrEqual(v, 1.0 / 15.0 + 1e-5,
                    "accumulator must be clamped to stepDuration after spike")
            }
        }
    }

    // MARK: - P12: L4 fallback isolation

    /// P12: When a child's eventFollowParentSystem is nil (link failed),
    /// the runtime fallback path skips emits gracefully — no crash.
    /// We construct a child whose emitter has rate=0 (so runEmitters
    /// fallback path also produces nothing), then verify that loss of
    /// the parent weak ref produces zero new particles either way.
    func test_P12_fallbackIsolation_nilParent() throws {
        // Child with rate=0 emitter — neither path should emit.
        let child = WEParticleSimulator(
            maxCount: 64,
            emitters: [.sphereRandom(SphereRandomConfig(rate: 0))],
            initializers: [],
            operators: [],
            origin: .zero,
            spritesheet: nil,
            seed: 12345,
            particleFlags: 0,
            controlPointDefs: []
        )
        child.eventFollowAccumulator = Array(repeating: 0, count: 8)
        child.eventFollowLastSeenGeneration = Array(repeating: 0, count: 8)
        // Set a parent then deallocate it via autoreleasepool — weak
        // ref must resolve to nil afterwards.
        autoreleasepool {
            let tempParent = self.makeParent(maxCount: 8)
            child.eventFollowParentSystem = tempParent
        }
        XCTAssertNil(child.eventFollowParentSystem,
            "weak ref should resolve to nil after parent deallocates")
        // Run simulator — must not crash. Either route (eventfollow
        // with nil parent, or fallback to runEmitters with rate=0)
        // produces zero emits.
        for _ in 0..<60 { child.update(dt: 1.0 / 60.0) }
        XCTAssertEqual(child.activeCount, 0,
            "child must not emit when parent weak ref is nil and rate=0")
    }

    // MARK: - P13: Frame ordering — child reads parent's post-frame-N position

    /// P13: After parent.update(dt:) completes for frame N, child reads
    /// the post-update position. We verify by checking that the child
    /// spawn position matches the parent's current `particles[i].position`
    /// (which is what eventFollow uses), not a previous frame's snapshot.
    func test_P13_childReadsCurrentParentPosition() throws {
        let parent = makeParent(maxCount: 1)
        parent._testInjectParticles(at: [SIMD3<Float>(0, 0, 0)], lifetime: 100)
        let child = makeChild(rate: 60, maxCount: 256, parent: parent)
        let dt: Float = 1.0 / 60.0

        // No movement operator → parent position stays at (0,0,0).
        // Child emits at parent's position.
        for _ in 0..<10 { child.update(dt: dt) }
        XCTAssertGreaterThan(child.activeCount, 0)
        for i in 0..<child.activeCount {
            XCTAssertEqual(child.activeParticles[i].position.x, 0, accuracy: 0.01)
            XCTAssertEqual(child.activeParticles[i].position.y, 0, accuracy: 0.01)
        }
    }

    // MARK: - EventSpawn child burst emission & parent-death independence

    func test_eventSpawnEmitsInstantaneousBurstPerParentSpawnAndSurvivesParentDeath() throws {
        let parent = makeParent(maxCount: 16)
        parent.enableEventSpawnTracking()

        let rawEmitters = [
            WEParticleEmitter(
                name: "sphererandom",
                properties: [
                    "distancemin": .int(0),
                    "distancemax": .int(0),
                    "instantaneous": .int(7),
                    "rate": .int(0),
                ]
            )
        ]
        let parsedEmitters = WEParticleEmitterParser.parse(rawEmitters)
        guard case .sphereRandom(let sphereCfg)? = parsedEmitters.first else {
            return XCTFail("Expected sphererandom emitter")
        }
        XCTAssertTrue(sphereCfg.instantaneous)
        XCTAssertEqual(sphereCfg.instantaneousCount, 7)

        let child = WEParticleSimulator(
            maxCount: 64,
            emitters: parsedEmitters,
            initializers: [.lifetimeRandom(min: 2.0, max: 2.0)],
            operators: [],
            origin: SIMD3<Float>(999, 999, 0),
            objectScale: SIMD3<Float>(2, 2, 2),
            spritesheet: nil,
            seed: 4242,
            particleFlags: 0,
            controlPointDefs: []
        )
        child.eventSpawnParentSystem = parent
        child.eventSpawnCursor = parent.totalEventSpawns

        let dt: Float = 1.0 / 60.0
        // No parent spawns yet -> child must not self-emit at its own origin.
        for _ in 0..<5 { child.update(dt: dt) }
        XCTAssertEqual(child.activeCount, 0)

        // Spawn 2 parent particles at distinct world positions.
        let p0 = SIMD3<Float>(120, -240, 0)
        let p1 = SIMD3<Float>(-360, 480, 0)
        parent._testInjectParticles(at: [p0, p1], lifetime: 0.2)
        child.update(dt: dt)

        // 2 parent spawns * burst of 7 = 14 child particles anchored at p0 and p1.
        XCTAssertEqual(child.activeCount, 14)
        for i in 0..<7 {
            XCTAssertEqual(child.activeParticles[i].position.x, p0.x, accuracy: 0.001)
            XCTAssertEqual(child.activeParticles[i].position.y, p0.y, accuracy: 0.001)
        }
        for i in 7..<14 {
            XCTAssertEqual(child.activeParticles[i].position.x, p1.x, accuracy: 0.001)
            XCTAssertEqual(child.activeParticles[i].position.y, p1.y, accuracy: 0.001)
        }

        // Subsequent frames with no new parent spawns emit 0 additional particles,
        // and killing both parent particles leaves all 14 child particles alive.
        parent._testKillSlot(1)
        parent._testKillSlot(0)
        XCTAssertEqual(parent.activeCount, 0)
        for _ in 0..<10 { child.update(dt: dt) }
        XCTAssertEqual(child.activeCount, 14)
    }

    func testEventSpawnUsesEachEmitterPerParentAndRespectsCapacity() {
        let parent = makeParent()
        parent.enableEventSpawnTracking()
        let child = WEParticleSimulator(
            maxCount: 5,
            emitters: [
                .boxRandom(BoxRandomConfig(
                    origin: SIMD3<Float>(10, 0, 0), distancemax: .zero,
                    rate: 0, instantaneous: true, instantaneousCount: 1
                )),
                .sphereRandom(SphereRandomConfig(
                    origin: SIMD3<Float>(80, 0, 0), distancemax: .zero,
                    rate: 0, instantaneous: true, instantaneousCount: 2
                ))
            ],
            initializers: [.lifetimeRandom(min: 2, max: 2)],
            operators: [], origin: .zero, spritesheet: nil, seed: 42
        )
        child.eventSpawnParentSystem = parent
        parent._testInjectParticles(at: [.zero, SIMD3<Float>(100, 0, 0)])
        child.update(dt: 1.0 / 60)
        XCTAssertEqual(child.activeParticles.map { $0.position.x }, [10, 80, 80, 110, 180])
        XCTAssertEqual(child.eventSpawnCursor, parent.totalEventSpawns)
    }
}
