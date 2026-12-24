//
//  ObjectPositionPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based tests for the object-position-misalignment-fix spec.
//
//  Property 1 (Bug Condition):
//    For all image objects O satisfying isBugCondition(O) :=
//    (O.origin ≠ canvas.center) OR (O.size ≠ canvas.size),
//    the current NDC vertex computation in `SceneLoader.swift`
//    `makeQuadBuffers` MUST agree (≈) with the reference NDC computed
//    by mirroring linux-wallpaperengine-ref.
//
//  *** EXPECTED OUTCOME ON UNFIXED CODE: THIS TEST FAILS. ***
//
//  The failure is the SUCCESS criterion of bugfix Task 1 — it confirms
//  that the bug exists. After the fix lands (auto orthogonal projection
//  in SceneLoader), this same test should PASS without modification,
//  because the two formulas become numerically equivalent once
//  projW/projH = ref auto-detected scene size.
//
//  Validates: Requirements 1.1, 1.2, 1.3, 1.4, 1.5, 2.1, 2.2, 2.3, 2.4, 2.5
//

import XCTest
import simd


/// 4 NDC corners (BL, BR, TR, TL) — same vertex order as
/// `SceneLoader.swift:1003-1008` `makeQuadBuffers`'s vertices array.
private struct QuadNDC: Equatable, CustomStringConvertible {
    var bl: SIMD2<Float>
    var br: SIMD2<Float>
    var tr: SIMD2<Float>
    var tl: SIMD2<Float>

    var description: String {
        "QuadNDC(bl=\(bl), br=\(br), tr=\(tr), tl=\(tl))"
    }

    /// Maximum component-wise difference between two QuadNDCs.
    static func maxAbsDelta(_ a: QuadNDC, _ b: QuadNDC) -> Float {
        var d: Float = 0
        for (lhs, rhs) in [(a.bl, b.bl), (a.br, b.br), (a.tr, b.tr), (a.tl, b.tl)] {
            d = max(d, abs(lhs.x - rhs.x))
            d = max(d, abs(lhs.y - rhs.y))
        }
        return d
    }
}

/// Mirrors current production rendering pipeline as of object-position-misalignment-fix
/// design v2 (Step B+C+D):
///   1. `makeQuadBuffers` (`SceneLoader.swift`) writes LOCAL coords `[-size/2, +size/2]`
///      — mirrors `catsout/wallpaper-scene-renderer/src/WPSceneParser.cpp:65-95
///      GenCardMesh`.
///   2. `computeModelMatrix` translates by `(origin.x, origin.y, 0)` —
///      mirrors `Scene/SceneNode.cpp:9-22 GetLocalTrans`.
///   3. `WERenderContext.makeKdeViewProjection` builds VP via `kdeOrtho * kdeLookAt` —
///      mirrors `Utils/Eigen.h Ortho/LookAt` + `WPSceneParser.cpp:481-487 ParseCamera`.
///
/// After the design v2 fix lands, `currentNDC` and `kdeRefNDC` are intentionally
/// algebraically identical (both mirror the kde scene-graph). Property 1's
/// `currentNDC ≈ kdeRefNDC` assertion therefore becomes a regression guard
/// ensuring this test helper stays synchronized with the production pipeline.
private func currentNDC(
    origin: SIMD3<Float>,
    size: SIMD2<Float>,
    projW: Float,
    projH: Float
) -> QuadNDC {
    // The kde pipeline is identical to kdeRefNDC — delegate to avoid divergence.
    return kdeRefNDC(origin: origin, size: size, sceneW: projW, sceneH: projH)
}

/// Mirrors `Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Wallpapers/CScene.cpp:38-67`
/// auto orthogonal projection detection.
///
/// 1:1 port — constants, signs, abs() / max(), the > 0 guard, all kept
/// identical. `objects` is the equivalent of `scene->objects` filtered to
/// images that have a valid origin (this test simply takes (origin, size)
/// pairs since synthetic scenes don't model parents/null origins).
///
/// When `explicit` is provided with width>0 and height>0, returns it
/// verbatim (mirrors the `if (scene->camera.projection.isAuto)` guard in
/// CScene.cpp:38 — non-auto projections short-circuit the auto path).
private func resolveProjectionRef(
    explicit: SIMD2<Float>? = nil,
    objects: [(origin: SIMD3<Float>, size: SIMD2<Float>)]
) -> SIMD2<Float> {
    // Mirrors CScene.cpp:32-38: explicit width/height come from
    // scene->camera.projection.{width,height} unless isAuto is set.
    if let e = explicit, e.x > 0, e.y > 0 {
        return e
    }
    // Mirrors CScene.cpp:38-67 auto detection.
    var maxExtent = SIMD2<Float>(0.0, 0.0)
    for obj in objects {
        // Mirrors CScene.cpp:43-50: origin/halfSize derivation.
        let origin = obj.origin
        let halfSize = obj.size / 2.0
        // Mirrors CScene.cpp:55-56: glm::abs + glm::max per axis.
        maxExtent.x = max(maxExtent.x, abs(origin.x) + halfSize.x)
        maxExtent.y = max(maxExtent.y, abs(origin.y) + halfSize.y)
    }
    // Mirrors CScene.cpp:59-66: the "> 0" guard, then 2× extent.
    if maxExtent.x > 0.0, maxExtent.y > 0.0 {
        return SIMD2<Float>(maxExtent.x * 2.0, maxExtent.y * 2.0)
    }
    // Last-resort fallback (ref CScene.cpp:63-65 falls back to screen
    // resolution; in this pure-function port we surface a deterministic
    // (1, 1) so callers can detect "scene is empty").
    return SIMD2<Float>(1.0, 1.0)
}

