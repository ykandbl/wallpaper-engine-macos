//
//  ShaderTranspiler.swift
//  Wallpaper Engine for macOS
//
//  4-step GLSL 330 → Metal Shading Language transpilation pipeline:
//
//    Step A: WPEShaderPreprocessor (already done upstream)
//    Step B: glslangValidator — GLSL 330 → SPIR-V binary
//    Step C: spirv-cross — SPIR-V → MSL source string
//    Step D: MTLDevice.makeLibrary(source:) — MSL → MTLLibrary
//
//  Results are cached by SHA-256 hash of the preprocessed GLSL source
//  + defines. Cache location: ~/Library/Application Support/
//  org.openwallpaperengine.mac/ShaderCache/
//
//  Release builds carry both tools in Contents/Helpers. Source builds can use PATH.
//
//  Not in SPM harness — uses Metal + Process.
//
//  Validates: Requirements 5.1, 5.2, 5.3, 5.4, 5.5, 5.7, 5.8
//

import Foundation
import Metal
import CryptoKit
import os.log

public final class ShaderTranspiler {

    // MARK: - Public

    public struct Request {
        public let glsl330Source: String
        public let stage: WPEShaderPreprocessor.ShaderStage
        public let cacheKey: String
        /// Optional asset-relative path of the originating effect / material
        /// file, used purely for diagnostics when transpilation fails.
        /// Has no effect on transpile output or cache keys.
        public let materialPath: String?

        public init(
            glsl330Source: String,
            stage: WPEShaderPreprocessor.ShaderStage,
            cacheKey: String,
            materialPath: String? = nil
        ) {
            self.glsl330Source = glsl330Source
            self.stage = stage
            self.cacheKey = cacheKey
            self.materialPath = materialPath
        }
    }

    private static let pipelineVersion = "v3-intrinsic-table"

    public func transpile(_ request: Request) throws -> MTLLibrary {
        let mslSource = try loadMSL(request)
        let fixedSource = Self.fixAddressSpaceMismatches(mslSource)
        return try compileMSL(fixedSource, request: request)
    }

    /// Transpiles and compiles a linked vertex/fragment pair.
    ///
    /// Varying locations must be reconciled with both interfaces visible at
    /// once.  Compiling each stage independently and compacting its locations
    /// can corrupt valid holes left by fragment dead-code elimination.
    public func transpilePair(
        vertex vertexRequest: Request,
        fragment fragmentRequest: Request
    ) throws -> (vertex: MTLLibrary, fragment: MTLLibrary) {
        guard vertexRequest.stage == .vertex, fragmentRequest.stage == .fragment else {
            throw ShaderTranspileError.invalidSource(
                "transpilePair requires a vertex request followed by a fragment request"
            )
        }

        let rawVertexMSL = try loadMSL(vertexRequest)
        let rawFragmentMSL = try loadMSL(fragmentRequest)
        let fixedVertexMSL = Self.fixAddressSpaceMismatches(rawVertexMSL)
        let fixedFragmentMSL = Self.fixAddressSpaceMismatches(rawFragmentMSL)
        let linked = WEShaderVaryingLinker.link(
            vertexMSL: fixedVertexMSL,
            fragmentMSL: fixedFragmentMSL
        )

        return (
            vertex: try compileMSL(linked.vertexMSL, request: vertexRequest),
            fragment: try compileMSL(linked.fragmentMSL, request: fragmentRequest)
        )
    }

