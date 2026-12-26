//
//  WEUniformBinder.swift
//  Wallpaper Engine for macOS
//
//  Binds uniform values to Metal render command encoder based on
//  pipeline reflection. Supports two binding models:
//
//  1. UBO model (post -V fix): After switching glslang to Vulkan SPIR-V
//     target, spirv-cross generates MSL with a single UBO struct at one
//     buffer index. This binder discovers struct members via
//     MTLStructType, packs all uniform values at their reflected offsets,
//     and calls setVertexBytes/setFragmentBytes ONCE with the full buffer.
//
//  2. Legacy per-uniform model: For backward compatibility, if reflection
//     shows individual non-struct buffer arguments, falls back to the
//     original per-binding setBytes calls.
//
//  Mirrors catsout/wallpaper-scene-renderer/src/VulkanRender/
//    CustomShaderPass.cpp:83-103 (UpdateUniform writes to staging buffer
//    at uni->second.offset).
//  Mirrors catsout/wallpaper-scene-renderer/src/Vulkan/include/
//    Vulkan/Shader.hpp:14-18 (BlockedUniform has offset and size fields).
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//

import Foundation
import Metal
import simd
import os.log

struct WEPreparedUniformConstant {
    let lookup: WEUniformConstantLookupPlan
    let baselineBytes: [UInt8]?
    let defaultBytes: [UInt8]?
}

/// Describes a single uniform member within a UBO struct, discovered from
/// MTLStructType reflection.
public struct WEUBOMember {
    public let name: String
    public let offset: Int
    public let size: Int
    public let dataType: MTLDataType
    /// For array members (e.g. g_AudioSpectrum32Left[32]), the element count.
    /// Non-array members have arrayLength == 0.
    public let arrayLength: Int
    /// For array members, the stride between elements (std140: 16 bytes for scalars).
    public let arrayStride: Int
    let preparedConstant: WEPreparedUniformConstant?
    let standardPlan: WEStandardUniformBindingPlan

    public init(name: String, offset: Int, size: Int, dataType: MTLDataType,
                arrayLength: Int = 0, arrayStride: Int = 0) {
        self.init(
            name: name,
            offset: offset,
            size: size,
            dataType: dataType,
            arrayLength: arrayLength,
            arrayStride: arrayStride,
            preparedConstant: nil
        )
    }

    init(
        name: String,
        offset: Int,
        size: Int,
        dataType: MTLDataType,
        arrayLength: Int,
        arrayStride: Int,
        preparedConstant: WEPreparedUniformConstant?
    ) {
        self.name = name
        self.offset = offset
        self.size = size
        self.dataType = dataType
        self.arrayLength = arrayLength
        self.arrayStride = arrayStride
        self.preparedConstant = preparedConstant
        self.standardPlan = WEStandardUniformBindingPlan(name: name)
    }
}

/// Describes a UBO (Uniform Buffer Object) for one shader stage.
/// Contains the buffer index and all member entries with their offsets.
public struct WEUBODescriptor {
    public let bufferIndex: Int
    public let totalSize: Int
    public let members: [WEUBOMember]

    /// Lookup member by name. Returns nil if not found.
    public func member(named name: String) -> WEUBOMember? {
        members.first { $0.name == name }
    }

    public init(bufferIndex: Int, totalSize: Int, members: [WEUBOMember]) {
        self.bufferIndex = bufferIndex
        self.totalSize = totalSize
        self.members = members
    }
}

/// Describes a single uniform buffer argument discovered from reflection (legacy model).
public struct WEUniformBinding {
    public let name: String
    public let index: Int
    public let size: Int
    public let dataType: MTLDataType
    let preparedConstant: WEPreparedUniformConstant?
    let standardPlan: WEStandardUniformBindingPlan

    public init(name: String, index: Int, size: Int, dataType: MTLDataType) {
        self.init(
            name: name,
            index: index,
            size: size,
            dataType: dataType,
            preparedConstant: nil
        )
    }

    init(
        name: String,
        index: Int,
        size: Int,
        dataType: MTLDataType,
        preparedConstant: WEPreparedUniformConstant?
    ) {
        self.name = name
        self.index = index
        self.size = size
        self.dataType = dataType
        self.preparedConstant = preparedConstant
        self.standardPlan = WEStandardUniformBindingPlan(name: name)
    }
}

/// Describes a texture argument discovered from reflection.
public struct WETextureBinding {
    public let name: String
    public let index: Int
    let logicalTextureSlot: Int?

    public init(name: String, index: Int) {
        self.name = name
        self.index = index
        self.logicalTextureSlot = WEUniformBindingNamePlan.textureSlot(name)
    }
}

/// Discovered uniform bindings for a shader stage.
/// Supports both UBO model (single struct buffer) and legacy per-uniform model.
public struct WEUniformBindings {
    /// UBO descriptor for vertex stage (nil if legacy model or no vertex uniforms).
    public let vertexUBO: WEUBODescriptor?
    /// UBO descriptor for fragment stage (nil if legacy model or no fragment uniforms).
    public let fragmentUBO: WEUBODescriptor?