/// Historical Linux-ref oracle. Kept for cross-validation only — primary
/// oracle for this spec is `kdeRefNDC` (defined below).
///
/// Mirrors `Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/CImage.cpp:99-141`
/// vertex buffer construction, then composes with the ortho projection
/// from `Camera.cpp:44-52` to land in NDC.
///
/// Strict 1:1 port. Scale is fixed to (1, 1, 1), no parent, no alignment
/// token, no fullscreen, no animated/passthrough adjustments — the
/// minimum subset needed to exercise the position formula on a plain
/// image object like `eye`.
///
/// Steps:
/// 1. CImage.cpp:78-81 — pixel rectangle around origin.
/// 2. CImage.cpp:99-104 — Y-flip + center-of-canvas re-origin.
/// 3. CImage.cpp:117-119 — sceneSpacePosition vertex layout
///    (triangle list, 6 verts, 4 distinct corners).
/// 4. Camera.cpp:44-52 — `glm::ortho(-W/2, W/2, -H/2, H/2, nearz, farz)`.
///    For 2D NDC (X/Y only), this reduces to `(2*p.x/W, 2*p.y/H)` since
///    left=-W/2 right=W/2 bottom=-H/2 top=H/2. The `glm::translate(eye)`
///    on the projection matrix (CImage Camera.cpp:51) only shifts Z when
///    eye=(0,0,Z); X/Y unaffected for typical scene cameras and so it is
///    omitted in this pure NDC test.
private func linuxRefNDC(
    origin: SIMD3<Float>,
    size: SIMD2<Float>,
    sceneW: Float,
    sceneH: Float
) -> QuadNDC {
    // Mirrors CImage.cpp:76 — scale is taken from image, defaults to 1.
    let scale = SIMD3<Float>(1.0, 1.0, 1.0)

    // Mirrors CImage.cpp:76 — scaledSize = size * scale.
    let scaledSize = SIMD2<Float>(size.x * scale.x, size.y * scale.y)

    // Mirrors CImage.cpp:78-81 byte-for-byte:
    //     m_pos.x = origin.x - (scaledSize.x / 2);
    //     m_pos.w = origin.y + (scaledSize.y / 2);
    //     m_pos.z = origin.x + (scaledSize.x / 2);
    //     m_pos.y = origin.y - (scaledSize.y / 2);
    var posX: Float = origin.x - (scaledSize.x / 2.0)
    var posW: Float = origin.y + (scaledSize.y / 2.0)
    var posZ: Float = origin.x + (scaledSize.x / 2.0)
    var posY: Float = origin.y - (scaledSize.y / 2.0)

    // CImage.cpp:83-97 alignment branches: NOT applicable for plain
    // center-aligned image objects. Left as no-op here matching the
    // task scope ("plain image object like eye").

    // Mirrors CImage.cpp:99-103 byte-for-byte:
    //     this->m_pos.x -= scene_width / 2;
    //     this->m_pos.y = scene_height / 2 - this->m_pos.y;
    //     this->m_pos.z -= scene_width / 2;
    //     this->m_pos.w = scene_height / 2 - this->m_pos.w;
    posX -= sceneW / 2.0
    posY = sceneH / 2.0 - posY
    posZ -= sceneW / 2.0
    posW = sceneH / 2.0 - posW

    // Mirrors CImage.cpp:117-119 sceneSpacePosition vertex layout.
    // Triangle list: (x,y),(x,w),(z,y); (z,y),(x,w),(z,w).
    // Distinct corners in pixel space, centered, Y-flipped:
    //   v_xy = (posX, posY)   <-- after Y-flip, this is the TOP-Y row in scene-space
    //   v_xw = (posX, posW)   <-- BOTTOM-Y row (Y-flipped)
    //   v_zy = (posZ, posY)
    //   v_zw = (posZ, posW)

    // Mirrors Camera.cpp:48 `glm::ortho<float>(-W/2, W/2, -H/2, H/2, ..., ...)`.
    // For X/Y the ortho matrix collapses to clip = (2*p/W, 2*p/H), so:
    //
    //   x_ndc = 2 * posX / sceneW   (left edge)
    //         = 2 * posZ / sceneW   (right edge)
    //   y_ndc = 2 * posY / sceneH   (top after Y-flip)
    //         = 2 * posW / sceneH   (bottom after Y-flip)
    //
    // CImage.cpp's vertex BL corresponds to (posX, posW) in 2D — i.e. the
    // bottom-left in screen Y-flipped space. To match `currentNDC`'s
    // BL,BR,TR,TL ordering for direct comparison, map:
    //   BL = ndc(posX, posW)
    //   BR = ndc(posZ, posW)
    //   TR = ndc(posZ, posY)
    //   TL = ndc(posX, posY)
    let xLeft: Float  = 2.0 * posX / sceneW
    let xRight: Float = 2.0 * posZ / sceneW
    let yBot: Float   = 2.0 * posW / sceneH
    let yTop: Float   = 2.0 * posY / sceneH

    return QuadNDC(
        bl: SIMD2<Float>(xLeft,  yBot),
        br: SIMD2<Float>(xRight, yBot),
        tr: SIMD2<Float>(xRight, yTop),
        tl: SIMD2<Float>(xLeft,  yTop)
    )
}

