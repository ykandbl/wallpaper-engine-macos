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