    /// Legacy per-uniform bindings (empty when UBO model is active for that stage).
    public let vertex: [WEUniformBinding]
    public let fragment: [WEUniformBinding]

    public let vertexTextures: [WETextureBinding]
    public let fragmentTextures: [WETextureBinding]

    public init(
        vertex: [WEUniformBinding] = [],
        fragment: [WEUniformBinding] = [],
        vertexTextures: [WETextureBinding] = [],
        fragmentTextures: [WETextureBinding] = [],
        vertexUBO: WEUBODescriptor? = nil,
        fragmentUBO: WEUBODescriptor? = nil
    ) {
        self.vertex = vertex
        self.fragment = fragment
        self.vertexTextures = vertexTextures
        self.fragmentTextures = fragmentTextures
        self.vertexUBO = vertexUBO
        self.fragmentUBO = fragmentUBO
    }

    /// Uniform names that survived shader compilation and Metal reflection.
    /// Source-level declarations are intentionally not used here: compiler
    /// specialization/DCE can remove a nominally dynamic uniform (for example
    /// `g_Time` behind a disabled combo), making the reflected set the only
    /// reliable description of values that can affect this pipeline.
    public var liveUniformNames: Set<String> {
        var names = Set<String>()
        names.reserveCapacity(
            vertex.count + fragment.count
                + (vertexUBO?.members.count ?? 0)
                + (fragmentUBO?.members.count ?? 0)
        )
        names.formUnion(vertex.lazy.map(\.name))
        names.formUnion(fragment.lazy.map(\.name))
        if let vertexUBO {
            names.formUnion(vertexUBO.members.lazy.map(\.name))
        }
        if let fragmentUBO {
            names.formUnion(fragmentUBO.members.lazy.map(\.name))
        }
        return names
    }

    /// Build from MTLRenderPipelineReflection.
    /// Detects UBO struct arguments (from -V Vulkan SPIR-V) vs individual
    /// buffer arguments (legacy -G OpenGL SPIR-V).
    ///
    /// Mirrors catsout/wallpaper-scene-renderer/src/Vulkan/include/
    ///   Vulkan/Shader.hpp:14-18 — BlockedUniform discovery from reflection.
    public static func fromReflection(_ reflection: MTLRenderPipelineReflection, vertexBufferIndexForVertices: Int = 30) -> WEUniformBindings {
        var vertBindings: [WEUniformBinding] = []
        var fragBindings: [WEUniformBinding] = []
        var vertTextures: [WETextureBinding] = []
        var fragTextures: [WETextureBinding] = []
        var vertUBO: WEUBODescriptor?
        var fragUBO: WEUBODescriptor?

        if let vertArgs = reflection.vertexArguments {
            let (ubo, bindings, textures) = Self.processArguments(
                vertArgs, excludeBufferIndex: vertexBufferIndexForVertices
            )
            vertUBO = ubo
            vertBindings = bindings
            vertTextures = textures
        }

        if let fragArgs = reflection.fragmentArguments {
            let (ubo, bindings, textures) = Self.processArguments(
                fragArgs, excludeBufferIndex: nil
            )
            fragUBO = ubo
            fragBindings = bindings
            fragTextures = textures
        }

        return WEUniformBindings(
            vertex: vertBindings, fragment: fragBindings,
            vertexTextures: vertTextures, fragmentTextures: fragTextures,
            vertexUBO: vertUBO, fragmentUBO: fragUBO
        )
    }

    /// Process arguments from one shader stage's reflection.
    /// Returns (UBO descriptor if struct found, legacy bindings, texture bindings).
    private static func processArguments(
        _ args: [MTLArgument],
        excludeBufferIndex: Int?
    ) -> (WEUBODescriptor?, [WEUniformBinding], [WETextureBinding]) {
        var ubo: WEUBODescriptor?
        var bindings: [WEUniformBinding] = []
        var textures: [WETextureBinding] = []

        for arg in args {
            if arg.type == .texture {
                textures.append(WETextureBinding(name: arg.name, index: arg.index))
                continue
            }

            guard arg.type == .buffer else { continue }
            if let exclude = excludeBufferIndex, arg.index == exclude { continue }

            // UBO detection: if the buffer argument has a struct type,
            // it's the auto-generated UBO from glslang -V + --auto-map-bindings.
            if let structType = arg.bufferStructType {
                let members = Self.extractStructMembers(structType)
                if !members.isEmpty {
                    ubo = WEUBODescriptor(
                        bufferIndex: arg.index,
                        totalSize: arg.bufferDataSize,
                        members: members
                    )
                    continue
                }
            }

            // Legacy per-uniform binding (no struct type, or empty struct).
            bindings.append(WEUniformBinding(
                name: arg.name, index: arg.index,
                size: arg.bufferDataSize, dataType: arg.bufferDataType
            ))
        }

        return (ubo, bindings, textures)
    }