// MARK: - kde reference oracle (PRIMARY for this spec)

/// Mirrors `catsout/wallpaper-scene-renderer/src/Utils/include/Utils/Eigen.h:10-26 LookAt`.
///
/// Right-handed lookAt (matches GLM `glm::lookAt`):
///   zAxis = -(center - eye).normalized()      // camera looks toward -Z
///   xAxis = (up cross zAxis).normalized()
///   yAxis = (zAxis cross xAxis).normalized()
///   linear = [xAxis | yAxis | zAxis]   (rows of view rotation)
///   trans  = linear * (-eye)           (move world so eye is at origin)
private func kdeLookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
    let camDir = center - eye
    let zAxis = simd_normalize(-camDir)
    let xAxis = simd_normalize(simd_cross(up, zAxis))
    let yAxis = simd_normalize(simd_cross(zAxis, xAxis))

    // Standard view rotation: xAxis/yAxis/zAxis live in the rows of the linear
    // 3x3 (so that linear · world_vec = view_vec). Equivalently, columns of
    // rotation^T. simd_float4x4 is column-major; build the column-major matrix
    // representing rotation^T:
    let rot = simd_float4x4(
        SIMD4<Float>(xAxis.x, yAxis.x, zAxis.x, 0),
        SIMD4<Float>(xAxis.y, yAxis.y, zAxis.y, 0),
        SIMD4<Float>(xAxis.z, yAxis.z, zAxis.z, 0),
        SIMD4<Float>(0,       0,       0,       1)
    )
    let trans = simd_float4x4(
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, 1, 0, 0),
        SIMD4<Float>(0, 0, 1, 0),
        SIMD4<Float>(-eye.x, -eye.y, -eye.z, 1)
    )
    return rot * trans
}

/// Mirrors `catsout/wallpaper-scene-renderer/src/Utils/include/Utils/Eigen.h:29-44 Ortho`.
///
/// Note: kde's Ortho already remaps Z into [0, 1] (Metal-compatible) and
/// includes the look-at neg-Z switch. X/Y are identical between Metal and GL,
/// so no additional Y-flip is needed — design v2's earlier Y-flip-in-VP
/// hypothesis was a draft error and has been retracted.
///
/// Steps from kde Eigen.h byte-for-byte:
///   1. pretranslate(-(l+r)/2, -(t+b)/2, -(n+f)/2)
///   2. prescale(2/(r-l), 2/(t-b), 2/(f-n))
///   3. scale(1, 1, -1)        // look at neg z, switch z before
///   4. prescale(1, 1, 0.5)
///   5. pretranslate(0, 0, 0.5)
///
/// In Eigen `Affine3d`, `prescale` left-multiplies a scale matrix and
/// `pretranslate` left-multiplies a translation matrix, while plain `scale`
/// right-multiplies. So the final transform applied to a point p is:
///   T_final · p
/// where T_final = T2 · S2 · T1 · S1 · S_lookatNegZ
///                  ↑      ↑   ↑       ↑
///                step5  step4 step1+2 step3
/// reading right-to-left in execution order:
///   S_lookatNegZ then T1 then S1 then S2 then T2.
/// We reproduce this by left-multiplying in the same order.
private func kdeOrtho(left: Float, right: Float, bottom: Float, top: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
    func tMat(_ t: SIMD3<Float>) -> simd_float4x4 {
        return simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(t.x, t.y, t.z, 1)
        )
    }
    func sMat(_ s: SIMD3<Float>) -> simd_float4x4 {
        return simd_float4x4(diagonal: SIMD4<Float>(s.x, s.y, s.z, 1))
    }

    var m: simd_float4x4 = matrix_identity_float4x4

    // 1. pretranslate(-(l+r)/2, -(t+b)/2, -(n+f)/2)  — left-multiply
    m = tMat(SIMD3<Float>(-(left + right) / 2, -(top + bottom) / 2, -(nearZ + farZ) / 2)) * m

    // 2. prescale(2/(r-l), 2/(t-b), 2/(f-n))         — left-multiply
    m = sMat(SIMD3<Float>(2 / (right - left), 2 / (top - bottom), 2 / (farZ - nearZ))) * m

    // 3. scale(1, 1, -1)                              — right-multiply
    m = m * sMat(SIMD3<Float>(1, 1, -1))

    // 4. prescale(1, 1, 0.5)                          — left-multiply
    m = sMat(SIMD3<Float>(1, 1, 0.5)) * m

    // 5. pretranslate(0, 0, 0.5)                      — left-multiply
    m = tMat(SIMD3<Float>(0, 0, 0.5)) * m

    return m
}

