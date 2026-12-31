//
//  WEPuppetStaticMeshParser.swift
//  Wallpaper Engine for macOS
//
//  Bounds-checked MDLV0017/0021/0023 mesh parser with the matching legacy and
//  current skeleton/animation slices. Invalid rig data is deliberately recoverable:
//  callers still receive the valid bind-pose mesh used by the previous static
//  Puppet compatibility path.
//

import Foundation
import simd

public struct WEPuppetStaticMeshVertex: Equatable, Sendable {
    public let position: SIMD3<Float>
    public let texCoord: SIMD2<Float>
    public let blendIndices: SIMD4<UInt32>
    public let blendWeights: SIMD4<Float>

    public init(
        position: SIMD3<Float>,
        texCoord: SIMD2<Float>,
        blendIndices: SIMD4<UInt32> = .zero,
        blendWeights: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 0)
    ) {
        self.position = position
        self.texCoord = texCoord
        self.blendIndices = blendIndices
        self.blendWeights = blendWeights
    }
}

public struct WEPuppetBone: Equatable, Sendable {
    public let name: String
    public let parent: Int?
    /// Column-major 4x4 local bind matrix, matching the MDLS byte order.
    public let localBindMatrix: [Float]

    public init(name: String, parent: Int?, localBindMatrix: [Float]) {
        self.name = name
        self.parent = parent
        self.localBindMatrix = localBindMatrix
    }
}

public struct WEPuppetAttachment: Equatable, Sendable {
    public let boneIndex: Int
    public let name: String
    /// Column-major 4x4 transform in the anchored bone's local space.
    public let localMatrix: [Float]

    public init(boneIndex: Int, name: String, localMatrix: [Float]) {
        self.boneIndex = boneIndex
        self.name = name
        self.localMatrix = localMatrix
    }
}

public struct WEPuppetBoneFrame: Equatable, Sendable {
    public let position: SIMD3<Float>
    public let angle: SIMD3<Float>
    public let scale: SIMD3<Float>

    public init(
        position: SIMD3<Float>,
        angle: SIMD3<Float>,
        scale: SIMD3<Float>
    ) {
        self.position = position
        self.angle = angle
        self.scale = scale
    }
}

public enum WEPuppetAnimationMode: String, Equatable, Sendable {
    case loop
    case mirror
    case single
}

public struct WEPuppetAnimation: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let mode: WEPuppetAnimationMode
    public let fps: Float
    public let length: Int
    public let framesByBone: [[WEPuppetBoneFrame]]
    // Only the parser can install a complete, finite track for every bone.
    fileprivate(set) var alphaByBone: [[Float]]?
    fileprivate(set) var invalidAlphaTrack = false

    public init(
        id: Int,
        name: String,
        mode: WEPuppetAnimationMode,
        fps: Float,
        length: Int,
        framesByBone: [[WEPuppetBoneFrame]]
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.fps = fps
        self.length = length
        self.framesByBone = framesByBone
    }
}

public struct WEPuppetRig: Equatable, Sendable {
    public let bones: [WEPuppetBone]
    public let attachments: [WEPuppetAttachment]
    public let animations: [WEPuppetAnimation]

    public init(
        bones: [WEPuppetBone],
        attachments: [WEPuppetAttachment] = [],
        animations: [WEPuppetAnimation]
    ) {
        self.bones = bones
        self.attachments = attachments
        self.animations = animations
    }
}

public struct WEPuppetIndexRange: Equatable, Sendable {
    public let boneIndex: UInt32
    public let depthOffset: UInt32
    public let indexStart: Int
    public let indexCount: Int

    public init(
        boneIndex: UInt32,
        depthOffset: UInt32,
        indexStart: Int,
        indexCount: Int
    ) {
        self.boneIndex = boneIndex
        self.depthOffset = depthOffset
        self.indexStart = indexStart
        self.indexCount = indexCount
    }
}

public struct WEPuppetClippingMask: Equatable, Sendable {
    public let id: UInt64
    public let texturePath: String
    public let flags: UInt32
    public let sourceRangeIndices: [Int]
    public let targetRangeIndices: [Int]

    public init(
        id: UInt64,
        texturePath: String,
        flags: UInt32,
        sourceRangeIndices: [Int],
        targetRangeIndices: [Int]
    ) {
        self.id = id
        self.texturePath = texturePath
        self.flags = flags
        self.sourceRangeIndices = sourceRangeIndices
        self.targetRangeIndices = targetRangeIndices
    }
}

public struct WEPuppetStaticMesh: Equatable, Sendable {
    public let vertices: [WEPuppetStaticMeshVertex]
    public let indices: [UInt16]
    public let indexRanges: [WEPuppetIndexRange]
    public let clippingMasks: [WEPuppetClippingMask]
    public let rig: WEPuppetRig?
    /// Present only when mesh parsing succeeded but the optional rig did not.
    public let rigIssue: WEPuppetStaticMeshError?

    public init(
        vertices: [WEPuppetStaticMeshVertex],
        indices: [UInt16],
        indexRanges: [WEPuppetIndexRange] = [],
        clippingMasks: [WEPuppetClippingMask] = [],
        rig: WEPuppetRig? = nil,
        rigIssue: WEPuppetStaticMeshError? = nil
    ) {
        self.vertices = vertices
        self.indices = indices
        self.indexRanges = indexRanges
        self.clippingMasks = clippingMasks
        self.rig = rig
        self.rigIssue = rigIssue
    }
}

public enum WEPuppetStaticMeshError: Error, Equatable, Sendable {
    case truncated
    case unsupportedVersion(String)
    case unsupportedMeshCount(UInt32)
    case missingPrimaryUV
    case invalidVertexData
    case invalidIndexData
    case indexOutOfRange(UInt16)
    case unsupportedSkeletonVersion(String)
    case unsupportedAnimationVersion(String)
    case invalidSkeletonData
    case invalidAnimationData
    case unsupportedAnimationMode(String)
}

public enum WEPuppetStaticMeshParser {
    private static let normal: UInt32 = 0x0000_0002
    private static let tangent: UInt32 = 0x0000_0004
    private static let uv: UInt32 = 0x0000_0008
    private static let uv2: UInt32 = 0x0000_0020
    private static let extra4: UInt32 = 0x0001_0000
    private static let skinBlend: UInt32 = 0x0080_0000
    private static let skinWeight: UInt32 = 0x0100_0000
    private static let noParent = UInt32.max

