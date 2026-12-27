//
//  SceneRendererError.swift
//  Wallpaper Engine for macOS
//
//  Top-level error type for the scene rendering pipeline.
//  Wraps errors from sub-components (package reader, texture decoder,
//  shader transpiler, etc.) into a unified error with localized
//  descriptions.
//
//  Validates: Requirements 10.1, 10.2, 10.3
//

import Foundation

public enum SceneRendererError: Error, LocalizedError {
    /// The wallpaper package/folder could not be opened.
    case packageError(String)
    /// scene.json is missing or malformed.
    case sceneParseError(String)
    /// A required asset (texture, shader, model) could not be found.
    case assetNotFound(String)
    /// Texture decoding failed.
    case textureError(String)
    /// Shader transpilation failed.
    case shaderError(String)
    /// Metal resource creation failed.
    case metalError(String)
    /// The Wallpaper Engine assets path is not configured.
    case assetsPathNotConfigured
    /// Shader tools (glslang/spirv-cross) are not installed.
    case shaderToolsNotInstalled

    // MARK: - M2 error cases

    /// An effect failed to load for a specific object.
    case effectLoadFailed(objectId: Int, effectName: String, reason: String)
    /// Uniform buffer creation/reflection failed.
    case uniformBufferError(shader: String, reason: String)
    /// FBO allocation failed (memory budget or Metal error).
    case fboAllocationFailed(name: String, reason: String)

    // MARK: - M4 error cases (Particles)

    /// A particle system failed to load.
    case particleLoadFailed(objectId: Int, reason: String)
    /// A particle material could not be found or parsed.
    case particleMaterialMissing(objectId: Int, materialPath: String)

    public var errorDescription: String? {
        switch self {
        case .packageError(let d): return "壁纸包错误: \(d)"
        case .sceneParseError(let d): return "场景解析错误: \(d)"
        case .assetNotFound(let d): return "资源未找到: \(d)"
        case .textureError(let d): return "纹理错误: \(d)"
        case .shaderError(let d): return "着色器错误: \(d)"
        case .metalError(let d): return "Metal 错误: \(d)"
        case .assetsPathNotConfigured:
            return "未配置 Wallpaper Engine 资源路径。请在设置中指定 assets 文件夹。"
        case .shaderToolsNotInstalled:
            return "缺少着色器工具。请重新安装完整应用，或查看源码构建说明。"
        case .effectLoadFailed(let id, let name, let reason):
            return "Effect 加载失败 (object \(id), '\(name)'): \(reason)"
        case .uniformBufferError(let shader, let reason):
            return "Uniform buffer 错误 (\(shader)): \(reason)"
        case .fboAllocationFailed(let name, let reason):
            return "FBO 分配失败 ('\(name)'): \(reason)"
        case .particleLoadFailed(let id, let reason):
            return "粒子系统加载失败 (object \(id)): \(reason)"
        case .particleMaterialMissing(let id, let path):
            return "粒子材质未找到 (object \(id)): \(path)"
        }
    }
}

extension SceneDiagnostics.Issue.Reason {
    static func classify(_ error: Error) -> Self? {
        guard let rendererError = error as? SceneRendererError else { return nil }
        switch rendererError {
        case .packageError: return .package
        case .sceneParseError: return .parse
        case .assetNotFound: return .missingResource
        case .textureError: return .texture
        case .shaderError: return .shader
        case .metalError, .fboAllocationFailed: return .metal
        case .assetsPathNotConfigured: return .assets
        case .shaderToolsNotInstalled: return .shaderTools
        default: return nil
        }
    }
}