    /// Extract members from an MTLStructType, handling nested arrays.
    /// Mirrors catsout/wallpaper-scene-renderer/src/Vulkan/include/
    ///   Vulkan/Shader.hpp:14-18 — BlockedUniform { offset, size, num }.
    private static func extractStructMembers(_ structType: MTLStructType) -> [WEUBOMember] {
        var members: [WEUBOMember] = []
        for member in structType.members {
            if let arrayType = member.arrayType() {
                // Array uniform (e.g. g_AudioSpectrum32Left[32])
                let elementCount = arrayType.arrayLength
                let stride = arrayType.stride
                let elementSize = Self.sizeForDataType(arrayType.elementType)
                let totalSize = elementCount * stride
                members.append(WEUBOMember(
                    name: member.name,
                    offset: member.offset,
                    size: totalSize,
                    dataType: arrayType.elementType,
                    arrayLength: elementCount,
                    arrayStride: stride
                ))
            } else {
                // Scalar/vector/matrix uniform
                let size = Self.sizeForDataType(member.dataType)
                members.append(WEUBOMember(
                    name: member.name,
                    offset: member.offset,
                    size: size,
                    dataType: member.dataType
                ))
            }
        }
        return members
    }

    private static func sizeForDataType(_ type: MTLDataType) -> Int {
        switch type {
        case .float:        return 4
        case .float2:       return 8
        case .float3:       return 12
        case .float4:       return 16
        case .float4x4:     return 64
        case .float3x3:     return 36
        case .int:          return 4
        case .int2:         return 8
        case .int3:         return 12
        case .int4:         return 16
        case .uint:         return 4
        case .uint2:        return 8
        case .uint3:        return 12
        case .uint4:        return 16
        case .half:         return 2
        case .half2:        return 4
        case .half3:        return 6
        case .half4:        return 8
        default:            return 4
        }
    }
}


/// Binds uniform values to a render command encoder.
/// Supports both UBO model (single packed buffer) and legacy per-uniform model.
///
/// Mirrors catsout/wallpaper-scene-renderer/src/VulkanRender/
///   CustomShaderPass.cpp:83-103 — UpdateUniform writes values into a staging
///   buffer at uni->second.offset, then the entire buffer is bound once.
@MainActor
public final class WEUniformBinder {

    private static let logger = Logger(
        subsystem: "org.openwallpaperengine.mac",
        category: "WEUniformBinder"
    )

    /// Builds pass-local immutable lookup metadata. No shared cache or lock is
    /// involved; runtime dictionaries are still consulted so script/property
    /// mutations preserve the existing fallback order.
    nonisolated static func prepareBindings(
        _ bindings: WEUniformBindings,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata
    ) -> WEUniformBindings {
        var descriptorsByName: [
            String: WEShaderMetadataParser.WEUniformDescriptor
        ] = [:]
        descriptorsByName.reserveCapacity(metadata.uniforms.count)
        for descriptor in metadata.uniforms
        where descriptorsByName[descriptor.name] == nil {
            descriptorsByName[descriptor.name] = descriptor
        }

        func preparedConstant(
            name: String,
            size: Int
        ) -> WEPreparedUniformConstant? {
            let descriptor = descriptorsByName[name]
            let lookup = WEUniformConstantLookupPlan(
                uniformName: name,
                materialName: descriptor?.materialName,
                constantValues: constantValues
            )
            guard lookup.baselineValue != nil || descriptor != nil else {
                return nil
            }
            return WEPreparedUniformConstant(
                lookup: lookup,
                baselineBytes: lookup.baselineValue.map {
                    valueToBytes($0, size: size)
                },
                defaultBytes: descriptor.map {
                    defaultToBytes($0.defaultValue, size: size)
                }
            )
        }

        func preparedMember(_ member: WEUBOMember) -> WEUBOMember {
            WEUBOMember(
                name: member.name,
                offset: member.offset,
                size: member.size,
                dataType: member.dataType,
                arrayLength: member.arrayLength,
                arrayStride: member.arrayStride,
                preparedConstant: preparedConstant(
                    name: member.name,
                    size: member.size
                )
            )
        }

        func preparedUBO(_ ubo: WEUBODescriptor?) -> WEUBODescriptor? {
            guard let ubo else { return nil }
            return WEUBODescriptor(
                bufferIndex: ubo.bufferIndex,
                totalSize: ubo.totalSize,
                members: ubo.members.map(preparedMember)
            )
        }

        func preparedBinding(_ binding: WEUniformBinding) -> WEUniformBinding {
            WEUniformBinding(
                name: binding.name,
                index: binding.index,
                size: binding.size,
                dataType: binding.dataType,
                preparedConstant: preparedConstant(
                    name: binding.name,
                    size: binding.size
                )
            )
        }

        return WEUniformBindings(
            vertex: bindings.vertex.map(preparedBinding),
            fragment: bindings.fragment.map(preparedBinding),
            vertexTextures: bindings.vertexTextures,
            fragmentTextures: bindings.fragmentTextures,
            vertexUBO: preparedUBO(bindings.vertexUBO),
            fragmentUBO: preparedUBO(bindings.fragmentUBO)
        )
    }

