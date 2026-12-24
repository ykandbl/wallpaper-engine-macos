@testable import WallpaperEngineMacSourcesUnderTest
import XCTest
import Foundation

final class ShaderPolyfillInputReservedWord_PreservationTests: XCTestCase {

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
    .filter { id in
        id != "input" && !id.contains("input")
    }

    static let extraIdentCountGen: Gen<Int> = Gen<Int>.int(in: 0...3)

    static var bugConditionSourceGen: Gen<String> {
        let idTriple = identGen.zip(identGen).zip(identGen).map { nested -> (String, String, String) in
            let ((a, b), c) = nested
            return (a, b, c)
        }
        return idTriple.zip(extraIdentCountGen).map { triple, extras -> String in
            let (a, b, c) = triple
            var extraDecls = ""
            if extras > 0 {
                for i in 0..<extras {
                    extraDecls += "uniform float \(a)_extra\(i);\n"
                }
            }
            return """
            \(extraDecls)varying vec2 input;
            uniform float \(a);
            void main() {
                vec2 uv = input * 2.0;
                vec4 \(b) = vec4(input.x, input.y, 0.0, 1.0);
                gl_FragColor = vec4(uv, \(c), 1.0);
            }
            """
        }
    }

    static func baselinePreprocessIdentity(_ source: String) -> String {
        return source
    }

    func test_P1_bug_condition_present_in_baseline() {
        forAllXCT(Self.bugConditionSourceGen, iterations: 200) { source in
            XCTAssertNotNil(
                source.range(of: "\\binput\\b", options: .regularExpression),
                "Generator regression: produced source has no word-isolated `input` token"
            )
            let preprocessed = Self.baselinePreprocessIdentity(source)
            XCTAssertEqual(
                preprocessed, source,
                "Baseline preprocess unexpectedly modified source"
            )
            XCTAssertNotNil(
                preprocessed.range(of: "\\binput\\b", options: .regularExpression),
                "Bug condition C(X) was removed by baseline preprocess (expected to survive)"
            )
        }
    }

    func test_P7_bug_condition_present_in_minimal_fixture() {
        let fixture = Self.reservedNameFragment

        XCTAssertNotNil(
            fixture.range(of: "\\binput\\b", options: .regularExpression),
            "Fixture regression: fragment has no word-isolated `input` (expected at the declaration)"
        )

        XCTAssertTrue(
            fixture.contains("vec4 input = albedo;"),
            "Fixture regression: the declaration `vec4 input = albedo;` not found"
        )

        XCTAssertTrue(
            fixture.contains("input.rgb"),
            "Fixture regression: reference `input.rgb` not found"
        )

        XCTAssertTrue(fixture.contains("inputTint"))
    }

    func test_P2_fix_removes_word_isolated_input() {
        forAllXCT(Self.bugConditionSourceGen, iterations: 200) { source in
            let glsl_new = WPEShaderPreprocessor.polyfillInputReservedWord(source)

            XCTAssertNil(
                glsl_new.range(of: "\\binput\\b", options: .regularExpression),
                "Polyfill output still contains word-isolated `input`. Source:\n\(source)\nOutput:\n\(glsl_new)"
            )
            XCTAssertTrue(
                glsl_new.contains("_input"),
                "Polyfill output does not contain `_input` (expected rename target). Output:\n\(glsl_new)"
            )
        }
    }

    static var noInputSubstringSourceGen: Gen<String> {
        let triple = identGen.zip(identGen).zip(identGen).map { nested -> (String, String, String) in
            let ((a, b), c) = nested
            return (a, b, c)
        }
        return triple.map { triple -> String in
            let (a, b, c) = triple
            return """
            void main() {
                float \(a) = 1.0;
                vec4 \(b) = vec4(\(c));
                gl_FragColor = \(b);
            }
            """
        }
    }

    func test_P3_preservation_byte_equal_when_no_input_substring() {
        forAllXCT(Self.noInputSubstringSourceGen, iterations: 200) { source in
            XCTAssertFalse(
                source.contains("input"),
                "Generator regression: source unexpectedly contains substring `input`"
            )

            let output = WPEShaderPreprocessor.polyfillInputReservedWord(source)
            XCTAssertEqual(
                output, source,
                "Polyfill modified a source with no `input` substring (expected byte-equal no-op)"
            )
        }
    }

