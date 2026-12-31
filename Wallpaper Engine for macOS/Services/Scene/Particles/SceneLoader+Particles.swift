//
//  SceneLoader+Particles.swift
//  Wallpaper Engine for macOS
//
//  Extends SceneLoader to load particle systems from scene objects.
//  Uses a self-contained Metal pipeline (WEParticlePipeline) instead of the
//  WE shader transpilation chain — M4 doesn't need WE's lighting/refract/fog
//  features, so the simpler pipeline avoids spirv-cross translation issues.
//
//  Metal-dependent — NOT included in SPM test harness.
//
//  Validates: Requirements 1.2, 1.6, 2.1-2.8, 9.2, 10.1, 10.2, 11.1, 11.3, 14.1-14.5
//

import Foundation
import Metal
import simd
import os.log

// MARK: - Render Order

public enum RenderItem {
    case image(index: Int)
    case particle(index: Int)
}

// MARK: - Particle Load Statistics

public struct ParticleLoadStats {
    public let totalSystems: Int
    public let successfulSystems: Int
    public let skippedSystems: [(objectId: Int, reason: String)]
}

// MARK: - SceneLoader Particle Extension

extension SceneLoader {

    /// Hard cap for total particles across all systems in a scene.
    static let particleHardCap: Int = 16000

    /// Load all particle systems from scene objects.
    ///
    /// Returns `eventFollowLinkRecords` alongside the loaded systems —
    /// a flat list of (childIndex, parentIndex, isEventFollow) consumed
    /// by `Particle_EventFollow_Linker` after this function returns.
    /// _Validates: Requirements 1.4, 1.2
    ///  (particle-eventfollow-children)._
    func loadParticleSystems(
        objects: [WESceneObject],
        resolver: AssetResolver,
        device: MTLDevice,
        projection: WEOrthoProjection,
        transpiler: ShaderTranspiler,
        particleQuality: ParticleQuality,
        effectiveVisibilityByID: [Int: WEEffectiveVisibility],
        logger: Logger
    ) -> (
        systems: [WELoadedParticleSystem],
        stats: ParticleLoadStats,
        eventFollowLinkRecords: [EventFollowLinkRecord]
    ) {
        // Mirrors catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:1095-1097
        // (AddWPObject) — wpobj.visible == false objects are filtered out at parse
        // time and never enter the scene. However, particle systems whose visible
        // is controlled by a userBinding (e.g. mouseparticleeffect) must still be
        // loaded so they can be activated at runtime when the user toggles the property.
        let particleObjects = objects.filter { obj in
            guard obj.particle != nil else { return false }
            let visibility = effectiveVisibilityByID[obj.id]
                ?? WEEffectiveVisibility(rules: [obj.visibilityRule])
            return !visibility.isPermanentlyHidden
        }
        guard !particleObjects.isEmpty else {
            return ([], ParticleLoadStats(totalSystems: 0, successfulSystems: 0, skippedSystems: []), [])
        }

        let qualityMultiplier = Self.qualityMultiplier(for: particleQuality)
        var totalParticleCount = 0
        var systems: [WELoadedParticleSystem] = []
        var skipped: [(objectId: Int, reason: String)] = []
        var eventFollowLinkRecords: [EventFollowLinkRecord] = []

        for obj in particleObjects {
            do {
                let (system, particleDoc) = try loadSingleParticleSystem(
                    obj: obj,
                    rootLayerID: obj.id,
                    resolver: resolver,
                    device: device,
                    projection: projection,
                    qualityMultiplier: qualityMultiplier,
                    remainingBudget: Self.particleHardCap - totalParticleCount,
                    effectiveVisibility: effectiveVisibilityByID[obj.id]
                        ?? WEEffectiveVisibility(rules: [obj.visibilityRule]),
                    logger: logger
                )
                totalParticleCount += system.simulator.maxCount
                let parentIndexInSystems = systems.count
                systems.append(system)

                // Recursively load child particle systems referenced via
                // particleDoc.children (DFS, depth-first per design §3
                // data flow). Cycle detection is scoped to the current
                // root particle object's tree so distinct scene layers that
                // share a preset child JSON are not falsely skipped.
                var childrenVisitedPaths: Set<String> = []
                if let rawParentPath = obj.particle {
                    let normalisedParent = (rawParentPath.hasSuffix(".json")
                        ? rawParentPath
                        : "particles/\(rawParentPath).json")
                        .lowercased()
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    childrenVisitedPaths.insert(normalisedParent)
                }
                if let children = particleDoc.children, !children.isEmpty {
                    loadParticleChildren(
                        parentObj: obj,
                        rootLayerID: obj.id,
                        parentDoc: particleDoc,
                        parentIndex: parentIndexInSystems,
                        parentStartTime: system.starttime,
                        children: children,
                        depth: 1,
                        visitedPaths: &childrenVisitedPaths,
                        systems: &systems,
                        totalParticleCount: &totalParticleCount,
                        skipped: &skipped,
                        linkRecords: &eventFollowLinkRecords,
                        resolver: resolver,
                        device: device,
                        projection: projection,
                        qualityMultiplier: qualityMultiplier,
                        effectiveVisibility: effectiveVisibilityByID[obj.id]
                            ?? WEEffectiveVisibility(rules: [obj.visibilityRule]),
                        logger: logger
                    )
                }
            } catch {
                let reason = error.localizedDescription
                diagnostics.record(.particle, object: obj.id, reason: .classify(error))
                logger.error("Failed to load particle system for object \(obj.id) '\(obj.name ?? "")': \(reason)")
                skipped.append((objectId: obj.id, reason: reason))
            }
        }

        let stats = ParticleLoadStats(
            totalSystems: particleObjects.count,
            successfulSystems: systems.count,
            skippedSystems: skipped
        )

        if stats.successfulSystems > 0 {
            logger.info("Loaded \(stats.successfulSystems)/\(stats.totalSystems) particle systems, total particles: \(totalParticleCount)")
        }

        return (systems, stats, eventFollowLinkRecords)
    }

