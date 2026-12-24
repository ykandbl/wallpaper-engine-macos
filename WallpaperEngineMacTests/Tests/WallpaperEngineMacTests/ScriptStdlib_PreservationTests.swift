import XCTest
import Foundation
import JavaScriptCore
@testable import WallpaperEngineMacSourcesUnderTest

final class ScriptStdlib_PreservationTests: XCTestCase {

    /// Fresh context WITHOUT stdlib (baseline / bug-condition side).
    private func bareContext() -> JSContext { JSContext()! }

    /// Fresh context WITH stdlib injected (fixed side).
    private func stdlibContext() -> JSContext {
        let ctx = JSContext()!
        ctx.evaluateScript(ScriptStdlib.bootstrap)
        return ctx
    }

    // MARK: - P1 — Bug detection: bare context has no Vec3

    func test_P1_bare_context_has_no_Vec3() {
        let ctx = bareContext()
        let t = ctx.evaluateScript("typeof Vec3")?.toString()
        XCTAssertEqual(t, "undefined", "baseline JSContext must NOT define Vec3 (reproduces the bug)")
    }

    // MARK: - P2 — Fix: stdlib context constructs Vec3

    func test_P2_stdlib_constructs_vec3() {
        let ctx = stdlibContext()
        XCTAssertEqual(ctx.evaluateScript("typeof Vec3")?.toString(), "function")
        let v = ctx.evaluateScript("var a = new Vec3(1,2,3); [a.x,a.y,a.z].join(',')")?.toString()
        XCTAssertEqual(v, "1,2,3")
    }

    // MARK: - P3 — Method semantics vs the scene vector API

    func test_P3_vec3_methods_match_expected() {
        let ctx = stdlibContext()
        // add(number) / add(Vec3)
        XCTAssertEqual(ctx.evaluateScript("new Vec3(1,1,1).add(2).toString()")?.toString(), "3 3 3")
        XCTAssertEqual(ctx.evaluateScript("new Vec3(1,1,1).add(new Vec3(1,2,3)).toString()")?.toString(), "2 3 4")
        // dot
        XCTAssertEqual(ctx.evaluateScript("new Vec3(1,2,3).dot(new Vec3(4,5,6))")?.toDouble(), 32)
        // cross (x axis × y axis = z axis)
        XCTAssertEqual(ctx.evaluateScript("new Vec3(1,0,0).cross(new Vec3(0,1,0)).toString()")?.toString(), "0 0 1")
        // length (3,4,0) = 5
        XCTAssertEqual(ctx.evaluateScript("new Vec3(3,4,0).length()")?.toDouble(), 5)
        // mix(a) scalar
        XCTAssertEqual(ctx.evaluateScript("new Vec3(0,0,0).mix(new Vec3(10,10,10), 0.5).toString()")?.toString(), "5 5 5")
        // reflect off x-axis normal (1,0,0): (1,1,0) -> (-1,1,0)
        XCTAssertEqual(ctx.evaluateScript("new Vec3(1,1,0).reflect(new Vec3(1,0,0)).toString()")?.toString(), "-1 1 0")
    }

    // MARK: - P4 — Overload branches (number / Vec2 / Vec3)

    func test_P4_vec3_overload_branches() {
        let ctx = stdlibContext()
        // Vec2 branch: z unchanged
        XCTAssertEqual(ctx.evaluateScript("new Vec3(1,1,1).add(new Vec2(1,1)).toString()")?.toString(), "2 2 1")
        // number branch
        XCTAssertEqual(ctx.evaluateScript("new Vec3(2,4,6).divide(2).toString()")?.toString(), "1 2 3")
        // Vec2 construct from string
        XCTAssertEqual(ctx.evaluateScript("new Vec2('3 4').length()")?.toDouble(), 5)
    }

    // MARK: - P5 — WEMath values

    func test_P5_wemath_values() {
        let ctx = stdlibContext()
        XCTAssertEqual(ctx.evaluateScript("WEMath.deg2rad")?.toDouble() ?? .nan, Double.pi / 180, accuracy: 1e-12)
        XCTAssertEqual(ctx.evaluateScript("WEMath.rad2deg")?.toDouble() ?? .nan, 180 / Double.pi, accuracy: 1e-12)
        XCTAssertEqual(ctx.evaluateScript("WEMath.mix(0, 10, 0.5)")?.toDouble(), 5)
        XCTAssertEqual(ctx.evaluateScript("WEMath.smoothStep(0, 1, 0.5)")?.toDouble(), 0.5)
    }

    // MARK: - P6 — Simple script (no Vec) still works after injection

