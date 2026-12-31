//
//  SceneObjectParentResolver.swift
//  Wallpaper Engine for macOS
//
//  Recursive multi-layer parent-transform resolution pass for scene
//  objects.
//
//  References Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/
//  Objects/CImage.cpp:36-39 where `CImage` constructor accumulates
//  `parent->origin` SINGLE-LAYER and marks itself as
//      // TODO: PROPERLY SUPPORT PARENTS, FOR NOW THIS SHOULD BE ENOUGH
//
//  Step 0 dump of 3219908811 shows chain_len=2 in 10/14 parent-having
//  objects (single-layer covers only 4/14 = 28.6%). We implement the
//  TODO portion: recursive accumulation of all ancestor origins along
//  the parent chain. Done at scene-load time (data layer) rather than
//  per-CImage construction (renderer layer), so the renderer remains
//  hierarchy-unaware — see design.md §2.2.
//
//  Scope:
//    - Image and text renderables are accumulated. Text objects use the
//      same scene-object parent/group convention as images (notably clocks
//      whose local origin is relative to a language/position group).
//    - Parent and local transforms are composed as full affine matrices.
//      Flattened origin/scale/angles remain available for legacy consumers,
//      while image rendering consumes the exact composed matrix.
//    - Recursive multi-layer. Walks parent chain to root (parent ==
//      nil) or first fallback condition (cycle / missing parent /
//      unsupported renderable ancestor). Payload-free objects are legal
//      group/transform ancestors even though they are not image layers.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: bugfix.md §2.1, §2.2, §2.3, §2.4, §2.5, §3.7;
//             design.md §4.3, §5 Algorithm 1, §6 Property 1-12.
//

import Foundation
import simd
import os.log

public enum SceneObjectParentResolver {

    /// Text objects do not have a dedicated modeled payload field. Keep this
    /// predicate aligned with SceneLoader's text-object selection so parent
    /// resolution and rendering cannot disagree about which objects are text.
    private static func isTextObject(_ object: WESceneObject) -> Bool {
        object.image == nil
            && object.particle == nil
            && object.extras["text"] != nil
    }

    /// Visual object types whose local transform is consumed by a renderer and
    /// therefore must be converted to world space here.
    private static func supportsParentTransform(_ object: WESceneObject) -> Bool {
        object.image != nil || object.particle != nil || isTextObject(object)
            || object.extras["model"]?.resolvedStringValue?.lowercased().hasSuffix(".mdl") == true
    }

    /// Scene graph nodes that participate in the regular layer transform
    /// hierarchy. Images, text layers, particles, and payload-free groups all
    /// qualify. Sound nodes do not have visual geometry and stop the chain.
    private static func supportsTransformAncestry(_ object: WESceneObject) -> Bool {
        object.sound == nil
    }

    /// One node's local scene transform. Runtime scripts replace these values
    /// without mutating the decoded scene document.
    public struct LocalTransform: Equatable, Sendable {
        public let origin: SIMD3<Float>
        public let scale: SIMD3<Float>
        public let angles: SIMD3<Float>

        public init(
            origin: SIMD3<Float>,
            scale: SIMD3<Float>,
            angles: SIMD3<Float>
        ) {
            self.origin = origin
            self.scale = scale
            self.angles = angles
        }

        public init(object: WESceneObject) {
            self.init(
                origin: object.origin,
                scale: object.scale,
                angles: object.angles
            )
        }
    }

    /// Scene-lifetime topology compiled once for per-frame transform updates.
    /// Local transforms and puppet attachment translations remain live inputs;
    /// only immutable parent-chain lookup and malformed-chain outcomes are
    /// cached here.
    public struct RuntimeTransformPlan: Sendable {
        fileprivate struct Node: Sendable {
            let objectID: Int
            let localTransformSourceIndex: Int
            let parentID: Int?
            let attachmentName: String?
            let alignmentOffset: SIMD3<Float>
        }

