import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderMaxMacroArgOrderFix_PreservationTests: XCTestCase {

    static let swapMacroLine: String = "#define max(x, y) max(y, x)\n"

    func test_P1prime_swap_macro_absent_after_fix() {
        forAllXCT(
            Self.stageDefinesGen,
            iterations: 200
        ) { stagedef in
            let (stage, defines) = stagedef
            let header = WPEShaderPreprocessor.generateHeader(
                stage: stage, defines: defines
            )
            XCTAssertFalse(
                header.contains(Self.swapMacroLine),
                "Header still contains swap macro `\(Self.swapMacroLine.trimmingCharacters(in: .newlines))` for (stage=\(stage), defines=\(defines)) — task 2.1 production deletion may not have landed"
            )
        }
    }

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
            let value = Int.random(in: 0...127, using: &rng)
            defines[key] = value
        }
        return (stage, defines)
    }
}

extension ShaderMaxMacroArgOrderFix_PreservationTests {

    static let fixtureA: String = """
    #define ANTIALIAS 1
    #define HID_BTM 0
    #define max(x, y) max(y, x)
    varying vec2 v_TexCoord;
    float contour(vec2 CurPosition, vec2 Size, float r) {
        vec2 delta = CurPosition * 0.75;
        float edge = length(max(abs(CurPosition) - Size.xy + r, 0.0)) - r;
        return edge + length(max(delta, 0.0)) - r;
    }
    """
    static var fixtureB: String {
        fixtureA.replacingOccurrences(of: "#define ANTIALIAS 1", with: "#define ANTIALIAS 0")
            .replacingOccurrences(of: "#define HID_BTM 0", with: "#define HID_BTM 1")
    }

    func test_P5_synthetic_fixtures_have_swap_macro_and_sdf_pattern() throws {
        let a = Self.fixtureA, b = Self.fixtureB
        let fixtures: [(String, String)] = [
            (a, "A (ANTIALIAS=1, HID_BTM=0)"),
            (b, "B (ANTIALIAS=0, HID_BTM=1)"),
        ]
        for (text, label) in fixtures {
            XCTAssertTrue(
                text.contains("#define max(x, y) max(y, x)"),
                "Fixture \(label): missing swap macro (header injection)"
            )
            XCTAssertTrue(
                text.contains("length(max(abs(CurPosition) - Size.xy + r, 0.0)) - r"),
                "Fixture \(label): missing SDF rounded-corner pattern (line 486)"
            )
            XCTAssertTrue(
                text.contains("length(max(delta, 0.0)) - r"),
                "Fixture \(label): missing same-pattern variant (line 498)"
            )
        }

        XCTAssertNotEqual(a, b)
    }
}

extension ShaderMaxMacroArgOrderFix_PreservationTests {

    static func stripHeader(
        _ glsl330: String,
        stage: WPEShaderPreprocessor.ShaderStage,
        defines: [String: Int]
    ) -> String {
        let header = WPEShaderPreprocessor.generateHeader(stage: stage, defines: defines)
        if glsl330.hasPrefix(header) {
            return String(glsl330.dropFirst(header.count))
        }
        return glsl330
    }

    static func makeInput(
        source: String,
        stage: WPEShaderPreprocessor.ShaderStage,
        defines: [String: Int] = [:]
    ) -> WPEShaderPreprocessor.Input {
        return WPEShaderPreprocessor.Input(
            source: source,
            stage: stage,
            defines: defines,
            resolveInclude: { _ in "" }
        )
    }

    func test_P2a_preservation_byte_equal_when_no_max_call() throws {
        let identGen: Gen<String> = Gen { rng in
            let len = Int.random(in: 4...10, using: &rng)
            let head = Array("abcdefghijklmnopqrstuvwxyz_")
            let body = head + Array("0123456789")
            var s = String(head[Int.random(in: 0..<head.count, using: &rng)])
            for _ in 1..<len {
                s.append(body[Int.random(in: 0..<body.count, using: &rng)])
            }
            return s == "max" ? "x" + s : s
        }
        let sourceGen = identGen.zip(identGen).zip(identGen).map { nested -> String in
            let ((a, b), c) = nested
            return """
            void main() {
                float \(a) = 1.0;
                vec4 \(b) = vec4(\(c));
                gl_FragColor = \(b);
            }
            """
        }
        forAllXCT(sourceGen, iterations: 50) { source in
            XCTAssertFalse(
                source.contains("max("),
                "Generator regression: produced source contains `max(`"
            )
            let input = Self.makeInput(source: source, stage: .fragment)
            do {
                let output = try WPEShaderPreprocessor.preprocess(input)
                let expectedUserSource = source.replacingOccurrences(of: "gl_FragColor", with: "out_FragColor")
                let actualUserSource = Self.stripHeader(output.glsl330, stage: .fragment, defines: [:])
                XCTAssertEqual(
                    actualUserSource, expectedUserSource,
                    "User-source not byte-equal after stripping header"
                )
            } catch {
                XCTFail("preprocess threw: \(error)")
            }
        }
    }

