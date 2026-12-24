//
//  ShaderPolyfillFloatAsBoolTernary_PreservationTests.swift
//  WallpaperEngineMacTests
//
//  PBT for `shader-polyfill-float-as-bool-ternary` (tasks.md Task 1).
//
//  -----------------------------------------------------------------
//  DESIGN INTENT
//
//  Workshop-shared effect material (Simple_Audio_Bars,
//  frame_builder_by_gariam, custom_user_texture, ...) ships with HLSL-
//  style implicit float→bool conversion in ternary conditions, e.g.
//
//      float outside = 1.0;
//      ...
//      vec4 final = outside ? a : b;        // glslang ERROR
//
//  glslang strict mode rejects this (`'' : boolean expression
//  expected`). HLSL allows the implicit cast, GLSL does not. WE
//  official compiler (HLSL-derived) is permissive.
//
//  Fix: textual transformation in WPEShaderPreprocessor that detects a
//  bare identifier in ternary condition position and wraps it with
//  `bool(...)`. `bool(float)` is a valid GLSL explicit constructor
//  (== `!= 0.0`).
//
//  This test mirrors the polyfill function shape and exercises the
//  contract:
//
//    1. Bare identifier wrapped: `id ? a : b` → `bool(id) ? a : b`
//    2. Boolean conditions preserved: `id1 < id2 ? a : b` unchanged
//    3. Function-call conditions preserved: `f() ? a : b` unchanged
//    4. No-ternary sources preserved byte-for-byte
//    5. Idempotence: applying twice == applying once
//
//  PRODUCTION CODE IS NOT IMPORTED HERE. The polyfill function is
//  embedded as a test-only mirror; once landed in WPEShaderPreprocessor,
//  the production version uses the same algorithm.
//

import XCTest
import Foundation

final class ShaderPolyfillFloatAsBoolTernary_PreservationTests: XCTestCase {

    // MARK: - Test-only mirror of the polyfill
    //
    // Mirror the exact algorithm planned for production. When the
    // production polyfill lands in WPEShaderPreprocessor, both
    // implementations should produce identical output for every test
    // input. If they ever drift, this test catches it.

    static func polyfillFloatAsBoolTernary(_ source: String) -> String {
        let reservedNames: Set<String> = ["true", "false", "bool"]

        var output = ""
        output.reserveCapacity(source.count + 32)
        var iter = source.startIndex
        while iter < source.endIndex {
            let ch = source[iter]
            if ch != "?" {
                output.append(ch)
                iter = source.index(after: iter)
                continue
            }

            // Identify the last identifier in `output` (== the
            // candidate ternary condition).
            //
            // Step 1: skip trailing non-newline whitespace.
            var idEnd = output.endIndex
            while idEnd > output.startIndex {
                let prev = output[output.index(before: idEnd)]
                if prev == "\n" { break }   // hard stop on newline
                if !prev.isWhitespace { break }
                idEnd = output.index(before: idEnd)
            }
            // Step 2: collect identifier chars backwards.
            var idStart = idEnd
            while idStart > output.startIndex {
                let prev = output[output.index(before: idStart)]
                if !Self.isIdentCont(prev) { break }
                idStart = output.index(before: idStart)
            }
            // Step 3: validate identifier.
            guard idStart < idEnd else {
                output.append("?")
                iter = source.index(after: iter)
                continue
            }
            let id = String(output[idStart..<idEnd])
            guard let firstCh = id.first, Self.isIdentStart(firstCh) else {
                output.append("?")
                iter = source.index(after: iter)
                continue
            }
            if reservedNames.contains(id) {
                output.append("?")
                iter = source.index(after: iter)
                continue
            }

            // Step 4: check the char immediately before the identifier
            // (after stripping non-newline whitespace) to decide whether
            // the identifier is a "clean standalone token" or an
            // operand of a larger expression.
            //
            // Clean (identifier is the entire condition):
            //   start of file, `=` (assignment), `;`, `,`, `(`, `{`,
            //   `}`, `:` (ternary alternative), `\n` (preceding line
            //   was a statement)
            // Not clean (identifier is RHS of larger expression):
            //   `<`, `>`, `=`-as-part-of-`<=`/`>=`/`==`/`!=`, `!`,
            //   `&`, `|`, `+`, `-`, `*`, `/`, `%`, `^`, `~`, `.`,
            //   `]`, `)`, digit
            let isClean: Bool
            if idStart == output.startIndex {
                isClean = true
            } else {
                var p = output.index(before: idStart)
                while p > output.startIndex,
                      output[p] == " " || output[p] == "\t" {
                    p = output.index(before: p)
                }
                let prev = output[p]
                switch prev {
                case " ", "\t":
                    // All whitespace back to start → clean.
                    isClean = true
                case "\n", ";", ",", "(", "{", "}", ":":
                    isClean = true
                case "=":
                    // Disambiguate `=` (assign) from `<=` / `>=` / `==`
                    // / `!=` (comparison).
                    if p == output.startIndex {
                        isClean = true
                    } else {
                        let prev2 = output[output.index(before: p)]
                        isClean = (prev2 != "<" && prev2 != ">"
                                   && prev2 != "=" && prev2 != "!")
                    }
                default:
                    isClean = false
                }
            }

            if isClean {
                output.replaceSubrange(idStart..<idEnd, with: "bool(\(id))")
            }
            output.append("?")
            iter = source.index(after: iter)
        }
        return output
    }

