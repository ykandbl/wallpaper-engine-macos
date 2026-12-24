//
//  ShaderTranspileError.swift
//  Wallpaper Engine for macOS
//
//  Errors thrown during the GLSL→SPIR-V→MSL transpilation pipeline.
//
//  Validates: Requirement 5.4
//

import Foundation

public enum ShaderTranspileError: Error, LocalizedError {
    /// glslangValidator or spirv-cross not found on PATH.
    case toolNotFound(String)

    /// glslangValidator failed to compile GLSL to SPIR-V.
    ///
    /// `glslangValidator` writes diagnostics (syntax errors, type errors,
    /// undeclared identifiers, etc.) to **stdout**, not stderr. stderr is
    /// usually empty unless the tool itself crashes. This case carries
    /// both streams so callers can read whichever is non-empty.
    ///
    /// `sourcePath` is the absolute path of a copy of the GLSL source
    /// written next to the shader cache (`<sha>-<stage>.failed.glsl`),
    /// for offline inspection. Long sources get truncated by os_log,
    /// so we always persist the full source on disk.
    case glslangFailed(
        material: String,
        stage: WPEShaderPreprocessor.ShaderStage,
        sourcePath: String,
        stdout: String,
        stderr: String,
        cacheKey: String
    )

    /// spirv-cross failed to convert SPIR-V to MSL.
    case spirvCrossFailed(shader: String, stderr: String)
    /// Metal shader compilation failed.
    case metalCompileFailed(shader: String, detail: String)
    /// Cache I/O error.
    case cacheError(String)
    /// The preprocessed GLSL source was empty or invalid.
    case invalidSource(String)

    public var errorDescription: String? {
        switch self {
        case .toolNotFound(let tool):
            return "Shader tool not found: \(tool). Reinstall the complete app or check the source build instructions."
        case .glslangFailed(let material, let stage, let sourcePath, let stdout, let stderr, let cacheKey):
            // Prefer stdout because that's where glslangValidator writes its
            // GLSL diagnostics. Fall back to stderr only when stdout is empty.
            let stageStr = (stage == .vertex) ? "vert" : "frag"
            let primary = stdout.isEmpty ? stderr : stdout
            return """
                glslang failed: material=\(material) stage=\(stageStr) \
                source=\(sourcePath) cacheKey=\(cacheKey) \
                diag=\(primary.prefix(500))
                """
        case .spirvCrossFailed(let shader, let stderr):
            return "spirv-cross failed for \(shader): \(stderr.prefix(500))"
        case .metalCompileFailed(let shader, let detail):
            return "Metal compile failed for \(shader): \(detail.prefix(500))"
        case .cacheError(let detail):
            return "Shader cache error: \(detail)"
        case .invalidSource(let detail):
            return "Invalid shader source: \(detail)"
        }
    }
}