    static var compoundInputIdentGen: Gen<String> {
        let prefixes = ["", "my", "_", "_my", "u", "v", "g", "in", "out_", "tmp_"]
        let suffixes = ["", "Count", "Buffer", "Data", "Vec", "1", "2", "3",
                        "_t", "_pos", "Position"]
        let prefixGen = Gen<String>.choose(from: prefixes)
        let suffixGen = Gen<String>.choose(from: suffixes)
        return prefixGen.zip(suffixGen).map { (p, s) -> String in
            if p.isEmpty && s.isEmpty {
                return "myinputCount"   // deterministic fallback
            }
            return p + "input" + s
        }
    }

    static var compoundInputSourceGen: Gen<String> {
        let pair = compoundInputIdentGen.zip(compoundInputIdentGen)
        return pair.map { (compound1, compound2) -> String in
            return """
            uniform float \(compound1);
            void main() {
                vec4 r = vec4(\(compound2));
                gl_FragColor = r;
            }
            """
        }
    }

    func test_P4_preservation_compound_identifiers_unchanged() {
        forAllXCT(Self.compoundInputSourceGen, iterations: 200) { source in
            XCTAssertTrue(
                source.contains("input"),
                "Generator regression: compound-input source has no `input` substring"
            )
            XCTAssertNil(
                source.range(of: "\\binput\\b", options: .regularExpression),
                "Generator regression: compound-input source has a word-isolated `input` (expected only compound forms)"
            )

            let output = WPEShaderPreprocessor.polyfillInputReservedWord(source)
            XCTAssertEqual(
                output, source,
                "Polyfill modified compound identifiers (expected byte-equal no-op)"
            )
        }
    }

    static var commentInputSourceGen: Gen<String> {
        let shapeGen = Gen<Int>.int(in: 0...1)
        return shapeGen.map { shape -> String in
            switch shape {
            case 0:
                return """
                void main() {
                    // read input here
                    gl_FragColor = vec4(0);
                }
                """
            default:
                return """
                void main() {
                    /* read input here */
                    gl_FragColor = vec4(0);
                }
                """
            }
        }
    }

    func test_P5_comment_rewrite_is_functionally_preserving() {
        forAllXCT(Self.commentInputSourceGen, iterations: 200) { source in
            let output = WPEShaderPreprocessor.polyfillInputReservedWord(source)

            XCTAssertNil(
                output.range(of: "\\binput\\b", options: .regularExpression),
                "Polyfill left word-isolated `input` in comment-only source. Output:\n\(output)"
            )

            XCTAssertTrue(
                output.contains("_input"),
                "Polyfill output missing `_input` after rewrite. Output:\n\(output)"
            )

            let regexReplace = source.replacingOccurrences(
                of: "\\binput\\b",
                with: "_input",
                options: .regularExpression
            )
            XCTAssertEqual(
                output, regexReplace,
                "Polyfill rewrite differs from regex-replace semantics"
            )
        }
    }

    func test_P6_idempotent() {
        forAllXCT(Self.bugConditionSourceGen, iterations: 200) { source in
            let once = WPEShaderPreprocessor.polyfillInputReservedWord(source)
            let twice = WPEShaderPreprocessor.polyfillInputReservedWord(once)
            XCTAssertEqual(
                once, twice,
                "Polyfill not idempotent.\nOnce:\n\(once)\nTwice:\n\(twice)"
            )
        }
    }

    func test_P7_minimal_fixture_fix_removes_input_keyword() {
        let fixture = Self.reservedNameFragment
        let fixed = WPEShaderPreprocessor.polyfillInputReservedWord(fixture)

        XCTAssertNil(
            fixed.range(of: "\\binput\\b", options: .regularExpression),
            "Polyfill output still contains word-isolated `input` for the minimal fixture"
        )
        XCTAssertTrue(
            fixed.contains("vec4 _input = albedo;"),
            "Declaration at the declaration not correctly renamed to `vec4 _input = albedo;`"
        )
        XCTAssertTrue(
            fixed.contains("_input.rgb"),
            "Reference `input.rgb` not correctly renamed to `_input.rgb`"
        )
    }

    static let reservedNameFragment = """
    #version 330
    in vec4 albedo;
    out vec4 outputColor;
    void main() {
        vec4 input = albedo;
        vec3 inputTint = vec3(0.6, 0.7, 1.0);
        outputColor = vec4(input.rgb * inputTint, input.a);
    }
    """
}