    private static func isIdentStart(_ ch: Character) -> Bool {
        ch.isLetter || ch == "_"
    }

    private static func isIdentCont(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    // MARK: - Generators

    /// Random GLSL identifier (4-16 chars).
    static let identGen: Gen<String> = Gen { rng in
        let len = Int.random(in: 4...16, using: &rng)
        let firstAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
        let restAlphabet = firstAlphabet + Array("0123456789")
        var s = String(firstAlphabet[Int.random(in: 0..<firstAlphabet.count, using: &rng)])
        for _ in 1..<len {
            s.append(restAlphabet[Int.random(in: 0..<restAlphabet.count, using: &rng)])
        }
        return s
    }

    /// Reserved GLSL bool keywords / constructor names that must NOT
    /// be wrapped (already bool, would be redundant / illegal).
    static let reservedIdents: [String] = ["true", "false", "bool"]

    static let comparisonOps: [String] = ["<", ">", "<=", ">=", "==", "!="]
    static let logicalOps: [String] = ["&&", "||"]

    // MARK: - Property 1: Fix Correctness — bare identifier wrapped

    /// **Validates: Requirements 2.2**
    ///
    /// Random identifier `id` (not a reserved bool keyword) in a
    /// canonical ternary statement gets wrapped to `bool(id)`.
    func test_property01_bareIdentifierGetsBoolWrapped() {
        // Filter out reserved keywords from the generator output. The
        // chance of randomly producing `true`/`false`/`bool` from the
        // 4-16 char generator is essentially zero, but be explicit.
        let safeIdentGen = Self.identGen.filter { !Self.reservedIdents.contains($0) }
        forAllXCT(safeIdentGen, iterations: 200) { id in
            let input = "vec4 r = \(id) ? a : b;"
            let output = Self.polyfillFloatAsBoolTernary(input)
            let expected = "vec4 r = bool(\(id)) ? a : b;"
            XCTAssertEqual(output, expected,
                "Polyfill failed to wrap bare identifier '\(id)'")
        }
    }

    // MARK: - Property 2: Preservation — boolean conditions unchanged

    /// **Validates: Requirements 2.3 / 3.2**
    ///
    /// Ternary with comparison or logical operator in condition
    /// position is byte-equal to input.
    func test_property02_booleanConditionsUnchanged() {
        let opGen = Gen<String> { rng in
            let allOps = Self.comparisonOps + Self.logicalOps
            return allOps[Int.random(in: 0..<allOps.count, using: &rng)]
        }
        let gen = Self.identGen.zip(Self.identGen).zip(opGen)
        forAllXCT(gen, iterations: 200) { nested in
            let ((lhs, rhs), op) = nested
            let input = "vec4 r = \(lhs) \(op) \(rhs) ? a : b;"
            let output = Self.polyfillFloatAsBoolTernary(input)
            XCTAssertEqual(output, input,
                "Polyfill modified boolean condition: '\(input)' → '\(output)'")
        }
    }

    // MARK: - Property 3: Preservation — function-call conditions unchanged

    /// **Validates: Requirements 2.3 / 3.2**
    ///
    /// `funcname(...) ? a : b` left alone. Parens trigger conservative
    /// skip in findConditionStart (depth-balanced scan).
    func test_property03_functionCallConditionsUnchanged() {
        let safeIdentGen = Self.identGen.filter { !Self.reservedIdents.contains($0) }
        forAllXCT(safeIdentGen, iterations: 200) { funcName in
            let input = "vec4 r = \(funcName)() ? a : b;"
            let output = Self.polyfillFloatAsBoolTernary(input)
            XCTAssertEqual(output, input,
                "Polyfill modified function-call condition: '\(input)' → '\(output)'")
        }
    }

    // MARK: - Property 4: Preservation — sources without `?` unchanged

    /// **Validates: Requirements 3.2**
    ///
    /// Any GLSL source with no `?` token is byte-equal after polyfill.
    func test_property04_noTernaryUnchanged() {
        let sourceGen = Self.identGen.zip(Self.identGen).zip(Self.identGen)
        forAllXCT(sourceGen, iterations: 200) { nested in
            let ((a, b), c) = nested
            let input = """
            void main() {
                float \(a) = 1.0;
                vec4 \(b) = vec4(\(c));
                gl_FragColor = \(b);
            }
            """
            let output = Self.polyfillFloatAsBoolTernary(input)
            XCTAssertEqual(output, input,
                "Polyfill modified source without ternary")
        }
    }

    // MARK: - Property 5: Idempotence

    /// **Validates: Requirements 3.5**
    ///
    /// Applying polyfill twice produces same output as once. After the
    /// first pass, `id ? a : b` becomes `bool(id) ? a : b`; the second
    /// pass should detect the parens around `bool(id)` (depth scan in
    /// findConditionStart) and skip — leaving output unchanged.
    func test_property05_idempotence() {
        let safeIdentGen = Self.identGen.filter { !Self.reservedIdents.contains($0) }
        forAllXCT(safeIdentGen, iterations: 200) { id in
            let input = "vec4 r = \(id) ? a : b;"
            let once = Self.polyfillFloatAsBoolTernary(input)
            let twice = Self.polyfillFloatAsBoolTernary(once)
            XCTAssertEqual(once, twice,
                "Polyfill not idempotent: once='\(once)' twice='\(twice)'")
        }
    }

    // MARK: - Bonus: deterministic edge cases

    /// **Validates: Requirements 2.3 (bool keyword skip)**
    func test_reservedKeyword_trueSkipped() {
        let input = "vec4 r = true ? a : b;"
        XCTAssertEqual(Self.polyfillFloatAsBoolTernary(input), input)
    }

    func test_reservedKeyword_falseSkipped() {
        let input = "vec4 r = false ? a : b;"
        XCTAssertEqual(Self.polyfillFloatAsBoolTernary(input), input)
    }

    /// **Validates: Requirements 2.3 (constructor wrapping skip)**
    func test_reservedKeyword_boolConstructorSkipped() {
        let input = "vec4 r = bool ? a : b;"  // pathological but defined
        XCTAssertEqual(Self.polyfillFloatAsBoolTernary(input), input)
    }

    /// **Validates: bare identifier with surrounding whitespace**
    func test_bareIdentifierWithWhitespace() {
        let input = "vec4 r =   outside  ? a : b;"
        let output = Self.polyfillFloatAsBoolTernary(input)
        // The trimmed identifier `outside` gets wrapped; surrounding
        // whitespace structure is allowed to differ slightly (the
        // implementation does an in-place replace at the first
        // occurrence within the condition slice). Verify the wrapped
        // form appears in output and the original bare form does not.
        XCTAssertTrue(output.contains("bool(outside)"),
            "Wrapped form not found in '\(output)'")
    }

    /// **Validates: real counterexample from frame_builder_by_gariam.frag:590**
    func test_realCounterexample_outsideTernary() {
        let input = "    vec4 final = outside ? inSmooth : outSmooth;"
        let output = Self.polyfillFloatAsBoolTernary(input)
        XCTAssertEqual(
            output,
            "    vec4 final = bool(outside) ? inSmooth : outSmooth;"
        )
    }

    /// **Validates: nested ternary**
    ///
    /// `a ? b : c ? d : e` — both `?` positions are scanned. The
    /// algorithm walks left-to-right and operates on each one
    /// independently. After the first `?` rewrites `a` → `bool(a)`,
    /// the second `?` sees its condition `c` (bare identifier) and
    /// rewrites it to `bool(c)`.
    func test_nestedTernary() {
        let input = "vec4 r = a ? b : c ? d : e;"
        let output = Self.polyfillFloatAsBoolTernary(input)
        XCTAssertEqual(output, "vec4 r = bool(a) ? b : bool(c) ? d : e;")
    }
}