    /// Bind all uniforms for a pass to the encoder.
    /// Detects UBO vs legacy model per-stage and dispatches accordingly.
    public static func bind(
        encoder: MTLRenderCommandEncoder,
        bindings: WEUniformBindings,
        context: WERenderContext,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata,
        textureSlotResolutions: [Int: SIMD4<Float>] = [:],
        standardOverrides: [String: [UInt8]] = [:]
    ) {
        // Vertex stage
        // Vertex stage: bind UBO (if any) + legacy bindings
        if let ubo = bindings.vertexUBO {
            bindUBO(encoder: encoder, ubo: ubo, stage: .vertex,
                    context: context, constantValues: constantValues,
                    metadata: metadata, textureResolutions: textureSlotResolutions,
                    standardOverrides: standardOverrides)
        }
        for binding in bindings.vertex {
            bindSingle(encoder: encoder, binding: binding, stage: .vertex,
                       context: context, constantValues: constantValues,
                       metadata: metadata, textureResolutions: textureSlotResolutions,
                       standardOverrides: standardOverrides)
        }

        // Fragment stage: bind UBO (if any) + legacy bindings
        if let ubo = bindings.fragmentUBO {
            bindUBO(encoder: encoder, ubo: ubo, stage: .fragment,
                    context: context, constantValues: constantValues,
                    metadata: metadata, textureResolutions: textureSlotResolutions,
                    standardOverrides: standardOverrides)
        }
        for binding in bindings.fragment {
            bindSingle(encoder: encoder, binding: binding, stage: .fragment,
                       context: context, constantValues: constantValues,
                       metadata: metadata, textureResolutions: textureSlotResolutions,
                       standardOverrides: standardOverrides)
        }
    }

    private enum Stage { case vertex, fragment }

    // MARK: - UBO Model (new — post -V switch)

    /// Pack all uniform values into a single buffer at their reflected offsets,
    /// then call setBytes ONCE with the full packed buffer.
    ///
    /// Mirrors catsout/wallpaper-scene-renderer/src/VulkanRender/
    ///   CustomShaderPass.cpp:83-103 — UpdateUniform writes to staging buffer
    ///   at uni->second.offset; entire buffer bound once per draw.
    private static func bindUBO(
        encoder: MTLRenderCommandEncoder,
        ubo: WEUBODescriptor,
        stage: Stage,
        context: WERenderContext,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata,
        textureResolutions: [Int: SIMD4<Float>],
        standardOverrides: [String: [UInt8]]
    ) {
        // Allocate the packed buffer (zero-filled as default).
        var buffer = [UInt8](repeating: 0, count: ubo.totalSize)

        // Fill each member using the same fallback chain as the legacy model:
        // standardOverrides → standardUniformBytes → resolveConstantValue → metadata default → zero-fill
        for member in ubo.members {
            let bytes: [UInt8]

            if let override = standardOverrides[member.name] {
                bytes = override
            } else {
                let standardBytes: [UInt8]?
                if WEPreparedStandardUniformBindingPlan.isEnabled {
                    if member.arrayLength > 0 {
                        switch member.standardPlan {
                        case .audioSpectrum16, .audioSpectrum32,
                             .audioSpectrum64, .unknownAudioSpectrum:
                            standardBytes = audioSpectrumBytesForUBO(
                                plan: member.standardPlan,
                                member: member,
                                context: context
                            )
                        default:
                            standardBytes = standardUniformBytes(
                                plan: member.standardPlan,
                                context: context,
                                size: member.size,
                                textureResolutions: textureResolutions
                            )
                        }
                    } else {
                        standardBytes = standardUniformBytes(
                            plan: member.standardPlan,
                            context: context,
                            size: member.size,
                            textureResolutions: textureResolutions
                        )
                    }
                } else if member.arrayLength > 0,
                          member.name.hasPrefix("g_AudioSpectrum") {
                    standardBytes = audioSpectrumBytesForUBO(
                        plan: WEStandardUniformBindingPlan(name: member.name),
                        member: member,
                        context: context
                    )
                } else {
                    standardBytes = standardUniformBytes(
                        name: member.name,
                        context: context,
                        size: member.size,
                        textureResolutions: textureResolutions
                    )
                }

                if let standardBytes {
                    bytes = standardBytes
                } else if let constantBytes = constantOrDefaultBytes(
                    name: member.name,
                    size: member.size,
                    prepared: member.preparedConstant,
                    constantValues: constantValues,
                    metadata: metadata
                ) {
                    bytes = constantBytes
                } else {
                    // Zero-fill (already in buffer)
                    continue
                }
            }

            // Write bytes at the member's offset in the packed buffer.
            let writeSize = min(bytes.count, member.size)
            guard member.offset + writeSize <= buffer.count else { continue }
            for i in 0..<writeSize {
                buffer[member.offset + i] = bytes[i]
            }
        }

        // Bind the entire packed buffer at the UBO's buffer index.
        buffer.withUnsafeBufferPointer { ptr in
            switch stage {
            case .vertex:
                // A 64-joint palette plus MVP exceeds Metal's inline byte limit.
                if buffer.count > 4096 {
                    let storage = encoder.device.makeBuffer(bytes: ptr.baseAddress!, length: buffer.count, options: .storageModeShared)
                    encoder.setVertexBuffer(storage, offset: 0, index: ubo.bufferIndex)
                } else {
                    encoder.setVertexBytes(ptr.baseAddress!, length: buffer.count, index: ubo.bufferIndex)
                }
            case .fragment:
                encoder.setFragmentBytes(ptr.baseAddress!, length: buffer.count, index: ubo.bufferIndex)
            }
        }
    }