    /// Returns raw spirv-cross MSL, using the on-disk cache when possible.
    /// Address-space and cross-stage interface fixes are deliberately applied
    /// after this boundary so cached source remains reusable by pair linking.
    private func loadMSL(_ request: Request) throws -> String {
        let lightingKey = request.glsl330Source.contains("PerformLighting_V1") ? lighting ?? "" : ""
        let hash = sha256(request.glsl330Source + request.cacheKey + Self.pipelineVersion + lightingKey)
        let cachedMSLPath = cacheURL.appendingPathComponent("\(hash).msl")
        let shouldDump = Self.shouldDumpSources(for: request)

        let mslSource: String
        if !shouldDump, fm.fileExists(atPath: cachedMSLPath.path) {
            // Cache hit — read MSL from disk
            mslSource = try String(contentsOf: cachedMSLPath, encoding: .utf8)
        } else {
            // Cache miss (or Tag 7 dump requested) — run the full pipeline
            // so each intermediate stage can be observed.
            try? ensureCacheDirectory()
            if shouldDump {
                let dumpDir = cacheURL.appendingPathComponent("dump")
                if !fm.fileExists(atPath: dumpDir.path) {
                    try? fm.createDirectory(at: dumpDir, withIntermediateDirectories: true)
                }
            }

            // Stage 1 entry — preprocessed GLSL 330 source.
            let glslDumpPath = shouldDump
                ? dumpStem(request: request, hash: hash).appendingPathExtension("glsl")
                : nil
            if let glslDumpPath {
                try? request.glsl330Source.write(to: glslDumpPath, atomically: true, encoding: .utf8)
            }

            let spirvData = try runGlslang(request)

            // Stage 2 entry — spirv-cross input SPIR-V binary.
            let spirvDumpPath = shouldDump
                ? dumpStem(request: request, hash: hash).appendingPathExtension("spv.bin")
                : nil
            if let spirvDumpPath {
                try? spirvData.write(to: spirvDumpPath)
            }

            mslSource = try runSpirvCross(spirvData: spirvData, request: request)

            // Stage 3 entry — spirv-cross output MSL source (before
            // `fixAddressSpaceMismatches` post-process inside `compileMSL`).
            let mslDumpPath = shouldDump
                ? dumpStem(request: request, hash: hash).appendingPathExtension("msl")
                : nil
            if let mslDumpPath {
                try? mslSource.write(to: mslDumpPath, atomically: true, encoding: .utf8)
            }

            if shouldDump {
                emitTranspileSourceDumpDiag(
                    request: request,
                    hash: hash,
                    glslPath: glslDumpPath,
                    spirvSize: spirvData.count,
                    spirvPath: spirvDumpPath,
                    mslPath: mslDumpPath
                )
            }

            // Write MSL to cache (production path — same bytes regardless
            // of dump toggle).
            try mslSource.write(to: cachedMSLPath, atomically: true, encoding: .utf8)
        }

        return mslSource
    }

    /// Checks whether the required CLI tools are available.
    public var toolsAvailable: Bool {
        findTool("glslangValidator") != nil && findTool("spirv-cross") != nil
    }

    /// Clears the shader cache directory.
    public func clearCache() throws {
        if fm.fileExists(atPath: cacheURL.path) {
            try fm.removeItem(at: cacheURL)
        }
    }

    // MARK: - Init

    private let lighting: String?

    public init(device: MTLDevice, cacheURL: URL, lighting: String? = nil) {
        self.lighting = lighting
        self.device = device
        self.cacheURL = cacheURL
    }

    // MARK: - Private

    private let device: MTLDevice
    private let cacheURL: URL
    private let fm = FileManager.default

    /// Diagnostic logger for transpile failures. Emits at load boundary only
    /// (one entry per failed transpile call); never used in per-frame paths.
    /// All interpolations must be `, privacy: .public` so unified-log
    /// redaction doesn't hide the diagnostic.
    private let logger = Logger(
        subsystem: "org.openwallpaperengine.mac",
        category: "ShaderTranspiler"
    )

    // MARK: - Phase 0 add-on Tag 7 [ShaderTranspileSourceDumpDiag]

    public static var shaderTranspileSourceDumpKey: String?

    private static func shouldDumpSources(for request: Request) -> Bool {
        guard let key = shaderTranspileSourceDumpKey, !key.isEmpty else { return false }
        if request.cacheKey.contains(key) { return true }
        if let path = request.materialPath, path.contains(key) { return true }
        return false
    }