    /// Build unified render order from image objects and particle systems.
    ///
    /// Mirrors `catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp` —
    /// objects are processed (and rendered) in scene.json array order, NOT id order.
    /// scene.json's `objects` array order encodes the painter's algorithm bottom-up
    /// stacking: earlier entries are painted first (background-most), later entries
    /// paint on top.
    ///
    /// `sceneObjectOrder` is the original scene.json `objects` array (in order).
    /// We use it to compute a sceneIndex for each loaded image / particle, then
    /// sort by that sceneIndex.
    static func buildRenderOrder(
        imageObjects: [WELoadedObject],
        particleSystems: [WELoadedParticleSystem],
        sceneObjectOrder: [WESceneObject]
    ) -> [RenderItem] {
        // Map id → sceneIndex (position in scene.json `objects` array).
        var sceneIndexById: [Int: Int] = [:]
        for (i, obj) in sceneObjectOrder.enumerated() {
            sceneIndexById[obj.id] = i
        }

        // Pair each loaded item with its sceneIndex.
        var items: [(sceneIndex: Int, item: RenderItem)] = []
        for (idx, obj) in imageObjects.enumerated() {
            let sceneIndex = sceneIndexById[obj.id] ?? Int.max
            items.append((sceneIndex: sceneIndex, item: .image(index: idx)))
        }
        for (idx, ps) in particleSystems.enumerated() {
            let sceneIndex = sceneIndexById[ps.objectId] ?? Int.max
            items.append((sceneIndex: sceneIndex, item: .particle(index: idx)))
        }

        items.sort { $0.sceneIndex < $1.sceneIndex }
        return items.map { $0.item }
    }

    /// Convert origin from WE_Top_Left_Space to Particle_World_Space.
    /// Particle world space here is CENTERED but uses Y-down (matching scene object
    /// origin convention from WE: y=0 is top, y=h is bottom). The MVP in the renderer
    /// flips Y in the projection so that increasing Y in particle world = downward on screen.
    static func convertToParticleWorldSpace(
        origin: SIMD3<Float>,
        projection: WEOrthoProjection
    ) -> SIMD3<Float> {
        let w = Float(projection.width > 0 ? projection.width : 1920)
        let h = Float(projection.height > 0 ? projection.height : 1080)
        return SIMD3<Float>(
            origin.x - w / 2,
            origin.y - h / 2,
            origin.z
        )
    }

    /// Quality multiplier for particle count.
    /// Validates: Requirements 3.1 (low→0.25), 3.2 (medium→0.5), 3.3 (high→1.0), 3.4 (ultra→2.0)
    static func qualityMultiplier(for quality: ParticleQuality) -> Float {
        switch quality {
        case .low: return 0.25
        case .medium: return 0.5
        case .high: return 1.0
        case .ultra: return 2.0
        }
    }

    // MARK: - Private

