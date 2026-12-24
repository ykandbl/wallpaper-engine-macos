//
//  ComposelayerShaderVaryingFix_BugConditionTests.swift
//  WallpaperEngineMacTests
//
//  Bug condition exploration test for composelayer-shader-varying-fix (Task 1).
//
//  Property 1: Bug Condition — Vertex Shader Missing Varying Output
//
//  This test transpiles composelayer.vert and composelayer.frag through the
//  same pipeline as ShaderTranspiler (GLSL 330 → SPIR-V → MSL via spirv-cross),
//  then checks that every fragment input [[user(locnN)]] has a matching vertex
//  output with the same location and type.
//
//  EXPECTED: This test FAILS on unfixed code — the vertex MSL output struct
//  is missing a varying that the fragment MSL reads (locn1), confirming the bug.
//
//  Validates: Requirements 1.1, 1.3
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ComposelayerShaderVaryingFix_BugConditionTests: XCTestCase {

    // MARK: - Constants

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: assetsPath),
                          "Set OWE_ASSETS to the shared assets directory")
        try XCTSkipIf(glslangPath.isEmpty || spirvCrossPath.isEmpty, "Shader tools unavailable")
    }

    private let assetsPath = TestEnvironment.path("OWE_ASSETS", "shaders")
    private let glslangPath = TestEnvironment.tool("glslangValidator")
    private let spirvCrossPath = TestEnvironment.tool("spirv-cross")

    // MARK: - Property 1: Bug Condition — Vertex Shader Missing Varying Output

    /// **Validates: Requirements 1.1, 1.3**
    ///
    /// Property: FOR EACH fragment input with [[user(locnN)]],
    ///           EXISTS a vertex output with same locn and compatible type.
    ///
    /// This test is EXPECTED TO FAIL on unfixed code, confirming the bug exists.
    /// spirv-cross DCE removes vertex outputs that fragment needs when shaders
    /// are compiled independently.
    func test_property01_bugCondition_vertexOutputCoversAllFragmentInputs() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: assetsPath) else {
            XCTFail("Assets path not found: \(assetsPath)")
            return
        }

        // Step 1: Read composelayer shader sources
        let vertSource = try String(contentsOfFile: "\(assetsPath)/composelayer.vert", encoding: .utf8)
        let fragSource = try String(contentsOfFile: "\(assetsPath)/composelayer.frag", encoding: .utf8)

        // Step 2: Preprocess through WPEShaderPreprocessor (mirrors ShaderTranspiler Step A)
        let vertInput = WPEShaderPreprocessor.Input(
            source: vertSource,
            stage: .vertex,
            defines: [:],
            resolveInclude: { path in
                let fullPath = "\(self.assetsPath)/\(path)"
                return try String(contentsOfFile: fullPath, encoding: .utf8)
            }
        )
        let fragInput = WPEShaderPreprocessor.Input(
            source: fragSource,
            stage: .fragment,
            defines: [:],
            resolveInclude: { path in
                let fullPath = "\(self.assetsPath)/\(path)"
                return try String(contentsOfFile: fullPath, encoding: .utf8)
            }
        )

        let vertPreprocessed = try WPEShaderPreprocessor.preprocess(vertInput)
        let fragPreprocessed = try WPEShaderPreprocessor.preprocess(fragInput)

        // Step 3: GLSL 330 → SPIR-V via glslangValidator (mirrors ShaderTranspiler Step B)
        let vertSpirv = try runGlslang(source: vertPreprocessed.glsl330, stage: "vert")
        let fragSpirv = try runGlslang(source: fragPreprocessed.glsl330, stage: "frag")

        // Step 4: SPIR-V → MSL via spirv-cross (mirrors ShaderTranspiler Step C)
        let vertMSL = try runSpirvCross(spirvData: vertSpirv)
        let fragMSL = try runSpirvCross(spirvData: fragSpirv)

        // Step 5: Apply normalizeVaryingLocations (mirrors ShaderTranspiler Step D post-process)
        let vertMSLNormalized = Self.normalizeVaryingLocations(vertMSL)
        let fragMSLNormalized = Self.normalizeVaryingLocations(fragMSL)

        // Step 6: Extract struct members
        // Note: spirv-cross puts the opening brace on a new line, so we use
        // [\s\S] with a non-greedy match to handle the multiline struct body.
        let vertOutputMembers = Self.extractStructMembers(
            from: vertMSLNormalized,
            structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
        )
        let fragInputMembers = Self.extractStructMembers(
            from: fragMSLNormalized,
            structPattern: "struct main0_in\\s*\\{([^}]*)\\}"
        )

        // Tag 7 [ShaderTranspileSourceDumpDiag] — diagnostic context on failure.
        // Kept as addContext attachments so they appear in test output only on failure.
        let diagContext = """
            [ShaderTranspileSourceDumpDiag] vertex output members: \(vertOutputMembers)
            [ShaderTranspileSourceDumpDiag] fragment input members: \(fragInputMembers)
            """
        _ = diagContext // suppress unused warning; visible in test failure message below

        // Step 7: Assert property — every fragment [[user(locnN)]] input
        // must have a matching vertex output with same locn and type
        let fragUserInputs = fragInputMembers.filter { $0.location != nil }
        XCTAssertFalse(fragUserInputs.isEmpty,
                       "Fragment shader should have at least one [[user(locnN)]] input")

        for fragInput in fragUserInputs {
            guard let fragLocn = fragInput.location else { continue }
            let matchingVertOutput = vertOutputMembers.first { member in
                member.location == fragLocn && member.type == fragInput.type
            }
            XCTAssertNotNil(
                matchingVertOutput,
                """
                VARYING MISMATCH DETECTED (Bug Condition Confirmed):
                Fragment input '\(fragInput.name)' at [[user(locn\(fragLocn))]] type=\(fragInput.type)
                has NO matching vertex output.
                Vertex outputs: \(vertOutputMembers.map { "  \($0.type) \($0.name) locn=\($0.location.map(String.init) ?? "none")" }.joined(separator: "\n"))
                Fragment inputs: \(fragInputMembers.map { "  \($0.type) \($0.name) locn=\($0.location.map(String.init) ?? "none")" }.joined(separator: "\n"))
                """
            )
        }
    }

    // MARK: - Transpile Pipeline Helpers

    /// Mirrors ShaderTranspiler.runGlslang: GLSL 330 → SPIR-V binary
    /// Uses -V -R (Vulkan target + relaxed Vulkan rules) to mirror the production pipeline.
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

    /// Represents a struct member with [[user(locnN)]] annotation
    struct VaryingMember: CustomStringConvertible {
        let type: String
        let name: String
        let location: Int?

        var description: String {
            "\(type) \(name) [[user(locn\(location.map(String.init) ?? "?"))]]"
        }
    }

    /// Extracts struct members from MSL source using the given struct pattern.
    /// Returns members that have [[user(locnN)]] annotations.
    static func extractStructMembers(from msl: String, structPattern: String) -> [VaryingMember] {
        guard let regex = try? NSRegularExpression(pattern: structPattern, options: .dotMatchesLineSeparators) else {
            return []
        }

        let range = NSRange(msl.startIndex..., in: msl)
        guard let match = regex.firstMatch(in: msl, range: range),
              let bodyRange = Range(match.range(at: 1), in: msl) else {
            return []
        }

        let structBody = String(msl[bodyRange])
        var members: [VaryingMember] = []

        // Pattern: <type> <name> [[user(locnN)]];
        // Also matches [[position]] etc but we filter for user locations
        let memberPattern = #"(float[234]?|half[234]?|int[234]?|uint[234]?)\s+(\w+)\s+\[\[user\(locn(\d+)\)\]\]"#
        guard let memberRegex = try? NSRegularExpression(pattern: memberPattern) else {
            return []
        }

        let bodyNSRange = NSRange(structBody.startIndex..., in: structBody)
        let matches = memberRegex.matches(in: structBody, range: bodyNSRange)

        for m in matches {
            guard let typeRange = Range(m.range(at: 1), in: structBody),
                  let nameRange = Range(m.range(at: 2), in: structBody),
                  let locnRange = Range(m.range(at: 3), in: structBody) else { continue }

            let type = String(structBody[typeRange])
            let name = String(structBody[nameRange])
            let locn = Int(structBody[locnRange])

            members.append(VaryingMember(type: type, name: name, location: locn))
        }

        return members
    }

    /// Mirrors ShaderTranspiler.normalizeVaryingLocations — sorts varyings
    /// alphabetically by name and reassigns location numbers.
    /// This is a copy of the production logic since ShaderTranspiler is not
    /// available in the SPM test target (it uses Metal + Process).
    static func normalizeVaryingLocations(_ msl: String) -> String {
        var varyingEntries: [(name: String, currentLocn: Int)] = []

        let lines = msl.components(separatedBy: "\n")
        for line in lines {
            guard line.contains("[[user(locn") else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let userRange = trimmed.range(of: "[[user(locn") else { continue }
            let beforeUser = trimmed[..<userRange.lowerBound].trimmingCharacters(in: .whitespaces)
            let parts = beforeUser.split(separator: " ")
            guard let name = parts.last.map(String.init) else { continue }
            let afterLocn = trimmed[userRange.upperBound...]
            if let endParen = afterLocn.firstIndex(of: ")") {
                let locnStr = String(afterLocn[..<endParen])
                if let locn = Int(locnStr) {
                    if !varyingEntries.contains(where: { $0.name == name }) {
                        varyingEntries.append((name: name, currentLocn: locn))
                    }
                }
            }
        }

        guard !varyingEntries.isEmpty else { return msl }

        let sortedNames = varyingEntries.map(\.name).sorted()

        var result = msl
        for entry in varyingEntries {
            let oldPattern = "\(entry.name) [[user(locn\(entry.currentLocn))]]"
            let placeholder = "\(entry.name) [[user(LOCN_PLACEHOLDER_\(entry.name))]]"
            result = result.replacingOccurrences(of: oldPattern, with: placeholder)
        }

        for (newLocn, name) in sortedNames.enumerated() {
            let placeholder = "\(name) [[user(LOCN_PLACEHOLDER_\(name))]]"
            let finalPattern = "\(name) [[user(locn\(newLocn))]]"
            result = result.replacingOccurrences(of: placeholder, with: finalPattern)
        }

        return result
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
