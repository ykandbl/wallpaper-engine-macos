import XCTest
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticleInstanceOverrideTests: XCTestCase {
    func testPaletteKeepsNormalizedTriplesAndIgnoresInvalidLists() {
        let parsed = WEParticleInitializerParser.parse([
            .init(name: "colorlist", properties: ["colors": .array([.string("1 0.5 0"), .string("0 0 1")])]),
            .init(name: "colorlist", properties: ["colors": .array([])]),
            .init(name: "colorlist", properties: ["colors": .string("bad")])
        ])
        XCTAssertEqual(parsed.result.count, 1)
        guard case .colorList(let colors) = parsed.result.first else { return XCTFail("missing colors") }
        XCTAssertEqual(colors, [SIMD3<Float>(1, 0.5, 0), SIMD3<Float>(0, 0, 1)])
    }

    func test_authoredAndGlobalMultipliersComposeWithoutDroppingColor() {
        let authored = WEParticleInstanceOverrides(
            count: 0.5,
            size: 1.2,
            lifetime: 0.75,
            speed: 0.8,
            alpha: 0.6,
            rate: 0.4,
            brightness: 0.9,
            color: SIMD3<Float>(0.2, 0.4, 0.6)
        )
        let global = WEParticleInstanceOverrides(
            count: 1.5,
            size: 2,
            lifetime: 0.5,
            speed: 1.25
        )

        let result = authored.combined(with: global)
        XCTAssertEqual(result.count, 0.75, accuracy: 0.0001)
        XCTAssertEqual(result.size, 2.4, accuracy: 0.0001)
        XCTAssertEqual(result.lifetime, 0.375, accuracy: 0.0001)
        XCTAssertEqual(result.speed, 1, accuracy: 0.0001)
        XCTAssertEqual(result.alpha, 0.6, accuracy: 0.0001)
        XCTAssertEqual(result.rate, 0.4, accuracy: 0.0001)
        XCTAssertEqual(result.color, authored.color)
    }

    func test_instanceSizeAlphaAndNormalizedColorApplyAfterInitializers() {
        let emitter: LoadedEmitter = .sphereRandom(SphereRandomConfig(
            distancemin: .zero,
            distancemax: .zero,
            rate: 1,
            instantaneous: true
        ))
        let simulator = WEParticleSimulator(
            maxCount: 1,
            emitters: [emitter],
            initializers: [
                .colorRandom(min: SIMD3<Float>(1, 0, 0), max: SIMD3<Float>(1, 0, 0)),
                .alphaRandom(min: 0.8, max: 0.8),
            ],
            operators: [],
            origin: .zero,
            spritesheet: nil,
            seed: 7
        )
        simulator.overrides = WEParticleInstanceOverrides(
            size: 2,
            alpha: 0.5,
            brightness: 0.5,
            color: SIMD3<Float>(0.2, 0.4, 0.6)
        )

        simulator.update(dt: 1.0 / 60.0)

        XCTAssertEqual(simulator.activeCount, 1)
        let particle = simulator.particles[0]
        XCTAssertEqual(particle.size, 40, accuracy: 0.0001)
        XCTAssertEqual(particle.alpha, 0.4, accuracy: 0.0001)
        XCTAssertEqual(particle.color, SIMD3<Float>(0.1, 0.2, 0.3))
        XCTAssertEqual(particle.initialColor, particle.color)
    }
}

final class ParticleTurbulenceTests: XCTestCase {
    private let movement = LoadedOperator.movement(MovementConfig())
    private func flow(_ speed: Float = 4, mask: SIMD3<Float> = SIMD3(1, 1, 0),
                      time: Float = 0, scale: Float = 0.01,
                      phase: ClosedRange<Float> = 0...0) -> LoadedOperator {
        .turbulence(TurbulenceConfig(scale: scale, timeScale: time, speed: speed...speed,
                                    phase: phase, mask: mask))
    }

    private func system(_ ops: [LoadedOperator], count: Int = 1, flags: UInt32 = 0,
                        origin: SIMD3<Float> = SIMD3(15, 12, 0)) -> WEParticleSimulator {
        let emitter = SphereRandomConfig(distancemin: .zero, distancemax: .zero,
                                         rate: Float(count), instantaneous: true)
        return WEParticleSimulator(maxCount: count, emitters: [.sphereRandom(emitter)],
                                   initializers: [.lifetimeRandom(min: 3, max: 5)],
                                   operators: ops, origin: origin, spritesheet: nil,
                                   seed: 23, particleFlags: flags)
    }