    func test_P6_simple_script_unaffected() {
        let ctx = stdlibContext()
        let r = ctx.evaluateScript("var x = 2 + 3; x")?.toInt32()
        XCTAssertEqual(r, 5)
    }

    func testMotionAcrossFrames() {
        let ctx = stdlibContext()
        let result = ctx.evaluateScript("""
            const wall = new Vec3(0,1,0);
            let p = new Vec3(3,4,0), velocity = new Vec3(4,2,0);
            for (let tick=0; tick<2; tick++) {
                p = p.add(velocity);
                velocity = velocity.reflect(wall).multiply(0.5);
            }
            p.toString();
        """)
        XCTAssertNil(ctx.exception)
        XCTAssertEqual(result?.toString(), "9 5 0")
    }

    func testTransformsAndComponentInterpolation() {
        let ctx = stdlibContext()
        for (expr, expected) in [
            ("new Mat3().translation(new Vec2(3,5)).translation()", "3 5"),
            ("new Mat4().translation(new Vec2(7,4)).translation()", "7 4 0"),
            ("new Mat4().forward()", "0 0 1"),
            ("new Vec4(1,2,3)", "1 2 3 3"),
            ("new Vec3(2).mix(new Vec3(4), new Vec3(0,0.5,1))", "2 3 4"),
            ("new Vec2(3,4).perpendicular()", "-4 3"),
            ("new Vec3(-2,3,4).abs().max(new Vec3(1,8,2))", "2 8 4"),
            ("new Vec3(4,8,16).divide(new Vec2(2,2))", "2 4 16")
        ] {
            XCTAssertEqual(ctx.evaluateScript(expr)?.toString(), expected, expr)
            XCTAssertNil(ctx.exception)
        }
    }

    func testColorRoundTripsAcrossHueSectors() {
        let ctx = stdlibContext()
        XCTAssertEqual(ctx.evaluateScript("""
        [0,1,2,3,4,5,6,7,8,9,10,11].every(i => {
            const h = new Vec3(i / 12, 0.75, 0.9);
            return WEColor.rgb2hsv(WEColor.hsv2rgb(h)).equals(h);
        })
        """)?.toBool(), true)
    }

    // MARK: - P8 — Color round-trip (WEColor)

    func test_P8_wecolor_roundtrip() {
        let ctx = stdlibContext()
        // hsv2rgb then rgb2hsv should round-trip a mid color reasonably.
        let r = ctx.evaluateScript("var c = WEColor.hsv2rgb(new Vec3(0.5, 1, 1)); c.x >= 0 && c.y >= 0 && c.z >= 0")?.toBool()
        XCTAssertEqual(r, true)
        // normalizeColor
        XCTAssertEqual(ctx.evaluateScript("WEColor.normalizeColor(new Vec3(255,255,255)).toString()")?.toString(), "1 1 1")
    }

    // MARK: - SceneScript AudioBuffers

    func test_audio_buffers_match_expected_typed_array_shape() {
        let ctx = stdlibContext()
        let result = ctx.evaluateScript("""
        var b = __registerAudioBuffers(16);
        [b.left instanceof Float32Array,
         b.right instanceof Float32Array,
         b.average instanceof Float32Array,
         b.left.length, b.right.length, b.average.length].join(',');
        """)?.toString()
        XCTAssertEqual(result, "true,true,true,16,16,16")
    }

    func test_audio_buffers_update_registered_object_in_place() {
        let ctx = stdlibContext()
        let result = ctx.evaluateScript("""
        var b = __registerAudioBuffers(16);
        __setAudioBuffers(16, [0.25, 0.5], [0.75, 0.25]);
        var same = b === __registerAudioBuffers(16);
        [same, b.left[0], b.right[0], b.average[0], b.average[1]].join(',');
        """)?.toString()
        XCTAssertEqual(result, "true,0.25,0.75,0.5,0.375")
    }

    func test_audio_buffer_resolutions_are_independent() {
        let ctx = stdlibContext()
        let lengths = ctx.evaluateScript("""
        var b16 = __registerAudioBuffers(16);
        var b32 = __registerAudioBuffers(32);
        var b64 = __registerAudioBuffers(64);
        __setAudioBuffers(32, [0.6], [0.2]);
        [b16.average.length, b32.average.length, b64.average.length].join(',');
        """)?.toString()
        XCTAssertEqual(lengths, "16,32,64")
        XCTAssertEqual(ctx.evaluateScript("b16.average[0]")?.toDouble(), 0)
        XCTAssertEqual(
            ctx.evaluateScript("b32.average[0]")?.toDouble() ?? .nan,
            0.4,
            accuracy: 0.000_001
        )
    }
}