    private func loadSingleParticleSystem(
        obj: WESceneObject,
        rootLayerID: Int,
        resolver: AssetResolver,
        device: MTLDevice,
        projection: WEOrthoProjection,
        qualityMultiplier: Float,
        remainingBudget: Int,
        effectiveVisibility: WEEffectiveVisibility,
        maxCountOverride: Int? = nil,
        minStartTime: Float = 0,
        logger: Logger
    ) throws -> (system: WELoadedParticleSystem, particleDoc: WEParticleDocument) {
        guard let particlePath = obj.particle else {
            throw SceneRendererError.particleLoadFailed(objectId: obj.id, reason: "No particle path")
        }

        // 1. Load and decode particle JSON
        let particleData: Data
        do {
            particleData = try resolver.read("particles/\(particlePath).json")
        } catch {
            do {
                particleData = try resolver.read(particlePath)
            } catch {
                throw SceneRendererError.particleLoadFailed(objectId: obj.id, reason: "Particle JSON not found: \(particlePath)")
            }
        }

        let particleDoc: WEParticleDocument
        do {
            particleDoc = try JSONDecoder().decode(WEParticleDocument.self, from: particleData)
        } catch {
            throw SceneRendererError.particleLoadFailed(objectId: obj.id, reason: "Particle JSON decode failed: \(error.localizedDescription)")
        }

        // 2. Compute effective maxCount (quality + hard cap)
        let authoredMaxCount = maxCountOverride ?? particleDoc.maxcount
        var maxCount = Int(Float(authoredMaxCount) * qualityMultiplier)
        maxCount = max(1, min(maxCount, remainingBudget))

        // [QualityDiag] — particle quality diagnostic (Requirement 3.5, 6.2)
        let qualityLogger = Logger(subsystem: "com.openWE.qualitySettings", category: "particleQuality")
        qualityLogger.info("[QualityDiag] particle '\(obj.name ?? "(unnamed)", privacy: .private)' originalMaxCount=\(authoredMaxCount) multiplier=\(qualityMultiplier) effectiveMaxCount=\(maxCount)")

        // 3. Load material (just to get texture path and blend mode — we don't compile WE shaders)
        let materialData: Data
        do {
            materialData = try resolver.read(particleDoc.material)
        } catch {
            throw SceneRendererError.particleMaterialMissing(objectId: obj.id, materialPath: particleDoc.material)
        }

        let materialDoc: WEMaterialDocument
        do {
            materialDoc = try JSONDecoder().decode(WEMaterialDocument.self, from: materialData)
        } catch {
            throw SceneRendererError.particleMaterialMissing(objectId: obj.id, materialPath: particleDoc.material)
        }

        guard !materialDoc.passes.isEmpty else {
            throw SceneRendererError.particleMaterialMissing(objectId: obj.id, materialPath: particleDoc.material)
        }

        // R2.8: Multi-pass warning, use only passes[0]
        if materialDoc.passes.count > 1 {
            logger.warning("Particle material '\(particleDoc.material)' has \(materialDoc.passes.count) passes, using only first pass")
        }

        let pass = materialDoc.passes[0]

        // 4. Load texture and detect spritesheet metadata
        let texLoadResult = loadPassTexturesWithMetadata(
            pass.textures, resolver: resolver, device: device, logger: logger
        )
        // texLoadResult.textures is [MTLTexture?]; first ?? nil flattens [MTLTexture?].first to MTLTexture??
        let texture: MTLTexture? = texLoadResult.textures.first.flatMap { $0 }
        let textureSpritesheet = texLoadResult.spritesheets.first(where: { $0 != nil }) ?? nil

        let refractParticleName = obj.name ?? ""
        let refractCombo = pass.combos?["REFRACT"] ?? 0
        var refractEnabled = (refractCombo == 1)
        // Official common_particles.h declares g_RefractAmount = 0.05.
        // Materials that omit the editor override inherit that shader default.
        var refractAmount: Float = refractEnabled ? 0.05 : 0.0
        if let amountValue = pass.constantshadervalues?["ui_editor_properties_refract_amount"] {
            refractAmount = amountValue.asFloat() ?? refractAmount
        }

        // L1 — REFRACT requires at least 2 textures (albedo + normal map).
        if refractEnabled && pass.textures.count < 2 {
            logger.warning("[ParticleRefractDiag] particle '\(refractParticleName, privacy: .private)' REFRACT=1 but pass.textures.count=\(pass.textures.count) (<2); falling back to non-REFRACT")
            refractEnabled = false
            refractAmount = 0.0
        }

        // L2 — Load normal map texture. On failure, force refractEnabled=false
        // and continue with g_Texture0 only (the white-blob fallback).
        var normalMapTexture: MTLTexture? = nil
        if refractEnabled, let normalPathOpt = pass.textures.dropFirst().first, let normalPath = normalPathOpt {
            let normalLoad = loadPassTexturesWithMetadata(
                [normalPath], resolver: resolver, device: device, logger: logger
            )
            if let nTex = normalLoad.textures.first.flatMap({ $0 }) {
                normalMapTexture = nTex
            } else {
                logger.warning("[ParticleRefractDiag] particle '\(refractParticleName, privacy: .private)' normalMap='\(normalPath, privacy: .private)' load failed; falling back to non-REFRACT")
                refractEnabled = false
                refractAmount = 0.0
            }
        } else if refractEnabled {
            // Defensive: should be caught by L1 above, but guard anyway.
            logger.warning("[ParticleRefractDiag] particle '\(refractParticleName, privacy: .private)' REFRACT=1 but pass.textures[1] is nil; falling back to non-REFRACT")
            refractEnabled = false
            refractAmount = 0.0
        }

        // 5. Build spritesheet metadata for the simulator (for frame animation update)
        let spritesheet: WESpritesheetMetadata?
        var textureAspect: Float = 1.0  // height / width per frame, for non-stretched quads
        if let texSS = textureSpritesheet ?? nil {
            let framerate: Float = texSS.totalDuration > 0 ? Float(texSS.frameCount) / texSS.totalDuration : 30.0
            spritesheet = WESpritesheetMetadata(
                framerate: framerate,
                framecount: texSS.frameCount,
                gridx: texSS.cols,
                gridy: texSS.rows,
                loop: true,
                animationMode: particleDoc.animationmode,
                sequenceMultiplier: particleDoc.sequencemultiplier
            )
            // Compute per-frame aspect ratio from frame size in pixels
            if texSS.frameWidth > 0 {
                textureAspect = texSS.frameHeight / texSS.frameWidth
            }
        } else {
            // No spritesheet — derive aspect from texture dimensions
            spritesheet = nil
            if let tex = texture, tex.width > 0 {
                textureAspect = Float(tex.height) / Float(tex.width)
            }
        }

        // 6. Determine blend mode
        let blendMode = WEBlendMode(from: pass.blending ?? "translucent")

        var pipelineRefract = refractEnabled
        var pipelineState = WEParticlePipeline.makePipeline(
            device: device,
            blendMode: blendMode,
            refractEnabled: pipelineRefract
        )
        if pipelineState == nil && pipelineRefract {
            logger.warning("[ParticleRefractDiag] particle '\(refractParticleName, privacy: .private)' refract pipeline creation failed; falling back to non-REFRACT")
            pipelineRefract = false
            refractEnabled = false
            refractAmount = 0.0
            normalMapTexture = nil
            pipelineState = WEParticlePipeline.makePipeline(
                device: device,
                blendMode: blendMode,
                refractEnabled: false
            )
        }
        guard let finalPipelineState = pipelineState else {
            throw SceneRendererError.particleLoadFailed(objectId: obj.id, reason: "Failed to create particle pipeline state")
        }

        // 7b. One-shot REFRACT diagnostic per particle system (load boundary).
        // _Validates: Requirements 1.6, 10.1, 10.5._
        let texture0Path = pass.textures.first.flatMap { $0 } ?? "<none>"
        let texture1Path: String = {
            if pass.textures.count >= 2, let n = pass.textures[1] { return n }
            return "<none>"
        }()
        logger.info("[ParticleRefractDiag] particle '\(refractParticleName, privacy: .private)' id=\(obj.id) refractEnabled=\(refractEnabled) refractAmount=\(refractAmount) texture0='\(texture0Path, privacy: .private)' texture1='\(texture1Path, privacy: .private)'")

        let trailInfo = particleDoc.parseRendererTrail()
        logger.info("[SpriteTrailDiag] particle '\(refractParticleName, privacy: .private)' id=\(obj.id) isSpriteTrail=\(trailInfo.isSpriteTrail) trailLength=\(trailInfo.trailLength) trailMinLength=\(trailInfo.trailMinLength) trailMaxLength=\(trailInfo.trailMaxLength)")
        let ropeInfo = particleDoc.parseRendererRope()
        logger.info("[RopeDiag] particle '\(refractParticleName, privacy: .private)' id=\(obj.id) isRope=\(ropeInfo.isRope) subdivision=\(ropeInfo.subdivision) uvScale=\(ropeInfo.uvScale)")

        // 8. Parse emitters, initializers, operators
        let emitters = WEParticleEmitterParser.parse(particleDoc.emitters)
        let (initializers, _) = WEParticleInitializerParser.parse(particleDoc.initializers)
        let operators = WEParticleOperatorParser.parse(particleDoc.operators) {
            // Nested systems have synthetic IDs. Report the editable scene
            // layer once, even if several of its children skip an operator.
            diagnostics.record(.particleOperator, object: rootLayerID)
        }

        // 9. Convert origin to particle world space
        let worldOrigin = Self.convertToParticleWorldSpace(origin: obj.origin, projection: projection)

        // 10. Allocate GPU buffers
        guard let buffers = WELoadedParticleSystem.allocateBuffers(
            device: device,
            maxCount: maxCount,
            geometryMultiplier: ropeInfo.isRope ? ropeInfo.subdivision : 1
        ) else {
            throw SceneRendererError.particleLoadFailed(objectId: obj.id, reason: "GPU buffer allocation failed")
        }

        // 11. Create simulator
        // Use bitPattern conversions for negative ids (synthetic child ids
        // are negative — see loadParticleChildren). UInt64(_:) traps on
        // negative input; UInt64(bitPattern:) reinterprets the bit pattern.
        let seed = UInt64(bitPattern: Int64(obj.id)) ^ UInt64(bitPattern: Int64(particleDoc.maxcount))
        logger.info("M4: particle '\(obj.name ?? "", privacy: .private)' id=\(obj.id, privacy: .public) origin=(\(obj.origin.x, privacy: .public),\(obj.origin.y, privacy: .public)) scale=(\(obj.scale.x, privacy: .public),\(obj.scale.y, privacy: .public),\(obj.scale.z, privacy: .public)) worldOrigin=(\(worldOrigin.x, privacy: .public),\(worldOrigin.y, privacy: .public)) maxCount=\(buffers.effectiveMaxCount, privacy: .public) flags=\(particleDoc.flags, privacy: .public) particlePath=\(particlePath, privacy: .private) materialPath=\(particleDoc.material, privacy: .public) visible=\(obj.visible, privacy: .public) cpCount=\((particleDoc.controlpoints ?? []).count) hasMouseCP=\((particleDoc.controlpoints ?? []).contains(where: { $0.flags & 1 != 0 }))")

        let simulator = WEParticleSimulator(
            maxCount: buffers.effectiveMaxCount,
            emitters: emitters,
            initializers: initializers,
            operators: operators,
            origin: worldOrigin,
            objectScale: obj.scale,
            spritesheet: spritesheet,
            seed: seed,
            particleFlags: particleDoc.flags,
            controlPointDefs: particleDoc.controlpoints ?? [],
            preservesParticleOrder: ropeInfo.isRope
        )

        let instanceOverrideSettings: [String: WESceneSettingValue]
        if case .object(let values)? = obj.extras["instanceoverride"] {
            instanceOverrideSettings = values
        } else {
            instanceOverrideSettings = [:]
        }

        return (
            WELoadedParticleSystem(
                objectId: obj.id,
                name: obj.name,
                simulator: simulator,
                pipelineState: finalPipelineState,
                texture: texture,
                textureAspect: textureAspect,
                vertexBuffers: buffers.vertexBuffers,
                indexBuffer: buffers.indexBuffer,
                spritesheet: spritesheet,
                starttime: max(minStartTime, particleDoc.starttime),
                blendMode: blendMode,
                visibleUserPropertyName: obj.visibleUserPropertyName,
                visibleUserPropertyCondition: obj.visibleUserPropertyCondition,
                visible: obj.visible,
                effectiveVisibility: effectiveVisibility,
                objectScale: obj.scale,
                instanceOverrideSettings: instanceOverrideSettings,
                refractEnabled: refractEnabled,
                normalMapTexture: normalMapTexture,
                refractAmount: refractAmount,
                isSpriteTrail: trailInfo.isSpriteTrail,
                trailLength: trailInfo.trailLength,
                trailMaxLength: trailInfo.trailMaxLength,
                trailMinLength: trailInfo.trailMinLength,
                isRope: ropeInfo.isRope,
                ropeSubdivision: ropeInfo.subdivision,
                ropeUVScale: ropeInfo.uvScale
            ),
            particleDoc
        )
    }