    public static func parse(_ data: Data) throws -> WEPuppetStaticMesh {
        var cursor = Cursor(data: data)
        let versionBytes = try cursor.readBytes(count: 9)
        let version = String(bytes: versionBytes.prefix(8), encoding: .ascii) ?? ""
        guard ["MDLV0013", "MDLV0016", "MDLV0017", "MDLV0019", "MDLV0021", "MDLV0023"].contains(version),
              let modelVersion = Int(version.dropFirst(4)) else {
            throw WEPuppetStaticMeshError.unsupportedVersion(version)
        }

        let topLevelFlag = try cursor.readUInt32() // top-level vertex layout flag
        _ = try cursor.readUInt32() // always_one
        let meshCount = try cursor.readUInt32()
        guard meshCount == 1 else {
            throw WEPuppetStaticMeshError.unsupportedMeshCount(meshCount)
        }

        _ = try cursor.readCString() // material JSON path
        let flagA = try cursor.readUInt32()
        if flagA == 2 {
            _ = try cursor.readUInt32()
        }
        if modelVersion >= 17 {
            try cursor.skip(count: 6 * MemoryLayout<Float>.size) // MDLV17+ AABB
        }

        let meshFlag = modelVersion >= 16 ? try cursor.readUInt32() : topLevelFlag
        guard meshFlag & (uv | uv2) != 0 else {
            throw WEPuppetStaticMeshError.missingPrimaryUV
        }

        let stride = try vertexStride(for: meshFlag)
        let vertexByteCount = Int(try cursor.readUInt32())
        guard vertexByteCount > 0,
              vertexByteCount % stride == 0 else {
            throw WEPuppetStaticMeshError.invalidVertexData
        }
        let vertexCount = vertexByteCount / stride
        guard vertexCount > 0, vertexCount <= Int(UInt16.max) else {
            throw WEPuppetStaticMeshError.invalidVertexData
        }

        var vertices: [WEPuppetStaticMeshVertex] = []
        vertices.reserveCapacity(vertexCount)
        for _ in 0..<vertexCount {
            let position = SIMD3<Float>(
                try cursor.readFloat(),
                try cursor.readFloat(),
                try cursor.readFloat()
            )
            if meshFlag & normal != 0 { try cursor.skip(count: 12) }
            if meshFlag & tangent != 0 { try cursor.skip(count: 16) }
            if meshFlag & extra4 != 0 { try cursor.skip(count: 4) }

            var blendIndices = SIMD4<UInt32>.zero
            if meshFlag & skinBlend != 0 {
                blendIndices = SIMD4<UInt32>(
                    try cursor.readUInt32(), try cursor.readUInt32(),
                    try cursor.readUInt32(), try cursor.readUInt32()
                )
            }

            var blendWeights = SIMD4<Float>(1, 0, 0, 0)
            if meshFlag & skinWeight != 0 {
                blendWeights = SIMD4<Float>(
                    try cursor.readFloat(), try cursor.readFloat(),
                    try cursor.readFloat(), try cursor.readFloat()
                )
            }

            let texCoord = SIMD2<Float>(try cursor.readFloat(), try cursor.readFloat())
            if meshFlag & uv2 != 0 { try cursor.skip(count: 8) }
            vertices.append(.init(
                position: position,
                texCoord: texCoord,
                blendIndices: blendIndices,
                blendWeights: blendWeights
            ))
        }

        let indexByteCount = Int(try cursor.readUInt32())
        guard indexByteCount > 0, indexByteCount % 6 == 0 else {
            throw WEPuppetStaticMeshError.invalidIndexData
        }
        let indexCount = indexByteCount / MemoryLayout<UInt16>.size
        var indices: [UInt16] = []
        indices.reserveCapacity(indexCount)
        for _ in 0..<indexCount {
            let index = try cursor.readUInt16()
            guard Int(index) < vertexCount else {
                throw WEPuppetStaticMeshError.indexOutOfRange(index)
            }
            indices.append(index)
        }

        guard cursor.remaining > 0 else {
            return WEPuppetStaticMesh(vertices: vertices, indices: indices)
        }

        // Static unrigged models (e.g. MDLV0019) may terminate with a single
        // zero extension byte and no MDLS section.
        if cursor.remaining <= 2,
           cursor.findHeaderOffset(prefix: "MDLS") == nil,
           cursor.data[cursor.offset..<cursor.data.count].allSatisfy({ $0 == 0 }) {
            return WEPuppetStaticMesh(vertices: vertices, indices: indices)
        }

        let extensions = parseMeshExtensionsIfPresent(
            cursor: cursor,
            indexCount: indices.count
        )

        do {
            let rig = try parseRig(cursor: &cursor)
            try validateSkinning(vertices: vertices, boneCount: rig.bones.count)
            return WEPuppetStaticMesh(
                vertices: vertices,
                indices: indices,
                indexRanges: extensions.indexRanges,
                clippingMasks: extensions.clippingMasks,
                rig: rig
            )
        } catch let issue as WEPuppetStaticMeshError {
            return WEPuppetStaticMesh(
                vertices: vertices,
                indices: indices,
                indexRanges: extensions.indexRanges,
                clippingMasks: extensions.clippingMasks,
                rigIssue: issue
            )
        } catch {
            return WEPuppetStaticMesh(
                vertices: vertices,
                indices: indices,
                indexRanges: extensions.indexRanges,
                clippingMasks: extensions.clippingMasks,
                rigIssue: .invalidAnimationData
            )
        }
    }

    private static func parseMeshExtensionsIfPresent(
        cursor: Cursor,
        indexCount: Int
    ) -> (indexRanges: [WEPuppetIndexRange], clippingMasks: [WEPuppetClippingMask]) {
        let endOffset = cursor.findHeaderOffset(prefix: "MDLS") ?? cursor.data.count
        guard endOffset > cursor.offset else { return ([], []) }

        var extensionCursor = Cursor(
            data: cursor.data.subdata(in: cursor.offset..<endOffset)
        )
        do {
            let hasAuxiliaryVertexData = try extensionCursor.readUInt8()
            guard hasAuxiliaryVertexData <= 1 else {
                throw WEPuppetStaticMeshError.invalidVertexData
            }
            if hasAuxiliaryVertexData == 1 {
                _ = try extensionCursor.readUInt32() // auxiliary vertex layout
                let byteCount = Int(try extensionCursor.readUInt32())
                guard byteCount >= 0 else {
                    throw WEPuppetStaticMeshError.invalidVertexData
                }
                try extensionCursor.skip(count: byteCount)
            }

            let hasIndexRanges = try extensionCursor.readUInt8()
            guard hasIndexRanges <= 1 else {
                throw WEPuppetStaticMeshError.invalidIndexData
            }
            var indexRanges: [WEPuppetIndexRange] = []
            if hasIndexRanges == 1 {
                let byteCount = Int(try extensionCursor.readUInt32())
                guard byteCount > 0,
                      byteCount % 16 == 0,
                      byteCount / 16 <= 1_000_000 else {
                    throw WEPuppetStaticMeshError.invalidIndexData
                }
                indexRanges.reserveCapacity(byteCount / 16)
                for _ in 0..<(byteCount / 16) {
                    let boneIndex = try extensionCursor.readUInt32()
                    let depthOffset = try extensionCursor.readUInt32()
                    let indexStart = Int(try extensionCursor.readUInt32())
                    let rangeIndexCount = Int(try extensionCursor.readUInt32())
                    guard indexStart >= 0,
                          rangeIndexCount > 0,
                          rangeIndexCount % 3 == 0,
                          indexStart <= indexCount,
                          rangeIndexCount <= indexCount - indexStart else {
                        throw WEPuppetStaticMeshError.invalidIndexData
                    }
                    indexRanges.append(.init(
                        boneIndex: boneIndex,
                        depthOffset: depthOffset,
                        indexStart: indexStart,
                        indexCount: rangeIndexCount
                    ))
                }
            }

            let maskCount = Int(try extensionCursor.readUInt32())
            guard maskCount >= 0, maskCount <= 4_096 else {
                throw WEPuppetStaticMeshError.invalidIndexData
            }
            var clippingMasks: [WEPuppetClippingMask] = []
            clippingMasks.reserveCapacity(maskCount)
            for _ in 0..<maskCount {
                let id = try extensionCursor.readUInt64()
                let texturePath = try extensionCursor.readCString()
                let flags = try extensionCursor.readUInt32()
                let sourceRangeIndices = try readRangeIndices(
                    cursor: &extensionCursor,
                    rangeCount: indexRanges.count
                )
                let targetRangeIndices = try readRangeIndices(
                    cursor: &extensionCursor,
                    rangeCount: indexRanges.count
                )
                guard !texturePath.isEmpty,
                      !sourceRangeIndices.isEmpty,
                      !targetRangeIndices.isEmpty else {
                    throw WEPuppetStaticMeshError.invalidIndexData
                }
                clippingMasks.append(.init(
                    id: id,
                    texturePath: texturePath,
                    flags: flags,
                    sourceRangeIndices: sourceRangeIndices,
                    targetRangeIndices: targetRangeIndices
                ))
            }
            return (indexRanges, clippingMasks)
        } catch {
            // Mesh extensions are optional. Malformed or unsupported metadata must
            // not discard a valid Puppet bind-pose mesh or its following rig.
            return ([], [])
        }
    }

