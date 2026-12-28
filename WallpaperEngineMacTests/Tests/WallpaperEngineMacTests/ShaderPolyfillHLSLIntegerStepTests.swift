//
//  ShaderPolyfillHLSLIntegerStepTests.swift
//  WallpaperEngineMacTests
//
//  Regression coverage for Simple_Audio_Bars' HLSL-style integer gates
//  (`int bar = step(...)` and their discrete compound multipliers).
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderPolyfillHLSLIntegerStepTests: XCTestCase {
    func testActual329SimpleAudioBarsShaderCompilesAcrossPropertyMatrix() throws {
        let glslang = TestEnvironment.tool("glslangValidator")
        let packagePath = TestEnvironment.path("OWE_SCENES", "3299228616/scene.pkg")
        let sharedShaders = TestEnvironment.path("OWE_ASSETS", "shaders")
        guard FileManager.default.isExecutableFile(atPath: glslang) else {
            throw XCTSkip("glslangValidator is not installed at \(glslang)")
        }
        guard FileManager.default.fileExists(atPath: packagePath),
              FileManager.default.fileExists(atPath: "\(sharedShaders)/common.h") else {
            throw XCTSkip("3299228616 or the shared WE shader fixture is unavailable")
        }

        let reader = try WEPackageReader(url: URL(fileURLWithPath: packagePath))
        let shaderPath = "shaders/workshop/3299008209/workshop/2084198056/effects/Simple_Audio_Bars.frag"
        let rawSource = try XCTUnwrap(String(
            data: reader.read(shaderPath),
            encoding: .utf8
        ))
        let baseDefines = [
            "A_SMOOTH_CURVE": 0,
            "BLENDMODE": 31,
            "TRANSPARENCY": 1,
        ]

        // BOTTOM through STEREO_V (0...9), including CIRCLE_INNER=4 and
        // CIRCLE_OUTER=5. The remaining dimensions are the complete values
        // exposed by this material for spectrum size, AA, and bound clipping.
        for shape in 0...9 {
            for resolution in [16, 32, 64] {
                for antialias in [0, 1] {
                    for clipLow in [0, 1] {
                        for clipHigh in [0, 1] {
                            let label = "SHAPE=\(shape),RESOLUTION=\(resolution)," +
                                "ANTIALIAS=\(antialias),CLIP_LOW=\(clipLow)," +
                                "CLIP_HIGH=\(clipHigh)"
                            var defines = baseDefines
                            defines["SHAPE"] = shape
                            defines["RESOLUTION"] = resolution
                            defines["ANTIALIAS"] = antialias
                            defines["CLIP_LOW"] = clipLow
                            defines["CLIP_HIGH"] = clipHigh
                            let output = try WPEShaderPreprocessor.preprocess(.init(
                                source: rawSource,
                                stage: .fragment,
                                defines: defines,
                                resolveInclude: { path in
                                    try String(
                                        contentsOfFile: "\(sharedShaders)/\(path)",
                                        encoding: .utf8
                                    )
                                }
                            )).glsl330

                            XCTAssertTrue(output.contains("int bar = int(step("), label)
                            XCTAssertTrue(output.contains(
                                "barLeft = we_hlsl_compound_mul(barLeft, isLeftChannel); " +
                                "barRight = we_hlsl_compound_mul(barRight, isRightChannel);"
                            ), label)
                            XCTAssertTrue(output.contains(
                                "shapeCoord.x += float(endAngle - startAngle < 0.0);"
                            ), label)
                            try assertGlslangAccepts(
                                output,
                                executable: glslang,
                                context: label
                            )
                        }
                    }
                }
            }
        }
    }

    func testRealSimpleAudioBarsGateShapesCompile() throws {
        let glslang = TestEnvironment.tool("glslangValidator")
        guard FileManager.default.isExecutableFile(atPath: glslang) else {
            throw XCTSkip("glslangValidator is not installed at \(glslang)")
        }

        let source = """
        varying vec2 v_TexCoord;

        void main() {
            float shapeY = v_TexCoord.y;
            float barHeightLeft = 0.25;
            float barHeightRight = 0.75;
            bool isLeftChannel = shapeY < 0.49;
            bool isRightChannel = shapeY > 0.51;

        #if ANTIALIAS == 1
            float barLeft = smoothstep(shapeY - 0.01, shapeY + 0.01, barHeightLeft);
            float barRight = smoothstep(1.0 - shapeY - 0.01, 1.0 - shapeY + 0.01, barHeightRight);
        #else
            int barLeft = step(shapeY, barHeightLeft);
            int barRight = step(1 - shapeY, barHeightRight);
        #endif

        #if CENTER == 1
            barLeft *= isLeftChannel; barRight *= isRightChannel;
        #endif

            int bar = step(1 - shapeY, 0.5);
            bar *= step(shapeY, 0.9);
            float result = float(barLeft) + float(barRight) + float(bar);
            gl_FragColor = vec4(result);
        }
        """

        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            defines: ["ANTIALIAS": 0, "CENTER": 1],
            resolveInclude: { _ in "" }
        )).glsl330

        XCTAssertTrue(output.contains(
            "int barLeft = int(step(shapeY, barHeightLeft));"
        ))
        XCTAssertTrue(output.contains(
            "int barRight = int(step(1 - shapeY, barHeightRight));"
        ))
        XCTAssertTrue(output.contains(
            "barLeft = we_hlsl_compound_mul(barLeft, isLeftChannel); " +
            "barRight = we_hlsl_compound_mul(barRight, isRightChannel);"
        ))
        XCTAssertTrue(output.contains(
            "int bar = int(step(1 - shapeY, 0.5));"
        ))
        XCTAssertTrue(output.contains(
            "bar = we_hlsl_compound_mul(bar, float(step(shapeY, 0.9)));"
        ))
        try assertGlslangAccepts(output, executable: glslang)
    }

    func testOnlySignedIntStepGatesReceiveExplicitAssignmentCast() {
        let source = """
        void f() {
            bool enabled = true;
            int signedGate = step(a, b);
            uint unsignedGate = step(c, d);
            signedGate *= enabled;
            unsignedGate *= step(e, f);
        }
        """

        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLIntegerStepAssignments(source),
            """
            void f() {
                bool enabled = true;
                int signedGate = int(step(a, b));
                uint unsignedGate = step(c, d);
                signedGate = we_hlsl_compound_mul(signedGate, enabled);
                unsignedGate *= step(e, f);
            }
            """
        )
    }

    func testBooleanExpressionMultiplierStaysIntegerGate() {
        let source = """
        void f() {
            int gate = step(a, b);
            gate *= shapeCoord.x > 0.0 && shapeCoord.x < 1.0;
        }
        """

        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLIntegerStepAssignments(source),
            """
            void f() {
                int gate = int(step(a, b));
                gate = we_hlsl_compound_mul(gate, shapeCoord.x > 0.0 && shapeCoord.x < 1.0);
            }
            """
        )
    }

    func testPolyfillIsIdempotentAndLexicallyScoped() {
        let source = """
        bool enabled = true;
        void first() {
            int gate = step(a, b);
            gate *= enabled;
            float normalCoverage = step(a, b);
            int composite = step(a, b) + 1;
            unrelated *= enabled;
            {
                float gate = step(c, d);
                gate *= step(e, f);
            }
        }
        void second() {
            float gate = step(c, d);
            gate *= enabled;
        }
        // int commented = step(a, b);
        #define INTEGER_STEP_EXAMPLE int macroGate = step(a, b)
        """

        let once = WPEShaderPreprocessor.polyfillHLSLIntegerStepAssignments(source)
        let twice = WPEShaderPreprocessor.polyfillHLSLIntegerStepAssignments(once)

        XCTAssertEqual(once, """
        bool enabled = true;
        void first() {
            int gate = int(step(a, b));
            gate = we_hlsl_compound_mul(gate, enabled);
            float normalCoverage = step(a, b);
            int composite = step(a, b) + 1;
            unrelated *= enabled;
            {
                float gate = step(c, d);
                gate *= step(e, f);
            }
        }
        void second() {
            float gate = step(c, d);
            gate *= enabled;
        }
        // int commented = step(a, b);
        #define INTEGER_STEP_EXAMPLE int macroGate = step(a, b)
        """)
        XCTAssertEqual(twice, once)
    }

    func testIntegerSemanticsRemainAvailableAfterStepInitialization() throws {
        let source = """
        varying vec2 v_TexCoord;
        void main() {
            int values[2] = int[2](3, 7);
            int gate = step(0.5, v_TexCoord.x);
            int selected = values[gate];
            int quotient = selected / (gate + 1);
            gl_FragColor = vec4(float(quotient));
        }
        """

        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            defines: [:],
            resolveInclude: { _ in "" }
        )).glsl330

        XCTAssertTrue(output.contains(
            "int gate = int(step(0.5, v_TexCoord.x));"
        ))
        XCTAssertTrue(output.contains("int selected = values[gate];"))
        XCTAssertTrue(output.contains("int quotient = selected / (gate + 1);"))
        XCTAssertFalse(output.contains("float gate ="))
        try assertGlslangAccepts(output, executable: TestEnvironment.tool("glslangValidator"))
    }

    func testFloatCompoundArithmeticCastsTheResultBackToInt() {
        let source = """
        void f() {
            int exactMultiplier = 2;
            float scale = 0.75;
            int gate = step(a, b);
            gate *= exactMultiplier;
            gate *= 1.0 - step(c, d);
            gate += smoothstep(e, f, g);
            gate -= 0.25;
            gate /= scale;
            gate %= scale;
        }
        """

        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLIntegerStepAssignments(source),
            """
            void f() {
                int exactMultiplier = 2;
                float scale = 0.75;
                int gate = int(step(a, b));
                gate *= exactMultiplier;
                gate = we_hlsl_compound_mul(gate, float(1.0 - step(c, d)));
                gate = we_hlsl_compound_add(gate, float(smoothstep(e, f, g)));
                gate = we_hlsl_compound_sub(gate, float(0.25));
                gate = we_hlsl_compound_div(gate, float(scale));
                gate = we_hlsl_compound_rem(gate, float(scale));
            }
            """
        )
    }

    func testAmbiguousExpressionsAndSmoothstepRemainUntouched() {
        let source = """
        int offset = step(a, b) + 1;
        int smoothed = smoothstep(a, b, c);
        int vectorGate = step(a, b).x;
        existing = step(a, b);
        """
        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLIntegerStepAssignments(source),
            source
        )
    }

    func testFloatSubscriptIndicesAndElifSemicolonsCompileAcrossAudioSampleCombos() throws {
        let glslang = TestEnvironment.tool("glslangValidator")
        guard FileManager.default.isExecutableFile(atPath: glslang) else {
            throw XCTSkip("glslangValidator is not installed at \(glslang)")
        }

        let source = """
        uniform float u_band;
        #if AUDIOSAMPLES == 16
        layout(std140) uniform _AudioSpectrumBlock { float g_AudioSpectrum16Left[16]; float g_AudioSpectrum16Right[16]; };
        #elif AUDIOSAMPLES == 32
        layout(std140) uniform _AudioSpectrumBlock { float g_AudioSpectrum32Left[32]; float g_AudioSpectrum32Right[32]; };
        #elif AUDIOSAMPLES == 64
        layout(std140) uniform _AudioSpectrumBlock { float g_AudioSpectrum64Left[64]; float g_AudioSpectrum64Right[64]; };
        #endif
        varying vec2 v_TexCoord;

        void main() {
        #if AUDIOSAMPLES == 16
            float left[AUDIOSAMPLES] = g_AudioSpectrum16Left;
            float right[AUDIOSAMPLES] = g_AudioSpectrum16Right;
        #elif AUDIOSAMPLES == 32;
            float left[AUDIOSAMPLES] = g_AudioSpectrum32Left;
            float right[AUDIOSAMPLES] = g_AudioSpectrum32Right;
        #elif AUDIOSAMPLES == 64;
            float left[AUDIOSAMPLES] = g_AudioSpectrum64Left;
            float right[AUDIOSAMPLES] = g_AudioSpectrum64Right;
        #endif
            float i = floor(v_TexCoord.x * float(AUDIOSAMPLES));
            int exactIndex = 0;
            float l = mix(left[i], right[i], 0.5) + left[u_band] + right[exactIndex];
            gl_FragColor = vec4(l);
        }
        """

        for samples in [16, 32, 64] {
            let output = try WPEShaderPreprocessor.preprocess(.init(
                source: source,
                stage: .fragment,
                defines: ["AUDIOSAMPLES": samples],
                resolveInclude: { _ in "" }
            )).glsl330
            XCTAssertTrue(output.contains("mix(left[int(i)], right[int(i)], 0.5)"))
            XCTAssertTrue(output.contains("left[int(u_band)]"))
            XCTAssertTrue(output.contains("right[exactIndex]"))
            XCTAssertFalse(output.contains("== 32;"))
            try assertGlslangAccepts(
                output,
                executable: glslang,
                context: "AUDIOSAMPLES=\(samples)"
            )
        }
    }

    private func assertGlslangAccepts(
        _ source: String,
        executable: String,
        context: String = "excerpt"
    ) throws {
        let input = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "--stdin", "-S", "frag", "-G",
            "--auto-map-locations", "--auto-map-bindings",
            "--relaxed-errors", "--suppress-warnings",
            "-o", "/dev/null"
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
            "glslang rejected the fixed Simple_Audio_Bars \(context):\n\(stdoutText)\n\(stderrText)"
        )
    }
}