    // MARK: - Particle Children Recursive Loading

    /// Recursively load particle systems referenced by `parentDoc.children`.
    /// DFS: for each child entry, load the child as an independent
    /// `WELoadedParticleSystem`, append it to `systems`, then recurse into
    /// the child's own children up to `Self.particleChildrenMaxDepth`.
    ///
    /// All failures are isolated — a missing / corrupt / cyclic / pipeline-
    /// failed child is logged and skipped, leaving the parent and sibling
    /// children unaffected (Property 7 / Requirements 1.5, 3.5).
    ///
    /// `linkRecords` is appended once per successful child load with the
    /// child's index in `systems` and the parent's index. The
    /// `Particle_EventFollow_Linker` (particle-eventfollow-children C2)
    /// consumes this list at scene-load end to wire `child.eventFollow`.
    /// `parentIndex` is the index of `parentObj` in `systems` (recorded
    /// by the caller before recursion).
    ///
    /// _Validates: Requirements 1.5, 1.6, 2.1, 2.2, 2.3, 2.4, 2.5, 3.1,
    ///  3.2, 3.3, 3.4, 3.5, 3.6, 3.7, 7.4, 11.10, 12.1, 12.2, 12.4,
    ///  12.6 (particle-children-and-spritetrail) +
    ///  1.2, 8.1, 8.3 (particle-eventfollow-children)._
    private func loadParticleChildren(
        parentObj: WESceneObject,
        rootLayerID: Int,
        parentDoc: WEParticleDocument,
        parentIndex: Int,
        parentStartTime: Float = 0,
        children: [WEParticleChildDocument],
        depth: Int,
        visitedPaths: inout Set<String>,
        systems: inout [WELoadedParticleSystem],
        totalParticleCount: inout Int,
        skipped: inout [(objectId: Int, reason: String)],
        linkRecords: inout [EventFollowLinkRecord],
        resolver: AssetResolver,
        device: MTLDevice,
        projection: WEOrthoProjection,
        qualityMultiplier: Float,
        effectiveVisibility: WEEffectiveVisibility,
        logger: Logger
    ) {
        let parentName = parentObj.name ?? "(unnamed)"

        // R12.1 — one-shot info log per parent describing the children
        // about to be processed. Parent name + child entries (name, type).
        let entriesDesc = children.map { c -> String in
            let t = c.type ?? "static"
            return "(\(c.name), \(t))"
        }.joined(separator: ", ")
        logger.info("[ParticleChildrenDiag] parent='\(parentName, privacy: .private)' depth=\(depth) children=\(children.count) entries=[\(entriesDesc, privacy: .public)]")

        // R3.3 — depth limit enforcement. Phase 1 maxDepth = 2 (parent=0,
        // child=1, grandchild=2). depth >= 3 → skip all entries.
        guard depth <= Self.particleChildrenMaxDepth else {
            for child in children {
                logger.warning("[ParticleChildrenDiag] depth limit (\(Self.particleChildrenMaxDepth)) exceeded; skipping child='\(child.name, privacy: .private)' under parent='\(parentName, privacy: .private)'")
            }
            return
        }

        var loadedCount = 0
        var skippedCount = 0
        var skippedReasons: [String] = []

        for (childIdx, child) in children.enumerated() {
            // R2.3 — type validation. Phase 1 recognises static / nil /
            // eventfollow; any other value is treated as static + warning.
            // Phase 2 (particle-eventfollow-children) gives "eventfollow"
            // real semantics — the deferred-log line that previously printed
            // here was removed in C2.5; the new [EventFollowDiag] log emits
            // from the linker pass after all systems are loaded (R7.3).
            let resolvedType: String
            let linkMode: EventChildLinkMode
            switch child.type {
            case nil, "static":
                resolvedType = "static"
                linkMode = .none
            case "eventfollow":
                resolvedType = "eventfollow"
                linkMode = .eventFollow
            case "eventspawn":
                resolvedType = "eventspawn"
                linkMode = .eventSpawn
            default:
                resolvedType = "static"
                linkMode = .none
                diagnostics.record(.particleMode, object: parentObj.id)
                logger.warning("[ParticleChildrenDiag] child='\(child.name, privacy: .private)' under parent='\(parentName, privacy: .private)' has unrecognised type='\(child.type ?? "", privacy: .public)' — falling back to static")
            }

            // Path normalisation for cycle detection. Lowercase + strip
            // leading slashes; resolver itself is case-insensitive on
            // macOS file system but explicit normalisation guards against
            // mixed-case JSON references.
            let normalisedPath = child.name
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            if visitedPaths.contains(normalisedPath) {
                let reason = "cycle (already loaded earlier in this scene)"
                logger.warning("[ParticleChildrenDiag] cycle detected; skipping child='\(child.name, privacy: .private)' under parent='\(parentName, privacy: .private)'")
                skipped.append((objectId: parentObj.id, reason: "child[\(childIdx)] '\(child.name)': \(reason)"))
                skippedCount += 1
                skippedReasons.append("cycle:\(child.name)")
                continue
            }

            // Synthesise a WESceneObject for the child by copying the
            // parent's WESceneObject and overriding the fields the loader
            // actually reads: id, name, particle path. Origin / scale /
            // visibility flags are inherited from parent (R3.7 — Phase 1
            // does not honour an explicit child localOrigin since
            // WEParticleChildDocument has no such field).
            //
            // Synthetic id: use a derived id that does not collide with
            // any real scene object. Negative range below INT32_MIN/2 is
            // unused by scene.json (which uses small positive ids).
            let syntheticId = -((abs(parentObj.id) + 1) * 1000 + childIdx + 1) - depth * 100
            var childObj = parentObj
            childObj.id = syntheticId
            childObj.name = "\(parentName)/\(child.name.split(separator: "/").last.map(String.init) ?? child.name)"
            childObj.particle = child.name  // full path with .json suffix
            if let childScale = child.scale {
                childObj.scale *= childScale
            }

            // Insert into visited BEFORE recursive loading to ensure
            // self-references (A→A) skip immediately on the second encounter.
            visitedPaths.insert(normalisedPath)
            _ = resolvedType  // recorded in log above; behaviour-wise treated as static in Phase 1

            do {
                let (childSystem, childDoc) = try loadSingleParticleSystem(
                    obj: childObj,
                    rootLayerID: rootLayerID,
                    resolver: resolver,
                    device: device,
                    projection: projection,
                    qualityMultiplier: qualityMultiplier,
                    remainingBudget: Self.particleHardCap - totalParticleCount,
                    effectiveVisibility: effectiveVisibility,
                    maxCountOverride: child.maxcount,
                    minStartTime: linkMode == .eventSpawn ? parentStartTime : 0,
                    logger: logger
                )
                totalParticleCount += childSystem.simulator.maxCount
                let childIndexInSystems = systems.count
                systems.append(childSystem)
                // Record (childIndex, parentIndex, linkMode) for the
                // Particle_EventFollow_Linker pass that runs after all
                // particle systems have been loaded.
                linkRecords.append(EventFollowLinkRecord(
                    childIndex: childIndexInSystems,
                    parentIndex: parentIndex,
                    linkMode: linkMode
                ))
                loadedCount += 1

                // R3.1 / R3.2 — DFS recursion into the child's own children.
                if let grandChildren = childDoc.children, !grandChildren.isEmpty {
                    loadParticleChildren(
                        parentObj: childObj,
                        rootLayerID: rootLayerID,
                        parentDoc: childDoc,
                        parentIndex: childIndexInSystems,
                        parentStartTime: childSystem.starttime,
                        children: grandChildren,
                        depth: depth + 1,
                        visitedPaths: &visitedPaths,
                        systems: &systems,
                        totalParticleCount: &totalParticleCount,
                        skipped: &skipped,
                        linkRecords: &linkRecords,
                        resolver: resolver,
                        device: device,
                        projection: projection,
                        qualityMultiplier: qualityMultiplier,
                        effectiveVisibility: effectiveVisibility,
                        logger: logger
                    )
                }
            } catch {
                let reason = error.localizedDescription
                diagnostics.record(.particleChild, object: parentObj.id, reason: .classify(error))
                logger.warning("[ParticleChildrenDiag] child='\(child.name, privacy: .private)' under parent='\(parentName, privacy: .private)' load failed: \(reason, privacy: .public); skipping (sibling-isolated)")
                skipped.append((objectId: parentObj.id, reason: "child[\(childIdx)] '\(child.name)': \(reason)"))
                skippedCount += 1
                skippedReasons.append("loadFail:\(child.name)")
            }
        }

        // R3.6 / R12.2 — completion summary log.
        let reasonsDesc = skippedReasons.isEmpty ? "" : " reasons=[\(skippedReasons.joined(separator: ", "))]"
        logger.info("[ParticleChildrenDiag] parent='\(parentName, privacy: .private)' depth=\(depth) completion: requested=\(children.count) loaded=\(loadedCount) skipped=\(skippedCount)\(reasonsDesc, privacy: .public)")
    }

