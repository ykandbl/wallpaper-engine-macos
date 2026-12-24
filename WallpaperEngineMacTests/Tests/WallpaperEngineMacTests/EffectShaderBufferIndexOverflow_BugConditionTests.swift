//
//  EffectShaderBufferIndexOverflow_BugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition exploration test for effect-shader-buffer-index-overflow (Task 1).
//
//  Property 1: Bug Condition — Buffer Index Overflow on Large Uniform Arrays
//
//  This test transpiles Simple_Audio_Bars.frag through the same pipeline as
//  ShaderTranspiler (preprocess → glslangValidator -G → spirv-cross --msl),
//  then parses the generated MSL for `[[buffer(N)]]` patterns and asserts
//  that ALL buffer indices N ≤ 30 (Metal's limit).
//
//  EXPECTED: This test FAILS on unfixed code — spirv-cross assigns each array
//  element a separate buffer index, causing `g_AudioSpectrum32Right` to get
//  `[[buffer(33)]]` or higher, confirming the bug.
//
//  Validates: Requirements 1.1, 1.2
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class EffectShaderBufferIndexOverflow_BugConditionTests: XCTestCase {

    // MARK: - Constants

    private let assetsBasePath = TestEnvironment.path("OWE_ASSETS", "")
    private let shaderSourcePath = TestEnvironment.path("OWE_ASSETS", "zcompat/scene/shaders/2084198056/Simple_Audio_Bars.frag")
    private let glslangPath = TestEnvironment.tool("glslangValidator")
    private let spirvCrossPath = TestEnvironment.tool("spirv-cross")

    /// Combo defines for Simple_Audio_Bars effect pass (from material JSON).
    /// RESOLUTION=32 activates the 32-element audio spectrum arrays.
    private let comboDefines: [String: Int] = [
        "ANTIALIAS": 0,
        "A_SMOOTH_CURVE": 0,
        "BLENDMODE": 31,
        "CLIP_HIGH": 0,
        "CLIP_LOW": 0,
        "RESOLUTION": 32,
        "SHAPE": 0,
        "TRANSPARENCY": 1
    ]

    // MARK: - Property 1: Bug Condition — Buffer Index Overflow

    /// **Validates: Requirements 1.1, 1.2**
    ///
    /// Property: FOR ALL buffer indices N in generated MSL,
    ///           N ≤ 30 (Metal's maximum buffer index).
    ///
    /// This test is EXPECTED TO FAIL on unfixed code, confirming the bug exists.
    /// spirv-cross assigns each uniform array element a separate [[buffer(N)]]
    /// index, causing overflow when arrays have 32+ elements.
    func test_property01_bugCondition_allBufferIndicesWithinMetalLimit() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: shaderSourcePath) else {
            throw XCTSkip("Optional audio spectrum fixture unavailable (OWE_ASSETS)")
        }

        try XCTSkipIf(glslangPath.isEmpty || spirvCrossPath.isEmpty, "Shader tools unavailable")
        let fragSource = try String(contentsOfFile: shaderSourcePath, encoding: .utf8)

        // Step 2: Preprocess through WPEShaderPreprocessor (mirrors ShaderTranspiler Step A)
        // Include resolver looks in the global shaders directory (common.h, common_blending.h)
        let shadersDir = "\(assetsBasePath)/shaders"
        let fragInput = WPEShaderPreprocessor.Input(
            source: fragSource,
            stage: .fragment,
            defines: comboDefines,
            resolveInclude: { path in
                let fullPath = "\(shadersDir)/\(path)"
                return try String(contentsOfFile: fullPath, encoding: .utf8)
            }
        )

        let fragPreprocessed = try WPEShaderPreprocessor.preprocess(fragInput)

        // Step 3: GLSL 330 → SPIR-V via glslangValidator -G (mirrors current pipeline)
        let fragSpirv = try runGlslang(source: fragPreprocessed.glsl330, stage: "frag")

        // Step 4: SPIR-V → MSL via spirv-cross --msl (mirrors current pipeline)
        let fragMSL = try runSpirvCross(spirvData: fragSpirv)

        // Step 5: Extract ALL [[buffer(N)]] indices from the MSL output
        let bufferIndices = Self.extractBufferIndices(from: fragMSL)

        // Diagnostic context — visible in test failure output
        let maxIndex = bufferIndices.max() ?? -1
        let diagContext = """
            [EffectShaderBufferOverflowDiag] MSL buffer indices found: \(bufferIndices.sorted())
            [EffectShaderBufferOverflowDiag] max buffer index: \(maxIndex)
            [EffectShaderBufferOverflowDiag] Metal limit: 30
            [EffectShaderBufferOverflowDiag] MSL output length: \(fragMSL.count) chars
            """
        _ = diagContext // suppress unused warning; visible in assertion message below

        // Step 6: Assert property — ALL buffer indices must be ≤ 30
        XCTAssertFalse(bufferIndices.isEmpty,
                       "MSL output should contain at least one [[buffer(N)]] binding")

        let overflowIndices = bufferIndices.filter { $0 > 30 }
        XCTAssertTrue(
            overflowIndices.isEmpty,
            """
            BUFFER INDEX OVERFLOW DETECTED (Bug Condition Confirmed):
            Metal allows buffer indices 0-30 (max 31 slots).
            Found \(overflowIndices.count) buffer index(es) exceeding limit: \(overflowIndices.sorted())
            Max buffer index: \(maxIndex)
            All buffer indices: \(bufferIndices.sorted())

            Root cause: spirv-cross assigns each uniform array element a separate
            [[buffer(N)]] index. With g_AudioSpectrum32Left[32] starting at buffer(1),
            g_AudioSpectrum32Right gets buffer(33) — exceeding Metal's 31-slot limit.
            """
        )
    }

    // MARK: - Transpile Pipeline Helpers

    /// Mirrors ShaderTranspiler.runGlslang: GLSL 330 → SPIR-V binary
    /// Uses -V -R (Vulkan target + relaxed Vulkan rules) to mirror the production pipeline fix.
    private func runGlslang(source: String, stage: String) throws -> Data {
        let fm = FileManager.default
        let tmpInput = fm.temporaryDirectory.appendingPathComponent("test_shader_\(UUID().uuidString).\(stage)")
        let tmpOutput = fm.temporaryDirectory.appendingPathComponent("test_shader_\(UUID().uuidString).spv")
        defer {
            try? fm.removeItem(at: tmpInput)
            try? fm.removeItem(at: tmpOutput)
        }

        try source.write(to: tmpInput, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: glslangPath)
        process.arguments = [
            "-V", "-R", "--auto-map-locations", "--auto-map-bindings",
            "--relaxed-errors", "--suppress-warnings",
            "-S", stage, "-o", tmpOutput.path, tmpInput.path
        ]

        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            throw TestTranspileError.glslangFailed(stage: stage, stderr: stderr)
        }

        guard let spirvData = fm.contents(atPath: tmpOutput.path), !spirvData.isEmpty else {
            throw TestTranspileError.glslangFailed(stage: stage, stderr: "No SPIR-V output produced")
        }

        return spirvData
    }

    /// Mirrors ShaderTranspiler.runSpirvCross: SPIR-V → MSL source string
    private func runSpirvCross(spirvData: Data) throws -> String {
        let fm = FileManager.default
        let tmpInput = fm.temporaryDirectory.appendingPathComponent("test_shader_\(UUID().uuidString).spv")
        defer { try? fm.removeItem(at: tmpInput) }

        try spirvData.write(to: tmpInput)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: spirvCrossPath)
        process.arguments = ["--msl", tmpInput.path]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            throw TestTranspileError.spirvCrossFailed(stderr: stderr)
        }

        guard !stdout.isEmpty else {
            throw TestTranspileError.spirvCrossFailed(stderr: "No MSL output produced")
        }

        return stdout
    }

    // MARK: - MSL Parsing Helpers

    /// Extracts all buffer index values from `[[buffer(N)]]` patterns in MSL source.
    /// Returns an array of all N values found (may contain duplicates if same index
    /// appears in multiple function signatures).
    static func extractBufferIndices(from msl: String) -> [Int] {
        // Pattern matches [[buffer(N)]] where N is one or more digits
        let pattern = #"\[\[buffer\((\d+)\)\]\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let range = NSRange(msl.startIndex..., in: msl)
        let matches = regex.matches(in: msl, range: range)

        var indices: [Int] = []
        for match in matches {
            guard let numRange = Range(match.range(at: 1), in: msl) else { continue }
            if let index = Int(msl[numRange]) {
                indices.append(index)
            }
        }

        // Deduplicate — same buffer index may appear in multiple function signatures
        return Array(Set(indices)).sorted()
    }

    // MARK: - Error Types

    enum TestTranspileError: Error, CustomStringConvertible {
        case glslangFailed(stage: String, stderr: String)
        case spirvCrossFailed(stderr: String)

        var description: String {
            switch self {
            case .glslangFailed(let stage, let stderr):
                return "glslangValidator failed for \(stage): \(stderr)"
            case .spirvCrossFailed(let stderr):
                return "spirv-cross failed: \(stderr)"
            }
        }
    }
}