    private static func readRangeIndices(
        cursor: inout Cursor,
        rangeCount: Int
    ) throws -> [Int] {
        let count = Int(try cursor.readUInt32())
        guard count >= 0, count <= rangeCount else {
            throw WEPuppetStaticMeshError.invalidIndexData
        }
        var result: [Int] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            let index = Int(try cursor.readUInt32())
            guard index >= 0, index < rangeCount else {
                throw WEPuppetStaticMeshError.invalidIndexData
            }
            result.append(index)
        }
        return result
    }

    private static func parseRig(cursor: inout Cursor) throws -> WEPuppetRig {
        guard let skeletonOffset = cursor.findHeaderOffset(prefix: "MDLS") else {
            let nextHeader = cursor.findHeader(prefix: "MDLS") ?? "missing"
            throw WEPuppetStaticMeshError.unsupportedSkeletonVersion(nextHeader)
        }
        try cursor.seek(to: skeletonOffset)
        let skeletonHeader = try cursor.readHeader()
        guard ["MDLS0001", "MDLS0002", "MDLS0003", "MDLS0004"].contains(skeletonHeader),
              let skeletonVersion = Int(skeletonHeader.dropFirst(4)) else {
            throw WEPuppetStaticMeshError.unsupportedSkeletonVersion(skeletonHeader)
        }

        let skeletonEnd = Int(try cursor.readUInt32())
        let boneCount = Int(try cursor.readUInt16())
        _ = try cursor.readUInt16()
        guard boneCount > 0, boneCount <= 1_024 else {
            throw WEPuppetStaticMeshError.invalidSkeletonData
        }

        var bones: [WEPuppetBone] = []
        bones.reserveCapacity(boneCount)
        for index in 0..<boneCount {
            let name = try cursor.readCString()
            _ = try cursor.readUInt32()
            let rawParent = try cursor.readUInt32()
            let parent: Int?
            if rawParent == noParent {
                parent = nil
            } else {
                guard rawParent < UInt32(index) else {
                    throw WEPuppetStaticMeshError.invalidSkeletonData
                }
                parent = Int(rawParent)
            }

            guard try cursor.readUInt32() == 64 else {
                throw WEPuppetStaticMeshError.invalidSkeletonData
            }
            var localBind: [Float] = []
            localBind.reserveCapacity(16)
            for _ in 0..<16 {
                let value = try cursor.readFloat()
                guard value.isFinite else {
                    throw WEPuppetStaticMeshError.invalidSkeletonData
                }
                localBind.append(value)
            }
            _ = try cursor.readCString() // simulation JSON
            bones.append(.init(
                name: name,
                parent: parent,
                localBindMatrix: localBind
            ))
        }

        // MDLS0002+ extension fields, mirrored from WPMdlParser.cpp.
        if skeletonVersion >= 2 {
            _ = try cursor.readUInt16()
            if try cursor.readUInt8() != 0 {
                try cursor.skip(count: boneCount * 16 * MemoryLayout<Float>.size)
            }
            let unknownRecordCount = Int(try cursor.readUInt32())
            guard unknownRecordCount <= 1_000_000 else {
                throw WEPuppetStaticMeshError.invalidSkeletonData
            }
            try cursor.skip(count: unknownRecordCount * 3 * MemoryLayout<UInt32>.size)
            _ = try cursor.readUInt32()
            if try cursor.readUInt8() != 0 {
                try cursor.skip(count: boneCount * (3 + 16) * MemoryLayout<Float>.size)
            }
            if try cursor.readUInt8() != 0 {
                try cursor.skip(count: boneCount * MemoryLayout<UInt32>.size)
            }
        }

        guard let animationOffset = cursor.findHeaderOffset(prefix: "MDLA") else {
            // A static parent can end with MDLS + MDAT and no clips.
            // MDLS ends at the next section, not necessarily at EOF. Only
            // accept a complete terminal section (plus optional NUL padding).
            let end = cursor.data.count
            guard skeletonEnd >= cursor.offset, skeletonEnd <= end else {
                throw WEPuppetStaticMeshError.unsupportedAnimationVersion("missing")
            }
            if skeletonEnd == end || (skeletonEnd == end - 1 && cursor.data[skeletonEnd] == 0) {
                return WEPuppetRig(bones: bones, attachments: [], animations: [])
            }
            try cursor.seek(to: skeletonEnd)
            guard cursor.findHeaderOffset(prefix: "MDAT") == skeletonEnd else {
                throw WEPuppetStaticMeshError.unsupportedAnimationVersion("missing")
            }
            let attachments = try parseAttachments(
                cursor: cursor, animationOffset: end, boneCount: boneCount,
                requireTerminalSection: true
            )
            return WEPuppetRig(bones: bones, attachments: attachments, animations: [])
        }
        let attachments = (try? parseAttachments(
            cursor: cursor,
            animationOffset: animationOffset,
            boneCount: boneCount
        )) ?? []
        try cursor.seek(to: animationOffset)
        let animationHeader = try cursor.readHeader()
        guard ["MDLA0001", "MDLA0003", "MDLA0004", "MDLA0005", "MDLA0006"].contains(animationHeader),
              let animationVersion = Int(animationHeader.dropFirst(4)) else {
            throw WEPuppetStaticMeshError.unsupportedAnimationVersion(animationHeader)
        }

        _ = try cursor.readUInt32() // animation section end offset/size
        let animationCount = Int(try cursor.readUInt32())
        guard animationCount > 0, animationCount <= 1_024 else {
            throw WEPuppetStaticMeshError.invalidAnimationData
        }

        var animations: [WEPuppetAnimation] = []
        var animationIDs = Set<Int>()
        animations.reserveCapacity(animationCount)
        for clip in 0..<animationCount {
            // MDLA3+ writers may put a byte-padded trailer between tracks.
            // Only realign a run of zeros when a complete clip header follows;
            // don't truncate aligned IDs such as 256 to their high byte.
            if clip > 0, animationVersion >= 3 {
                cursor.skipAnimationPadding(boneCount: boneCount)
            }
            var animationID: Int32 = 0
            var zeroPaddingWords = 0
            while animationID == 0 {
                animationID = try cursor.readInt32()
                zeroPaddingWords += 1
                guard zeroPaddingWords <= 1_024 else {
                    throw WEPuppetStaticMeshError.invalidAnimationData
                }
            }
            guard animationID > 0 else {
                throw WEPuppetStaticMeshError.invalidAnimationData
            }

            _ = try cursor.readUInt32()
            var name = try cursor.readCString()
            if name.isEmpty { name = try cursor.readCString() }
            let modeString = try cursor.readCString()
            guard let mode = WEPuppetAnimationMode(rawValue: modeString.isEmpty ? "loop" : modeString) else {
                throw WEPuppetStaticMeshError.unsupportedAnimationMode(modeString)
            }
            let fps = try cursor.readFloat()
            let length = Int(try cursor.readInt32())
            _ = try cursor.readUInt32()
            guard fps.isFinite, fps > 0, length > 0, length <= 1_000_000 else {
                throw WEPuppetStaticMeshError.invalidAnimationData
            }

            let animatedBoneCount = Int(try cursor.readUInt32())
            guard animatedBoneCount == boneCount else {
                throw WEPuppetStaticMeshError.invalidAnimationData
            }
            var framesByBone: [[WEPuppetBoneFrame]] = []
            framesByBone.reserveCapacity(animatedBoneCount)
            for _ in 0..<animatedBoneCount {
                _ = try cursor.readInt32() // reference parser uses array order
                let frameByteCount = Int(try cursor.readUInt32())
                guard frameByteCount > 0, frameByteCount % 36 == 0 else {
                    throw WEPuppetStaticMeshError.invalidAnimationData
                }
                let frameCount = frameByteCount / 36
                guard frameCount >= length, frameCount <= 1_000_000 else {
                    throw WEPuppetStaticMeshError.invalidAnimationData
                }
                var frames: [WEPuppetBoneFrame] = []
                frames.reserveCapacity(frameCount)
                for _ in 0..<frameCount {
                    let position = try cursor.readVec3()
                    let angle = try cursor.readVec3()
                    let scale = try cursor.readVec3()
                    guard position.allFinite, angle.allFinite, scale.allFinite else {
                        throw WEPuppetStaticMeshError.invalidAnimationData
                    }
                    frames.append(.init(position: position, angle: angle, scale: scale))
                }
                framesByBone.append(frames)
            }

            // Optional metadata records after every animation.
            let metadataCount = Int(try cursor.readUInt32())
            guard metadataCount <= 1_000_000 else {
                throw WEPuppetStaticMeshError.invalidAnimationData
            }
            for _ in 0..<metadataCount {
                _ = try cursor.readFloat()
                _ = try cursor.readCString()
            }

            guard animationIDs.insert(Int(animationID)).inserted else {
                throw WEPuppetStaticMeshError.invalidAnimationData
            }
            var animation = WEPuppetAnimation(
                id: Int(animationID),
                name: name,
                mode: mode,
                fps: fps,
                length: length,
                framesByBone: framesByBone
            )
            // A following clip ID may itself start with 0x00 or 0x01.
            // Commit the lookahead only after validating the entire block.
            if animationVersion >= 3, cursor.remaining > 0, cursor.data[cursor.offset] == 1 {
                var probe = cursor
                if let tracks = try? probe.readBoneAlpha(count: boneCount, length: length) {
                    cursor = probe
                    if tracks.contains(where: { $0.contains(where: { !$0.isFinite }) }) {
                        animation.invalidAlphaTrack = true
                    } else if tracks.contains(where: { $0.contains(where: { $0 != 1 }) }) {
                        animation.alphaByBone = tracks
                    }
                } else if clip == animationCount - 1 {
                    animation.invalidAlphaTrack = true
                }
            }
            animations.append(animation)
        }

        return WEPuppetRig(
            bones: bones,
            attachments: attachments,
            animations: animations
        )
    }

    private static func parseAttachments(
        cursor: Cursor,
        animationOffset: Int,
        boneCount: Int,
        requireTerminalSection: Bool = false
    ) throws -> [WEPuppetAttachment] {
        guard let attachmentOffset = cursor.findHeaderOffset(prefix: "MDAT"),
              attachmentOffset < animationOffset else {
            return []
        }

        var attachmentCursor = cursor
        try attachmentCursor.seek(to: attachmentOffset)
        guard try attachmentCursor.readHeader() == "MDAT0001" else {
            if requireTerminalSection { throw WEPuppetStaticMeshError.invalidSkeletonData }
            return []
        }
        let sectionEnd = Int(try attachmentCursor.readUInt32())
        let attachmentCount = Int(try attachmentCursor.readUInt16())
        guard attachmentCount <= 4_096 else {
            throw WEPuppetStaticMeshError.invalidSkeletonData
        }

        var attachments: [WEPuppetAttachment] = []
        attachments.reserveCapacity(attachmentCount)
        for _ in 0..<attachmentCount {
            let boneIndex = Int(try attachmentCursor.readUInt16())
            guard boneIndex < boneCount else {
                throw WEPuppetStaticMeshError.invalidSkeletonData
            }
            let name = try attachmentCursor.readCString()
            var localMatrix: [Float] = []
            localMatrix.reserveCapacity(16)
            for _ in 0..<16 {
                let value = try attachmentCursor.readFloat()
                guard value.isFinite else {
                    throw WEPuppetStaticMeshError.invalidSkeletonData
                }
                localMatrix.append(value)
            }
            attachments.append(.init(
                boneIndex: boneIndex,
                name: name,
                localMatrix: localMatrix
            ))
        }
        if requireTerminalSection {
            let end = cursor.data.count
            guard sectionEnd == attachmentCursor.offset,
                  sectionEnd == end || (sectionEnd == end - 1 && cursor.data[sectionEnd] == 0) else {
                throw WEPuppetStaticMeshError.invalidSkeletonData
            }
        }
        return attachments
    }

    private static func validateSkinning(
        vertices: [WEPuppetStaticMeshVertex],
        boneCount: Int
    ) throws {
        guard boneCount > 0 else {
            throw WEPuppetStaticMeshError.invalidSkeletonData
        }
        for vertex in vertices {
            for lane in 0..<4 {
                let weight = vertex.blendWeights[lane]
                guard weight.isFinite, weight >= 0 else {
                    throw WEPuppetStaticMeshError.invalidVertexData
                }
                if weight > 0, vertex.blendIndices[lane] >= UInt32(boneCount) {
                    throw WEPuppetStaticMeshError.invalidSkeletonData
                }
            }
        }
    }

    private static func vertexStride(for flag: UInt32) throws -> Int {
        var stride = 12
        if flag & normal != 0 { stride += 12 }
        if flag & tangent != 0 { stride += 16 }
        if flag & extra4 != 0 { stride += 4 }
        if flag & skinBlend != 0 { stride += 16 }
        if flag & skinWeight != 0 { stride += 16 }
        if flag & (uv | uv2) != 0 { stride += 8 }
        if flag & uv2 != 0 { stride += 8 }
        guard stride >= 20 else { throw WEPuppetStaticMeshError.invalidVertexData }
        return stride
    }

    private struct Cursor {
        let data: Data
        var offset = 0

        var remaining: Int { data.count - offset }

        mutating func readBytes(count: Int) throws -> Data {
            guard count >= 0, offset <= data.count - count else {
                throw WEPuppetStaticMeshError.truncated
            }
            defer { offset += count }
            return data.subdata(in: offset..<(offset + count))
        }

        mutating func skip(count: Int) throws {
            _ = try readBytes(count: count)
        }

        mutating func seek(to newOffset: Int) throws {
            guard newOffset >= 0, newOffset <= data.count else {
                throw WEPuppetStaticMeshError.truncated
            }
            offset = newOffset
        }

        func find(_ sequence: Data) -> Int? {
            guard !sequence.isEmpty, offset <= data.count - sequence.count else { return nil }
            return data.range(of: sequence, options: [], in: offset..<data.count)?.lowerBound
        }

        func findHeader(prefix: String) -> String? {
            guard let range = data.range(
                of: Data(prefix.utf8),
                options: [],
                in: offset..<data.count
            ), range.lowerBound <= data.count - 8 else { return nil }
            return String(data: data.subdata(in: range.lowerBound..<(range.lowerBound + 8)), encoding: .ascii)
        }

        func findHeaderOffset(prefix: String) -> Int? {
            data.range(
                of: Data(prefix.utf8),
                options: [],
                in: offset..<data.count
            )?.lowerBound
        }

        mutating func readHeader() throws -> String {
            let bytes = try readBytes(count: 9)
            return String(bytes: bytes.prefix(8), encoding: .ascii) ?? ""
        }

        mutating func readUInt8() throws -> UInt8 {
            guard offset < data.count else { throw WEPuppetStaticMeshError.truncated }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func readUInt16() throws -> UInt16 {
            guard offset <= data.count - 2 else { throw WEPuppetStaticMeshError.truncated }
            let b0 = UInt16(data[offset])
            let b1 = UInt16(data[offset + 1])
            offset += 2
            return b0 | (b1 << 8)
        }

        mutating func readUInt32() throws -> UInt32 {
            guard offset <= data.count - 4 else { throw WEPuppetStaticMeshError.truncated }
            let b0 = UInt32(data[offset])
            let b1 = UInt32(data[offset + 1])
            let b2 = UInt32(data[offset + 2])
            let b3 = UInt32(data[offset + 3])
            offset += 4
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }

        mutating func readUInt64() throws -> UInt64 {
            let low = UInt64(try readUInt32())
            let high = UInt64(try readUInt32())
            return low | (high << 32)
        }

        mutating func readInt32() throws -> Int32 {
            Int32(bitPattern: try readUInt32())
        }

        mutating func readFloat() throws -> Float {
            Float(bitPattern: try readUInt32())
        }

        mutating func readVec3() throws -> SIMD3<Float> {
            SIMD3<Float>(try readFloat(), try readFloat(), try readFloat())
        }

        mutating func readBoneAlpha(count: Int, length: Int) throws -> [[Float]] {
            _ = try readUInt8() // optional block marker
            var tracks: [[Float]] = []
            for index in 0..<count {
                // Writers either number bones in order or write zero for every record.
                let tag = try readInt32()
                let bytes = Int(try readUInt32())
                guard (tag == 0 || tag == Int32(index)),
                      bytes.isMultiple(of: 4), bytes / 4 >= length,
                      bytes <= 4_000_000, bytes <= remaining else {
                    throw WEPuppetStaticMeshError.invalidAnimationData
                }
                var values: [Float] = []
                values.reserveCapacity(length)
                for _ in 0..<length { values.append(try readFloat()) }
                // Some exporters duplicate the first key after the loop.
                try skip(count: bytes - length * 4)
                tracks.append(values)
            }
            return tracks
        }

        mutating func skipAnimationPadding(boneCount: Int) {
            let start = offset
            var first = start
            while first < data.count, first - start < 4096, data[first] == 0 { first += 1 }
            let aligned = first - (first - start) % 4
            guard aligned != first, first - start >= 4 else { return }
            func header(at index: Int) -> Bool {
                var probe = self
                probe.offset = index
                guard let id = try? probe.readInt32(), id > 0,
                      (try? probe.readUInt32()) == 0,
                      let name = try? probe.readCString(), !name.isEmpty,
                      let mode = try? probe.readCString(), WEPuppetAnimationMode(rawValue: mode) != nil,
                      let fps = try? probe.readFloat(), fps.isFinite, fps > 0,
                      let count = try? probe.readInt32(), count > 0,
                      (try? probe.readUInt32()) != nil,
                      (try? probe.readUInt32()) == UInt32(boneCount) else { return false }
                return true
            }
            if !header(at: aligned), header(at: first) { offset = first }
        }

        mutating func readCString() throws -> String {
            let start = offset
            while offset < data.count, data[offset] != 0 {
                offset += 1
            }
            guard offset < data.count else { throw WEPuppetStaticMeshError.truncated }
            let value = String(data: data.subdata(in: start..<offset), encoding: .utf8) ?? ""
            offset += 1
            return value
        }
    }
}

