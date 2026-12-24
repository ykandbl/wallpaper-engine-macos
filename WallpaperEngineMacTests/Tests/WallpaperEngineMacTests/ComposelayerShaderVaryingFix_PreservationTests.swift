//
//  ComposelayerShaderVaryingFix_PreservationTests.swift
//  WallpaperEngineMacTests
//
//  Preservation property tests for composelayer-shader-varying-fix (Task 2).
//
//  Property 2: Preservation — Non-Mismatched Shader Pairs Unchanged
//
//  These tests verify that non-buggy shader pairs (where vertex outputs
//  already cover all fragment inputs) continue to transpile correctly
//  through the pipeline. They establish baselines on UNFIXED code and
//  confirm that the fix (when applied) does not regress these shaders.
//
//  EXPECTED: These tests PASS on UNFIXED code — all non-buggy shaders
//  compile correctly and produce consistent output struct members.
//
//  Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ComposelayerShaderVaryingFix_PreservationTests: XCTestCase {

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

    // MARK: - Reusable Types (mirrors Task 1 test)

    /// Represents a struct member with [[user(locnN)]] annotation
    struct VaryingMember: Equatable, CustomStringConvertible {
        let type: String
        let name: String
        let location: Int?

        var description: String {
            "\(type) \(name) [[user(locn\(location.map(String.init) ?? "?"))]]"
        }
    }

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

    // MARK: - Property 2.1: genericimage2 Preservation

    /// **Validates: Requirements 3.1**
    ///
    /// Property: genericimage2 vertex/fragment shader pair transpiles successfully,
    /// vertex output struct members cover all fragment input struct members
    /// (same locations and types), and normalizeVaryingLocations is idempotent.
    func test_property02_preservation_genericimage2_vertexOutputCoversFragmentInputs() throws {
        let (vertMSL, fragMSL) = try transpileShaderPair(
            vertFile: "genericimage2.vert",
            fragFile: "genericimage2.frag",
            defines: [:]
        )

        // Apply fixAddressSpaceMismatches + normalizeVaryingLocations (mirrors production)
        let vertMSLFixed = Self.fixAddressSpaceMismatches(vertMSL)
        let fragMSLFixed = Self.fixAddressSpaceMismatches(fragMSL)

        let vertOutputMembers = Self.extractStructMembers(
            from: vertMSLFixed,
            structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
        )
        let fragInputMembers = Self.extractStructMembers(
            from: fragMSLFixed,
            structPattern: "struct main0_in\\s*\\{([^}]*)\\}"
        )

        // Assert: vertex outputs cover all fragment inputs
        let fragUserInputs = fragInputMembers.filter { $0.location != nil }
        XCTAssertFalse(fragUserInputs.isEmpty,
                       "genericimage2 fragment should have at least one [[user(locnN)]] input")

        for fragInput in fragUserInputs {
            guard let fragLocn = fragInput.location else { continue }
            let matchingVertOutput = vertOutputMembers.first { member in
                member.location == fragLocn && member.type == fragInput.type
            }
            XCTAssertNotNil(
                matchingVertOutput,
                """
                PRESERVATION FAILURE: genericimage2 vertex output missing fragment input.
                Fragment input '\(fragInput.name)' at [[user(locn\(fragLocn))]] type=\(fragInput.type)
                has NO matching vertex output.
                Vertex outputs: \(vertOutputMembers)
                Fragment inputs: \(fragInputMembers)
                """
            )
        }

        // Assert: isBugCondition returns false for this pair
        let hasMismatch = Self.isBugCondition(vertMSL: vertMSLFixed, fragMSL: fragMSLFixed)
        XCTAssertFalse(hasMismatch,
                       "genericimage2 should NOT trigger bug condition (it's a non-buggy pair)")
    }

    // MARK: - Property 2.2: genericparticle Preservation

    /// **Validates: Requirements 3.1**
    ///
    /// Property: genericparticle vertex/fragment shader pair transpiles successfully,
    /// vertex output struct members cover all fragment input struct members.
    func test_property02_preservation_genericparticle_vertexOutputCoversFragmentInputs() throws {
        let (vertMSL, fragMSL) = try transpileShaderPair(
            vertFile: "genericparticle.vert",
            fragFile: "genericparticle.frag",
            defines: [:]
        )

        let vertMSLFixed = Self.fixAddressSpaceMismatches(vertMSL)
        let fragMSLFixed = Self.fixAddressSpaceMismatches(fragMSL)

        let vertOutputMembers = Self.extractStructMembers(
            from: vertMSLFixed,
            structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
        )
        let fragInputMembers = Self.extractStructMembers(
            from: fragMSLFixed,
            structPattern: "struct main0_in\\s*\\{([^}]*)\\}"
        )

        // Assert: vertex outputs cover all fragment inputs
        let fragUserInputs = fragInputMembers.filter { $0.location != nil }
        XCTAssertFalse(fragUserInputs.isEmpty,
                       "genericparticle fragment should have at least one [[user(locnN)]] input")

        for fragInput in fragUserInputs {
            guard let fragLocn = fragInput.location else { continue }
            let matchingVertOutput = vertOutputMembers.first { member in
                member.location == fragLocn && member.type == fragInput.type
            }
            XCTAssertNotNil(
                matchingVertOutput,
                """
                PRESERVATION FAILURE: genericparticle vertex output missing fragment input.
                Fragment input '\(fragInput.name)' at [[user(locn\(fragLocn))]] type=\(fragInput.type)
                has NO matching vertex output.
                Vertex outputs: \(vertOutputMembers)
                Fragment inputs: \(fragInputMembers)
                """
            )
        }

        let hasMismatch = Self.isBugCondition(vertMSL: vertMSLFixed, fragMSL: fragMSLFixed)
        XCTAssertFalse(hasMismatch,
                       "genericparticle should NOT trigger bug condition")
    }

    // MARK: - Property 2.3: Effect Pass Shader Preservation

    /// **Validates: Requirements 3.1**
    ///
    /// Property: Effect pass shader pairs (passthrough, blur, effectcomposebackground)
    /// transpile successfully with vertex outputs covering all fragment inputs.
    func test_property02_preservation_effectPassShaders_vertexOutputCoversFragmentInputs() throws {
        // Test multiple effect pass shader pairs
        let effectPairs: [(vert: String, frag: String)] = [
            ("passthrough.vert", "passthrough.frag"),
            ("blur_h_bloom.vert", "blur_h_bloom.frag"),
            ("downsample_eighth_blur_v.vert", "downsample_eighth_blur_v.frag"),
            ("effectcomposebackground.vert", "effectcomposebackground.frag"),
        ]

        for pair in effectPairs {
            let (vertMSL, fragMSL) = try transpileShaderPair(
                vertFile: pair.vert,
                fragFile: pair.frag,
                defines: [:]
            )

            let vertMSLFixed = Self.fixAddressSpaceMismatches(vertMSL)
            let fragMSLFixed = Self.fixAddressSpaceMismatches(fragMSL)

            let vertOutputMembers = Self.extractStructMembers(
                from: vertMSLFixed,
                structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
            )
            let fragInputMembers = Self.extractStructMembers(
                from: fragMSLFixed,
                structPattern: "struct main0_in\\s*\\{([^}]*)\\}"
            )

            // Assert: vertex outputs cover all fragment inputs
            let fragUserInputs = fragInputMembers.filter { $0.location != nil }

            for fragInput in fragUserInputs {
                guard let fragLocn = fragInput.location else { continue }
                let matchingVertOutput = vertOutputMembers.first { member in
                    member.location == fragLocn && member.type == fragInput.type
                }
                XCTAssertNotNil(
                    matchingVertOutput,
                    """
                    PRESERVATION FAILURE: \(pair.vert)/\(pair.frag) vertex output missing fragment input.
                    Fragment input '\(fragInput.name)' at [[user(locn\(fragLocn))]] type=\(fragInput.type)
                    has NO matching vertex output.
                    Vertex outputs: \(vertOutputMembers)
                    Fragment inputs: \(fragInputMembers)
                    """
                )
            }

            let hasMismatch = Self.isBugCondition(vertMSL: vertMSLFixed, fragMSL: fragMSLFixed)
            XCTAssertFalse(hasMismatch,
                           "\(pair.vert)/\(pair.frag) should NOT trigger bug condition")
        }
    }

    // MARK: - Property 2.4: normalizeVaryingLocations Idempotency

    /// **Validates: Requirements 3.2**
    ///
    /// Property: Applying normalizeVaryingLocations twice produces the same result
    /// as applying it once (idempotent) for all non-buggy shader pairs.
    func test_property02_preservation_normalizeVaryingLocations_isIdempotent() throws {
        let shaderFiles = [
            "genericimage2.vert",
            "genericimage2.frag",
            "genericparticle.vert",
            "genericparticle.frag",
            "passthrough.vert",
            "passthrough.frag",
            "blur_h_bloom.vert",
            "blur_h_bloom.frag",
            "effectcomposebackground.vert",
            "effectcomposebackground.frag",
        ]

        for file in shaderFiles {
            let stage = file.hasSuffix(".vert") ? "vert" : "frag"
            let source = try String(contentsOfFile: "\(assetsPath)/\(file)", encoding: .utf8)

            let input = WPEShaderPreprocessor.Input(
                source: source,
                stage: stage == "vert" ? .vertex : .fragment,
                defines: [:],
                resolveInclude: { [assetsPath] path in
                    try String(contentsOfFile: "\(assetsPath)/\(path)", encoding: .utf8)
                }
            )
            let preprocessed = try WPEShaderPreprocessor.preprocess(input)
            let spirv = try runGlslang(source: preprocessed.glsl330, stage: stage)
            let msl = try runSpirvCross(spirvData: spirv)

            // Apply normalizeVaryingLocations once
            let normalized1 = Self.normalizeVaryingLocations(msl)
            // Apply normalizeVaryingLocations twice
            let normalized2 = Self.normalizeVaryingLocations(normalized1)

            XCTAssertEqual(
                normalized1, normalized2,
                "normalizeVaryingLocations is NOT idempotent for \(file). " +
                "First application differs from second application."
            )
        }
    }

    // MARK: - Property 2.5: fixAddressSpaceMismatches Preservation

    /// **Validates: Requirements 3.3**
    ///
    /// Property: fixAddressSpaceMismatches continues to correctly replace
    /// `thread const floatN&` patterns in MSL output from non-buggy shaders.
    func test_property02_preservation_fixAddressSpaceMismatches_worksCorrectly() throws {
        let shaderFiles = [
            "genericimage2.vert",
            "genericparticle.vert",
            "passthrough.vert",
            "effectcomposebackground.vert",
        ]

        for file in shaderFiles {
            let source = try String(contentsOfFile: "\(assetsPath)/\(file)", encoding: .utf8)

            let input = WPEShaderPreprocessor.Input(
                source: source,
                stage: .vertex,
                defines: [:],
                resolveInclude: { [assetsPath] path in
                    try String(contentsOfFile: "\(assetsPath)/\(path)", encoding: .utf8)
                }
            )
            let preprocessed = try WPEShaderPreprocessor.preprocess(input)
            let spirv = try runGlslang(source: preprocessed.glsl330, stage: "vert")
            let msl = try runSpirvCross(spirvData: spirv)

            let fixed = Self.fixAddressSpaceMismatches(msl)

            // Assert: no remaining "thread const floatN&" patterns
            let threadConstPatterns = [
                "thread const float&",
                "thread const float2&",
                "thread const float3&",
                "thread const float4&",
                "thread const float3x3&",
                "thread const float4x4&",
                "thread const int&",
                "thread const uint&"
            ]

            for pattern in threadConstPatterns {
                XCTAssertFalse(
                    fixed.contains(pattern),
                    "fixAddressSpaceMismatches failed to remove '\(pattern)' in \(file)"
                )
            }

            // Assert: the fix is idempotent (applying twice = same result)
            let fixedTwice = Self.fixAddressSpaceMismatches(fixed)
            XCTAssertEqual(fixed, fixedTwice,
                           "fixAddressSpaceMismatches is NOT idempotent for \(file)")
        }
    }

    // MARK: - Property 2.6: Output Struct Members Stability

    /// **Validates: Requirements 3.1, 3.5**
    ///
    /// Property: For non-buggy shader pairs, the output struct members (names,
    /// locations, types) are stable across multiple transpile runs. This ensures
    /// deterministic behavior that the fix must preserve.
    func test_property02_preservation_outputStructMembers_areStableAcrossRuns() throws {
        let pairs: [(vert: String, frag: String)] = [
            ("genericimage2.vert", "genericimage2.frag"),
            ("genericparticle.vert", "genericparticle.frag"),
            ("passthrough.vert", "passthrough.frag"),
        ]

        for pair in pairs {
            // Run transpile twice
            let (vertMSL1, _) = try transpileShaderPair(
                vertFile: pair.vert, fragFile: pair.frag, defines: [:]
            )
            let (vertMSL2, _) = try transpileShaderPair(
                vertFile: pair.vert, fragFile: pair.frag, defines: [:]
            )

            let fixed1 = Self.fixAddressSpaceMismatches(vertMSL1)
            let fixed2 = Self.fixAddressSpaceMismatches(vertMSL2)

            let members1 = Self.extractStructMembers(
                from: fixed1, structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
            )
            let members2 = Self.extractStructMembers(
                from: fixed2, structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
            )

            XCTAssertEqual(members1.count, members2.count,
                           "Output struct member count differs between runs for \(pair.vert)")

            for (m1, m2) in zip(members1, members2) {
                XCTAssertEqual(m1, m2,
                               "Output struct member differs between runs for \(pair.vert): \(m1) vs \(m2)")
            }
        }
    }

    // MARK: - Transpile Pipeline Helpers

    /// Transpiles a vertex/fragment shader pair through the full pipeline.
    /// Returns (vertexMSL, fragmentMSL) after spirv-cross but BEFORE fixAddressSpaceMismatches.
    private func transpileShaderPair(
        vertFile: String,
        fragFile: String,
        defines: [String: Int]
    ) throws -> (vertMSL: String, fragMSL: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: assetsPath) else {
            throw TestTranspileError.glslangFailed(stage: "setup", stderr: "Assets path not found: \(assetsPath)")
        }

        let vertSource = try String(contentsOfFile: "\(assetsPath)/\(vertFile)", encoding: .utf8)
        let fragSource = try String(contentsOfFile: "\(assetsPath)/\(fragFile)", encoding: .utf8)

        let vertInput = WPEShaderPreprocessor.Input(
            source: vertSource,
            stage: .vertex,
            defines: defines,
            resolveInclude: { [assetsPath] path in
                try String(contentsOfFile: "\(assetsPath)/\(path)", encoding: .utf8)
            }
        )
        let fragInput = WPEShaderPreprocessor.Input(
            source: fragSource,
            stage: .fragment,
            defines: defines,
            resolveInclude: { [assetsPath] path in
                try String(contentsOfFile: "\(assetsPath)/\(path)", encoding: .utf8)
            }
        )

        let vertPreprocessed = try WPEShaderPreprocessor.preprocess(vertInput)
        let fragPreprocessed = try WPEShaderPreprocessor.preprocess(fragInput)

        let vertSpirv = try runGlslang(source: vertPreprocessed.glsl330, stage: "vert")
        let fragSpirv = try runGlslang(source: fragPreprocessed.glsl330, stage: "frag")

        let vertMSL = try runSpirvCross(spirvData: vertSpirv)
        let fragMSL = try runSpirvCross(spirvData: fragSpirv)

        return (vertMSL, fragMSL)
    }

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

    /// Extracts struct members from MSL source using the given struct pattern.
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

    /// Checks if a shader pair has the bug condition (fragment reads a varying
    /// that vertex doesn't output at the same location with the same type).
    static func isBugCondition(vertMSL: String, fragMSL: String) -> Bool {
        let vertOutputMembers = extractStructMembers(
            from: vertMSL,
            structPattern: "struct main0_out\\s*\\{([^}]*)\\}"
        )
        let fragInputMembers = extractStructMembers(
            from: fragMSL,
            structPattern: "struct main0_in\\s*\\{([^}]*)\\}"
        )

        let fragUserInputs = fragInputMembers.filter { $0.location != nil }

        for fragInput in fragUserInputs {
            guard let fragLocn = fragInput.location else { continue }
            let hasMatch = vertOutputMembers.contains { member in
                member.location == fragLocn && member.type == fragInput.type
            }
            if !hasMatch { return true }
        }

        return false
    }

    // MARK: - MSL Post-Processing (mirrors production ShaderTranspiler)

    /// Mirrors ShaderTranspiler.fixAddressSpaceMismatches — applies both
    /// address space fix and normalizeVaryingLocations.
    static func fixAddressSpaceMismatches(_ msl: String) -> String {
        var result = msl
        let patterns = [
            "thread const float&": "float",
            "thread const float2&": "float2",
            "thread const float3&": "float3",
            "thread const float4&": "float4",
            "thread const float3x3&": "float3x3",
            "thread const float4x4&": "float4x4",
            "thread const int&": "int",
            "thread const uint&": "uint"
        ]
        for (old, new) in patterns {
            result = result.replacingOccurrences(of: old, with: new)
        }
        result = normalizeVaryingLocations(result)
        return result
    }

    /// Mirrors ShaderTranspiler.normalizeVaryingLocations — sorts varyings
    /// alphabetically by name and reassigns location numbers.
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
}