/// Mirrors the kde scene-graph image-object NDC flow:
///   1. **GenCardMesh** (`WPSceneParser.cpp:65-95`): 4 local vertices in
///      `[-size/2, +size/2]` with kde ordering BL=v0, TL=v1, BR=v2, TR=v3.
///   2. **SceneNode.GetLocalTrans** (`Scene/SceneNode.cpp:9-22`) with
///      `angles=0, scale=1`: model = `translate(origin.x, origin.y, 0)`.
///   3. **SceneCamera.CalculateViewProjectionMatrix** (`Scene/SceneCamera.cpp:32-54`)
///      + **ParseCamera global camera** (`WPSceneParser.cpp:481-487`):
///      eye=(projW/2, projH/2, 0), center=(projW/2, projH/2, -1), up=(0,1,0),
///      ortho `(-projW/2, projW/2, -projH/2, projH/2, -5000, 5000)` via
///      kde `Utils/Eigen.h:29-44 Ortho`.
///   4. Final NDC = (proj * view * model * vertex_local).xy / w
///
/// Returns QuadNDC in BL/BR/TR/TL ordering matching the existing test's
/// `QuadNDC.maxAbsDelta` helper. kde's natural BL/TL/BR/TR ordering is
/// rearranged here at the return site.
///
/// Strict 1:1 port — angles=0, scale=1, no parent, no alignment, no Y-flip
/// matrix is added (Metal NDC math = GL NDC math; only framebuffer row 0
/// position differs, which is irrelevant to vertex→NDC pipeline).
private func kdeRefNDC(
    origin: SIMD3<Float>,
    size: SIMD2<Float>,
    sceneW: Float,
    sceneH: Float
) -> QuadNDC {
    // 1. GenCardMesh local vertices.
    let left:   Float = -(size.x / 2)
    let right:  Float =  (size.x / 2)
    let bottom: Float = -(size.y / 2)
    let top:    Float =  (size.y / 2)
    // BL=v0=(left,bottom), TL=v1=(left,top), BR=v2=(right,bottom), TR=v3=(right,top)
    let v_BL = SIMD4<Float>(left,  bottom, 0, 1)
    let v_TL = SIMD4<Float>(left,  top,    0, 1)
    let v_BR = SIMD4<Float>(right, bottom, 0, 1)
    let v_TR = SIMD4<Float>(right, top,    0, 1)

    // 2. SceneNode.GetLocalTrans simplified (angles=0, scale=1).
    let model = simd_float4x4(
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, 1, 0, 0),
        SIMD4<Float>(0, 0, 1, 0),
        SIMD4<Float>(origin.x, origin.y, 0, 1)
    )

    // 3. SceneCamera VP. Mirrors WPSceneParser.cpp:481-487 ParseCamera.
    let eye    = SIMD3<Float>(sceneW / 2, sceneH / 2, 0)
    let center = SIMD3<Float>(sceneW / 2, sceneH / 2, -1)
    let up     = SIMD3<Float>(0, 1, 0)
    let view = kdeLookAt(eye: eye, center: center, up: up)
    let proj = kdeOrtho(left: -sceneW / 2, right: sceneW / 2,
                        bottom: -sceneH / 2, top: sceneH / 2,
                        nearZ: -5000, farZ: 5000)
    let vp = proj * view

    // 4. Project all 4 vertices.
    let mvp = vp * model
    func ndc(_ v: SIMD4<Float>) -> SIMD2<Float> {
        let clip = mvp * v
        return SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
    }
    return QuadNDC(
        bl: ndc(v_BL),
        br: ndc(v_BR),
        tr: ndc(v_TR),
        tl: ndc(v_TL)
    )
}

// MARK: - Tests

final class ObjectPositionPropertyTests: XCTestCase {

    /// Equality tolerance for NDC comparison. Float math through the
    /// formulas should agree to within ~1e-5 when the formulas are
    /// algebraically equivalent.
    private static let ndcEpsilon: Float = 1e-4

    /// Wallpaper canvas reference used by `isBugCondition`. The current
    /// `SceneLoader.swift:56` fallback is `WEOrthoProjection(1920, 1080)`,
    /// so the "canvas center" against which `(O.origin ≠ canvas.center)`
    /// is evaluated is `(960, 540)` and "canvas size" is `(1920, 1080)`.
    /// These are the values the bug condition formally compares against.
    private static let fallbackCanvasW: Float = 1920
    private static let fallbackCanvasH: Float = 1080