    /// Returns the on-disk filename stem (no extension) used for the three
    /// Tag 7 dump artifacts. Lives under the existing shader cache
    /// directory so it inherits the `ensureCacheDirectory()` invariant
    /// already established for `<hash>.msl` and the
    /// `<sha>-<stage>.failed.glsl` failure path. The stem includes
    /// material path stem + stage + cache-key + truncated hash to allow
    /// multiple combos / stages of the same shader to coexist on disk.
    private func dumpStem(request: Request, hash: String) -> URL {
        let materialStem: String
        if let path = request.materialPath, !path.isEmpty {
            let base = (path as NSString).lastPathComponent
            materialStem = (base as NSString).deletingPathExtension
        } else {
            materialStem = "shader"
        }
        let stageStr = request.stage == .vertex ? "vert" : "frag"
        let safeCacheKey = request.cacheKey
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let shortHash = String(hash.prefix(8))
        let stem = "\(materialStem).\(stageStr).\(safeCacheKey).\(shortHash)"
        return cacheURL.appendingPathComponent("dump").appendingPathComponent(stem)
    }

    private func emitTranspileSourceDumpDiag(
        request: Request,
        hash: String,
        glslPath: URL?,
        spirvSize: Int,
        spirvPath: URL?,
        mslPath: URL?
    ) {
        let stageStr = request.stage == .vertex ? "vert" : "frag"
        let materialStr = request.materialPath ?? "(none)"
        let glslStr = glslPath?.path ?? "(skipped)"
        let spirvStr = spirvPath?.path ?? "(skipped)"
        let mslStr = mslPath?.path ?? "(skipped)"
        logger.info("""
            [ShaderTranspileSourceDumpDiag] \
            material=\(materialStr, privacy: .public) \
            stage=\(stageStr, privacy: .public) \
            cacheKey=\(request.cacheKey, privacy: .public) \
            hash=\(hash, privacy: .public) \
            glslPath=\(glslStr, privacy: .private) \
            spirvSize=\(spirvSize) \
            spirvPath=\(spirvStr, privacy: .private) \
            mslPath=\(mslStr, privacy: .private)
            """)
    }

    // MARK: Step B — glslangValidator

    private func runGlslang(_ request: Request) throws -> Data {
        guard let toolPath = findTool("glslangValidator") else {
            throw ShaderTranspileError.toolNotFound("glslangValidator")
        }

        // Write GLSL source to a temp file
        let ext = request.stage == .vertex ? "vert" : "frag"
        let tmpInput = fm.temporaryDirectory.appendingPathComponent("shader_\(UUID().uuidString).\(ext)")
        let tmpOutput = fm.temporaryDirectory.appendingPathComponent("shader_\(UUID().uuidString).spv")
        defer {
            try? fm.removeItem(at: tmpInput)
            try? fm.removeItem(at: tmpOutput)
        }

        // Pre-process: wrap g_AudioSpectrum* array declarations in a uniform
        // block so glslang -G packs them into a single buffer instead of
        // per-element bindings (which overflow Metal's 31-slot limit).
        let glslSource = Self.wrapAudioSpectrumInBlock(request.glsl330Source)

        try glslSource.write(to: tmpInput, atomically: true, encoding: .utf8)

        // Run glslangValidator -G --auto-map-locations --auto-map-bindings
        //   --relaxed-errors --suppress-warnings -S <stage> -o <output> <input>
        //
        // -G: OpenGL SPIR-V target. This is the WE-dialect-compatible mode —
        //   it accepts `#version 330` shaders that declare non-opaque uniforms
        //   at main scope (`uniform mat4 g_X;` without a `uniform block {}`
        //   wrapper), which is how official WE shaders are written
        //   NOTE: a previous spec switched this to `-V -R` (Vulkan + relaxed)
        //   and that introduced a regression breaking other wallpapers — see
        //   DO NOT change this flag without a multi-wallpaper regression pass.
        //
        // --relaxed-errors: allows HLSL-style scalar-vector mixed operations
        //   (e.g. max(float, vec3)) that Workshop shaders rely on.
        // --suppress-warnings: silences the large volume of warnings that
        //   relaxed mode produces.
        let stageFlag = request.stage == .vertex ? "vert" : "frag"
        let arguments = ["-G", "--auto-map-locations", "--auto-map-bindings",
                         "--relaxed-errors", "--suppress-warnings",
                         "-S", stageFlag, "-o", tmpOutput.path, tmpInput.path]
        var (exitCode, stdout, stderr) = runProcess(toolPath, arguments: arguments)
        // The compiler can stop at the first type error. Re-evaluate only
        // the latest diagnostic, with a strict bound on extra tool launches.
        var candidate = glslSource
        var diagnostic = stdout + stderr
        for _ in 0..<2 {
            guard exitCode != 0, let retry = WPEShaderPreprocessor.compatibilityRetry(
                candidate, diagnostics: diagnostic, lighting: lighting
            ), retry != candidate else { break }
            candidate = retry
            try candidate.write(to: tmpInput, atomically: true, encoding: .utf8)
            let next = runProcess(toolPath, arguments: arguments)
            exitCode = next.0
            if exitCode != 0 {
                diagnostic = next.1 + next.2
                stdout += "\nCompatibility retry:\n" + next.1
                stderr += "\n" + next.2
            }
        }

        guard exitCode == 0 else {
            throw try makeGlslangError(
                request: request,
                stageStr: stageFlag,
                stdout: stdout,
                stderr: stderr
            )
        }

        guard let spirvData = fm.contents(atPath: tmpOutput.path), !spirvData.isEmpty else {
            throw try makeGlslangError(
                request: request,
                stageStr: stageFlag,
                stdout: stdout,
                stderr: stderr.isEmpty ? "No SPIR-V output produced" : stderr
            )
        }

        return spirvData
    }

