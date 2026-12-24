//
//  WEUniformBufferBuilder.swift
//  Wallpaper Engine for macOS
//
//  Fills a pre-allocated MTLBuffer region with uniform values based
//  on a WEUniformBufferLayout. Supports setting individual uniforms
//  by name, applying constant shader values from material JSON, and
//  filling standard WE uniforms (g_Time, g_ModelViewProjectionMatrix, etc.)
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//
//  Validates: Requirements 2.2, 2.3, 2.4, 2.5
//

import Foundation
import Metal
import simd
import os.log

@MainActor
public final class WEUniformBufferBuilder {

    // MARK: - Properties

    public let layout: WEUniformBufferLayout
    private var buffer: [UInt8]
    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "UniformBuffer")

    // MARK: - Init

    public init(layout: WEUniformBufferLayout) {
        self.layout = layout
        self.buffer = [UInt8](repeating: 0, count: layout.totalSize)
    }

    // MARK: - Set individual values

    public func set(_ name: String, float value: Float) {
        guard let entry = layout.entry(named: name) else {
            logger.debug("Uniform '\(name)' not found in layout")
            return
        }
        var v = value
        writeBytes(&v, size: 4, at: entry.offset)
    }

    public func set(_ name: String, vec2 value: SIMD2<Float>) {
        guard let entry = layout.entry(named: name) else {
            logger.debug("Uniform '\(name)' not found in layout")
            return
        }
        var v = value
        writeBytes(&v, size: 8, at: entry.offset)
    }

    public func set(_ name: String, vec3 value: SIMD3<Float>) {
        guard let entry = layout.entry(named: name) else {
            logger.debug("Uniform '\(name)' not found in layout")
            return
        }
        var v = value
        writeBytes(&v, size: 12, at: entry.offset)
    }

    public func set(_ name: String, vec4 value: SIMD4<Float>) {
        guard let entry = layout.entry(named: name) else {
            logger.debug("Uniform '\(name)' not found in layout")
            return
        }
        var v = value
        writeBytes(&v, size: 16, at: entry.offset)
    }

    public func set(_ name: String, mat4 value: simd_float4x4) {
        guard let entry = layout.entry(named: name) else {
            logger.debug("Uniform '\(name)' not found in layout")
            return
        }
        var v = value
        writeBytes(&v, size: 64, at: entry.offset)
    }

    /// Write a float array uniform (e.g., g_AudioSpectrum16Left).
    /// Metal layout: float[N] is N consecutive 4-byte floats at entry.offset.
    /// Returns silently if uniform name not found in layout (safe for shaders without audio uniforms).
    /// Mirrors: Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/CPass.cpp:673-678
    public func set(_ name: String, floatArray values: [Float], count: Int) {
        guard let entry = layout.entry(named: name) else { return }
        let bytesToWrite = min(count * MemoryLayout<Float>.size, entry.size)
        guard bytesToWrite > 0 else { return }
        values.withUnsafeBufferPointer { ptr in
            guard let baseAddress = ptr.baseAddress else { return }
            let src = UnsafeRawPointer(baseAddress)
            writeBytes(src, size: bytesToWrite, at: entry.offset)
        }
    }

    /// Applies audio spectrum uniforms from provider data.
    /// Called per-frame when supportsaudioprocessing is true.
    /// Left = Right = mono (v1, matching ref behavior).
    /// Mirrors: Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/CPass.cpp:673-678
    public func applyAudioUniforms(_ spectrum: WEAudioSpectrumData) {
        set("g_AudioSpectrum16Left", floatArray: spectrum.audio16, count: 16)
        set("g_AudioSpectrum16Right", floatArray: spectrum.audio16, count: 16)
        set("g_AudioSpectrum32Left", floatArray: spectrum.audio32, count: 32)
        set("g_AudioSpectrum32Right", floatArray: spectrum.audio32, count: 32)
        set("g_AudioSpectrum64Left", floatArray: spectrum.audio64, count: 64)
        set("g_AudioSpectrum64Right", floatArray: spectrum.audio64, count: 64)
    }

    // MARK: - Apply constant shader values

    /// Applies constantshadervalues from material/effect pass JSON.
    /// Uses metadata to map material names to uniform names and determine types.
    public func applyConstants(
        _ values: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata
    ) {
        for descriptor in metadata.uniforms {
            // Look up by materialName in constantshadervalues
            let key = descriptor.materialName
            if let settingValue = values[key] {
                applySettingValue(settingValue, to: descriptor)
            } else if let settingValue = values[descriptor.name] {
                // Fallback: try uniform name directly
                applySettingValue(settingValue, to: descriptor)
            } else {
                // Apply metadata default if no constant override
                applyDefault(descriptor.defaultValue, name: descriptor.name, type: descriptor.type)
            }
        }
    }

    /// Applies standard WE uniforms from a render context.
    public func applyStandardUniforms(_ context: WERenderContext) {
        set("g_Time", float: context.time)
        set("g_Daytime", float: context.daytime)
        set("g_ModelViewProjectionMatrix", mat4: context.modelViewProjectionMatrix)
        set("g_ModelViewProjectionMatrixInverse", mat4: context.modelViewProjectionMatrixInverse)
        set("g_ViewProjectionMatrix", mat4: context.viewProjectionMatrix)
        set("g_ModelMatrix", mat4: context.modelMatrix)
        set("g_EffectTextureProjectionMatrix", mat4: matrix_identity_float4x4)
        set("g_EffectTextureProjectionMatrixInverse", mat4: matrix_identity_float4x4)
        set("g_PointerPosition", vec2: context.pointerPosition)
        set("g_Color4", vec4: context.color4)
        set("g_Texture0Resolution", vec4: context.texture0Resolution)
    }

    // MARK: - Build

    /// Writes the current buffer contents into a ring buffer at the given offset.
    /// Returns the offset used (for binding to the render encoder).
    public func write(into ringBuffer: MTLBuffer, offset: Int) {
        guard offset + layout.totalSize <= ringBuffer.length else {
            logger.error("Ring buffer overflow: offset=\(offset), size=\(self.layout.totalSize), bufferLength=\(ringBuffer.length)")
            return
        }
        let dest = ringBuffer.contents().advanced(by: offset)
        buffer.withUnsafeBufferPointer { ptr in
            dest.copyMemory(from: ptr.baseAddress!, byteCount: layout.totalSize)
        }
    }

    /// Resets all values to zero for reuse.
    public func reset() {
        buffer = [UInt8](repeating: 0, count: layout.totalSize)
    }

    // MARK: - Private

    private func writeBytes(_ source: UnsafeRawPointer, size: Int, at offset: Int) {
        guard offset >= 0, offset + size <= buffer.count else { return }
        buffer.withUnsafeMutableBufferPointer { ptr in
            let dest = UnsafeMutableRawPointer(ptr.baseAddress!).advanced(by: offset)
            dest.copyMemory(from: source, byteCount: size)
        }
    }

    private func applySettingValue(
        _ value: WESceneSettingValue,
        to descriptor: WEShaderMetadataParser.WEUniformDescriptor
    ) {
        let name = descriptor.name
        switch value {
        case .double(let d):
            set(name, float: Float(d))
        case .int(let i):
            set(name, float: Float(i))
        case .string(let s):
            // Keep the builder path byte-equivalent to WEUniformBinder for
            // comma-separated workshop vectors such as `"0.0, 1.0"`.
            let parts = WESceneSettingValue.parseFloatComponents(s)
            switch parts.count {
            case 1: set(name, float: parts[0])
            case 2: set(name, vec2: SIMD2<Float>(parts[0], parts[1]))
            case 3: set(name, vec3: SIMD3<Float>(parts[0], parts[1], parts[2]))
            case 4: set(name, vec4: SIMD4<Float>(parts[0], parts[1], parts[2], parts[3]))
            default: break
            }
        case .object(let obj):
            // WE uses {"value": "x y z"} format for some settings
            if let inner = obj["value"] {
                applySettingValue(inner, to: descriptor)
            }
        default:
            break
        }
    }

    private func applyDefault(
        _ defaultValue: WEShaderMetadataParser.WEUniformDefault,
        name: String,
        type: WEShaderMetadataParser.WEUniformType
    ) {
        switch defaultValue {
        case .float(let f):
            set(name, float: f)
        case .vec2(let x, let y):
            set(name, vec2: SIMD2<Float>(x, y))
        case .vec3(let x, let y, let z):
            set(name, vec3: SIMD3<Float>(x, y, z))
        case .vec4(let x, let y, let z, let w):
            set(name, vec4: SIMD4<Float>(x, y, z, w))
        case .string, .none:
            // Zero-value already in buffer
            break
        }
    }
}