    func test_P2b_preservation_byte_equal_with_safe_max_calls() throws {
        let fixtures: [String] = [
            """
            void main() {
                float a = 0.5;
                float b = 0.7;
                float c = max(a, b);
                gl_FragColor = vec4(c);
            }
            """,
            """
            void main() {
                vec3 a = vec3(0.1, 0.2, 0.3);
                vec3 b = vec3(0.4, 0.5, 0.6);
                vec3 c = max(a, b);
                gl_FragColor = vec4(c, 1.0);
            }
            """,
            """
            void main() {
                float a = 0.1;
                float b = 0.2;
                float c = 0.3;
                float d = max(max(a, b), c);
                gl_FragColor = vec4(d);
            }
            """,
        ]
        for source in fixtures {
            XCTAssertTrue(
                source.contains("max("),
                "Fixture sanity check failed: missing `max(`"
            )
            let input = Self.makeInput(source: source, stage: .fragment)
            let output = try WPEShaderPreprocessor.preprocess(input)
            let expectedUserSource = source.replacingOccurrences(of: "gl_FragColor", with: "out_FragColor")
            let actualUserSource = Self.stripHeader(output.glsl330, stage: .fragment, defines: [:])
            XCTAssertEqual(
                actualUserSource, expectedUserSource,
                "User-source not byte-equal for safe max fixture:\n\(source)"
            )
            let inputCount = source.components(separatedBy: "max(").count - 1
            let outputCount = actualUserSource.components(separatedBy: "max(").count - 1
            XCTAssertEqual(
                inputCount, outputCount,
                "Number of `max(` call sites differs: input=\(inputCount), output=\(outputCount)"
            )
        }
    }

    func test_P2e_header_diff_only_in_max_line() {
        forAllXCT(Self.stageDefinesGen, iterations: 100) { stagedef in
            let (stage, defines) = stagedef
            let header = WPEShaderPreprocessor.generateHeader(
                stage: stage, defines: defines
            )
            XCTAssertFalse(
                header.contains(Self.swapMacroLine),
                "Swap macro present in fixed header"
            )
            XCTAssertTrue(
                header.contains("#define saturate(x) (clamp(x, 0.0, 1.0))\n#define float1 float\n"),
                "Adjacent macros (saturate, float1) not glued together — neighbor disturbed"
            )
        }
    }
}

extension ShaderMaxMacroArgOrderFix_PreservationTests {

    func test_P3_idempotent_preprocess() throws {
        let identGen: Gen<String> = Gen { rng in
            let len = Int.random(in: 4...10, using: &rng)
            let head = Array("abcdefghijklmnopqrstuvwxyz_")
            let body = head + Array("0123456789")
            var s = String(head[Int.random(in: 0..<head.count, using: &rng)])
            for _ in 1..<len {
                s.append(body[Int.random(in: 0..<body.count, using: &rng)])
            }
            return s == "max" ? "x" + s : s
        }
        let sourceGen = identGen.zip(identGen).map { (a, b) -> String in
            return """
            void main() {
                float \(a) = 0.5;
                vec4 \(b) = vec4(\(a));
                gl_FragColor = \(b);
            }
            """
        }
        forAllXCT(sourceGen, iterations: 30) { source in
            let input = Self.makeInput(source: source, stage: .fragment)
            do {
                let once = try WPEShaderPreprocessor.preprocess(input)
                let secondInput = Self.makeInput(source: once.glsl330, stage: .fragment)
                let twice = try WPEShaderPreprocessor.preprocess(secondInput)
                let twiceUserSource = Self.stripHeader(twice.glsl330, stage: .fragment, defines: [:])
                XCTAssertEqual(
                    twiceUserSource, once.glsl330,
                    "preprocess not idempotent — user-source after second pass should equal first-pass output"
                )
            } catch {
                XCTFail("preprocess threw: \(error)")
            }
        }
    }
}