    /// Pack audio spectrum float array into UBO layout respecting array stride.
    /// In std140 layout (used by glslang auto-UBO), each float array element
    /// occupies 16 bytes (stride = 16), with the float value in the first 4 bytes.
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/CPass.cpp:673-678
    private static func audioSpectrumBytesForUBO(
        plan: WEStandardUniformBindingPlan,
        member: WEUBOMember,
        context: WERenderContext
    ) -> [UInt8] {
        let values: [Float]
        if let spectrum = context.audioSpectrum {
            switch plan {
            case .audioSpectrum16:
                values = spectrum.audio16
            case .audioSpectrum32:
                values = spectrum.audio32
            case .audioSpectrum64:
                values = spectrum.audio64
            default:
                values = []
            }
        } else {
            values = []
        }

        // Pack with array stride from reflection.
        var bytes = [UInt8](repeating: 0, count: member.size)
        let stride = member.arrayStride > 0 ? member.arrayStride : 16
        for (i, val) in values.prefix(member.arrayLength).enumerated() {
            var f = val
            let offset = i * stride
            guard offset + 4 <= bytes.count else { break }
            withUnsafeBytes(of: &f) { src in
                for j in 0..<4 { bytes[offset + j] = src[j] }
            }
        }
        return bytes
    }

    // MARK: - Legacy Per-Uniform Model (backward compatibility)

    private static func bindSingle(
        encoder: MTLRenderCommandEncoder,
        binding: WEUniformBinding,
        stage: Stage,
        context: WERenderContext,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata,
        textureResolutions: [Int: SIMD4<Float>],
        standardOverrides: [String: [UInt8]]
    ) {
        // Standard overrides take highest priority (used by particles for g_RenderVar1)
        if let override = standardOverrides[binding.name] {
            let bytes = override.count == binding.size ? override : padOrTruncate(override, to: binding.size)
            setBytes(encoder: encoder, bytes: bytes, index: binding.index, stage: stage)
            return
        }

        let didBindStandard: Bool
        if WEPreparedStandardUniformBindingPlan.isEnabled {
            didBindStandard = bindStandardUniformDirect(
                plan: binding.standardPlan,
                encoder: encoder,
                index: binding.index,
                stage: stage,
                size: binding.size,
                context: context,
                textureResolutions: textureResolutions
            )
        } else {
            didBindStandard = bindStandardUniformDirect(
                name: binding.name,
                encoder: encoder,
                index: binding.index,
                stage: stage,
                size: binding.size,
                context: context,
                textureResolutions: textureResolutions
            )
        }
        if didBindStandard {
            return
        }

        // Try standard uniforms first (including g_TextureNResolution)
        let standardBytes: [UInt8]?
        if WEPreparedStandardUniformBindingPlan.isEnabled {
            standardBytes = standardUniformBytes(
                plan: binding.standardPlan,
                context: context,
                size: binding.size,
                textureResolutions: textureResolutions
            )
        } else {
            standardBytes = standardUniformBytes(
                name: binding.name,
                context: context,
                size: binding.size,
                textureResolutions: textureResolutions
            )
        }
        if let bytes = standardBytes {
            setBytes(encoder: encoder, bytes: bytes, index: binding.index, stage: stage)
            return
        }

        // Try constant shader values (by uniform/material name), then metadata
        // defaults. The immutable plan reuses bytes only while the current
        // runtime value remains equal to its load-time resolved baseline.
        if let bytes = constantOrDefaultBytes(
            name: binding.name,
            size: binding.size,
            prepared: binding.preparedConstant,
            constantValues: constantValues,
            metadata: metadata
        ) {
            setBytes(encoder: encoder, bytes: bytes, index: binding.index, stage: stage)
            return
        }

        // Zero-fill as last resort
        let zeros = [UInt8](repeating: 0, count: binding.size)
        setBytes(encoder: encoder, bytes: zeros, index: binding.index, stage: stage)
    }


    /// Zero-allocation byte writer: forwards `value`'s bytes to the encoder
    /// via `withUnsafeBytes(of:)`. Metal `setVertexBytes` / `setFragmentBytes`
    /// reads exactly `size` bytes from the supplied pointer; for standard
    /// uniforms the reflection-supplied `size` always satisfies
    /// `size <= MemoryLayout<T>.size`, so no zero-padding tail is needed.
    @inline(__always)
    private static func setBytesDirect<T>(
        encoder: MTLRenderCommandEncoder,
        value: T,
        size: Int,
        index: Int,
        stage: Stage
    ) {
        var v = value
        withUnsafeBytes(of: &v) { src in
            switch stage {
            case .vertex:
                encoder.setVertexBytes(src.baseAddress!, length: size, index: index)
            case .fragment:
                encoder.setFragmentBytes(src.baseAddress!, length: size, index: index)
            }
        }
    }