    /// Build a `glslangFailed` error with full diagnostic context: persists
    /// the failing GLSL source to the shader cache directory as
    /// `<sha>-<stage>.failed.glsl` (so unified-log truncation doesn't hide
    /// it) and emits a `logger.error` mirror with `privacy: .public` on
    /// every interpolation.
    private func makeGlslangError(
        request: Request,
        stageStr: String,
        stdout: String,
        stderr: String
    ) throws -> ShaderTranspileError {
        try? ensureCacheDirectory()
        let sha = sha256(request.glsl330Source + request.cacheKey)
        let failedPath = cacheURL.appendingPathComponent("\(sha)-\(stageStr).failed.glsl")
        try? request.glsl330Source.write(to: failedPath, atomically: true, encoding: .utf8)

        let materialStr = request.materialPath ?? "(unknown)"

        logger.error("""
            glslang failed: material=\(materialStr, privacy: .public) \
            stage=\(stageStr, privacy: .public) \
            sourcePath=\(failedPath.path, privacy: .private) \
            cacheKey=\(request.cacheKey, privacy: .public) \
            stdout=\(stdout, privacy: .public) \
            stderr=\(stderr, privacy: .public)
            """)

        return ShaderTranspileError.glslangFailed(
            material: materialStr,
            stage: request.stage,
            sourcePath: failedPath.path,
            stdout: stdout,
            stderr: stderr,
            cacheKey: request.cacheKey
        )
    }

    // MARK: Step C — spirv-cross

    private func runSpirvCross(spirvData: Data, request: Request) throws -> String {
        guard let toolPath = findTool("spirv-cross") else {
            throw ShaderTranspileError.toolNotFound("spirv-cross")
        }

        // Write SPIR-V to temp file
        let tmpInput = fm.temporaryDirectory.appendingPathComponent("shader_\(UUID().uuidString).spv")
        defer { try? fm.removeItem(at: tmpInput) }
        try spirvData.write(to: tmpInput)

        // Run spirv-cross --msl <input>
        let (exitCode, stdout, stderr) = runProcess(
            toolPath,
            arguments: ["--msl", tmpInput.path]
        )

        guard exitCode == 0 else {
            throw ShaderTranspileError.spirvCrossFailed(
                shader: request.cacheKey, stderr: stderr
            )
        }

        guard !stdout.isEmpty else {
            throw ShaderTranspileError.spirvCrossFailed(
                shader: request.cacheKey, stderr: "No MSL output produced"
            )
        }

        return stdout
    }

    // MARK: Step D — Metal compile

    private func compileMSL(_ mslSource: String, request: Request) throws -> MTLLibrary {
        let options = MTLCompileOptions()
        options.languageVersion = .version2_4
        do {
            return try device.makeLibrary(source: mslSource, options: options)
        } catch {
            throw ShaderTranspileError.metalCompileFailed(
                shader: request.cacheKey, detail: error.localizedDescription
            )
        }
    }

    // MARK: - Helpers