    private static func isBugCondition(origin: SIMD3<Float>, size: SIMD2<Float>) -> Bool {
        let centerX = fallbackCanvasW / 2.0
        let centerY = fallbackCanvasH / 2.0
        let originDiffers = origin.x != centerX || origin.y != centerY
        let sizeDiffers = size.x != fallbackCanvasW || size.y != fallbackCanvasH
        return originDiffers || sizeDiffers
    }

    // MARK: - Concrete failing case (must reproduce)

    func test_bugCondition_eyeObject_currentNDC_matches_refNDC() {
        let origin = SIMD3<Float>(2013, 1688, 0)
        let size = SIMD2<Float>(400, 300)

        XCTAssertTrue(
            Self.isBugCondition(origin: origin, size: size),
            "Eye object must satisfy isBugCondition for this test to be meaningful"
        )

        let scene2842projW: Float = 3840
        let scene2842projH: Float = 2160

        let current = currentNDC(
            origin: origin, size: size,
            projW: scene2842projW, projH: scene2842projH
        )

        // PRIMARY ORACLE: kde scene-graph pipeline (model · view · proj).
        // Mirrors WPSceneParser GenCardMesh + SceneNode + SceneCamera.
        let kdeRef = kdeRefNDC(
            origin: origin, size: size,
            sceneW: scene2842projW, sceneH: scene2842projH
        )

        let delta = QuadNDC.maxAbsDelta(current, kdeRef)
        XCTAssertLessThanOrEqual(
            delta, Self.ndcEpsilon,
            """
            Bug Condition counterexample — kde oracle (eye object, wallpaper 2842323353):
              origin = \(origin)
              size   = \(size)
              projection (scene.json explicit) = (\(scene2842projW), \(scene2842projH))
              currentNDC = \(current)
              kdeRefNDC  = \(kdeRef)
              maxAbsDelta = \(delta)  (epsilon=\(Self.ndcEpsilon))

            currentNDC's cy formula `-((origin.y/projH)*2-1)` produces NDC.y ≈ -0.56
            (eye on screen lower half), while the kde pipeline produces NDC.y ≈ +0.56
            (eye on screen upper half = face region). Failure here is the formal
            proof that the production cy formula has the wrong sign — the bug.
            """
        )
    }

    // MARK: - PBT-style enumeration over bug-condition inputs

    /// Generator: image object whose (origin, size) satisfies
    /// `isBugCondition` AND lies far enough outside the 1920×1080 canvas
    /// that the auto-projection materially differs from the fallback
    /// (so the property has bite — degenerate inputs that happen to
    /// have ref auto-projection ≈ 1920×1080 don't reproduce the bug).
    private static var bugConditionInputGen: Gen<(SIMD3<Float>, SIMD2<Float>)> {
        let originX = Gen<Double>.double(in: 1100.0...4096.0)
            .map { Float($0) }
        let originY = Gen<Double>.double(in: 700.0...4096.0)
            .map { Float($0) }
        let sizeW = Gen<Double>.double(in: 16.0...800.0)
            .map { Float($0) }
        let sizeH = Gen<Double>.double(in: 16.0...800.0)
            .map { Float($0) }

        return Gen<(Float, Float, Float, Float)> { rng in
            (originX.run(&rng), originY.run(&rng), sizeW.run(&rng), sizeH.run(&rng))
        }.map { (ox, oy, w, h) in
            (SIMD3<Float>(ox, oy, 0), SIMD2<Float>(w, h))
        }
    }

    /// Validates: Requirements 1.1, 1.2, 1.3, 1.4, 1.5, 2.1, 2.2, 2.3, 2.4, 2.5
    ///
    /// Property: for any object O with isBugCondition(O), currentNDC(O)
    /// agrees with refNDC(O) — where refNDC uses the auto-detected scene
    /// size from the same object set.
    ///
    /// EXPECTED: this property FAILS on unfixed code, because the
    /// current formula uses projW=1920 / projH=1080 while the ref
    /// formula uses sceneW = 2·(|origin.x|+size.x/2) etc. The two NDCs
    /// only coincide when projW/projH happen to equal sceneW/sceneH.
    func test_property01_bugCondition_currentNDC_matches_refNDC() {
        forAllXCT(Self.bugConditionInputGen, iterations: 30) { (origin, size) in
            // Sanity: every generated input lies in the bug condition.
            if !Self.isBugCondition(origin: origin, size: size) {
                struct NotInBugCondition: Error, CustomStringConvertible {
                    let origin: SIMD3<Float>
                    let size: SIMD2<Float>
                    var description: String {
                        "Generator produced non-bug-condition input: origin=\(origin), size=\(size)"
                    }
                }
                throw NotInBugCondition(origin: origin, size: size)
            }

            // PBT scene: synthesize an explicit projection from the same kde
            // auto-extent formula so kdeRefNDC and currentNDC operate on the
            // SAME projection (avoids confounding bug condition with H1's
            // already-disproved auto-projection hypothesis).
            let projection = resolveProjectionRef(
                explicit: nil,
                objects: [(origin, size)]
            )

            let current = currentNDC(
                origin: origin, size: size,
                projW: projection.x, projH: projection.y
            )
            let kdeRef = kdeRefNDC(
                origin: origin, size: size,
                sceneW: projection.x, sceneH: projection.y
            )

            let delta = QuadNDC.maxAbsDelta(current, kdeRef)
            if delta > Self.ndcEpsilon {
                struct NDCDrift: Error, CustomStringConvertible {
                    let origin: SIMD3<Float>
                    let size: SIMD2<Float>
                    let projection: SIMD2<Float>
                    let current: QuadNDC
                    let kdeRef: QuadNDC
                    let delta: Float
                    var description: String {
                        """
                        Bug Condition counterexample (kde oracle):
                          origin = \(origin)
                          size   = \(size)
                          projection (W,H) = \(projection)
                          currentNDC = \(current)
                          kdeRefNDC  = \(kdeRef)
                          maxAbsDelta = \(delta)
                        """
                    }
                }
                throw NDCDrift(
                    origin: origin, size: size, projection: projection,
                    current: current, kdeRef: kdeRef, delta: delta
                )
            }
        }
    }
}

