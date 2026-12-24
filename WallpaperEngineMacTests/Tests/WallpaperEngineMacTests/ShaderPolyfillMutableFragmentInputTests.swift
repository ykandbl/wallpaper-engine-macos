//
//  ShaderPolyfillMutableFragmentInputTests.swift
//  WallpaperEngineMacTests
//
//  Regression coverage for Workshop pixel shaders that use HLSL's mutable
//  interpolator semantics. GLSL fragment inputs are read-only.
//

import Foundation
import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderPolyfillMutableFragmentInputTests: XCTestCase {
    func testMutatedInputUsesLocalCopyAndCompiles() throws {
        let source = """
        varying vec2 v_TexCoord;
        varying vec2 p_TexCoord;

        void main() {
        #if SHAPE == 2
            v_TexCoord = v_TexCoord.yx;
            v_TexCoord.y = 1.0 - v_TexCoord.y;
        #endif
            // v_TexCoord remains untouched in comments.
            gl_FragColor = vec4(v_TexCoord, p_TexCoord.x, 1.0);
        }
        """

        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            defines: ["SHAPE": 2],
            resolveInclude: { _ in "" }
        )).glsl330

        XCTAssertTrue(output.contains(
            "vec2 __we_mutable_v_TexCoord = v_TexCoord;"
        ))
        XCTAssertTrue(output.contains(
            "__we_mutable_v_TexCoord = __we_mutable_v_TexCoord.yx;"
        ))
        XCTAssertTrue(output.contains(
            "__we_mutable_v_TexCoord.y = 1.0 - __we_mutable_v_TexCoord.y;"
        ))
        XCTAssertTrue(output.contains(
            "vec4(__we_mutable_v_TexCoord, p_TexCoord.x, 1.0)"
        ))
        XCTAssertFalse(output.contains("__we_mutable_p_TexCoord"))
        XCTAssertTrue(output.contains("// v_TexCoord remains untouched in comments."))
        try assertGlslangAccepts(output, context: "synthetic mutable fragment input")
    }

    func testReadOnlyInputsAreByteEqual() {
        let source = """
        varying vec2 v_TexCoord;
        void main() {
            gl_FragColor = vec4(v_TexCoord, 0.0, 1.0);
        }
        """

        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillMutableFragmentInputs(source),
            source
        )
    }

    func testLocalShadowAndMemberWithSameNameArePreserved() {
        let localShadow = """
        varying vec2 v_TexCoord;
        void main() {
            vec2 v_TexCoord = vec2(0.5);
            v_TexCoord.x = 1.0;
            gl_FragColor = vec4(v_TexCoord, 0.0, 1.0);
        }
        """
        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillMutableFragmentInputs(localShadow),
            localShadow
        )

        let member = """
        struct Payload { vec2 v_TexCoord; };
        varying vec2 v_TexCoord;
        void main() {
            Payload payload;
            payload.v_TexCoord = vec2(0.25);
            v_TexCoord.y += payload.v_TexCoord.x;
            gl_FragColor = vec4(v_TexCoord, 0.0, 1.0);
        }
        """
        let rewritten = WPEShaderPreprocessor.polyfillMutableFragmentInputs(member)
        XCTAssertTrue(rewritten.contains("payload.v_TexCoord = vec2(0.25);"))
        XCTAssertTrue(rewritten.contains(
            "__we_mutable_v_TexCoord.y += payload.v_TexCoord.x;"
        ))
    }

    func testTransformIsIdempotent() {
        let source = """
        varying vec2 v_TexCoord;
        void main() {
            v_TexCoord = v_TexCoord.yx;
            gl_FragColor = vec4(v_TexCoord, 0.0, 1.0);
        }
        """
        let once = WPEShaderPreprocessor.polyfillMutableFragmentInputs(source)
        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillMutableFragmentInputs(once),
            once
        )
    }

    func testActual333SimpleAudioBarsFailureComboCompiles() throws {
        let packagePath = TestEnvironment.path("OWE_SCENES", "3330774573/scene.pkg")
        let shaderPath = "shaders/workshop/3082978660/effects/Simple_Audio_Bars.frag"
        let sharedShaders = TestEnvironment.path("OWE_ASSETS", "shaders")
        guard FileManager.default.fileExists(atPath: packagePath),
              FileManager.default.fileExists(atPath: "\(sharedShaders)/common.h") else {
            throw XCTSkip("3330774573 or shared shader includes are unavailable")
        }

        let reader = try WEPackageReader(url: URL(fileURLWithPath: packagePath))
        let source = try XCTUnwrap(String(data: reader.read(shaderPath), encoding: .utf8))
        let defines = [
            "ANTIALIAS": 1,
            "BAR_STYLE": 1,
            "BLENDMODE": 0,
            "CLIP_HIGH": 0,
            "CLIP_LOW": 0,
            "DEFORMITY": 3,
            "HID_BTM": 0,
            "HOLLOW": 0,
            "RESOLUTION": 32,
            "SEGMENT": 1,
            "SHAPE": 2,
            "TRANSFORM": 1,
            "TRANSPARENCY": 1,
            "V_REMAPPING": 1,
        ]
        let output = try WPEShaderPreprocessor.preprocess(.init(
            source: source,
            stage: .fragment,
            defines: defines,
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

        XCTAssertTrue(output.contains(
            "vec2 __we_mutable_v_TexCoord = v_TexCoord;"
        ))
        try assertGlslangAccepts(output, context: "3330774573 Simple_Audio_Bars")
    }

    private func assertGlslangAccepts(_ source: String, context: String) throws {
        let executable = TestEnvironment.tool("glslangValidator")
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw XCTSkip("glslangValidator is unavailable")
        }

        let input = FileManager.default.temporaryDirectory
            .appendingPathComponent("mutable_fragment_\(UUID().uuidString).frag")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("mutable_fragment_\(UUID().uuidString).spv")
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
        let sourceContext = source.components(separatedBy: "\n")
            .enumerated()
            .filter { (560...610).contains($0.offset + 1) }
            .map { "\($0.offset + 1): \($0.element)" }
            .joined(separator: "\n")
        XCTAssertEqual(
            process.terminationStatus,
            0,
            "glslang rejected \(context):\n\(diagnostics)\n\(sourceContext)"
        )
    }
}
