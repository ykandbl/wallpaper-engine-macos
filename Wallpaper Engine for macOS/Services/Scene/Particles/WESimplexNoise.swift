//
//  WESimplexNoise.swift
//  Wallpaper Engine for macOS
//
//  3D simplex noise + curl noise for particle turbulence.
//  Standard Stefan Gustavson / Ken Perlin algorithm, ported to Swift.
//
//  Curl noise samples the gradient of three offset Perlin fields and
//  takes the cross-axis derivatives, producing a divergence-free vector
//  field that gives smooth swirling motion.
//
//  Pure Foundation — safe in SPM test harness.
//

import Foundation
import simd

public enum WESimplexNoise {

    /// 3D simplex noise. Returns a value in roughly [-1, 1].
    public static func noise3D(_ x: Float, _ y: Float, _ z: Float) -> Float {
        // Skew the input space to determine which simplex cell we're in
        let F3: Float = 1.0 / 3.0
        let G3: Float = 1.0 / 6.0

        let s = (x + y + z) * F3
        let i = floor(x + s)
        let j = floor(y + s)
        let k = floor(z + s)

        let t = (i + j + k) * G3
        let X0 = i - t
        let Y0 = j - t
        let Z0 = k - t
        let x0 = x - X0
        let y0 = y - Y0
        let z0 = z - Z0

        // Determine which simplex we are in
        var i1: Int = 0, j1: Int = 0, k1: Int = 0
        var i2: Int = 0, j2: Int = 0, k2: Int = 0

        if x0 >= y0 {
            if y0 >= z0 {
                i1 = 1; j1 = 0; k1 = 0
                i2 = 1; j2 = 1; k2 = 0
            } else if x0 >= z0 {
                i1 = 1; j1 = 0; k1 = 0
                i2 = 1; j2 = 0; k2 = 1
            } else {
                i1 = 0; j1 = 0; k1 = 1
                i2 = 1; j2 = 0; k2 = 1
            }
        } else {
            if y0 < z0 {
                i1 = 0; j1 = 0; k1 = 1
                i2 = 0; j2 = 1; k2 = 1
            } else if x0 < z0 {
                i1 = 0; j1 = 1; k1 = 0
                i2 = 0; j2 = 1; k2 = 1
            } else {
                i1 = 0; j1 = 1; k1 = 0
                i2 = 1; j2 = 1; k2 = 0
            }
        }

        let x1 = x0 - Float(i1) + G3
        let y1 = y0 - Float(j1) + G3
        let z1 = z0 - Float(k1) + G3
        let x2 = x0 - Float(i2) + 2.0 * G3
        let y2 = y0 - Float(j2) + 2.0 * G3
        let z2 = z0 - Float(k2) + 2.0 * G3
        let x3 = x0 - 1.0 + 3.0 * G3
        let y3 = y0 - 1.0 + 3.0 * G3
        let z3 = z0 - 1.0 + 3.0 * G3

        let ii = Int(i) & 255
        let jj = Int(j) & 255
        let kk = Int(k) & 255

        let gi0 = Self.permMod12[ii + Self.perm[jj + Self.perm[kk]]]
        let gi1 = Self.permMod12[ii + i1 + Self.perm[jj + j1 + Self.perm[kk + k1]]]
        let gi2 = Self.permMod12[ii + i2 + Self.perm[jj + j2 + Self.perm[kk + k2]]]
        let gi3 = Self.permMod12[ii + 1 + Self.perm[jj + 1 + Self.perm[kk + 1]]]

        // Calculate the contribution from the four corners
        var n0: Float = 0, n1: Float = 0, n2: Float = 0, n3: Float = 0

        var t0 = 0.6 - x0*x0 - y0*y0 - z0*z0
        if t0 >= 0 {
            t0 *= t0
            n0 = t0 * t0 * dot3(grad3[gi0], x0, y0, z0)
        }
        var t1 = 0.6 - x1*x1 - y1*y1 - z1*z1
        if t1 >= 0 {
            t1 *= t1
            n1 = t1 * t1 * dot3(grad3[gi1], x1, y1, z1)
        }
        var t2 = 0.6 - x2*x2 - y2*y2 - z2*z2
        if t2 >= 0 {
            t2 *= t2
            n2 = t2 * t2 * dot3(grad3[gi2], x2, y2, z2)
        }
        var t3 = 0.6 - x3*x3 - y3*y3 - z3*z3
        if t3 >= 0 {
            t3 *= t3
            n3 = t3 * t3 * dot3(grad3[gi3], x3, y3, z3)
        }

        return 32.0 * (n0 + n1 + n2 + n3)
    }

    /// XY curl of a scalar stream function. The third coordinate animates
    /// the field. Planar systems need four scalar samples, not a 3D curl.
    static func planarCurl(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let h: Float = 1.0 / 64
        let dx = noise3D(p.x + h, p.y, p.z) - noise3D(p.x - h, p.y, p.z)
        let dy = noise3D(p.x, p.y + h, p.z) - noise3D(p.x, p.y - h, p.z)
        // The caller normalizes the direction, so the common 2h cancels.
        return SIMD3(dy, -dx, 0)
    }