    func testTurbulenceDecodingAndRanges() throws {
        let data = Data(#"[{"name":"Turbulence","scale":{"value":0.0046},"timescale":-2,"speedmin":"4","speedmax":1,"mask":"1 0.5 0","phasemin":2,"phasemax":-1},{"name":"turbulence","speedmin":3}]"#.utf8)
        let raw = try JSONDecoder().decode([WEParticleOperator].self, from: data)
        let loaded = WEParticleOperatorParser.parse(raw)
        XCTAssertEqual(loaded, [
            .turbulence(TurbulenceConfig(scale: 0.0046, timeScale: -2, speed: 1...4,
                                        phase: -1...2, mask: SIMD3(1, 0.5, 0))),
            flow(3, mask: SIMD3(repeating: 1), time: 1)
        ])
    }

    func testUnsupportedOrInvalidOperatorsWarnWithoutLeakingNamesOrStoppingTheChain() {
        let journal = SceneDiagnostics()
        let ops = WEParticleOperatorParser.parse([
            WEParticleOperator(name: "private-path"),
            WEParticleOperator(name: "movement"),
            WEParticleOperator(name: "turbulence", properties: ["scale": .string("nan")]),
            WEParticleOperator(name: "turbulence", properties: ["mask": .string("invalid")]),
            WEParticleOperator(name: "alphafade")
        ]) { journal.record(.particleOperator, object: 7) }
        XCTAssertEqual(ops, [movement, .alphaFade(fadeInTime: 0, fadeOutTime: 0)])
        XCTAssertEqual(journal.snapshot.issues.map(\.context), ["particleOperator · layer #7"])
        XCTAssertTrue(journal.snapshot.hasWarnings)
        XCTAssertFalse(journal.snapshot.hasErrors)
        XCTAssertFalse(journal.snapshot.report(workshopID: nil, energySaving: false).contains("private-path"))
    }

    func testTurbulenceIntegratesVelocityInAuthoredOrder() {
        let after = system([movement, flow()])
        let before = system([flow(), movement])
        let only = system([flow()])
        for s in [after, before, only] { s.update(dt: 0.1) }
        let v = after.particles[0].velocity
        XCTAssertEqual(simd_length(v), 0.4, accuracy: 0.0001)
        XCTAssertEqual(before.particles[0].velocity, v)
        XCTAssertEqual(after.particles[0].position, after.origin)
        XCTAssertEqual(before.particles[0].position, before.origin + v * 0.1)
        only.update(dt: 0.1)
        XCTAssertEqual(only.particles[0].position, only.origin)
        after.update(dt: 0.1)
        XCTAssertEqual(after.particles[0].position, before.particles[0].position)
    }

    func testTurbulenceMasksSpeedAndZeroOverrides() {
        let full = system([flow()])
        let half = system([flow(mask: SIMD3(0, 0.5, 1))])
        let frozen = system([flow()])
        frozen.overrides.speed = 0
        let muted = system([flow(mask: .zero)])
        let zero = system([flow(0)])
        for s in [full, half, frozen, muted, zero] { s.update(dt: 0.1) }
        let y = full.particles[0].velocity.y
        XCTAssertGreaterThan(abs(y), 0.001)
        XCTAssertEqual(half.particles[0].velocity, SIMD3(0, y / 2, 0))
        for s in [frozen, muted, zero] { XCTAssertEqual(s.particles[0].velocity, .zero) }
    }

    func testPhaseVariesByParticleWithoutConsumingEmitterRandomness() {
        let plain = system([], count: 8)
        let a = system([flow(phase: 0...4)], count: 8)
        let b = system([flow(phase: 0...4)], count: 8)
        for _ in 0..<3 { for s in [plain, a, b] { s.update(dt: 0.1) } }
        XCTAssertEqual(a.activeCount, 8)
        XCTAssertEqual(a.particles.map(\.lifetime), plain.particles.map(\.lifetime))
        XCTAssertEqual(a.particles.map(\.velocity), b.particles.map(\.velocity))
        XCTAssertGreaterThan(Set(a.particles.map(\.velocity)).count, 1)
        for p in a.particles { XCTAssertEqual(simd_length(p.velocity), 1.2, accuracy: 0.001) }
    }

    func testFixedFieldIndependentOfStepAndPause() {
        let a = system([flow()])
        let b = system([flow()])
        a.update(dt: 0.1)
        for _ in 0..<6 { b.update(dt: 1 / 60) }
        XCTAssertLessThan(simd_distance(a.particles[0].velocity, b.particles[0].velocity), 1e-5)
        let v = a.particles[0].velocity
        a.paused = true
        a.update(dt: 0.1)
        XCTAssertEqual(a.particles[0].velocity, v)
    }

    func testTimeAndSpaceChangeDirectionAnd3DCanMoveInDepth() {
        let a = system([flow()])
        let b = system([flow(time: -3)])
        let c = system([flow(scale: 0.02)])
        let d = system([flow(mask: SIMD3(repeating: 1))], flags: 4)
        for s in [a, b, c, d] { s.update(dt: 0.1) }
        XCTAssertNotEqual(a.particles[0].velocity, b.particles[0].velocity)
        XCTAssertNotEqual(a.particles[0].velocity, c.particles[0].velocity)
        XCTAssertEqual(a.particles[0].velocity.z, 0)
        XCTAssertGreaterThan(abs(d.particles[0].velocity.z), 0.0001)
    }

    func testExtremeNoiseInputDoesNotIndexOutsideLattice() {
        let sim = system([flow(scale: .greatestFiniteMagnitude)])
        sim.update(dt: 0.1)
        XCTAssertEqual(sim.particles[0].velocity, .zero)
    }
}