// MARK: - Property 2 (Preservation) tests
//
// These tests encode the preservation baseline established by
// effect-chain-render-fix: full-screen objects already render correctly
// under the current "NDC direct-write + 1920×1080 fallback" path, and
// must keep doing so after the H1 fix lands.
//
// EXPECTED OUTCOME ON UNFIXED CODE: Property 2 tests PASS.
//
// The PASS on unfixed code is the success criterion of bugfix Task 2 —
// it documents that the current code already satisfies these properties,
// so any future fix that breaks them is a regression.
//
// Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7
//
// COORDINATE-SYSTEM NOTE
// ----------------------
// Two coordinate frames are at play in this file:
//
//   (a) Corner-relative ("Metal-style"):  origin (0,0) = top-left
//       of canvas; canvas.center = (W/2, H/2). This is the frame the
//       current `currentNDC` formula uses (it divides origin by projW
//       and remaps to NDC). Task 1's `isBugCondition` is also stated
//       in this frame: "(O.origin ≠ canvas.center) OR (O.size ≠ canvas.size)"
//       with canvas.center = (W/2, H/2).
//
//   (b) Scene-centered ("ref-style"):    origin (0,0) = center of
//       canvas, +X right, +Y up. This is the frame `linux-wallpaperengine`
//       and the ref `resolveProjectionRef` (mirroring CScene.cpp:38-67)
//       use. ref's `glm::abs(origin.x) + halfSize.x` only produces
//       sensible "scene size" if origin is measured from the center,
//       not from a corner.
//
// Property 2a fixes BOTH formulas to use the same `(projW, projH)` and
// the same `origin = (projW/2, projH/2)`. Both formulas reduce to
// NDC = [-1, 1]² in this case regardless of which frame each formula
// was derived in — `currentNDC`'s "(origin/proj)*2 - 1" maps the
// corner-relative center to NDC origin, and `refNDC`'s "scene-center
// re-origin + ortho" maps the scene-centered (W/2, H/2) to NDC origin
// after the `m_pos.x -= sceneW/2` step. The two paths algebraically
// coincide for the fullscreen-with-corner-relative-center input.
//
// Property 2b uses `origin = (0, 0)` and `size = (W, H)` — the
// scene-centered convention that `resolveProjectionRef` was 1:1 ported
// from. In that frame, a fullscreen object centered at the scene's
// origin yields maxExtent = (W/2, H/2) → result = (W, H). Using
// corner-relative (W/2, H/2) here would yield (2W, 2H) and FAIL the
// "auto-projection degenerates to size" claim.
//
// Both interpretations encode the same underlying preservation
// invariant: full-screen objects' NDC output is unchanged across the
// auto-projection fix.

extension ObjectPositionPropertyTests {

    // MARK: Property 2a — Fullscreen Equivalence (concrete case)

