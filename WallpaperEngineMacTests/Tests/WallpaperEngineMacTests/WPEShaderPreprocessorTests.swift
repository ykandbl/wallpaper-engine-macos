//
//  WPEShaderPreprocessorTests.swift
//  WallpaperEngineMacTests
//
//  Property-based and example tests for WPEShaderPreprocessor.
//
//  P6: Word-boundary macro replacement — WPE macros (texSample2D,
//      CAST3, frac, etc.) are injected as #define, not string-replaced.
//      Verify they appear in the header.
//
//  P7: Define injection — user combo defines appear in the output header.
//
//  Validates: Properties P6, P7 (Requirement 5.6)
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class WPEShaderPreprocessorTests: XCTestCase {

    // MARK: - P6: Macro defines present in header

    /// Validates: Property 6 (Requirement 5.6)
    ///
    /// The generated header must contain all WPE compatibility macros.
    func test_property06_headerContainsMacros() throws {
        let input = WPEShaderPreprocessor.Input(
            source: "void main() {}",
            stage: .fragment,
            defines: [:],
            resolveInclude: { _ in "" }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)

        let requiredMacros = [
            "#define texSample2D texture",
            "#define texSample2DLod textureLod",
            "#define CAST2(x) (vec2(x))",
            "#define CAST3(x) (vec3(x))",
            "#define CAST4(x) (vec4(x))",
            "#define CAST3X3(x) (mat3(x))",
            "#define frac fract",
            "#define mul(x, y) ((y) * (x))",
            "#define saturate(x) (clamp(x, 0.0, 1.0))",
            "#define lerp mix",
            "#define atan2 atan",
            "#define GLSL 1",
        ]
        for macro in requiredMacros {
            XCTAssertTrue(output.glsl330.contains(macro),
                          "Missing macro: \(macro)")
        }
    }

    /// Validates: Property 6 — vertex stage defines
    func test_property06_vertexStageDefines() throws {
        let input = WPEShaderPreprocessor.Input(
            source: "attribute vec3 a_Position;\nvarying vec2 v_TexCoord;\nvoid main() {}",
            stage: .vertex,
            defines: [:],
            resolveInclude: { _ in "" }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)
        XCTAssertTrue(output.glsl330.contains("#define attribute in"))
        XCTAssertTrue(output.glsl330.contains("#define varying out"))
        XCTAssertFalse(output.glsl330.contains("out vec4 out_FragColor"))
    }

    /// Validates: Property 6 — fragment stage defines
    func test_property06_fragmentStageDefines() throws {
        let input = WPEShaderPreprocessor.Input(
            source: "varying vec2 v_TexCoord;\nvoid main() { gl_FragColor = vec4(1); }",
            stage: .fragment,
            defines: [:],
            resolveInclude: { _ in "" }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)
        XCTAssertTrue(output.glsl330.contains("out vec4 out_FragColor;"))
        XCTAssertTrue(output.glsl330.contains("#define varying in"))
        // gl_FragColor should be replaced
        XCTAssertTrue(output.glsl330.contains("out_FragColor = vec4(1)"))
        XCTAssertFalse(output.glsl330.contains("gl_FragColor"))
    }

    // MARK: - P7: Define injection

    /// Validates: Property 7 (Requirement 5.6)
    ///
    /// User combo defines must appear in the output.
    func test_property07_defineInjection() throws {
        let iterations = 50
        for _ in 0..<iterations {
            let comboName = "COMBO_\(Int.random(in: 0...999))"
            let comboValue = Int.random(in: 0...10)
            let input = WPEShaderPreprocessor.Input(
                source: "void main() {}",
                stage: .vertex,
                defines: [comboName: comboValue],
                resolveInclude: { _ in "" }
            )
            let output = try WPEShaderPreprocessor.preprocess(input)
            XCTAssertTrue(
                output.glsl330.contains("#define \(comboName) \(comboValue)"),
                "Missing define: \(comboName) = \(comboValue)"
            )
        }
    }

    // MARK: - Metadata stripping

    func test_stripsCOMBOComments() throws {
        let source = """
        // [COMBO] {"material":"ui_editor_properties_lighting","combo":"LIGHTING","default":0}
        // [COMBO] {"material":"ui_editor_properties_reflection","combo":"REFLECTION","default":0}
        uniform sampler2D g_Texture0; // {"label":"albedo","nonremovable":true}
        void main() {}
        """
        let input = WPEShaderPreprocessor.Input(
            source: source, stage: .fragment, defines: [:],
            resolveInclude: { _ in "" }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)
        XCTAssertFalse(output.glsl330.contains("[COMBO]"))
        XCTAssertFalse(output.glsl330.contains("\"label\""))
        XCTAssertTrue(output.glsl330.contains("uniform sampler2D g_Texture0;"))
    }

    // MARK: - Include expansion

    func test_expandsIncludes() throws {
        let includeContent = "float helper() { return 1.0; }"
        let source = """
        #include "common.h"
        void main() { float x = helper(); }
        """
        let input = WPEShaderPreprocessor.Input(
            source: source, stage: .vertex, defines: [:],
            resolveInclude: { path in
                XCTAssertEqual(path, "common.h")
                return includeContent
            }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)
        XCTAssertTrue(output.glsl330.contains("float helper()"))
        XCTAssertFalse(output.glsl330.contains("#include"))
    }

    func test_includeDepthLimit() {
        let source = "#include \"recursive.h\""
        let input = WPEShaderPreprocessor.Input(
            source: source, stage: .vertex, defines: [:],
            resolveInclude: { _ in "#include \"recursive.h\"" }
        )
        XCTAssertThrowsError(try WPEShaderPreprocessor.preprocess(input)) { error in
            guard case WPEShaderPreprocessor.PreprocessError.includeDepthExceeded = error else {
                XCTFail("Expected includeDepthExceeded, got \(error)")
                return
            }
        }
    }

    /// Validates m6 fix: include must be hoisted ABOVE any #if block
    /// that contains the latest uniform/varying/attribute declaration,
    /// not inserted INSIDE the block. Mirrors waterwaves.vert layout
    /// where the last `varying vec3 v_TexCoordPerspective;` lives inside
    /// `#if PERSPECTIVE == 1 ... #endif` block. With PERSPECTIVE=0 the
    /// block is excluded — if the include lands inside it, functions in
    /// the include are unreachable from main() and glslang reports
    /// "undeclared identifier". The hoist must put the include BEFORE
    /// `#if PERSPECTIVE`.
    func test_includesHoistedAboveIfBlockWithLastUniform() throws {
        let source = """
        #include "common.h"

        uniform mat4 g_Top;

        #if PERSPECTIVE == 1
        uniform vec2 g_Inner;
        varying vec3 v_Inner;
        #endif

        void main() {}
        """
        let input = WPEShaderPreprocessor.Input(
            source: source, stage: .vertex, defines: [:],
            resolveInclude: { _ in "vec2 helper(vec2 v) { return v; }" }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)
        // The include body marker `vec2 helper` must appear BEFORE
        // `#if PERSPECTIVE` in the output, not after.
        guard let includeAt = output.glsl330.range(of: "vec2 helper")?.lowerBound,
              let ifBlockAt = output.glsl330.range(of: "#if PERSPECTIVE")?.lowerBound else {
            XCTFail("output missing markers; output was:\n\(output.glsl330)")
            return
        }
        XCTAssertLessThan(includeAt, ifBlockAt,
                          "include body should be hoisted above #if PERSPECTIVE; output was:\n\(output.glsl330)")
    }

    /// Mirrors waterwaves.vert exactly from the asset bundle. If we
    /// can read the file, drive a real preprocess and assert that the
    /// include body lands above the `#if PERSPECTIVE == 1` block.
    func test_includesHoistedAboveSecondIfBlockReal() throws {
        let assetVert = TestEnvironment.path("OWE_ASSETS", "effects/waterwaves/shaders/effects/waterwaves.vert")
        let fm = FileManager.default
        guard fm.fileExists(atPath: assetVert) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }

        let vertSource = try String(contentsOfFile: assetVert, encoding: .utf8)
        let resolver: @Sendable (String) throws -> String = { name in
            if name == "common.h" {
                return "vec2 rotateVec2(vec2 v, float r) { return v; }"
            }
            return "// stub for \(name)"
        }
        let input = WPEShaderPreprocessor.Input(
            source: vertSource, stage: .vertex,
            defines: ["DUALWAVES": 0, "PERSPECTIVE": 0],
            resolveInclude: resolver
        )
        let output = try WPEShaderPreprocessor.preprocess(input)

        guard let funcAt = output.glsl330.range(of: "vec2 rotateVec2")?.lowerBound,
              let perspectiveAt = output.glsl330.range(of: "#if PERSPECTIVE")?.lowerBound else {
            XCTFail("output missing markers; output was:\n\(output.glsl330)")
            return
        }
        XCTAssertLessThan(funcAt, perspectiveAt,
                          "rotateVec2 must be hoisted above #if PERSPECTIVE; output was:\n\(output.glsl330)")
    }

    /// Mirrors waterwaves.vert exactly: TWO consecutive #if blocks
    /// (`#if DUALWAVES` first, then `#if PERSPECTIVE` containing the last
    /// varying). The hoist must reach the OUTER block of the LAST one,
    /// not stop at the first.
    func test_includesHoistedAboveSecondIfBlock() throws {
        let source = """
        #include "common.h"

        uniform mat4 g_Top;

        #if DUALWAVES == 1
        uniform float g_Direction2;
        varying vec2 v_Direction2;
        #endif

        attribute vec3 a_Position;
        varying vec4 v_TexCoord;

        #if PERSPECTIVE == 1
        uniform vec2 g_Point0;
        uniform vec2 g_Point3;
        varying vec3 v_TexCoordPerspective;
        #endif

        void main() {
        #if MASK
            float a = 1.0;
        #else
        #if TIMEOFFSET
            float b = 2.0;
        #endif
        #endif
            vec2 r = helper(vec2(0));
        #if PERSPECTIVE == 1
            float c = 3.0;
        #endif
        }
        """
        let input = WPEShaderPreprocessor.Input(
            source: source, stage: .vertex, defines: [:],
            resolveInclude: { _ in "vec2 helper(vec2 v) { return v; }" }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)
        guard let includeAt = output.glsl330.range(of: "vec2 helper")?.lowerBound,
              let perspectiveAt = output.glsl330.range(of: "#if PERSPECTIVE")?.lowerBound else {
            XCTFail("output missing markers; output was:\n\(output.glsl330)")
            return
        }
        XCTAssertLessThan(includeAt, perspectiveAt,
                          "include body must hoist above #if PERSPECTIVE (the second block); output was:\n\(output.glsl330)")
    }

    // MARK: - Integration: real shader from assets

    func test_integration_genericimage4_vert() throws {
        let assetsPath = TestEnvironment.path("OWE_ASSETS", "shaders")
        let fm = FileManager.default
        guard fm.fileExists(atPath: assetsPath) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }

        let vertSource = try String(contentsOfFile: "\(assetsPath)/genericimage4.vert", encoding: .utf8)
        let input = WPEShaderPreprocessor.Input(
            source: vertSource,
            stage: .vertex,
            defines: ["SKINNING": 0, "MORPHING": 0, "VERTEXCOLOR": 0,
                      "LIGHTING": 0, "REFLECTION": 0, "NORMALMAP": 0,
                      "PBRMASKS": 0, "PRELIGHTING": 0, "PRELIGHTINGDUALVERTEX": 0],
            resolveInclude: { path in
                let fullPath = "\(assetsPath)/\(path)"
                return try String(contentsOfFile: fullPath, encoding: .utf8)
            }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)

        // Should start with #version 330
        XCTAssertTrue(output.glsl330.hasPrefix("#version 330"))
        // Should contain the main function
        XCTAssertTrue(output.glsl330.contains("void main()"))
        // Should not contain raw #include directives
        XCTAssertFalse(output.glsl330.contains("#include"))
        // Should contain the compatibility macros
        XCTAssertTrue(output.glsl330.contains("#define texSample2D texture"))
    }

    func test_integration_composelayer_frag() throws {
        let assetsPath = TestEnvironment.path("OWE_ASSETS", "shaders")
        let fm = FileManager.default
        guard fm.fileExists(atPath: assetsPath) else { throw XCTSkip("Optional local fixture not configured: OWE_ASSETS or OWE_SCENES") }

        let fragSource = try String(contentsOfFile: "\(assetsPath)/composelayer.frag", encoding: .utf8)
        let input = WPEShaderPreprocessor.Input(
            source: fragSource,
            stage: .fragment,
            defines: [:],
            resolveInclude: { path in
                let fullPath = "\(assetsPath)/\(path)"
                return try String(contentsOfFile: fullPath, encoding: .utf8)
            }
        )
        let output = try WPEShaderPreprocessor.preprocess(input)

        // gl_FragColor should be replaced
        XCTAssertFalse(output.glsl330.contains("gl_FragColor"))
        XCTAssertTrue(output.glsl330.contains("out_FragColor"))
        // Should have fragment output declaration
        XCTAssertTrue(output.glsl330.contains("out vec4 out_FragColor;"))
    }
}

