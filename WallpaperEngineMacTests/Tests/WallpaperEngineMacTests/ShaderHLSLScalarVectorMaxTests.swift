//
//  ShaderHLSLScalarVectorMaxTests.swift
//  WallpaperEngineMacTests
//
//  HLSL broadcasts a leading scalar in max(scalar, vector). GLSL only
//  provides the vector-first scalar overload.
//

import Foundation
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderHLSLScalarVectorMaxTests: XCTestCase {
    func testNarrowingOnlyAfterMatchingShaderDiagnostic() throws {
        let shader = """
        #version 330
        varying vec4 packedUV;
        vec2 rotateVec2(vec2 point, float angle) { return point; }
        void main() {
            vec2 uv = rotateVec2(packedUV, 0.5);
            vec3 color = texSample2D(tex, frac(uv)); // sample
        }
        """
        let rotate = "ERROR: /tmp/a.frag:5: 'rotateVec2' : no matching overloaded function found"
        let sample = "ERROR: /tmp/a.frag:6: '=' : cannot convert from ' global 4-component vector of float' to ' temp 3-component vector of float'"
        let first = try XCTUnwrap(WPEShaderPreprocessor.compatibilityRetry(shader, diagnostics: rotate))
        XCTAssertEqual(first, shader.replacingOccurrences(of: "(packedUV,", with: "(packedUV.xy,"))
        let second = try XCTUnwrap(WPEShaderPreprocessor.compatibilityRetry(first, diagnostics: sample))
        XCTAssertEqual(second, first.replacingOccurrences(of: "frac(uv));", with: "frac(uv)).rgb;"))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(first, diagnostics: rotate))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(second, diagnostics: sample))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(shader, diagnostics: "unrelated"))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(shader.replacingOccurrences(of: "vec4 packedUV", with: "vec2 packedUV"), diagnostics: rotate))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(shader.replacingOccurrences(of: "frac(uv));", with: "uv) + vec3(1);"), diagnostics: sample))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(shader, diagnostics: sample.replacingOccurrences(of: ":6:", with: ":5:")))
    }

    func testMultiplyRetryRequiresMatchingTypeAndLine() {
        let source = "#version 330\nvoid main() {\r\n  gain *= (depth < limit) * 2.0;\r\n  vec2 uv = point * scale * 0.5;\n}"
        func error(_ line: Int, _ types: String) -> String {
            "ERROR: /tmp/test.vert:\(line): '*' :  wrong operand types: no operation '*' exists that takes a left-hand operand of type ' temp \(types)'"
        }
        let mask = "bool' and a right operand of type ' const float"
        let vector = "4-component vector of float' and a right operand of type ' uniform 2-component vector of float"
        XCTAssertEqual(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: error(3, mask)),
                       source.replacingOccurrences(of: "(depth", with: "float(depth"))
        XCTAssertEqual(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: error(4, vector)),
                       source.replacingOccurrences(of: "point *", with: "point.xy *"))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: error(4, mask)))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: error(3, vector)))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: error(99, vector)))
    }

    func testScalarFirstVectorSwizzleIsReorderedWithoutSwapMacro() throws {
        let source = """
        varying vec4 v_Color;
        void main() {
            vec2 a = max(0, v_Color.xy);
            vec3 b = max(-1.5, v_Color.rgb);
            vec4 c = max(1, v_Color.rgba);
            gl_FragColor = vec4(a, b.x, c.w);
        }
        """
        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            resolveInclude: { _ in "" }
        )).glsl330

        XCTAssertFalse(output.contains("#define max"))
        XCTAssertTrue(output.contains("max(v_Color.xy, float(0))"))
        XCTAssertTrue(output.contains("max(v_Color.rgb, float(-1.5))"))
        XCTAssertTrue(output.contains("max(v_Color.rgba, float(1))"))
        try assertGlslangAccepts(output, context: "synthetic scalar-vector max")
    }

    func testLegalCallsCommentsAndTransformSecondPassArePreserved() {
        let source = """
        // max(0, albedo.rgb) is documentation only.
        float scalar = max(0.0, value);
        vec3 vectorFirst = max(albedo.rgb, 0.0);
        int integerPair = max(0, count);
        """
        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLScalarFirstVectorMax(source),
            source
        )

        let trigger = "vec3 color = max(0, albedo.rgb);"
        let once = WPEShaderPreprocessor.polyfillHLSLScalarFirstVectorMax(trigger)
        XCTAssertEqual(once, "vec3 color = max(albedo.rgb, float(0));")
        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLScalarFirstVectorMax(once),
            once
        )
    }

    func testActual337TestShaderCompiles() throws {
        let packagePath = TestEnvironment.path("OWE_SCENES", "3377869625/scene.pkg")
        let shaderPath = "shaders/workshop/2844906964/effects/test_shader.frag"
        let sharedShaders = TestEnvironment.path("OWE_ASSETS", "shaders")
        guard FileManager.default.fileExists(atPath: packagePath),
              FileManager.default.fileExists(atPath: "\(sharedShaders)/common.h") else {
            throw XCTSkip("3377869625 or shared shader includes are unavailable")
        }

        let reader = try WEPackageReader(url: URL(fileURLWithPath: packagePath))
        let source = try XCTUnwrap(String(data: reader.read(shaderPath), encoding: .utf8))
        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            defines: ["BLENDMODE": 31],
            resolveInclude: { path in
                if reader.contains(path) {
                    guard let included = String(data: try reader.read(path), encoding: .utf8) else {
                        throw CocoaError(.fileReadInapplicableStringEncoding)
                    }
                    return included
                }
                return try String(
                    contentsOfFile: "\(sharedShaders)/\(path)",
                    encoding: .utf8
                )
            }
        )).glsl330

        XCTAssertTrue(output.contains("max(albedo.rgb, float(0))"))
        XCTAssertFalse(output.contains("#define max"))
        try assertGlslangAccepts(output, context: "3377869625 test_shader")
    }

    func testNestedIncludePreservesWindowsLinesAndFollowingDefinitions() throws {
        for end in ["\r\n", "\n", "\r"] {
            let output = try WPEShaderPreprocessor.preprocess(.init(
                source: "#include \"outer\"\nvoid main() { gl_FragColor = vec4(sum()); }",
                stage: .fragment,
                resolveInclude: { path in
                    switch path {
                    case "outer":
                        return ["#include \"one\"", "#include \"two\"", "float sum() { return first() + second(); }"]
                            .joined(separator: end)
                    case "one": return "float first() { return 1.0; }"
                    default: return "float second() { return 2.0; }"
                    }
                }
            )).glsl330
            XCTAssertTrue(output.contains("float sum()"))
            try assertGlslangAccepts(output, context: "nested header")
        }
    }

    func testScalarSwizzleAndMixedInterpolationRetryOnlyOnMatchingFailures() throws {
        let source = """
        #version 330
        out vec4 color;
        void main() {
            float a = 0.25;
            vec3 c = mix(0.5, a.xxx, a);
            color = vec4(mix(c, 1.0, a) + mix(c, vec3(0), a), 1);
        }
        """
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: "syntax error"))
        let mixed = "'mix' : no matching overloaded function found"
        let scalar = "'scalar swizzle' : not supported"
        let result = try XCTUnwrap(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: scalar + mixed))
        try assertGlslangAccepts(result, context: "scalar compatibility")
        XCTAssertFalse(try XCTUnwrap(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: mixed))
            .contains("420pack"))
        XCTAssertFalse(try XCTUnwrap(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: scalar))
            .contains("mix(float"))
    }

    func testReciprocalRootRetryOnlyOnMissingIntrinsic() throws {
        let source = """
        #version 330
        out vec4 color;
        void main() {
            vec2 delta = vec2(1.0, 2.0);
            float r = rsqrt(max(.0004, dot(delta, delta)));
            color = vec4(rsqrt(delta), r, 1.0);
        }
        """
        let diagnostic = "'rsqrt' : no matching overloaded function found"
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: "unrelated syntax error"))
        XCTAssertNil(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: "'my_rsqrt' : no matching overloaded function"))
        let result = try XCTUnwrap(WPEShaderPreprocessor.compatibilityRetry(source, diagnostics: diagnostic))
        try assertGlslangAccepts(result, context: "scalar and vector reciprocal square roots")
    }

    private func assertGlslangAccepts(_ source: String, context: String) throws {
        let executable = TestEnvironment.tool("glslangValidator")
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw XCTSkip("glslangValidator is unavailable")
        }

        let input = FileManager.default.temporaryDirectory
            .appendingPathComponent("scalar_vector_max_\(UUID().uuidString).frag")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("scalar_vector_max_\(UUID().uuidString).spv")
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }
        try source.write(to: input, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "-G", "--auto-map-locations", "--auto-map-bindings",
            "--relaxed-errors", "--suppress-warnings",
            "-S", "frag", "-o", output.path, input.path,
        ]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()

        let diagnostics = String(
            data: stdout.fileHandleForReading.readDataToEndOfFile()
                + stderr.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        XCTAssertEqual(
            process.terminationStatus,
            0,
            "glslang rejected \(context):\n\(diagnostics)"
        )
    }
}