    /// Maximum nesting depth for particle children (parent=0, child=1,
    /// grandchild=2). depth >= 3 entries are skipped + logged.
    /// _Validates: Requirements 3.3 (particle-children-and-spritetrail)._
    static let particleChildrenMaxDepth: Int = 2


    enum EventChildLinkMode {
        case none
        case eventFollow
        case eventSpawn
    }

    /// Record produced by `loadParticleChildren` for each successfully
    /// loaded child; consumed by `linkParticleEventFollowChildren` after
    /// scene load completes.
    struct EventFollowLinkRecord {
        let childIndex: Int
        let parentIndex: Int
        let linkMode: EventChildLinkMode
    }

    /// Walk the link records produced by the children loader and wire
    /// each `type == "eventfollow"` or `"eventspawn"` child to its parent system.
    func linkParticleEventFollowChildren(
        systems: [WELoadedParticleSystem],
        records: [EventFollowLinkRecord],
        logger: Logger
    ) {
        var eventFollowChildCount = 0
        var eventSpawnChildCount = 0
        var linkedCount = 0
        var fallbackCount = 0

        for record in records {
            guard record.linkMode != .none else { continue }
            switch record.linkMode {
            case .eventFollow: eventFollowChildCount += 1
            case .eventSpawn: eventSpawnChildCount += 1
            case .none: continue
            }

            // L4 fallback gate 1: index bounds.
            guard record.childIndex >= 0, record.childIndex < systems.count,
                  record.parentIndex >= 0, record.parentIndex < systems.count else {
                logger.warning("[EventFollowDiag] L4 fallback childIdx=\(record.childIndex) parentIdx=\(record.parentIndex) — index out of range; child uses static semantics")
                fallbackCount += 1
                continue
            }

            let child = systems[record.childIndex]
            let parent = systems[record.parentIndex]

            // L4 fallback gate 2: self-reference (defensive).
            guard child !== parent else {
                logger.warning("[EventFollowDiag] L4 fallback child='\(child.name ?? "", privacy: .private)' parent='\(parent.name ?? "", privacy: .private)' — self-reference detected; child uses static semantics")
                fallbackCount += 1
                continue
            }

            // L4 fallback gate 3: parent has no particle slots.
            guard parent.simulator.maxCount > 0 else {
                logger.warning("[EventFollowDiag] L4 fallback child='\(child.name ?? "", privacy: .private)' parent='\(parent.name ?? "", privacy: .private)' — parent maxCount=0; child uses static semantics")
                fallbackCount += 1
                continue
            }

            child.eventFollow = EventFollowLink(
                parentSystem: parent,
                parentSystemSourceName: parent.name
            )

            switch record.linkMode {
            case .eventFollow:
                child.simulator.eventFollowParentSystem = parent.simulator
                child.simulator.eventFollowAccumulator =
                    Array(repeating: 0, count: parent.simulator.maxCount)
                child.simulator.eventFollowLastSeenGeneration =
                    Array(repeating: 0, count: parent.simulator.maxCount)

                if parent.simulator.particleSpawnGeneration == nil {
                    parent.simulator.particleSpawnGeneration =
                        Array(repeating: 0, count: parent.simulator.maxCount)
                }

                let childRate: Float = {
                    guard let firstEmitter = child.simulator.emitters.first else { return 0 }
                    switch firstEmitter {
                    case .boxRandom(let c): return c.rate
                    case .sphereRandom(let c): return c.rate
                    }
                }()
                logger.info("[EventFollowDiag] linked child='\(child.name ?? "", privacy: .private)' parent='\(parent.name ?? "", privacy: .private)' child_rate=\(childRate) parent_max=\(parent.simulator.maxCount) child_max=\(child.simulator.maxCount)")

            case .eventSpawn:
                parent.simulator.enableEventSpawnTracking()
                child.simulator.eventSpawnParentSystem = parent.simulator
                child.simulator.eventSpawnCursor = parent.simulator.totalEventSpawns
                logger.info("[EventSpawnDiag] linked child='\(child.name ?? "", privacy: .private)' parent='\(parent.name ?? "", privacy: .private)' parent_max=\(parent.simulator.maxCount) child_max=\(child.simulator.maxCount)")

            case .none:
                break
            }
            linkedCount += 1
        }

        // R12.1 — completion summary.
        logger.info("[EventFollowDiag] link summary: total_systems=\(systems.count) eventfollow_children=\(eventFollowChildCount) eventspawn_children=\(eventSpawnChildCount) linked=\(linkedCount) fallback=\(fallbackCount)")
    }
}