    private func sha256(_ input: String) -> String {
        let data = Data(input.utf8)
        let hash = SHA256.hash(data: data)
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    private func ensureCacheDirectory() throws {
        if !fm.fileExists(atPath: cacheURL.path) {
            try fm.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        }
    }

    // MARK: - Audio Spectrum UBO Wrapping

    /// Wraps all `uniform float g_AudioSpectrum*[N]` declarations within the same
    /// `#if` block into a single shared uniform block. This ensures glslang -G
    /// packs them into ONE buffer binding (avoiding Metal's 31-slot overflow)
    /// and produces a single struct in MSL (so processArguments finds one UBO,
    /// not multiple that overwrite each other).
    ///
    /// Input (within same #if RESOLUTION == 32):
    ///   `uniform float g_AudioSpectrum32Left[32];`
    ///   `uniform float g_AudioSpectrum32Right[32];`
    /// Output:
    ///   `layout(std140) uniform _AudioSpectrumBlock { float g_AudioSpectrum32Left[32]; float g_AudioSpectrum32Right[32]; };`
    ///
    /// Non-audio shaders pass through unchanged.
    static func wrapAudioSpectrumInBlock(_ glsl: String) -> String {
        guard glsl.contains("g_AudioSpectrum") else { return glsl }

        // Strategy: find consecutive audio spectrum uniform lines (possibly
        // separated only by whitespace) and replace them with a single block.
        // This handles the common pattern:
        //   uniform float g_AudioSpectrum32Left[32];
        //   uniform float g_AudioSpectrum32Right[32];
        var lines = glsl.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("uniform") && trimmed.contains("g_AudioSpectrum") && trimmed.contains("[") {
                // Found first audio line. Collect consecutive audio lines.
                var audioMembers: [String] = []
                var endIdx = i
                var j = i
                while j < lines.count {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("uniform") && t.contains("g_AudioSpectrum") && t.contains("[") {
                        let member = t.replacingOccurrences(of: "uniform ", with: "")
                                      .replacingOccurrences(of: "uniform\t", with: "")
                        audioMembers.append(member)
                        endIdx = j
                        j += 1
                    } else if t.isEmpty {
                        // Skip blank lines between audio declarations
                        j += 1
                    } else {
                        break
                    }
                }

                // Replace lines[i...endIdx] with a single uniform block
                let blockDecl = "layout(std140) uniform _AudioSpectrumBlock { " + audioMembers.joined(separator: " ") + " };"
                lines.replaceSubrange(i...endIdx, with: [blockDecl])
                i += 1
            } else {
                i += 1
            }
        }
        return lines.joined(separator: "\n")
    }

    private func findTool(_ name: String) -> String? {
        // A packaged app must not silently switch to a different compiler on PATH.
        if let helpers = Bundle.main.executableURL?
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Helpers", isDirectory: true),
           fm.fileExists(atPath: helpers.path) {
            let tool = helpers.appendingPathComponent(name).path
            return fm.isExecutableFile(atPath: tool) ? tool : nil
        }
        // Development builds without bundled tools.
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates {
            if fm.isExecutableFile(atPath: path) { return path }
        }
        // Fallback: use `which`
        let (exitCode, stdout, _) = runProcess("/usr/bin/which", arguments: [name])
        if exitCode == 0 {
            let path = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { return path }
        }
        return nil
    }

    private func runProcess(_ path: String, arguments: [String]) -> (Int32, String, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""

        return (process.terminationStatus, stdout, stderr)
    }

    // MARK: - MSL Post-Processing

    /// Fix address space mismatches in spirv-cross generated MSL.
    ///
    /// Problem 1: spirv-cross generates helper functions with `thread const float3&` parameters,
    /// but uniform buffer members are in `constant` address space. Metal doesn't allow
    /// passing `constant T&` to `thread const T&` parameters.
    /// Fix: Replace `thread const floatN&` with just `floatN` (pass by value).
    ///
    /// Cross-stage varying locations are handled by `WEShaderVaryingLinker`
    /// after both MSL stages are available.  They must not be compacted here:
    /// fragment DCE can legitimately retain a subset with location holes.
    static func fixAddressSpaceMismatches(_ msl: String) -> String {
        var result = msl
        // Fix 1: Replace "thread const floatN&" with "floatN" in function parameter lists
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

        return result
    }
}
