import XCTest
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticleInstanceOverrideTests: XCTestCase {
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
