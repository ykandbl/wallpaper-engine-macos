//
//  WEUniformBufferLayout.swift
//  Wallpaper Engine for macOS
//
//  Describes the byte layout of a uniform buffer for one shader stage.
//  Built from MTLFunction reflection to discover uniform names, offsets,
//  sizes, and types. Used by WEUniformBufferBuilder to write values at
//  correct positions.
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//
//  Validates: Requirements 2.1, 2.6
//

import Foundation
import Metal

public struct WEUniformBufferLayout: Sendable {

    // MARK: - Entry

    public struct Entry: Sendable {
        public let name: String
        public let offset: Int
        public let size: Int
        public let type: MTLDataType

        public init(name: String, offset: Int, size: Int, type: MTLDataType) {
            self.name = name
            self.offset = offset
            self.size = size
            self.type = type
        }
    }

    // MARK: - Properties

    public let entries: [Entry]
    public let totalSize: Int
    public let bufferIndex: Int

    // MARK: - Init

    public init(entries: [Entry], totalSize: Int, bufferIndex: Int) {
        self.entries = entries
        self.totalSize = totalSize
        self.bufferIndex = bufferIndex
    }

    // MARK: - Factory from MTLFunction reflection

    /// Build layout from MTLRenderPipelineReflection.
    /// Inspects the reflection's vertex/fragment arguments to find the struct buffer at the given index.
    public static func fromReflection(
        reflection: MTLRenderPipelineReflection,
        stage: Stage,
        bufferIndex: Int
    ) -> WEUniformBufferLayout? {
        let arguments: [MTLArgument]
        switch stage {
        case .vertex:
            arguments = reflection.vertexArguments ?? []
        case .fragment:
            arguments = reflection.fragmentArguments ?? []
        }

        // Find the buffer argument at the specified index
        guard let bufferArg = arguments.first(where: {
            $0.type == .buffer && $0.index == bufferIndex
        }) else {
            return nil
        }

        // Get the struct type from the buffer
        guard let structType = bufferArg.bufferStructType else {
            return nil
        }

        // Extract members
        var entries: [Entry] = []
        for member in structType.members {
            let entry = Entry(
                name: member.name,
                offset: member.offset,
                size: Self.sizeForDataType(member.dataType),
                type: member.dataType
            )
            entries.append(entry)
        }

        let totalSize = bufferArg.bufferDataSize
        return WEUniformBufferLayout(
            entries: entries,
            totalSize: totalSize,
            bufferIndex: bufferIndex
        )
    }

    public enum Stage {
        case vertex
        case fragment
    }


    // MARK: - Lookup

    /// Find an entry by name. Returns nil if not found.
    public func entry(named name: String) -> Entry? {
        entries.first { $0.name == name }
    }

    // MARK: - Size helpers

    private static func sizeForDataType(_ type: MTLDataType) -> Int {
        switch type {
        case .float:        return 4
        case .float2:       return 8
        case .float3:       return 12
        case .float4:       return 16
        case .float4x4:     return 64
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
        default:            return 4  // fallback
        }
    }
}