public enum WEPuppetAnimationRuntimeError: Error, Equatable, Sendable {
    case missingRig
    case missingLayers
    case unsupportedLayerFeatures
    case missingAnimation(Int)
    case unsupportedMode(WEPuppetAnimationMode)
    case invalidBindMatrix
    case invalidBlendIndex(UInt32)
}

public enum WEPuppetAttachmentPose {
    /// Computes bind-pose attachment translations in Puppet model space.
    /// Wallpaper Engine adds this translation to the attached child's local
    /// origin before normal parent scene-node composition.
    public static func bindTranslations(
        for rig: WEPuppetRig
    ) -> [String: SIMD3<Float>] {
        var combined: [simd_float4x4] = []
        combined.reserveCapacity(rig.bones.count)
        for bone in rig.bones {
            guard let local = matrix(fromColumnMajorValues: bone.localBindMatrix) else {
                return [:]
            }
            combined.append(bone.parent.map { combined[$0] * local } ?? local)
        }
        return translations(
            attachments: rig.attachments,
            combinedBoneMatrices: combined
        )
    }

    static func translations(
        attachments: [WEPuppetAttachment],
        combinedBoneMatrices: [simd_float4x4]
    ) -> [String: SIMD3<Float>] {
        var result: [String: SIMD3<Float>] = [:]
        result.reserveCapacity(attachments.count)
        for attachment in attachments where result[attachment.name] == nil {
            guard !attachment.name.isEmpty,
                  let transform = transform(attachment, in: combinedBoneMatrices) else { continue }
            let translation = SIMD3<Float>(
                transform.columns.3.x,
                transform.columns.3.y,
                transform.columns.3.z
            )
            guard translation.allFinite else { continue }
            result[attachment.name] = translation
        }
        return result
    }