    /// Fast path for the `standardUniformBytes` cases that resolve to a
    /// direct `toBytes(value, size:)` call. Returns `true` if the uniform
    /// was handled (encoder updated) and `false` if the caller should fall
    /// through to the legacy path. The covered names mirror every direct
    /// `toBytes(...)` branch in `standardUniformBytes` 1:1, plus the
    /// `g_TextureNResolution` happy paths (slot present and slot missing
    /// default `(1,1,1,1)`).
    private static func bindStandardUniformDirect(
        name: String,
        encoder: MTLRenderCommandEncoder,
        index: Int,
        stage: Stage,
        size: Int,
        context: WERenderContext,
        textureResolutions: [Int: SIMD4<Float>]
    ) -> Bool {
        bindStandardUniformDirect(
            plan: WEStandardUniformBindingPlan(name: name),
            encoder: encoder,
            index: index,
            stage: stage,
            size: size,
            context: context,
            textureResolutions: textureResolutions
        )
    }

    private static func bindStandardUniformDirect(
        plan: WEStandardUniformBindingPlan,
        encoder: MTLRenderCommandEncoder,
        index: Int,
        stage: Stage,
        size: Int,
        context: WERenderContext,
        textureResolutions: [Int: SIMD4<Float>]
    ) -> Bool {
        switch plan {
        case .modelViewProjectionMatrix:
            setBytesDirect(encoder: encoder, value: context.modelViewProjectionMatrix,
                           size: size, index: index, stage: stage)
            return true
        case .modelViewProjectionMatrixInverse:
            setBytesDirect(encoder: encoder, value: context.modelViewProjectionMatrixInverse,
                           size: size, index: index, stage: stage)
            return true
        case .viewProjectionMatrix:
            setBytesDirect(encoder: encoder, value: context.viewProjectionMatrix,
                           size: size, index: index, stage: stage)
            return true
        case .modelMatrix:
            setBytesDirect(encoder: encoder, value: context.modelMatrix,
                           size: size, index: index, stage: stage)
            return true
        case .effectTextureProjectionMatrix:
            setBytesDirect(encoder: encoder, value: matrix_identity_float4x4,
                           size: size, index: index, stage: stage)
            return true
        case .time:
            setBytesDirect(encoder: encoder, value: context.time,
                           size: size, index: index, stage: stage)
            return true
        case .daytime:
            setBytesDirect(encoder: encoder, value: context.daytime,
                           size: size, index: index, stage: stage)
            return true
        case .pointerPosition:
            setBytesDirect(encoder: encoder, value: context.pointerPosition,
                           size: size, index: index, stage: stage)
            return true
        case .color4:
            setBytesDirect(encoder: encoder, value: context.color4,
                           size: size, index: index, stage: stage)
            return true
        case .eyePosition:
            setBytesDirect(encoder: encoder, value: SIMD3<Float>(0, 0, 1000),
                           size: size, index: index, stage: stage)
            return true
        case .orientationUp:
            setBytesDirect(encoder: encoder, value: SIMD3<Float>(0, 1, 0),
                           size: size, index: index, stage: stage)
            return true
        case .orientationRight:
            setBytesDirect(encoder: encoder, value: SIMD3<Float>(1, 0, 0),
                           size: size, index: index, stage: stage)
            return true
        case .orientationForward:
            setBytesDirect(encoder: encoder, value: SIMD3<Float>(0, 0, 1),
                           size: size, index: index, stage: stage)
            return true
        case .viewUp:
            setBytesDirect(encoder: encoder, value: SIMD3<Float>(0, 1, 0),
                           size: size, index: index, stage: stage)
            return true
        case .viewRight:
            setBytesDirect(encoder: encoder, value: SIMD3<Float>(1, 0, 0),
                           size: size, index: index, stage: stage)
            return true
        case .renderVar0:
            setBytesDirect(encoder: encoder, value: SIMD4<Float>(0, 0, 0, 0),
                           size: size, index: index, stage: stage)
            return true
        case .renderVar1:
            setBytesDirect(encoder: encoder, value: SIMD4<Float>(0, 0, 0, 1),
                           size: size, index: index, stage: stage)
            return true
        // g_Texture0Rotation default = identity rotation (1,0,0,1) — see
        // standardUniformBytes for the rationale comment.
        case .texture0Rotation:
            setBytesDirect(encoder: encoder, value: SIMD4<Float>(1, 0, 0, 1),
                           size: size, index: index, stage: stage)
            return true
        case .texture0Translation:
            setBytesDirect(encoder: encoder, value: SIMD2<Float>(0, 0),
                           size: size, index: index, stage: stage)
            return true
        case .textureResolution(let slot):
            let res = textureResolutions[slot] ?? SIMD4<Float>(1, 1, 1, 1)
            setBytesDirect(encoder: encoder, value: res,
                           size: size, index: index, stage: stage)
            return true
        case .audioSpectrum16, .audioSpectrum32, .audioSpectrum64,
             .unknownAudioSpectrum, .none:
            return false
        }
    }

