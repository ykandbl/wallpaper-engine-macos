
import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderPolyfillHLSLIntegerModuloTests: XCTestCase {

    func testSimpleAudioBarsModuloCompilesAtAllSpectrumResolutions() throws {
        let glslang = TestEnvironment.tool("glslangValidator")
        guard FileManager.default.isExecutableFile(atPath: glslang) else {
            throw XCTSkip("glslangValidator is not installed at \(glslang)")
        }

        for resolution in [16, 32, 64] {
            let source = """
            uniform float u_AudioSpectrumLeft[\(resolution)];
            varying vec2 v_TexCoord;

            void main() {
                float frequency = floor(v_TexCoord.x * float(RESOLUTION));
                uint barFreq1 = frequency % RESOLUTION;
                uint barFreq2 = (barFreq1 + 1) % RESOLUTION;
                float volume = u_AudioSpectrumLeft[barFreq1]
                             + u_AudioSpectrumLeft[barFreq2];
                gl_FragColor = vec4(volume);
            }
            """
            let output = try WPEShaderPreprocessor.preprocess(.init(
                source: source,
                stage: .fragment,
                defines: ["RESOLUTION": resolution],
                resolveInclude: { _ in "" }
            )).glsl330

            XCTAssertTrue(output.contains(
                "uint barFreq1 = uint(frequency) % uint(RESOLUTION);"
            ))
            XCTAssertTrue(output.contains(
                "uint barFreq2 = uint((barFreq1 + 1u)) % uint(RESOLUTION);"
            ))
            try assertGlslangAccepts(output, executable: glslang,
                                     label: "RESOLUTION=\(resolution)")
        }
    }

    func testIntegerDestinationControlsExplicitConversion() {
        let source = """
        int wrapped = frequency % RESOLUTION;
        uint next = (wrappedIndex + 1) % RESOLUTION; // preserve this comment: 5 % 2
        """
        let fixed = WPEShaderPreprocessor.polyfillHLSLIntegerModuloAssignments(source)

        XCTAssertEqual(fixed, """
        int wrapped = int(frequency) % int(RESOLUTION);
        uint next = uint((wrappedIndex + 1u)) % uint(RESOLUTION); // preserve this comment: 5 % 2
        """)
    }

    func testAmbiguousAndNonDeclarationModuloFormsArePreserved() {
        let source = """
        // uint commented = frequency % RESOLUTION;
        /* uint blocked = frequency % RESOLUTION; */
        #define MODULO_EXAMPLE value % 4
        float floating = value % 4.0;
        existingUint = value % RESOLUTION;
        uint twoOperators = a % b % c;
        uint compound %= 2;
        """

        XCTAssertEqual(
            WPEShaderPreprocessor.polyfillHLSLIntegerModuloAssignments(source),
            source
        )
    }

    func testPolyfillIsIdempotentAndPreservesExistingNumericSuffixes() {
        let source = "uint next = (previous + 0x10u + 2U + 3) % 64u;"
        let once = WPEShaderPreprocessor.polyfillHLSLIntegerModuloAssignments(source)
        let twice = WPEShaderPreprocessor.polyfillHLSLIntegerModuloAssignments(once)

        XCTAssertEqual(
            once,
            "uint next = uint((previous + 0x10u + 2U + 3u)) % uint(64u);"
        )
        XCTAssertEqual(twice, once)
    }

    private func assertGlslangAccepts(
        _ source: String,
        executable: String,
        label: String
    ) throws {
        let input = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            // Keep this byte-for-byte aligned with ShaderTranspiler's
            // OpenGL SPIR-V path. `-V -R` is a known project regression:
            // it rejects legal WE main-scope uniforms used by other shaders.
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
            "glslang rejected \(label):\n\(stdoutText)\n\(stderrText)"
        )
    }
}