    static func transform(
        _ attachment: WEPuppetAttachment, in bones: [simd_float4x4]
    ) -> simd_float4x4? {
        guard bones.indices.contains(attachment.boneIndex),
              let local = matrix(fromColumnMajorValues: attachment.localMatrix) else { return nil }
        return bones[attachment.boneIndex] * local
    }

    private static func matrix(
        fromColumnMajorValues values: [Float]
    ) -> simd_float4x4? {
        guard values.count == 16, values.allSatisfy(\.isFinite) else {
            return nil
        }
        return simd_float4x4(columns: (
            SIMD4<Float>(values[0], values[1], values[2], values[3]),
            SIMD4<Float>(values[4], values[5], values[6], values[7]),
            SIMD4<Float>(values[8], values[9], values[10], values[11]),
            SIMD4<Float>(values[12], values[13], values[14], values[15])
        ))
    }
}

/// Pure CPU mirror of the KDE/WPPuppet bind, interpolation, blend, and skinning
/// semantics. Metal ownership stays outside this type so the runtime remains
/// deterministic and directly testable by the SPM harness.
public final class WEPuppetAnimator {
    private struct LayerState {
        let authoring: WEPuppetAnimationLayer
        var time: Double
        var scriptRate: Float?
        var pendingFrame: Float?
        var paused = false
        var finished = false
    }

    private struct ActiveLayer {
        let index: Int
        let animation: WEPuppetAnimation
        let rawBlend: Float
        let preparedBlend: Float
        let interpolation: (a: Int, b: Int, t: Float)
    }

    private let vertices: [WEPuppetStaticMeshVertex]
    private let rig: WEPuppetRig
    private let animationsByID: [Int: WEPuppetAnimation]
    private let inverseBindMatrices: [simd_float4x4]
    private let localBindMatrices: [simd_float4x4]
    private var layers: [LayerState]
    private var currentCombinedBoneMatrices: [simd_float4x4]
    public private(set) var deformedPositions: [SIMD3<Float>]

    // SceneScript local bone angles are radians, not the degrees used by layer.angles.
    private var localAngles: [SIMD3<Float>?]
    private var localOrigins: [SIMD3<Float>?]
    private var scriptBlends: [Float?]
    private struct Pose {
        var translation: SIMD3<Float>
        var rotation: simd_quatf
        var scale: SIMD3<Float>
    }
    private var sampledPose: [Pose] = []
    private var poseReady = false
    var layerCount: Int { layers.count }
    var layerNames: [String] { layers.map { $0.authoring.name ?? "" } }