    private static func setBytes(encoder: MTLRenderCommandEncoder, bytes: [UInt8], index: Int, stage: Stage) {
        bytes.withUnsafeBufferPointer { ptr in
            switch stage {
            case .vertex:
                encoder.setVertexBytes(ptr.baseAddress!, length: bytes.count, index: index)
            case .fragment:
                encoder.setFragmentBytes(ptr.baseAddress!, length: bytes.count, index: index)
            }
        }
    }

    // MARK: - Diagnostic resolution (Tag 5 [UniformBufferDumpDiag])

    public static func resolveBindingBytes(
        binding: WEUniformBinding,
        context: WERenderContext,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata,
        textureResolutions: [Int: SIMD4<Float>] = [:],
        standardOverrides: [String: [UInt8]] = [:]
    ) -> [UInt8] {
        if let override = standardOverrides[binding.name] {
            return override.count == binding.size ? override : padOrTruncate(override, to: binding.size)
        }
        if let bytes = standardUniformBytes(
            name: binding.name, context: context,
            size: binding.size, textureResolutions: textureResolutions
        ) {
            return bytes
        }
        if let value = resolveConstantValue(name: binding.name, constantValues: constantValues, metadata: metadata) {
            return valueToBytes(value, size: binding.size)
        }
        if let descriptor = metadata.uniforms.first(where: { $0.name == binding.name }) {
            return defaultToBytes(descriptor.defaultValue, size: binding.size)
        }
        return [UInt8](repeating: 0, count: binding.size)
    }

    // MARK: - Standard uniforms

    private static func standardUniformBytes(
        name: String,
        context: WERenderContext,
        size: Int,
        textureResolutions: [Int: SIMD4<Float>]
    ) -> [UInt8]? {
        standardUniformBytes(
            plan: WEStandardUniformBindingPlan(name: name),
            context: context,
            size: size,
            textureResolutions: textureResolutions
        )
    }

    private static func standardUniformBytes(
        plan: WEStandardUniformBindingPlan,
        context: WERenderContext,
        size: Int,
        textureResolutions: [Int: SIMD4<Float>]
    ) -> [UInt8]? {
        switch plan {
        case .modelViewProjectionMatrix:
            return toBytes(context.modelViewProjectionMatrix, size: size)
        case .modelViewProjectionMatrixInverse:
            return toBytes(context.modelViewProjectionMatrixInverse, size: size)
        case .viewProjectionMatrix:
            return toBytes(context.viewProjectionMatrix, size: size)
        case .modelMatrix:
            return toBytes(context.modelMatrix, size: size)
        case .effectTextureProjectionMatrix:
            return toBytes(matrix_identity_float4x4, size: size)
        case .time:
            return toBytes(context.time, size: size)
        case .daytime:
            return toBytes(context.daytime, size: size)
        case .pointerPosition:
            return toBytes(context.pointerPosition, size: size)
        case .color4:
            return toBytes(context.color4, size: size)
        case .eyePosition:
            return toBytes(SIMD3<Float>(0, 0, 1000), size: size)
        case .orientationUp:
            return toBytes(SIMD3<Float>(0, 1, 0), size: size)
        case .orientationRight:
            return toBytes(SIMD3<Float>(1, 0, 0), size: size)
        case .orientationForward:
            return toBytes(SIMD3<Float>(0, 0, 1), size: size)
        case .viewUp:
            return toBytes(SIMD3<Float>(0, 1, 0), size: size)
        case .viewRight:
            return toBytes(SIMD3<Float>(1, 0, 0), size: size)
        case .renderVar0:
            return toBytes(SIMD4<Float>(0, 0, 0, 0), size: size)
        case .renderVar1:
            return toBytes(SIMD4<Float>(0, 0, 0, 1), size: size)
        // g_Texture0Rotation: spritesheet UV rotation matrix packed as vec4.
        // Identity = (1, 0, 0, 1) meaning column0=(1,0), column1=(0,1).
        // Zero would collapse all UVs to a single point → solid color block.
        // Mirrors catsout/wallpaper-scene-renderer/src/WPShaderValueUpdater.cpp
        // where the default (no animation) is identity rotation.
        case .texture0Rotation:
            return toBytes(SIMD4<Float>(1, 0, 0, 1), size: size)
        case .texture0Translation:
            return toBytes(SIMD2<Float>(0, 0), size: size)
        case .textureResolution(let slot):
            if let res = textureResolutions[slot] {
                return toBytes(res, size: size)
            }
            return toBytes(SIMD4<Float>(1, 1, 1, 1), size: size)
        case .audioSpectrum16, .audioSpectrum32, .audioSpectrum64:
            if let spectrum = context.audioSpectrum {
                return audioSpectrumBytes(plan: plan, spectrum: spectrum, size: size)
            }
            return [UInt8](repeating: 0, count: size)
        case .unknownAudioSpectrum:
            if context.audioSpectrum == nil {
                return [UInt8](repeating: 0, count: size)
            }
            return nil
        case .none:
            return nil
        }
    }

