//
//  ShaderPolyfillHLSLBooleanNumericCompoundTests.swift
//  WallpaperEngineMacTests
//
//  Regression coverage for HLSL's implicit bool-to-number conversion in
//  numeric compound assignments.
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderPolyfillHLSLBooleanNumericCompoundTests: XCTestCase {
    func testScalarAndSingleVectorComponentUseDestinationScalarType() throws {
        let source = """
        varying vec2 v_TexCoord;

        void main() {
            vec2 shapeCoord;
            ivec2 signedCoord = ivec2(0);
            uvec2 unsignedCoord = uvec2(0u);
            float coverage = 0.0;
            int signedGate = 0;
            uint unsignedGate = 0u;
            float startAngle = 0.25;
            float endAngle = 0.75;
            bool enabled = v_TexCoord.x > 0.0;
            shapeCoord.x += endAngle - startAngle < 0.0;
            signedCoord.y += enabled;
            unsignedCoord.r *= enabled;
            coverage -= enabled;
            signedGate += enabled;
            unsignedGate += enabled;
            gl_FragColor = vec4(coverage + float(signedGate + int(unsignedGate)));
        }
        """

        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            defines: [:],
            resolveInclude: { _ in "" }
        )).glsl330

        XCTAssertTrue(output.contains(
            "shapeCoord.x += float(endAngle - startAngle < 0.0);"
        ))
        XCTAssertTrue(output.contains("signedCoord.y += int(enabled);"))
        XCTAssertTrue(output.contains("unsignedCoord.r *= uint(enabled);"))
        XCTAssertTrue(output.contains("coverage -= float(enabled);"))
        XCTAssertTrue(output.contains("signedGate += int(enabled);"))
        XCTAssertTrue(output.contains("unsignedGate += uint(enabled);"))
        try assertGlslangAccepts(output)
    }

    func testPolyfillIsIdempotentAndLexicallyScoped() {
        let source = """
        bool enabled = true;
        void first() {
            vec2 value;
            value.x += enabled;
        }
        void second() {
            ivec2 value = ivec2(0);
            value.y += enabled;
        }
        """
        let once = WPEShaderPreprocessor
            .polyfillHLSLBooleanNumericCompoundAssignments(source)
        let twice = WPEShaderPreprocessor
            .polyfillHLSLBooleanNumericCompoundAssignments(once)

        XCTAssertEqual(once, """
        bool enabled = true;
        void first() {
            vec2 value;
            value.x += float(enabled);
        }
        void second() {
            ivec2 value = ivec2(0);
            value.y += int(enabled);
        }
        """)
        XCTAssertEqual(twice, once)
    }

    func testAmbiguousOrUnsupportedFormsRemainUntouched() {
        let source = """
        void f() {
            vec2 coordinate;
            float scalar = 0.0;
            coordinate += a < b;
            coordinate.xy += a < b;
            coordinate.z += a < b;
            scalar += predicate();
            scalar += numericValue;
            unknown += a < b;
        }
        // float commented = 0.0; commented += a < b;
        #define BOOL_NUMERIC_EXAMPLE scalar += a < b
        """

        XCTAssertEqual(
            WPEShaderPreprocessor
                .polyfillHLSLBooleanNumericCompoundAssignments(source),
            source
        )
    }

    func testConflictingDeclarationsAreNotGuessed() {
        let source = """
        bool enabled = true;
        float value = 0.0;
        int value = 0;
        value += enabled;
        """
        XCTAssertEqual(
            WPEShaderPreprocessor
                .polyfillHLSLBooleanNumericCompoundAssignments(source),
            source
        )
    }

    func testLaterShadowDoesNotChangeEarlierAssignmentType() {
        let source = """
        bool enabled = true;
        int value = 0;
        void f() {
            value += enabled;
            float value = 0.0;
        }
        """
        XCTAssertEqual(
            WPEShaderPreprocessor
                .polyfillHLSLBooleanNumericCompoundAssignments(source),
            """
            bool enabled = true;
            int value = 0;
            void f() {
                value += int(enabled);
                float value = 0.0;
            }
            """
        )
    }

    private func assertGlslangAccepts(_ source: String) throws {
        let executable = TestEnvironment.tool("glslangValidator")
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw XCTSkip("glslangValidator is not installed at \(executable)")
        }

        let input = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "--stdin", "-S", "frag", "-G",
            "--auto-map-locations", "--auto-map-bindings",
            "--relaxed-errors", "--suppress-warnings",
            "-o", "/dev/null",
        ]
        process.standardInput = input
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        input.fileHandleForWriting.write(Data(source.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()

        let stdoutText = String(
            data: stdout.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        let stderrText = String(
            data: stderr.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        XCTAssertEqual(
            process.terminationStatus,
            0,
            "glslang rejected bool-to-numeric compound polyfill:\n\(stdoutText)\n\(stderrText)"
        )
    }
}