    enum Playback { case play, pause, stop }
    func controlLayer(_ index: Int, _ command: Playback) {
        guard layers.indices.contains(index) else { return }
        switch command {
        case .stop:
            layers[index].pendingFrame = nil
            layers[index].time = 0
            layers[index].finished = false
            layers[index].paused = true
        case .pause:
            layers[index].paused = true
        case .play:
            if layers[index].finished { layers[index].time = 0 }
            layers[index].finished = false
            layers[index].paused = false
        }
    }

    func layerRate(_ index: Int, overrides: [String: WESceneSettingValue] = [:]) -> Float {
        layers[index].scriptRate ?? layers[index].authoring.resolvedRate(overrides: overrides)
    }

    func setLayerRate(_ index: Int, _ rate: Float) {
        guard layers.indices.contains(index), rate.isFinite else { return }
        layers[index].scriptRate = rate
    }

    func seekLayer(_ index: Int, frame: Float) {
        guard layers.indices.contains(index), frame.isFinite else { return }
        layers[index].pendingFrame = frame
    }

    func layerBlend(_ index: Int, overrides: [String: WESceneSettingValue] = [:]) -> Float {
        scriptBlends[index] ?? layers[index].authoring.resolvedBlend(overrides: overrides)
    }
    func setLayerBlend(_ index: Int, _ value: Float) {
        guard scriptBlends.indices.contains(index), value.isFinite else { return }
        scriptBlends[index] = min(1, max(0, value))
    }
    func setLocalBoneOrigin(_ index: Int, _ value: SIMD3<Float>) {
        guard localOrigins.indices.contains(index), value.x.isFinite, value.y.isFinite,
              value.z.isFinite, localOrigins[index] != value else { return }
        localOrigins[index] = value
        needsPoseUpdate = true
    }