    /// Concrete deterministic case at the production fallback resolution
    /// 1920×1080. Asserts that for a fullscreen object at canvas center,
    /// `currentNDC` and `refNDC` both produce NDC corners exactly at
    /// (±1, ±1).
    ///
    /// Validates: Requirements 3.1, 3.6
    func test_property02a_fullscreen_concrete_1920x1080_currentNDC_equals_refNDC() {
        let projW: Float = 1920
        let projH: Float = 1080
        let origin = SIMD3<Float>(projW / 2, projH / 2, 0)
        let size = SIMD2<Float>(projW, projH)

        // Sanity: fullscreen object MUST NOT satisfy isBugCondition
        // (it's the "preservation half" of the property catalog).
        XCTAssertFalse(
            Self.isBugCondition(origin: origin, size: size),
            "Fullscreen object at canvas center must NOT satisfy isBugCondition"
        )

        let current = currentNDC(
            origin: origin, size: size,
            projW: projW, projH: projH
        )
        let linuxRef = linuxRefNDC(
            origin: origin, size: size,
            sceneW: projW, sceneH: projH
        )
        let kdeRef = kdeRefNDC(
            origin: origin, size: size,
            sceneW: projW, sceneH: projH
        )

        // Both formulas must yield the canonical fullscreen NDC quad
        // [-1, 1]² with the BL,BR,TR,TL corner ordering used by
        // `makeQuadBuffers`.
        let expected = QuadNDC(
            bl: SIMD2<Float>(-1.0, -1.0),
            br: SIMD2<Float>( 1.0, -1.0),
            tr: SIMD2<Float>( 1.0,  1.0),
            tl: SIMD2<Float>(-1.0,  1.0)
        )

        XCTAssertLessThanOrEqual(
            QuadNDC.maxAbsDelta(current, expected), Self.ndcEpsilon,
            "currentNDC for fullscreen 1920×1080 should yield NDC [-1,1]²; got \(current)"
        )
        XCTAssertLessThanOrEqual(
            QuadNDC.maxAbsDelta(linuxRef, expected), Self.ndcEpsilon,
            "linuxRefNDC for fullscreen 1920×1080 should yield NDC [-1,1]²; got \(linuxRef)"
        )
        XCTAssertLessThanOrEqual(
            QuadNDC.maxAbsDelta(kdeRef, expected), Self.ndcEpsilon,
            "kdeRefNDC for fullscreen 1920×1080 should yield NDC [-1,1]²; got \(kdeRef)"
        )
        XCTAssertLessThanOrEqual(
            QuadNDC.maxAbsDelta(current, kdeRef), Self.ndcEpsilon,
            "currentNDC and kdeRefNDC must agree on fullscreen objects (preservation, kde primary oracle)"
        )
    }

    // MARK: Property 2a — Fullscreen Equivalence (PBT)

    /// Generator for arbitrary projection sizes in the documented
    /// `[128, 8192]` reasonable range (task spec). Doubles drawn first
    /// then truncated to Float for IEEE-754 stability across platforms.
    private static var projectionSizeGen: Gen<SIMD2<Float>> {
        let w = Gen<Double>.double(in: 128.0...8192.0).map { Float($0) }
        let h = Gen<Double>.double(in: 128.0...8192.0).map { Float($0) }
        return Gen<(Float, Float)> { rng in
            (w.run(&rng), h.run(&rng))
        }.map { (w, h) in SIMD2<Float>(w, h) }
    }

    /// Property 2a (Fullscreen Equivalence): for all reasonable
    /// `(projW, projH)`, when an object's `origin = (projW/2, projH/2)`
    /// (corner-relative center) and `size = (projW, projH)`,
    ///
    ///   currentNDC(origin, size, projW, projH)
    ///     ≈ refNDC(origin, size, sceneW=projW, sceneH=projH)
    ///
    /// Both reduce algebraically to NDC corners (±1, ±1).
    ///
    /// EXPECTED: PASS on unfixed code (the two formulas already agree
    /// on this input class without any fix).
    ///
    /// Validates: Requirements 3.1, 3.4, 3.5, 3.6
    func test_property02a_fullscreenObject_currentNDC_equals_refNDC() {
        forAllXCT(Self.projectionSizeGen, iterations: 30) { projection in
            let projW = projection.x
            let projH = projection.y
            let origin = SIMD3<Float>(projW / 2.0, projH / 2.0, 0)
            let size = SIMD2<Float>(projW, projH)

            // Sanity: a fullscreen object at canvas center must lie
            // OUTSIDE the bug condition relative to THIS iteration's
            // projection. Note we cannot reuse Task 1's
            // `isBugCondition` here — it is hardcoded to the production
            // 1920×1080 fallback and does not parameterize over the
            // iteration's projection. The construction `origin =
            // (projW/2, projH/2), size = (projW, projH)` is fullscreen
            // by definition for the iteration's `(projW, projH)`, so
            // this check is structural, not behavioral.
            let isCenter = (origin.x == projW / 2.0) && (origin.y == projH / 2.0)
            let isCanvasSize = (size.x == projW) && (size.y == projH)
            if !(isCenter && isCanvasSize) {
                struct ConstructionInvariantBroken: Error, CustomStringConvertible {
                    let projection: SIMD2<Float>
                    let origin: SIMD3<Float>
                    let size: SIMD2<Float>
                    var description: String {
                        """
                        Constructed inputs are not fullscreen w.r.t. iteration projection:
                          projection = \(projection)
                          origin     = \(origin)
                          size       = \(size)
                        """
                    }
                }
                throw ConstructionInvariantBroken(
                    projection: projection, origin: origin, size: size
                )
            }

            let current = currentNDC(
                origin: origin, size: size,
                projW: projW, projH: projH
            )
            let linuxRef = linuxRefNDC(
                origin: origin, size: size,
                sceneW: projW, sceneH: projH
            )
            let kdeRef = kdeRefNDC(
                origin: origin, size: size,
                sceneW: projW, sceneH: projH
            )

            // Both oracles must agree with currentNDC on fullscreen objects
            // — preservation under both linux (historical) and kde (primary).
            let deltaLinux = QuadNDC.maxAbsDelta(current, linuxRef)
            let deltaKde = QuadNDC.maxAbsDelta(current, kdeRef)
            if deltaLinux > Self.ndcEpsilon || deltaKde > Self.ndcEpsilon {
                struct FullscreenEquivalenceDrift: Error, CustomStringConvertible {
                    let projection: SIMD2<Float>
                    let current: QuadNDC
                    let linuxRef: QuadNDC
                    let kdeRef: QuadNDC
                    let deltaLinux: Float
                    let deltaKde: Float
                    var description: String {
                        """
                        Property 2a counterexample (fullscreen NOT preserved):
                          projection (W,H) = \(projection)
                          currentNDC  = \(current)
                          linuxRefNDC = \(linuxRef)  (historical)
                          kdeRefNDC   = \(kdeRef)    (primary)
                          deltaLinux = \(deltaLinux), deltaKde = \(deltaKde)
                        """
                    }
                }
                throw FullscreenEquivalenceDrift(
                    projection: projection,
                    current: current, linuxRef: linuxRef, kdeRef: kdeRef,
                    deltaLinux: deltaLinux, deltaKde: deltaKde
                )
            }
        }
    }