        fileprivate struct Output: Sendable {
            let objectID: Int
            let chainIndices: [Int]
            let encounteredCycle: Bool
        }

        fileprivate let nodes: [Node]
        fileprivate let outputs: [Output]
        fileprivate let requiredNodeIndices: [Int]

        public var objectCount: Int { nodes.count }
    }

    /// Scene-lifetime parent topology shared by visibility propagation and
    /// parallax-depth inheritance. Dynamic values stay outside the plan and
    /// are supplied once per object on each frame.
    public struct RuntimeHierarchyPlan: Sendable {
        fileprivate struct Output: Sendable {
            let objectID: Int
            let sourceIndex: Int
            let visibilityChainIndices: [Int]
            let parallaxChainIndices: [Int]
            let visibilityEncounteredCycle: Bool
        }

        fileprivate let objectCount: Int
        fileprivate let outputs: [Output]

        public var count: Int { objectCount }
    }

    public struct RuntimeHierarchyValues: Equatable, Sendable {
        public let visibilityByID: [Int: Bool]
        public let parallaxDepthByID: [Int: SIMD2<Float>]

        public init(
            visibilityByID: [Int: Bool],
            parallaxDepthByID: [Int: SIMD2<Float>]
        ) {
            self.visibilityByID = visibilityByID
            self.parallaxDepthByID = parallaxDepthByID
        }
    }

    /// Converts Wallpaper Engine's edge/corner anchor into the centered
    /// image origin consumed by this renderer. Combined values such as
    /// `bottomleft` intentionally use substring matching, matching KDE's
    /// `LoadAlignment` implementation.
    public static func imageAlignedOrigin(
        origin: SIMD3<Float>,
        size: SIMD2<Float>,
        alignment: String?
    ) -> SIMD3<Float> {
        guard let alignment else { return origin }
        let normalized = alignment.lowercased()
        var result = origin

        if normalized.contains("top") {
            result.y -= size.y * 0.5
        } else if normalized.contains("bottom") {
            result.y += size.y * 0.5
        }

        if normalized.contains("left") {
            result.x += size.x * 0.5
        } else if normalized.contains("right") {
            result.x -= size.x * 0.5
        }
        return result
    }

    private static func localTransform(
        for object: WESceneObject,
        override: LocalTransform? = nil
    ) -> LocalTransform {
        let transform = override ?? LocalTransform(object: object)
        guard object.image != nil else { return transform }

        let alignedOrigin = imageAlignedOrigin(
            origin: transform.origin,
            size: object.size,
            alignment: object.extras["alignment"]?.resolvedStringValue
        )
        return LocalTransform(
            origin: alignedOrigin,
            scale: transform.scale,
            angles: transform.angles
        )
    }

    /// Categorized warning emitted when an object's parent reference cannot
    /// be resolved cleanly. Returned alongside resolved objects for
    /// unit-test assertion without OS log capture; also forwarded to
    /// os_log.
    public enum Warning: Equatable, Sendable {
        case selfReference(id: Int, name: String?)
        case parentNotFound(id: Int, name: String?, parentId: Int)
        case parentNotImage(id: Int, parentId: Int)
        case cycleDetected(id: Int)
    }

    public struct ResolveResult: Equatable, Sendable {
        public let objects: [WESceneObject]
        public let warnings: [Warning]
        public let modelMatricesByID: [Int: simd_float4x4]

        public init(
            objects: [WESceneObject],
            warnings: [Warning],
            modelMatricesByID: [Int: simd_float4x4] = [:]
        ) {
            self.objects = objects
            self.warnings = warnings
            self.modelMatricesByID = modelMatricesByID
        }
    }