    // Sample once, before update(). Read/modify/write scripts must start from
    // the current clip pose, not last frame's procedurally modified transform.
    func prepareScriptPose(deltaTime: TimeInterval, overrides: [String: WESceneSettingValue]) {
        guard acceptsScriptAngles, !layers.isEmpty else { return }
        samplePose(deltaTime: deltaTime, overrides: overrides)
        for i in localAngles.indices {
            localAngles[i] = nil
            localOrigins[i] = nil
        }
        poseReady = true
    }
    func localPose(_ i: Int) -> (angles: SIMD3<Float>, origin: SIMD3<Float>) {
        let m = sampledPose.isEmpty ? localBindMatrices[i] : simd_float4x4(sampledPose[i].rotation)
        let base = sampledPose.isEmpty
            ? SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) : sampledPose[i].translation
        func axis(_ v: SIMD4<Float>, _ fallback: SIMD3<Float>) -> SIMD3<Float> {
            let p = SIMD3(v.x, v.y, v.z)
            return simd_length_squared(p) > 1e-12 ? simd_normalize(p) : fallback
        }
        let x = axis(m.columns.0, SIMD3(1,0,0))
        let y = axis(m.columns.1, SIMD3(0,1,0))
        let z = axis(m.columns.2, SIMD3(0,0,1))
        let euler = SIMD3(atan2(y.z, z.z), asin(min(1, max(-1, -x.z))), atan2(x.y, x.x))
        return (localAngles[i] ?? euler, localOrigins[i] ?? base)
    }
    private var needsPoseUpdate = false
    private(set) var skinMatrices: [simd_float4x4]
    // std140 float arrays use a 16-byte stride. Empty for ordinary rigs.
    private(set) var skinAlpha: [SIMD4<Float>]
    let hasInvalidAlphaTrack: Bool
    var boneNames: [String] { rig.bones.map(\.name) }
    var needsAdvance: Bool { !layers.isEmpty || needsPoseUpdate }
    var acceptsScriptAngles: Bool { !localAngles.isEmpty }

    func setLocalBoneAngles(_ index: Int, _ value: SIMD3<Float>) {
        guard localAngles.indices.contains(index), value.x.isFinite, value.y.isFinite,
              value.z.isFinite, localAngles[index] != value else { return }
        localAngles[index] = value
        needsPoseUpdate = true
    }

    public init(mesh: WEPuppetStaticMesh, layers: [WEPuppetAnimationLayer],
                scriptDriven: Bool = false) throws {
        guard let rig = mesh.rig else {
            throw WEPuppetAnimationRuntimeError.missingRig
        }
        guard scriptDriven || !layers.isEmpty else {
            throw WEPuppetAnimationRuntimeError.missingLayers
        }
        guard layers.allSatisfy({ !$0.blendIn && !$0.blendOut }) else {
            throw WEPuppetAnimationRuntimeError.unsupportedLayerFeatures
        }

        var animationsByID: [Int: WEPuppetAnimation] = [:]
        for animation in rig.animations {
            animationsByID[animation.id] = animation
        }
        for layer in layers {
            guard let animationID = layer.resolvedAnimationID(),
                  let animation = animationsByID[animationID] else {
                throw WEPuppetAnimationRuntimeError.missingAnimation(
                    layer.resolvedAnimationID() ?? 0
                )
            }
            guard animation.mode != .mirror else {
                throw WEPuppetAnimationRuntimeError.unsupportedMode(animation.mode)
            }
        }

        // Additive clips accumulate deltas relative to each joint’s bind rotation,
        // even when no SceneScript accesses the skeleton.
        let keepBind = layers.isEmpty || scriptDriven || layers.contains(where: \.additive)
        var localBind: [simd_float4x4] = []
        var combinedBind: [simd_float4x4] = []
        var inverseBind: [simd_float4x4] = []
        combinedBind.reserveCapacity(rig.bones.count)
        inverseBind.reserveCapacity(rig.bones.count)
        for bone in rig.bones {
            guard let local = Self.matrix(fromColumnMajorValues: bone.localBindMatrix) else {
                throw WEPuppetAnimationRuntimeError.invalidBindMatrix
            }
            let combined = bone.parent.map { combinedBind[$0] * local } ?? local
            let inverse = simd_inverse(combined)
            guard Self.isFinite(combined), Self.isFinite(inverse) else {
                throw WEPuppetAnimationRuntimeError.invalidBindMatrix
            }
            if keepBind { localBind.append(local) }
            combinedBind.append(combined)
            inverseBind.append(inverse)
        }

        for vertex in mesh.vertices {
            for lane in 0..<4 where vertex.blendWeights[lane] > 0 {
                let index = vertex.blendIndices[lane]
                guard index < UInt32(rig.bones.count) else {
                    throw WEPuppetAnimationRuntimeError.invalidBlendIndex(index)
                }
            }
        }

        self.vertices = mesh.vertices
        self.rig = rig
        self.animationsByID = animationsByID
        self.inverseBindMatrices = inverseBind
        self.layers = layers.map { LayerState(authoring: $0, time: 0) }
        self.localBindMatrices = localBind
        self.localOrigins = scriptDriven ? Array(repeating: nil, count: rig.bones.count) : []
        self.scriptBlends = Array(repeating: nil, count: layers.count)
        self.localAngles = scriptDriven ? Array(repeating: nil, count: rig.bones.count) : []
        self.skinMatrices = Array(repeating: matrix_identity_float4x4, count: rig.bones.count)
        // A user property can switch clips after the material has been compiled.
        let selectable = layers.contains { $0.animation.userPropertyReference != nil }
            ? rig.animations
            : layers.compactMap { $0.resolvedAnimationID().flatMap { animationsByID[$0] } }
        self.hasInvalidAlphaTrack = selectable.contains { $0.invalidAlphaTrack }
        self.skinAlpha = selectable.contains { $0.alphaByBone != nil }
            ? Array(repeating: SIMD4<Float>(1, 0, 0, 0), count: rig.bones.count) : []
        self.currentCombinedBoneMatrices = combinedBind
        self.deformedPositions = mesh.vertices.map(\.position)
    }

    public var boneCount: Int { rig.bones.count }
    public var animationIDs: [Int] { rig.animations.map(\.id).sorted() }

    var attachments: [WEPuppetAttachment] { rig.attachments }

    func attachmentTransform(_ attachment: WEPuppetAttachment) -> simd_float4x4? {
        WEPuppetAttachmentPose.transform(attachment, in: currentCombinedBoneMatrices)
    }

    public func attachmentTranslations() -> [String: SIMD3<Float>] {
        WEPuppetAttachmentPose.translations(
            attachments: rig.attachments,
            combinedBoneMatrices: currentCombinedBoneMatrices
        )
    }

    private func samplePose(deltaTime: TimeInterval, overrides: [String: WESceneSettingValue]) {
        var resolved: [(index: Int, animation: WEPuppetAnimation, blend: Float)] = []
        resolved.reserveCapacity(layers.count)

        for index in layers.indices {
            let authoring = layers[index].authoring
            guard authoring.resolvedVisible(overrides: overrides),
                  let animationID = authoring.resolvedAnimationID(overrides: overrides),
                  let animation = animationsByID[animationID],
                  animation.mode != .mirror else { continue }
            let rate = layerRate(index, overrides: overrides)
            if let frame = layers[index].pendingFrame {
                // Resolve against the selected clip, including while paused or at
                // rate zero. Sample the requested pose before resuming playback.
                let last = Double(animation.length - 1)
                let clamped = min(last, max(0, Double(frame)))
                layers[index].time = clamped / Double(animation.fps)
                layers[index].finished = animation.mode == .single && clamped == last
                layers[index].pendingFrame = nil
            } else if !layers[index].paused, deltaTime.isFinite, rate.isFinite {
                let next = layers[index].time + deltaTime * Double(rate)
                if next.isFinite {
                    if animation.mode == .single {
                        let end = Double(animation.length - 1) / Double(animation.fps)
                        layers[index].time = min(end, max(0, next))
                        layers[index].finished = next >= end
                    } else {
                        layers[index].time = next
                    }
                }
            }
            resolved.append((
                index: index,
                animation: animation,
                blend: layerBlend(index, overrides: overrides)
            ))
        }

        let totalBlend = resolved.reduce(Float.zero) {
            $0 + (layers[$1.index].authoring.additive ? 0 : $1.blend)
        }
        var globalBlend: Float = 1
        var preparedByIndex: [Int: Float] = [:]
        preparedByIndex.reserveCapacity(resolved.count)
        for layer in resolved.reversed() {
            if layers[layer.index].authoring.additive { continue }
            let prepared: Float
            if totalBlend > 1 {
                prepared = layer.blend / totalBlend
                globalBlend = 0
            } else {
                prepared = globalBlend * layer.blend
                globalBlend = max(globalBlend * (1 - layer.blend), 0)
            }
            preparedByIndex[layer.index] = prepared
        }

        var active: [ActiveLayer] = []
        active.reserveCapacity(resolved.count)
        for layer in resolved {
            active.append(ActiveLayer(
                index: layer.index,
                animation: layer.animation,
                rawBlend: layer.blend,
                preparedBlend: preparedByIndex[layer.index] ?? 0,
                interpolation: Self.frameInterpolation(
                    time: layers[layer.index].time,
                    animation: layer.animation
                )
            ))
        }

        let identityQuaternion = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 0, 1))
        sampledPose.removeAll(keepingCapacity: true)
        sampledPose.reserveCapacity(rig.bones.count)
        for boneIndex in rig.bones.indices {
            let bone = rig.bones[boneIndex]
            let bindTranslation = SIMD3<Float>(
                bone.localBindMatrix[12],
                bone.localBindMatrix[13],
                bone.localBindMatrix[14]
            )
            var translation = bindTranslation * globalBlend
            var scale = SIMD3<Float>(repeating: globalBlend)
            var rotation = identityQuaternion
            var opacity: Float = 1

            for layer in active {
                let frames = layer.animation.framesByBone[boneIndex]
                let base = frames[0]
                let frameA = frames[layer.interpolation.a]
                let frameB = frames[layer.interpolation.b]
                let t = layer.interpolation.t
                if let track = layer.animation.alphaByBone?[boneIndex] {
                    let a = track[layer.interpolation.a], b = track[layer.interpolation.b]
                    let value = a + (b - a) * t
                    let weight = layers[layer.index].authoring.additive ? layer.rawBlend : layer.preparedBlend
                    // Unanimated bones and the unblended part of the pose are opaque.
                    opacity += weight * (value - 1)
                }

                let baseQuaternion = Self.quaternion(fromEuler: base.angle)
                let quaternionA = Self.quaternion(fromEuler: frameA.angle)
                let quaternionB = Self.quaternion(fromEuler: frameB.angle)
                if layers[layer.index].authoring.additive {
                    // Authored as absolute local transforms: add deltas from bind.
                    let weight = layer.rawBlend
                    let w = SIMD3<Float>(repeating: t)
                    translation += weight * (simd_mix(frameA.position, frameB.position, w) - bindTranslation)
                    scale += weight * (simd_mix(frameA.scale, frameB.scale, w) - SIMD3<Float>(repeating: 1))
                    let q = simd_slerp(quaternionA, quaternionB, t)
                    let bind = simd_quatf(localBindMatrices[boneIndex])
                    rotation = simd_mul(rotation, simd_slerp(identityQuaternion, simd_mul(bind.inverse, q), weight))
                    continue
                }
                let deltaA = simd_mul(quaternionA, baseQuaternion.inverse)
                let deltaB = simd_mul(quaternionB, baseQuaternion.inverse)
                let delta = simd_slerp(deltaA, deltaB, t)
                let blendedDelta = simd_slerp(identityQuaternion, delta, layer.rawBlend)
                let blendedBase = simd_slerp(
                    identityQuaternion,
                    baseQuaternion,
                    layer.preparedBlend
                )
                rotation = simd_mul(rotation, simd_mul(blendedDelta, blendedBase))

                let positionDelta = simd_mix(
                    frameA.position - base.position,
                    frameB.position - base.position,
                    SIMD3<Float>(repeating: t)
                )
                translation += layer.preparedBlend * base.position
                    + layer.rawBlend * positionDelta

                let scaleDelta = simd_mix(
                    frameA.scale - base.scale,
                    frameB.scale - base.scale,
                    SIMD3<Float>(repeating: t)
                )
                scale += layer.preparedBlend * base.scale
                    + layer.rawBlend * scaleDelta
            }

            if !skinAlpha.isEmpty { skinAlpha[boneIndex].x = min(1, max(0, opacity)) }
            rotation = simd_slerp(rotation, identityQuaternion, globalBlend)
            sampledPose.append(Pose(translation: translation, rotation: rotation, scale: scale))
        }
    }

    @discardableResult
    public func advance(
        deltaTime: TimeInterval,
        overrides: [String: WESceneSettingValue] = [:],
        deformVertices: Bool = true
    ) -> [SIMD3<Float>] {
        guard needsAdvance else { return deformedPositions }
        needsPoseUpdate = false
        if !layers.isEmpty && !poseReady { samplePose(deltaTime: deltaTime, overrides: overrides) }
        poseReady = false
        var animatedCombined = Array(
            repeating: matrix_identity_float4x4,
            count: rig.bones.count
        )

        for boneIndex in rig.bones.indices {
            let bone = rig.bones[boneIndex]
            if layers.isEmpty {
                // Preserve the authored basis for untouched joints. Setting a
                // local angle replaces rotation, not translation or bind scale.
                var local = localBindMatrices[boneIndex]
                if let euler = localAngles[boneIndex] {
                    let rotation = simd_float4x4(Self.quaternion(fromEuler: euler))
                    for axis in 0..<3 {
                        local[axis] = rotation[axis] * simd_length(local[axis])
                    }
                }
                if let origin = localOrigins[boneIndex] { local.columns.3 = SIMD4(origin, 1) }
                animatedCombined[boneIndex] = bone.parent.map {
                    animatedCombined[$0] * local
                } ?? local
                continue
            }
            let pose = sampledPose[boneIndex]
            let translation = acceptsScriptAngles ? localOrigins[boneIndex] ?? pose.translation : pose.translation
            let scale = pose.scale
            let rotation = acceptsScriptAngles
                ? localAngles[boneIndex].map { Self.quaternion(fromEuler: $0) } ?? pose.rotation
                : pose.rotation
            let local = Self.translationMatrix(translation)
                * simd_float4x4(rotation)
                * Self.scaleMatrix(scale)
            animatedCombined[boneIndex] = bone.parent.map {
                animatedCombined[$0] * local
            } ?? local
        }
        currentCombinedBoneMatrices = animatedCombined

        for index in animatedCombined.indices {
            skinMatrices[index] = animatedCombined[index] * inverseBindMatrices[index]
        }
        guard deformVertices else { return deformedPositions }
        for vertexIndex in vertices.indices {
            let vertex = vertices[vertexIndex]
            let bind = SIMD4<Float>(vertex.position, 1)
            var skinned = SIMD4<Float>.zero
            var weightSum: Float = 0
            for lane in 0..<4 {
                let weight = vertex.blendWeights[lane]
                guard weight > 0 else { continue }
                skinned += (skinMatrices[Int(vertex.blendIndices[lane])] * bind) * weight
                weightSum += weight
            }
            deformedPositions[vertexIndex] = weightSum > 0
                ? SIMD3<Float>(skinned.x, skinned.y, skinned.z)
                : vertex.position
        }
        return deformedPositions
    }

    private static func frameInterpolation(
        time: TimeInterval,
        animation: WEPuppetAnimation
    ) -> (a: Int, b: Int, t: Float) {
        if animation.mode == .single {
            let last = animation.length - 1
            let frame = min(Double(last), max(0, time * Double(animation.fps)))
            let a = Int(frame)
            return (a, min(a + 1, last), Float(frame - Double(a)))
        }
        let maxTime = Double(animation.length) / Double(animation.fps)
        var current = maxTime > 0 ? time.truncatingRemainder(dividingBy: maxTime) : 0
        if current < 0 { current += maxTime }
        let frame = current * Double(animation.fps)
        let a = Int(frame) % animation.length
        let b = (a + 1) % animation.length
        return (a, b, Float(frame - Double(a)))
    }

    private static func quaternion(fromEuler euler: SIMD3<Float>) -> simd_quatf {
        let qx = simd_quatf(angle: euler.x, axis: SIMD3<Float>(1, 0, 0))
        let qy = simd_quatf(angle: euler.y, axis: SIMD3<Float>(0, 1, 0))
        let qz = simd_quatf(angle: euler.z, axis: SIMD3<Float>(0, 0, 1))
        return simd_mul(simd_mul(qz, qy), qx)
    }

    private static func matrix(fromColumnMajorValues values: [Float]) -> simd_float4x4? {
        guard values.count == 16, values.allSatisfy(\.isFinite) else { return nil }
        return simd_float4x4(columns: (
            SIMD4<Float>(values[0], values[1], values[2], values[3]),
            SIMD4<Float>(values[4], values[5], values[6], values[7]),
            SIMD4<Float>(values[8], values[9], values[10], values[11]),
            SIMD4<Float>(values[12], values[13], values[14], values[15])
        ))
    }

    private static func translationMatrix(_ value: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(value, 1)
        ))
    }

    private static func scaleMatrix(_ value: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(value.x, 0, 0, 0),
            SIMD4<Float>(0, value.y, 0, 0),
            SIMD4<Float>(0, 0, value.z, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    private static func isFinite(_ matrix: simd_float4x4) -> Bool {
        for column in 0..<4 {
            for row in 0..<4 where !matrix[column][row].isFinite {
                return false
            }
        }
        return true
    }
}

private extension SIMD3 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}

