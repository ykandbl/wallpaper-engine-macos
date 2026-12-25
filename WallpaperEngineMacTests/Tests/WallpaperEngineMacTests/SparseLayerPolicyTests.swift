import XCTest
import simd
@testable import WallpaperEngineMacSourcesUnderTest

final class SparseLayerPolicyTests: XCTestCase {
    private typealias Policy = WESparseLayerPolicy
    private let w = 1024
    private func bounds(_ points: [(Int, Int, UInt32)]) -> WETexturePixelBounds? {
        var pixels = [UInt32](repeating: 0, count: w * w)
        for (x,y,value) in points { pixels[y * w + x] = value }
        return pixels.withUnsafeBytes { Policy.support($0, width: w, height: w) }
    }
    private var constants: [String: WESceneSettingValue] {
        ["strength": .double(0.1), "speed": .int(1), "bounds": .string("0 1"), "friction": .string("1 1")]
    }
    func testEnergySavingEnablesSparseLayersByDefault() {
        XCTAssertTrue(Policy.isEnabled(for: PowerControlSettings().sceneOptimizationMode))
        XCTAssertTrue(Policy.isEnabled(for: .energySaving))
    }
    func testPixelExactNeverEnablesSparseLayers() {
        XCTAssertFalse(Policy.isEnabled(for: .pixelExact))
    }
    func testEmptyAndDenseKeepFullPath() {
        XCTAssertNil(bounds([]))
        XCTAssertNil(bounds([(0,0,1),(1023,1023,1)]))
        XCTAssertNil(bounds([(30,30,1),(960,960,1)]))
    }
    func testTransparentRGBAndSingleAlphaUnitsCount() throws {
        let b = try XCTUnwrap(bounds([(100,140,0x00ff0000),(200,160,0x01000000),(170,180,1)]))
        XCTAssertEqual([b.minX, b.minY, b.maxX, b.maxY], [96,136,205,185])
    }
    func testRepeatSeamAlwaysFallsBack() {
        for (x,y) in [(0,512),(1023,512),(512,3),(512,1020)] {
            XCTAssertNil(bounds([(x,y,1)]))
        }
    }
    func testTruncatedBufferAndInvalidDimensions() {
        let bytes = [UInt8](repeating: 1, count: 256)
        bytes.withUnsafeBytes { p in
            for size in [0,8,1024,Int.max] {
                XCTAssertNil(Policy.support(p, width: size, height: size))
            }
        }
    }
    func testEnvelopeExpandsBothAxesAndClamps() throws {
        let b = try XCTUnwrap(bounds([(10,10,1),(60,80,1)]))
        let q = try XCTUnwrap(Policy.shakeSupport(b,constants: constants))
        XCTAssertEqual([q.minX,q.minY,q.maxX,q.maxY],[0,0,90,110])
    }
    func testRejectsUnauditedConstants() throws {
        let b = try XCTUnwrap(bounds([(512,512,1)]))
        for x: WESceneSettingValue in [.double(.nan), .double(.infinity), .double(-0.26), .string("0.1"), .null] {
            var c = constants
            c["strength"] = x
            XCTAssertNil(Policy.shakeSupport(b, constants:c))
        }
        for key in ["speed","friction","strength","bounds"] {
            var c = constants
            c[key] = nil
            XCTAssertNil(Policy.shakeSupport(b, constants:c))
        }
        var c = constants
        c["g_Amp"] = .int(1)
        XCTAssertNil(Policy.shakeSupport(b, constants:c))
    }
    func testCompositeRejectsPerspectiveLargeShiftAndScale() throws {
        let b = try XCTUnwrap(bounds([(510,400,1)]))
        var m = matrix_identity_float4x4
        m.columns.0.x = 1 / 512
        m.columns.1.y = 1 / 512
        m.columns.3.x = 12 / 512
        let box = try XCTUnwrap(Policy.compositeSupport(b,mvp:m))
        XCTAssertEqual(box.maxX,b.maxX+18)
        m.columns.3.x = 17 / 512
        XCTAssertNil(Policy.compositeSupport(b,mvp:m))
        m.columns.3.x = 0
        m.columns.1.w = 0.0001
        XCTAssertNil(Policy.compositeSupport(b,mvp:m))
        m.columns.1.w = 0
        m.columns.0.x *= 1.2
        XCTAssertNil(Policy.compositeSupport(b,mvp:m))
    }
    func testWrongProgramNeverInheritsCertificate() {
        let vertex = "b15e14be274bc41d01341c70506099bac0a36cf6274ade821066f4fdd07c868a"
        let fragment = "7580d67724a7adcfd57626390e1950f60a76a5af1f38835604a1d09718da67cf"
        XCTAssertTrue(Policy.isPlainImage(vertex:vertex,fragment:fragment))
        XCTAssertFalse(Policy.isPlainImage(vertex:vertex,fragment:fragment + "0"))
        XCTAssertFalse(Policy.isBoundedShake(vertex:vertex,fragment:fragment))
    }
}