    /// Matches the renderer's local transform convention:
    /// `T * Rz * Ry * Rx * S` with column vectors.
    public static func modelMatrix(
        for transform: LocalTransform
    ) -> simd_float4x4 {
        let translate = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(
                transform.origin.x,
                transform.origin.y,
                transform.origin.z,
                1
            )
        ))
        if transform.scale == .one && transform.angles == .zero {
            return translate
        }

        let scale = simd_float4x4(
            diagonal: SIMD4<Float>(
                transform.scale.x,
                transform.scale.y,
                transform.scale.z,
                1
            )
        )
        let cz = cos(transform.angles.z), sz = sin(transform.angles.z)
        let cy = cos(transform.angles.y), sy = sin(transform.angles.y)
        let cx = cos(transform.angles.x), sx = sin(transform.angles.x)
        let rotationZ = simd_float4x4(columns: (
            SIMD4<Float>(cz, sz, 0, 0),
            SIMD4<Float>(-sz, cz, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        let rotationY = simd_float4x4(columns: (
            SIMD4<Float>(cy, 0, -sy, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(sy, 0, cy, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        let rotationX = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, cx, sx, 0),
            SIMD4<Float>(0, -sx, cx, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
        return translate * rotationZ * rotationY * rotationX * scale
    }

    private static func modelMatrix(for object: WESceneObject) -> simd_float4x4 {
        modelMatrix(for: localTransform(for: object))
    }

    /// Compiles immutable scene-graph lookup into array indices. Duplicate IDs
    /// retain the legacy last-writer-wins behavior, and cycle/missing-parent
    /// decisions exactly match `resolveModelMatrices(objects:...)`.
    public static func makeRuntimeTransformPlan(
        objects: [WESceneObject]
    ) -> RuntimeTransformPlan {
        var indexByID: [Int: Int] = [:]
        indexByID.reserveCapacity(objects.count)
        for (index, object) in objects.enumerated() {
            indexByID[object.id] = index
        }

        let nodes = objects.enumerated().map { index, object in
            let alignmentOffset: SIMD3<Float>
            if object.image != nil {
                alignmentOffset = imageAlignedOrigin(
                    origin: .zero,
                    size: object.size,
                    alignment: object.extras["alignment"]?.resolvedStringValue
                )
            } else {
                alignmentOffset = .zero
            }
            return RuntimeTransformPlan.Node(
                objectID: object.id,
                localTransformSourceIndex: indexByID[object.id] ?? index,
                parentID: object.parent,
                attachmentName: attachmentName(for: object),
                alignmentOffset: alignmentOffset
            )
        }

        var outputs: [RuntimeTransformPlan.Output] = []
        outputs.reserveCapacity(objects.count)
        var requiredIndices = Set<Int>()
        for (index, object) in objects.enumerated()
            where supportsParentTransform(object) {
            var chainIndices = [index]
            var visited = Set([object.id])
            var cursor = object
            var encounteredCycle = false

            while let parentID = cursor.parent {
                guard visited.insert(parentID).inserted else {
                    encounteredCycle = true
                    break
                }
                guard let parentIndex = indexByID[parentID] else { break }
                let parent = objects[parentIndex]
                guard supportsTransformAncestry(parent) else { break }
                chainIndices.append(parentIndex)
                cursor = parent
            }

            requiredIndices.formUnion(chainIndices)
            outputs.append(RuntimeTransformPlan.Output(
                objectID: object.id,
                chainIndices: chainIndices,
                encounteredCycle: encounteredCycle
            ))
        }

        return RuntimeTransformPlan(
            nodes: nodes,
            outputs: outputs,
            requiredNodeIndices: requiredIndices.sorted()
        )
    }

    /// Compiles the immutable parent chains used by the runtime visibility and
    /// parallax passes. Duplicate IDs retain the legacy last-writer lookup.
    public static func makeRuntimeHierarchyPlan(
        objects: [WESceneObject]
    ) -> RuntimeHierarchyPlan {
        var indexByID: [Int: Int] = [:]
        indexByID.reserveCapacity(objects.count)
        for (index, object) in objects.enumerated() {
            indexByID[object.id] = index
        }

        var outputs: [RuntimeHierarchyPlan.Output] = []
        outputs.reserveCapacity(objects.count)
        for (index, object) in objects.enumerated() {
            var visibilityChain = [index]
            var parallaxChain = [index]
            var parallaxCanInherit = true
            var visited = Set([object.id])
            var cursor = object
            var encounteredCycle = false

            while let parentID = cursor.parent {
                guard visited.insert(parentID).inserted else {
                    encounteredCycle = true
                    break
                }
                guard let parentIndex = indexByID[parentID] else { break }
                let parent = objects[parentIndex]
                visibilityChain.append(parentIndex)
                if parallaxCanInherit {
                    if parent.disablepropagation {
                        parallaxCanInherit = false
                    } else {
                        parallaxChain.append(parentIndex)
                    }
                }
                cursor = parent
            }

            outputs.append(RuntimeHierarchyPlan.Output(
                objectID: object.id,
                sourceIndex: index,
                visibilityChainIndices: visibilityChain,
                parallaxChainIndices: parallaxChain,
                visibilityEncounteredCycle: encounteredCycle
            ))
        }
        return RuntimeHierarchyPlan(
            objectCount: objects.count,
            outputs: outputs
        )
    }

    /// Resolves live hierarchy values without rebuilding dictionaries, Sets,
    /// or decoded-object copies. Array positions correspond to the original
    /// `objects` array used to create the plan.
    public static func resolveRuntimeHierarchy(
        plan: RuntimeHierarchyPlan,
        ownVisibilityByIndex: [Bool],
        localParallaxDepthByIndex: [SIMD2<Float>?]
    ) -> RuntimeHierarchyValues? {
        guard ownVisibilityByIndex.count == plan.objectCount,
              localParallaxDepthByIndex.count == plan.objectCount else {
            return nil
        }

        var visibilityByID: [Int: Bool] = [:]
        var parallaxDepthByID: [Int: SIMD2<Float>] = [:]
        visibilityByID.reserveCapacity(plan.outputs.count)
        parallaxDepthByID.reserveCapacity(plan.outputs.count)

        for output in plan.outputs {
            let ownVisibility = ownVisibilityByIndex[output.sourceIndex]
            var visibility = ownVisibility
            if !output.visibilityEncounteredCycle {
                for parentIndex in output.visibilityChainIndices.dropFirst() {
                    visibility = visibility
                        && ownVisibilityByIndex[parentIndex]
                }
            }
            visibilityByID[output.objectID] = visibility

            var parallaxDepth = SIMD2<Float>.zero
            for index in output.parallaxChainIndices {
                if let depth = localParallaxDepthByIndex[index] {
                    parallaxDepth = depth
                }
            }
            parallaxDepthByID[output.objectID] = parallaxDepth
        }

        return RuntimeHierarchyValues(
            visibilityByID: visibilityByID,
            parallaxDepthByID: parallaxDepthByID
        )
    }

    /// Recomputes world matrices with live local values using a scene-lifetime
    /// topology plan. Matrix construction and multiplication order match the
    /// legacy resolver; only repeated dictionaries, Sets, and object copies are
    /// removed from the frame path.
    public static func resolveModelMatrices(
        plan: RuntimeTransformPlan,
        localTransformsByIndex: [LocalTransform],
        puppetAttachmentTranslationsByParentID: [
            Int: [String: SIMD3<Float>]
        ] = [:]
    ) -> [Int: simd_float4x4] {
        guard localTransformsByIndex.count == plan.nodes.count else {
            assertionFailure("Runtime transform values must match the compiled plan")
            return [:]
        }

        var localMatrices = Array(
            repeating: matrix_identity_float4x4,
            count: plan.nodes.count
        )
        for index in plan.requiredNodeIndices {
            let node = plan.nodes[index]
            let source = localTransformsByIndex[
                node.localTransformSourceIndex
            ]
            var origin = source.origin + node.alignmentOffset
            if let parentID = node.parentID,
               let attachmentName = node.attachmentName,
               let translation = puppetAttachmentTranslationsByParentID[
                   parentID
               ]?[attachmentName] {
                origin += translation
            }
            localMatrices[index] = modelMatrix(for: LocalTransform(
                origin: origin,
                scale: source.scale,
                angles: source.angles
            ))
        }

        var result: [Int: simd_float4x4] = [:]
        result.reserveCapacity(plan.outputs.count)
        for output in plan.outputs {
            guard let firstIndex = output.chainIndices.first else { continue }
            let localMatrix = localMatrices[firstIndex]
            var worldMatrix = localMatrix
            if !output.encounteredCycle {
                for ancestorIndex in output.chainIndices.dropFirst() {
                    worldMatrix = localMatrices[ancestorIndex] * worldMatrix
                }
            }
            result[output.objectID] = output.encounteredCycle
                ? localMatrix
                : worldMatrix
        }
        return result
    }

    /// Recomputes exact world matrices from local scene nodes plus any live
    /// script/animation overrides. This deliberately mirrors `resolve`'s
    /// best-effort malformed-chain behavior while leaving the decoded objects
    /// untouched. A cycle falls back to the queried node's local matrix;
    /// missing or unsupported ancestors preserve every verified prefix.
    public static func resolveModelMatrices(
        objects: [WESceneObject],
        localTransformsByID: [Int: LocalTransform] = [:],
        puppetAttachmentTranslationsByParentID: [
            Int: [String: SIMD3<Float>]
        ] = [:]
    ) -> [Int: simd_float4x4] {
        let objectsByID = Dictionary(
            objects.map { ($0.id, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
        var result: [Int: simd_float4x4] = [:]
        result.reserveCapacity(objects.count)

        func resolvedLocalTransform(for object: WESceneObject) -> LocalTransform {
            let base = localTransform(
                for: object,
                override: localTransformsByID[object.id]
            )
            guard let parentID = object.parent,
                  let attachmentName = attachmentName(for: object),
                  let translation = puppetAttachmentTranslationsByParentID[
                    parentID
                  ]?[attachmentName] else {
                return base
            }
            return LocalTransform(
                origin: base.origin + translation,
                scale: base.scale,
                angles: base.angles
            )
        }

        for object in objects where supportsParentTransform(object) {
            let localTransform = resolvedLocalTransform(for: object)
            let localMatrix = modelMatrix(for: localTransform)
            var worldMatrix = localMatrix
            var visited = Set([object.id])
            var cursor = object
            var encounteredCycle = false

            while let parentID = cursor.parent {
                guard visited.insert(parentID).inserted else {
                    encounteredCycle = true
                    break
                }
                guard let parent = objectsByID[parentID],
                      supportsTransformAncestry(parent) else {
                    break
                }
                let parentTransform = resolvedLocalTransform(for: parent)
                worldMatrix = modelMatrix(for: parentTransform) * worldMatrix
                cursor = parent
            }

            result[object.id] = encounteredCycle ? localMatrix : worldMatrix
        }
        return result
    }

    /// Only cutouts in a named attachment branch share a parallax origin.
    /// A sibling backdrop under the same folder is still an independent layer.
    /// Compute the topology once; the origin itself may move every frame.
    static func cutoutAnchors(in objects: [WESceneObject]) -> [Int: Int] {
        let parents = Set(objects.compactMap { attachmentName(for: $0) == nil ? nil : $0.parent })
        guard !parents.isEmpty else { return [:] }
        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var anchors: [Int: Int] = [:]
        for object in objects where object.image != nil {
            var node = object
            var seen = Set<Int>()
            var attached = false
            while seen.insert(node.id).inserted {
                attached = attached || (node.image != nil && parents.contains(node.id))
                guard let parentID = node.parent else {
                    if attached { anchors[object.id] = node.id }
                    break
                }
                guard let parent = byID[parentID], parent.sound == nil,
                      !parent.disablepropagation else { break }
                node = parent
            }
        }
        return anchors
    }

    private static func attachmentName(for object: WESceneObject) -> String? {
        func stringValue(_ value: WESceneSettingValue, depth: Int) -> String? {
            guard depth < 64 else { return nil }
            switch value {
            case .string(let name):
                return name.isEmpty ? nil : name
            case .object:
                guard let fallback = value.wrappedFallbackValue else {
                    return nil
                }
                return stringValue(fallback, depth: depth + 1)
            default:
                return nil
            }
        }

        guard let raw = object.extras["attachment"] else { return nil }
        return stringValue(raw, depth: 0)
    }

    /// Resolve image and text object transforms through their parent chains.
    /// Returns a new array with the same element count and order plus the exact
    /// composed model matrix for each supported renderable.
    ///
    /// `scene-parent-scale-accumulation-fix` (2026-05-24): also
    /// accumulates `scale` along the same chain via component-wise
    /// product `child.scale * parent.scale * grandparent.scale * ...`.
    /// Identity ancestor scales (kde default `(1, 1, 1)`) preserve
    /// today's behavior byte-identical (multiplying by 1 is no-op).
    /// Affects 3219908811 lantern subtree where 407 「Vinyl Cover」 has
    /// `scale=(-0.40, -0.40, -0.34)` relative to parent 386 which has
    /// `scale=(1.24, 1.29, 0.40)` — pre-fix our pipeline applied only
    /// the child scale; post-fix applies the multiplicative product.
    /// §1-§3.
    ///
    /// - Parameter objects: scene.objects array as decoded from
    ///   scene.json
    /// - Returns: ResolveResult containing the new array (input is not
    ///   mutated — Swift value semantics) and a list of categorized
    ///   warnings emitted.
    public static func resolve(objects: [WESceneObject]) -> ResolveResult {
        let logger = Logger(
            subsystem: "org.openwallpaperengine.mac",
            category: "SceneObjectParentResolver"
        )
        var warnings: [Warning] = []
        var modelMatricesByID: [Int: simd_float4x4] = [:]

        // Step 1: id → index (allows O(1) lookup).
        // Duplicate id: last writer wins (schema violation, out of scope).
        var idIndex: [Int: Int] = [:]
        idIndex.reserveCapacity(objects.count)
        for (i, obj) in objects.enumerated() {
            idIndex[obj.id] = i
        }

        // Step 2: per-object recursive accumulation with visited-Set
        // cycle detection.
        var result = objects
        for i in 0..<result.count {
            let obj = result[i]

            // Sounds retain their own playback path. Text and particles are
            // included because their render geometry consumes scene-space
            // placement just like image layers.
            guard supportsParentTransform(obj) else { continue }

            let localModelMatrix = modelMatrix(for: obj)
            modelMatricesByID[obj.id] = localModelMatrix

            // Skip when no parent declared (Property 1).
            guard let directParent = obj.parent else { continue }

            // Self-reference (Property 4).
            if directParent == obj.id {
                logger.warning("[ObjParentWarn] self-reference: id=\(obj.id, privacy: .public) name=\(obj.name ?? "", privacy: .private)")
                warnings.append(.selfReference(id: obj.id, name: obj.name))
                continue
            }

            // Walk parent chain and pre-multiply each ancestor transform. This
            // is the scene-graph relation used by KDE's SceneNode:
            // `world = parentWorld * local`. In particular, parent scale and
            // rotation must transform a child's local translation.
            // Read ancestors from `objects` (raw input), not from `result`
            // (in-progress accumulation) — avoids order-dependent double
            // accumulation when a parent has already been processed in an
            // earlier loop iteration.
            var accOrigin = obj.origin
            // scene-parent-scale-accumulation-fix: also accumulate scale
            // via component-wise product. Initial value = obj.scale; each
            // ancestor multiplies. Identity ancestor scale (1,1,1) is
            // no-op preservation.
            var accScale = obj.scale
            var accAngles = obj.angles
            var accModelMatrix = localModelMatrix
            var visited: Set<Int> = [obj.id]
            var cursor = obj
            var chainDepth = 0
            var cycleHit = false
            var missingParentMidChain = false
            var nonImageParentMidChain = false

            while let pid = cursor.parent {
                // Cycle (Properties 5, 6, 7).
                if visited.contains(pid) {
                    logger.warning("[ObjParentWarn] cycle detected: id=\(obj.id, privacy: .public) at ancestor=\(pid, privacy: .public)")
                    warnings.append(.cycleDetected(id: obj.id))
                    cycleHit = true
                    break
                }

                // Parent id not in scene.
                guard let pidx = idIndex[pid] else {
                    logger.warning("[ObjParentWarn] parent not found: id=\(obj.id, privacy: .public) parent=\(pid, privacy: .public)")
                    warnings.append(.parentNotFound(id: obj.id, name: obj.name, parentId: pid))
                    if chainDepth == 0 {
                        missingParentMidChain = true
                    }
                    break
                }

                let parentObj = objects[pidx]

                // Images, text layers, particles, and payload-free groups all
                // participate in the same visual hierarchy. In particular,
                // authored clocks can place one text layer beneath another.
                // Sounds retain the conservative fallback below.
                guard supportsTransformAncestry(parentObj) else {
                    logger.warning("[ObjParentWarn] parent is non-image: id=\(obj.id, privacy: .public) parent=\(pid, privacy: .public)")
                    warnings.append(.parentNotImage(id: obj.id, parentId: pid))
                    if chainDepth == 0 {
                        nonImageParentMidChain = true
                    }
                    break
                }

                // Accumulate this layer.
                accModelMatrix = modelMatrix(for: parentObj) * accModelMatrix
                accOrigin = SIMD3<Float>(
                    accModelMatrix.columns.3.x,
                    accModelMatrix.columns.3.y,
                    accModelMatrix.columns.3.z
                )
                // scene-parent-scale-accumulation-fix: component-wise
                // product accumulation. SIMD3<Float> * SIMD3<Float> is
                // element-wise multiplication.
                accScale *= parentObj.scale
                // Legacy text geometry still consumes flattened Euler angles.
                // Exact image rendering uses `accModelMatrix`, so this additive
                // value is only the best representable legacy projection.
                accAngles += parentObj.angles
                visited.insert(pid)
                cursor = parentObj
                chainDepth += 1
            }

            // Cycle: complete fallback to original origin (POST contract).
            if cycleHit {
                result[i].origin = obj.origin
                // scene-parent-scale-accumulation-fix: also fall back scale.
                result[i].scale = obj.scale
                modelMatricesByID[obj.id] = localModelMatrix
                continue
            }

            // Missing-parent or non-image-parent on the FIRST ancestor:
            // no accumulation happened, keep original.
            if missingParentMidChain || nonImageParentMidChain {
                result[i].origin = obj.origin
                result[i].scale = obj.scale
                modelMatricesByID[obj.id] = localModelMatrix
                continue
            }

            // Successful (possibly partial best-effort) accumulation.
            result[i].origin = accOrigin
            // scene-parent-scale-accumulation-fix: write accumulated scale.
            result[i].scale = accScale
            result[i].angles = accAngles
            modelMatricesByID[obj.id] = accModelMatrix

            logger.info("[ObjParentDiag] id=\(obj.id, privacy: .public) name=\(obj.name ?? "", privacy: .private) parent=\(directParent, privacy: .public) chainDepth=\(chainDepth, privacy: .public) origOrigin=(\(obj.origin.x),\(obj.origin.y),\(obj.origin.z)) worldOrigin=(\(accOrigin.x),\(accOrigin.y),\(accOrigin.z)) origScale=(\(obj.scale.x),\(obj.scale.y),\(obj.scale.z)) accScale=(\(accScale.x),\(accScale.y),\(accScale.z))")
        }

        return ResolveResult(
            objects: result,
            warnings: warnings,
            modelMatricesByID: modelMatricesByID
        )
    }
}