extension WPEShaderPreprocessorTests {

    // MARK: - patchForLoopFloatToIntCast

    func test_forLoopFloatToInt_singleIdentInitAndTest() throws {
        let source = """
        uniform float u_MinFreqRange;
        uniform float u_MaxFreqRange;
        void main() {
            for (int i = u_MinFreqRange; i < u_MaxFreqRange; i++) {
                float v = float(i);
            }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertTrue(patched.contains("int(u_MinFreqRange)"),
                      "Init clause should be wrapped; got:\n\(patched)")
        XCTAssertTrue(patched.contains("int(u_MaxFreqRange)"),
                      "Test clause should be wrapped; got:\n\(patched)")
    }

    /// Bare int literal as init must NOT be wrapped (it's already int).
    /// This is the most common shape and must round-trip unchanged.
    func test_forLoopFloatToInt_intLiteralUntouched() throws {
        let source = """
        uniform float u_End;
        void main() {
            for (int i = 0; i < 10; i++) { }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertFalse(patched.contains("int(0)"),
                       "Int literal must not be wrapped; got:\n\(patched)")
        XCTAssertFalse(patched.contains("int(10)"),
                       "Int literal must not be wrapped; got:\n\(patched)")
    }

    /// Identifier that is NOT declared as `uniform float` must not be
    /// wrapped — most identifiers in for-init are already int (loop
    /// counters, constants).
    func test_forLoopFloatToInt_intUniformUntouched() throws {
        let source = """
        uniform int u_End;
        void main() {
            for (int i = 0; i < u_End; i++) { }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertFalse(patched.contains("int(u_End)"),
                       "uniform int must not be wrapped; got:\n\(patched)")
    }

    /// `uniform vec2 / vec3 / vec4` declarations must be ignored — the
    /// patcher must not pick them up as float uniforms.
    func test_forLoopFloatToInt_vec3UniformUntouched() throws {
        let source = """
        uniform vec3 u_Color;
        void main() {
            for (int i = 0; i < 10; i++) { vec3 c = u_Color; }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertEqual(patched, source,
                       "vec3 uniform must not affect for-loop; got:\n\(patched)")
    }

    /// Expression on the RHS (not a bare identifier) must be left alone
    /// in the conservative version.
    func test_forLoopFloatToInt_expressionUntouched() throws {
        let source = """
        uniform float u_Start;
        uniform float u_End;
        void main() {
            for (int i = u_Start + 1; i < u_End * 2; i++) { }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertFalse(patched.contains("int(u_Start + 1)"),
                       "Expression must NOT be wrapped in conservative version; got:\n\(patched)")
        XCTAssertFalse(patched.contains("int(u_End * 2)"),
                       "Expression must NOT be wrapped in conservative version; got:\n\(patched)")
    }

    /// `forXyz` (token contained `for` as substring) must NOT be touched.
    func test_forLoopFloatToInt_forSubstringUntouched() throws {
        let source = """
        uniform float u_Val;
        float foreground = u_Val;
        void main() {
            for (int i = u_Val; i < 10; i++) { }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertTrue(patched.contains("foreground = u_Val;"),
                      "Statement outside for must be untouched; got:\n\(patched)")
        XCTAssertTrue(patched.contains("int(u_Val)"),
                      "Real for-loop init must still be wrapped; got:\n\(patched)")
    }

    /// `for (int i = u_X; i <= u_Y; i++)` covers the `<=` two-char op.
    func test_forLoopFloatToInt_lessEqualOp() throws {
        let source = """
        uniform float u_Lo;
        uniform float u_Hi;
        void main() {
            for (int i = u_Lo; i <= u_Hi; i++) { }
        }
        """
        let patched = WPEShaderPreprocessor.patchForLoopFloatToIntCast(source)
        XCTAssertTrue(patched.contains("int(u_Lo)"))
        XCTAssertTrue(patched.contains("int(u_Hi)"))
    }
}