extension ShaderMaxMacroArgOrderFix_PreservationTests {

    func test_P4_max_commutativity_holds_for_legal_overloads() {
        let scalarPair: Gen<(Float, Float)> = Gen { rng in
            (Float.random(in: -10...10, using: &rng),
             Float.random(in: -10...10, using: &rng))
        }
        let simdPair: Gen<(SIMD3<Float>, SIMD3<Float>)> = Gen { rng in
            let a = SIMD3<Float>(
                Float.random(in: -10...10, using: &rng),
                Float.random(in: -10...10, using: &rng),
                Float.random(in: -10...10, using: &rng)
            )
            let b = SIMD3<Float>(
                Float.random(in: -10...10, using: &rng),
                Float.random(in: -10...10, using: &rng),
                Float.random(in: -10...10, using: &rng)
            )
            return (a, b)
        }
        let vecScalar: Gen<(SIMD3<Float>, Float)> = Gen { rng in
            let v = SIMD3<Float>(
                Float.random(in: -10...10, using: &rng),
                Float.random(in: -10...10, using: &rng),
                Float.random(in: -10...10, using: &rng)
            )
            let s = Float.random(in: -10...10, using: &rng)
            return (v, s)
        }
        forAllXCT(scalarPair, iterations: 100) { (a, b) in
            XCTAssertEqual(max(a, b), max(b, a))
        }
        forAllXCT(simdPair, iterations: 100) { (a, b) in
            let lhs = SIMD3<Float>(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z))
            let rhs = SIMD3<Float>(max(b.x, a.x), max(b.y, a.y), max(b.z, a.z))
            XCTAssertEqual(lhs, rhs)
        }
        forAllXCT(vecScalar, iterations: 100) { (v, s) in
            let direct = SIMD3<Float>(max(v.x, s), max(v.y, s), max(v.z, s))
            let broadcast = SIMD3<Float>(repeating: s)
            let viaBroadcast = SIMD3<Float>(max(broadcast.x, v.x), max(broadcast.y, v.y), max(broadcast.z, v.z))
            XCTAssertEqual(direct, viaBroadcast)
        }
    }
}

extension ShaderMaxMacroArgOrderFix_PreservationTests {

    func test_P5_synthetic_fixtures_fix_removes_swap_macro_preserves_sdf() throws {
        let a = Self.fixtureA, b = Self.fixtureB
        let fixtures: [(String, String)] = [
            (a, "A (ANTIALIAS=1, HID_BTM=0)"),
            (b, "B (ANTIALIAS=0, HID_BTM=1)"),
        ]
        for (text, label) in fixtures {
            guard let userSource = Self.stripHistoricalHeader(text) else {
                XCTFail("Fixture \(label): cannot locate header/user-source boundary")
                continue
            }
            XCTAssertTrue(
                userSource.contains("length(max(abs(CurPosition) - Size.xy + r, 0.0)) - r"),
                "Fixture \(label): post-strip user-source missing SDF site"
            )
            XCTAssertFalse(
                userSource.contains(Self.swapMacroLine),
                "Fixture \(label): post-strip user-source still contains historical swap macro — strip anchor wrong"
            )

            let input = Self.makeInput(source: userSource, stage: .fragment, defines: [:])
            let result = try WPEShaderPreprocessor.preprocess(input)
            let glsl = result.glsl330

            XCTAssertFalse(
                glsl.contains(Self.swapMacroLine),
                "Fixture \(label): fixed-pipeline output still contains swap macro"
            )

            XCTAssertTrue(
                glsl.contains("length(max(abs(CurPosition) - Size.xy + r, 0.0)) - r"),
                "Fixture \(label): SDF rounded-corner pattern not preserved"
            )

            XCTAssertTrue(
                glsl.contains("length(max(delta, 0.0)) - r"),
                "Fixture \(label): same-pattern variant (line 498) not preserved"
            )
        }
    }

    static func stripHistoricalHeader(_ fixture: String) -> String? {
        if let range = fixture.range(of: "varying vec2 v_TexCoord") {
            let lineStart = fixture[..<range.lowerBound].lastIndex(of: "\n").map { fixture.index(after: $0) } ?? fixture.startIndex
            return String(fixture[lineStart...])
        }
        return nil
    }
}