    /// Resolves audio spectrum uniform bytes for a given uniform name (legacy path).
    /// Left = Right = mono (v1, matching ref behavior).
    /// Mirrors: Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/CPass.cpp:673-678
    private static func audioSpectrumBytes(
        plan: WEStandardUniformBindingPlan,
        spectrum: WEAudioSpectrumData,
        size: Int
    ) -> [UInt8]? {
        let values: [Float]
        switch plan {
        case .audioSpectrum16:
            values = spectrum.audio16
        case .audioSpectrum32:
            values = spectrum.audio32
        case .audioSpectrum64:
            values = spectrum.audio64
        default:
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: size)
        let bytesToWrite = min(values.count * MemoryLayout<Float>.size, size)
        values.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            let src = UnsafeRawPointer(base)
            bytes.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.withMemoryRebound(to: UInt8.self, capacity: bytesToWrite) { dstPtr in
                    dstPtr.update(from: src.assumingMemoryBound(to: UInt8.self), count: bytesToWrite)
                }
            }
        }
        return bytes
    }

    // MARK: - Constant value resolution

    private static func resolveConstantValue(
        name: String,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata
    ) -> WESceneSettingValue? {
        // Direct name match
        if let v = constantValues[name] { return v }

        // Try material name mapping
        if let descriptor = metadata.uniforms.first(where: { $0.name == name }) {
            if let v = constantValues[descriptor.materialName] { return v }
        }

        return nil
    }

    private static func constantOrDefaultBytes(
        name: String,
        size: Int,
        prepared: WEPreparedUniformConstant?,
        constantValues: [String: WESceneSettingValue],
        metadata: WEShaderMetadataParser.WEShaderMetadata
    ) -> [UInt8]? {
        if WEImmutableUniformBindingPlan.isEnabled, let prepared {
            if let value = prepared.lookup.resolve(in: constantValues) {
                if value == prepared.lookup.baselineValue,
                   let baselineBytes = prepared.baselineBytes {
                    return baselineBytes
                }
                return valueToBytes(value, size: size)
            }
            return prepared.defaultBytes
        }

        if let value = resolveConstantValue(
            name: name,
            constantValues: constantValues,
            metadata: metadata
        ) {
            return valueToBytes(value, size: size)
        }
        if let descriptor = metadata.uniforms.first(where: { $0.name == name }) {
            return defaultToBytes(descriptor.defaultValue, size: size)
        }
        return nil
    }

    // MARK: - Value conversion

    nonisolated private static func valueToBytes(
        _ value: WESceneSettingValue,
        size: Int
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        switch value {
        case .double(let d):
            var f = Float(d)
            withUnsafeBytes(of: &f) { bytes.replaceSubrange(0..<min(4, size), with: $0) }
        case .int(let i):
            var f = Float(i)
            withUnsafeBytes(of: &f) { bytes.replaceSubrange(0..<min(4, size), with: $0) }
        case .string(let s):
            // Workshop shaders use both `"x y"` and `"x, y"` spellings in
            // constantshadervalues. The latter previously turned
            // `"0.0, 1.0"` into only `[1.0]`, binding vec2 bounds as (1, 0)
            // and making silent audio bars render at full height.
            let parts = WESceneSettingValue.parseFloatComponents(s)
            for (i, p) in parts.enumerated() {
                var f = p
                let offset = i * 4
                if offset + 4 <= size {
                    withUnsafeBytes(of: &f) { bytes.replaceSubrange(offset..<offset+4, with: $0) }
                }
            }
        case .object(let obj):
            if let inner = obj["value"] {
                return valueToBytes(inner, size: size)
            }
        default:
            break
        }
        return bytes
    }

    nonisolated private static func defaultToBytes(
        _ def: WEShaderMetadataParser.WEUniformDefault,
        size: Int
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        switch def {
        case .float(let f):
            var v = f
            withUnsafeBytes(of: &v) { bytes.replaceSubrange(0..<min(4, size), with: $0) }
        case .vec2(let x, let y):
            var v = SIMD2<Float>(x, y)
            withUnsafeBytes(of: &v) { bytes.replaceSubrange(0..<min(8, size), with: $0) }
        case .vec3(let x, let y, let z):
            var v = SIMD3<Float>(x, y, z)
            withUnsafeBytes(of: &v) { bytes.replaceSubrange(0..<min(12, size), with: $0) }
        case .vec4(let x, let y, let z, let w):
            var v = SIMD4<Float>(x, y, z, w)
            withUnsafeBytes(of: &v) { bytes.replaceSubrange(0..<min(16, size), with: $0) }
        case .string, .none:
            break
        }
        return bytes
    }

    private static func toBytes<T>(_ value: T, size: Int) -> [UInt8] {
        var v = value
        var bytes = [UInt8](repeating: 0, count: size)
        let copySize = min(MemoryLayout<T>.size, size)
        withUnsafeBytes(of: &v) { src in
            bytes.withUnsafeMutableBufferPointer { dst in
                memcpy(dst.baseAddress!, src.baseAddress!, copySize)
            }
        }
        return bytes
    }

    private static func padOrTruncate(_ bytes: [UInt8], to size: Int) -> [UInt8] {
        if bytes.count == size { return bytes }
        if bytes.count > size { return Array(bytes.prefix(size)) }
        return bytes + [UInt8](repeating: 0, count: size - bytes.count)
    }
}