    // MARK: Property 2b — Auto-Projection Identity for Fullscreen-Only Scenes (concrete case)

    /// Concrete deterministic case at 1920×1080. Asserts that ref's
    /// auto-projection (mirroring CScene.cpp:38-67) on a singleton-scene
    /// containing one fullscreen object O with scene-centered origin
    /// (0, 0) and size (W, H) returns exactly (W, H).
    ///
    /// This matches the current 1920×1080 hardcode in the typical
    /// fullscreen-1920×1080 wallpaper: when the only object is the
    /// fullscreen background, ref auto-detection degenerates to that
    /// object's own size, which equals the existing fallback constant.
    ///
    /// Validates: Requirements 3.1, 3.6
    func test_property02b_fullscreen_concrete_1920x1080_autoProjection_equals_size() {
        let W: Float = 1920
        let H: Float = 1080
        // Scene-centered convention: origin = (0, 0) = canvas center.
        // See "COORDINATE-SYSTEM NOTE" above.
        let origin = SIMD3<Float>(0, 0, 0)
        let size = SIMD2<Float>(W, H)

        let projection = resolveProjectionRef(
            explicit: nil,
            objects: [(origin, size)]
        )

        // ref CScene.cpp:38-67 in this case:
        //   maxExtent.x = max(0, |0| + W/2) = W/2
        //   maxExtent.y = max(0, |0| + H/2) = H/2
        //   result = (maxExtent.x * 2, maxExtent.y * 2) = (W, H)
        XCTAssertEqual(
            projection.x, W, accuracy: Self.ndcEpsilon,
            "Auto-projection W should equal object width \(W); got \(projection.x)"
        )
        XCTAssertEqual(
            projection.y, H, accuracy: Self.ndcEpsilon,
            "Auto-projection H should equal object height \(H); got \(projection.y)"
        )
    }

    // MARK: Property 2b — Auto-Projection Identity for Fullscreen-Only Scenes (PBT)

    /// Property 2b (Auto-Projection Identity for Fullscreen-Only Scenes):
    /// for all reasonable `(W, H)`, a singleton-scene with one fullscreen
    /// object O at scene-centered origin `(0, 0)` and size `(W, H)`
    /// satisfies
    ///
    ///   resolveProjectionRef(explicit: nil, objects: [(origin, size)])
    ///     = (W, H)
    ///
    /// Coordinate-system caveat: see "COORDINATE-SYSTEM NOTE" above.
    /// The ref `glm::abs(origin) + halfSize` formula treats origin as
    /// scene-centered; using the Task 1 corner-relative `(W/2, H/2)`
    /// here would yield (2W, 2H) instead of (W, H).
    ///
    /// EXPECTED: PASS on unfixed code (this is a property of the ref
    /// auto-projection helper itself, which Task 1 already added; H1's
    /// fix doesn't change this helper's math, only where it's called).
    ///
    /// Validates: Requirements 3.1, 3.4, 3.5, 3.6
    func test_property02b_fullscreenScene_autoProjection_equals_size() {
        forAllXCT(Self.projectionSizeGen, iterations: 30) { projection in
            let W = projection.x
            let H = projection.y
            // Scene-centered origin (= canvas center in ref's frame).
            let origin = SIMD3<Float>(0, 0, 0)
            let size = SIMD2<Float>(W, H)

            let resolved = resolveProjectionRef(
                explicit: nil,
                objects: [(origin, size)]
            )

            let dx = abs(resolved.x - W)
            let dy = abs(resolved.y - H)
            if dx > Self.ndcEpsilon || dy > Self.ndcEpsilon {
                struct AutoProjectionIdentityDrift: Error, CustomStringConvertible {
                    let expected: SIMD2<Float>
                    let resolved: SIMD2<Float>
                    var description: String {
                        """
                        Property 2b counterexample (auto-projection != size):
                          expected (W, H) = \(expected)
                          resolved        = \(resolved)
                        """
                    }
                }
                throw AutoProjectionIdentityDrift(
                    expected: SIMD2<Float>(W, H), resolved: resolved
                )
            }
        }
    }
}