    /// 3D curl noise — divergence-free vector field for organic motion.
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Utils/NoiseUtils.h curlNoise().
    /// Uses Perlin noise (not simplex) with epsilon=1e-4, matching ref exactly.
    public static func curlNoise(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 1e-4

        let dx = SIMD3<Float>(e, 0, 0)
        let dy = SIMD3<Float>(0, e, 0)
        let dz = SIMD3<Float>(0, 0, e)

        let x0 = perlinNoiseVec3(p - dx)
        let x1 = perlinNoiseVec3(p + dx)
        let y0 = perlinNoiseVec3(p - dy)
        let y1 = perlinNoiseVec3(p + dy)
        let z0 = perlinNoiseVec3(p - dz)
        let z1 = perlinNoiseVec3(p + dz)

        let cx = (y1.z - y0.z) - (z1.y - z0.y)
        let cy = (z1.x - z0.x) - (x1.z - x0.z)
        let cz = (x1.y - x0.y) - (y1.x - y0.x)

        return SIMD3<Float>(cx, cy, cz) / (2.0 * e)
    }

    // MARK: - Perlin noise (matches ref NoiseUtils.h)

    /// 3D Perlin noise returning vec3 (3 independent samples with ref's offsets).
    /// Mirrors NoiseUtils.h perlinNoiseVec3().
    private static func perlinNoiseVec3(_ p: SIMD3<Float>) -> SIMD3<Float> {
        return SIMD3<Float>(
            perlinNoise(Double(p.x), Double(p.y), Double(p.z)),
            perlinNoise(Double(p.x) + 89.2, Double(p.y) + 33.1, Double(p.z) + 57.3),
            perlinNoise(Double(p.x) + 100.3, Double(p.y) + 120.1, Double(p.z) + 142.2)
        )
    }

    /// Evaluate one unit cell as two interpolated planes. The permutation
    /// and order of interpolation keep existing particle paths deterministic.
    private static func perlinNoise(_ x: Double, _ y: Double, _ z: Double) -> Float {
        let origin = SIMD3(floor(x), floor(y), floor(z))
        let local = SIMD3(x, y, z) - origin
        let cell = SIMD3(Int(origin.x) & 255, Int(origin.y) & 255, Int(origin.z) & 255)

        func weight(_ t: Double) -> Double {
            let curve = (6 * t - 15) * t + 10
            return (t * t * t) * curve
        }

        func corner(_ i: Int, _ j: Int, _ k: Int) -> Double {
            let column = perm[cell.x + i] + cell.y + j
            let direction = perm[perm[column] + cell.z + k] & 15
            let delta = local - SIMD3(Double(i), Double(j), Double(k))
            let first = direction < 8 ? delta.x : delta.y
            let second: Double
            switch direction {
            case 0...3: second = delta.y
            case 12, 14: second = delta.x
            default: second = delta.z
            }
            let signed = direction & 1 == 0 ? first : -first
            return direction & 2 == 0 ? signed + second : signed - second
        }

        let wx = weight(local.x), wy = weight(local.y)
        func plane(_ k: Int) -> Double {
            func row(_ j: Int) -> Double {
                let left = corner(0, j, k)
                return left + wx * (corner(1, j, k) - left)
            }
            let bottom = row(0)
            return bottom + wy * (row(1) - bottom)
        }
        let back = plane(0)
        return Float(back + weight(local.z) * (plane(1) - back))
    }

    // MARK: - Permutation table (Ken Perlin's standard)

    private static let perm: [Int] = {
        let base: [Int] = [
            151,160,137,91,90,15,131,13,201,95,96,53,194,233,7,225,140,36,103,
            30,69,142,8,99,37,240,21,10,23,190,6,148,247,120,234,75,0,26,197,
            62,94,252,219,203,117,35,11,32,57,177,33,88,237,149,56,87,174,20,
            125,136,171,168,68,175,74,165,71,134,139,48,27,166,77,146,158,231,
            83,111,229,122,60,211,133,230,220,105,92,41,55,46,245,40,244,102,
            143,54,65,25,63,161,1,216,80,73,209,76,132,187,208,89,18,169,200,
            196,135,130,116,188,159,86,164,100,109,198,173,186,3,64,52,217,
            226,250,124,123,5,202,38,147,118,126,255,82,85,212,207,206,59,227,
            47,16,58,17,182,189,28,42,223,183,170,213,119,248,152,2,44,154,
            163,70,221,153,101,155,167,43,172,9,129,22,39,253,19,98,108,110,
            79,113,224,232,178,185,112,104,218,246,97,228,251,34,242,193,238,
            210,144,12,191,179,162,241,81,51,145,235,249,14,239,107,49,192,
            214,31,181,199,106,157,184,84,204,176,115,121,50,45,127,4,150,254,
            138,236,205,93,222,114,67,29,24,72,243,141,128,195,78,66,215,61,
            156,180
        ]
        return base + base  // double for wrap-free indexing
    }()

    private static let permMod12: [Int] = perm.map { $0 % 12 }

    private static let grad3: [SIMD3<Float>] = [
        SIMD3<Float>(1,1,0), SIMD3<Float>(-1,1,0), SIMD3<Float>(1,-1,0), SIMD3<Float>(-1,-1,0),
        SIMD3<Float>(1,0,1), SIMD3<Float>(-1,0,1), SIMD3<Float>(1,0,-1), SIMD3<Float>(-1,0,-1),
        SIMD3<Float>(0,1,1), SIMD3<Float>(0,-1,1), SIMD3<Float>(0,1,-1), SIMD3<Float>(0,-1,-1)
    ]

    @inline(__always)
    private static func dot3(_ g: SIMD3<Float>, _ x: Float, _ y: Float, _ z: Float) -> Float {
        return g.x * x + g.y * y + g.z * z
    }
}
