
import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class WallpaperShaderEffectsFixRedo_PreservationTests: XCTestCase {

    // MARK: - Expected header substrings

    static let mixIntFloat   = "float mix(int a, float b, float t) { return mix(float(a), b, t); }"
    static let mixFloatInt   = "float mix(float a, int b, float t) { return mix(a, float(b), t); }"
    static let mixIntInt     = "float mix(int a, int b, float t) { return mix(float(a), float(b), t); }"
    static let mixVec4Vec3   = "vec3 mix(vec4 u, vec3 v, float k) { return mix(u.xyz, v.xyz, k); }"
    static let mixVec3Vec4   = "vec3 mix(vec3 u, vec4 v, float k) { return mix(u.xyz, v.xyz, k); }"

    // MARK: - P1' — Header contains the 3 mix(int) overloads

    func test_P1prime_header_contains_mix_int_overloads() {
        forAllXCT(Self.stageDefinesGen, iterations: 200) { stagedef in
            let (stage, defines) = stagedef
            let header = WPEShaderPreprocessor.generateHeader(stage: stage, defines: defines)
            XCTAssertTrue(header.contains(Self.mixIntFloat),
                "header must declare mix(int, float, float) for (stage=\(stage))")
            XCTAssertTrue(header.contains(Self.mixFloatInt),
                "header must declare mix(float, int, float) for (stage=\(stage))")
            XCTAssertTrue(header.contains(Self.mixIntInt),
                "header must declare mix(int, int, float) for (stage=\(stage))")
        }
    }

    // MARK: - P2 — Header preserves existing vec mix overloads

    func test_P2_header_preserves_vec_overloads() {
        forAllXCT(Self.stageDefinesGen, iterations: 200) { stagedef in
            let (stage, defines) = stagedef
            let header = WPEShaderPreprocessor.generateHeader(stage: stage, defines: defines)
            XCTAssertTrue(header.contains(Self.mixVec4Vec3),
                "preservation: mix(vec4, vec3, float) must still exist")
            XCTAssertTrue(header.contains(Self.mixVec3Vec4),
                "preservation: mix(vec3, vec4, float) must still exist")
        }
    }

    // MARK: - P3 — int overloads emitted AFTER vec overloads (ordering)

    func test_P3_int_overloads_after_vec_overloads() {
        forAllXCT(Self.stageDefinesGen, iterations: 200) { stagedef in
            let (stage, defines) = stagedef
            let header = WPEShaderPreprocessor.generateHeader(stage: stage, defines: defines)
            guard let vecIdx = header.range(of: Self.mixVec4Vec3)?.lowerBound,
                  let intIdx = header.range(of: Self.mixIntFloat)?.lowerBound else {
                XCTFail("both vec and int overloads must be present (P1'/P2)")
                return
            }
            XCTAssertLessThan(vecIdx, intIdx,
                "vec overload must be emitted before int overload (overload resolution order)")
        }
    }

    // MARK: - P4 — Both stages emit overloads

    func test_P4_both_stages_emit_overloads() {
        for stage: WPEShaderPreprocessor.ShaderStage in [.vertex, .fragment] {
            let header = WPEShaderPreprocessor.generateHeader(stage: stage, defines: [:])
            XCTAssertTrue(header.contains(Self.mixIntFloat),
                "\(stage) header must include mix(int, float, float)")
            XCTAssertTrue(header.contains(Self.mixVec4Vec3),
                "\(stage) header must include mix(vec4, vec3, float)")
        }
    }

    // MARK: - P5 — Idempotency / determinism

    func test_P5_header_deterministic() {
        forAllXCT(Self.stageDefinesGen, iterations: 100) { stagedef in
            let (stage, defines) = stagedef
            let h1 = WPEShaderPreprocessor.generateHeader(stage: stage, defines: defines)
            let h2 = WPEShaderPreprocessor.generateHeader(stage: stage, defines: defines)
            XCTAssertEqual(h1, h2, "generateHeader output must be deterministic for identical input")
        }
    }

    // MARK: - PBT generator

    static let stageDefinesGen: Gen<(WPEShaderPreprocessor.ShaderStage, [String: Int])> = Gen { rng in
        let stage: WPEShaderPreprocessor.ShaderStage = Bool.random(using: &rng) ? .vertex : .fragment
        let count = Int.random(in: 0...20, using: &rng)
        var defines: [String: Int] = [:]
        let keyHead = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ_")
        let keyBody = keyHead + Array("0123456789")
        for _ in 0..<count {
            let len = Int.random(in: 4...12, using: &rng)
            var key = String(keyHead[Int.random(in: 0..<keyHead.count, using: &rng)])
            for _ in 1..<len {
                key.append(keyBody[Int.random(in: 0..<keyBody.count, using: &rng)])
            }
            defines[key] = Int.random(in: 0...127, using: &rng)
        }
        return (stage, defines)
    }
}