// The standalone, unskinned scene model format stores one vertex and
// index stream per material. Do not interpret its submeshes as puppet rigs.
extension WEPuppetStaticMeshParser {
    struct StaticPart {
        let material: String
        let vertices: Data
        let indices: Data
    }

    static func staticParts(_ data: Data) throws -> [StaticPart] {
        // Cursor offsets are relative to zero; a Data slice may retain
        // the parent buffer's nonzero startIndex.
        guard data.count <= 128 * 1024 * 1024 else {
            throw WEPuppetStaticMeshError.invalidVertexData
        }
        var cursor = Cursor(data: data.startIndex == 0 ? data : Data(data))
        guard try cursor.readBytes(count: 9) == Data("MDLV0023\0".utf8),
              try cursor.readUInt32() == 15, try cursor.readUInt32() == 1 else {
            throw WEPuppetStaticMeshError.invalidVertexData
        }
        let count = try cursor.readUInt32()
        guard (1...128).contains(count) else {
            throw WEPuppetStaticMeshError.unsupportedMeshCount(count)
        }
        var parts: [StaticPart] = []
        for _ in 0..<count {
            let material = try cursor.readCString()
            guard material.hasPrefix("materials/"), material.hasSuffix(".json"),
                  material.utf8.count < 1024, !material.contains(".."), !material.contains("\\"),
                  try cursor.readUInt32() == 0 else {
                throw WEPuppetStaticMeshError.invalidVertexData
            }
            try cursor.skip(count: 24) // axis-aligned bounds
            guard try cursor.readUInt32() == 15 else {
                throw WEPuppetStaticMeshError.invalidVertexData
            }
            let bytes = Int(try cursor.readUInt32())
            guard bytes > 0, bytes % 48 == 0, bytes / 48 <= 65536 else {
                throw WEPuppetStaticMeshError.invalidVertexData
            }
            let vertices = try cursor.readBytes(count: bytes)
            try vertices.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: raw.count, by: 4)
                    where !raw.loadUnaligned(fromByteOffset: offset, as: Float.self).isFinite {
                    throw WEPuppetStaticMeshError.invalidVertexData
                }
            }
            let length = Int(try cursor.readUInt32())
            guard length > 0, length % 6 == 0, length <= 12 * 1024 * 1024 else {
                throw WEPuppetStaticMeshError.invalidIndexData
            }
            let indices = try cursor.readBytes(count: length)
            try indices.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: raw.count, by: 2) {
                    let index = raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                    guard Int(index) < bytes / 48 else {
                        throw WEPuppetStaticMeshError.indexOutOfRange(index)
                    }
                }
            }
            guard try cursor.readBytes(count: 6) == Data(repeating: 0, count: 6) else {
                throw WEPuppetStaticMeshError.invalidVertexData
            }
            parts.append(StaticPart(material: material, vertices: vertices, indices: indices))
        }
        guard cursor.remaining == 1, try cursor.readBytes(count: 1) == Data([0]) else {
            throw WEPuppetStaticMeshError.invalidVertexData
        }
        return parts
    }
}
