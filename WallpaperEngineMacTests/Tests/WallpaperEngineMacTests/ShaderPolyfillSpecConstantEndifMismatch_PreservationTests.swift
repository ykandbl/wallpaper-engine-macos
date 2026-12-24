@testable import WallpaperEngineMacSourcesUnderTest
import XCTest
import Foundation

final class ShaderPolyfillSpecConstantEndifMismatch_PreservationTests: XCTestCase {

    struct DirectiveScanResult {
        let depthWentNegativeAtAnyPoint: Bool
        let ifFamilyCount: Int
        let endifCount: Int
    }

    static func scanDirectiveDepth(_ source: String) -> DirectiveScanResult {
        var depth = 0
        var depthWentNegative = false
        var ifCount = 0
        var endifCount = 0
        var inBlockComment = false

        for line in source.components(separatedBy: "\n") {
            let (kind, newInBlock) = parseLineForJudge(line, inBlockComment: inBlockComment)
            inBlockComment = newInBlock

            switch kind {
            case .ifFamily:
                ifCount += 1
                depth += 1
            case .endif:
                endifCount += 1
                depth -= 1
                if depth < 0 {
                    depthWentNegative = true
                }
            case .elseElif, .none:
                break
            }
        }
        return DirectiveScanResult(
            depthWentNegativeAtAnyPoint: depthWentNegative,
            ifFamilyCount: ifCount,
            endifCount: endifCount
        )
    }

    enum JudgeDirective {
        case ifFamily, endif, elseElif, none
    }

    private static func parseLineForJudge(
        _ line: String, inBlockComment: Bool
    ) -> (JudgeDirective, Bool) {
        var inBlock = inBlockComment
        var directive: JudgeDirective? = nil
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            if inBlock {
                if i + 1 < chars.count && chars[i] == "*" && chars[i + 1] == "/" {
                    inBlock = false
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            let ch = chars[i]
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                inBlock = true
                i += 2
                continue
            }
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                break
            }
            if ch.isWhitespace {
                i += 1
                continue
            }
            if directive == nil {
                if ch == "#" {
                    directive = parseDirectiveTokenForJudge(chars, hashIdx: i)
                } else {
                    directive = .none
                }
            }
            i += 1
        }
        return (directive ?? .none, inBlock)
    }

    private static func parseDirectiveTokenForJudge(
        _ chars: [Character], hashIdx: Int
    ) -> JudgeDirective {
        var j = hashIdx + 1
        while j < chars.count && (chars[j] == " " || chars[j] == "\t") {
            j += 1
        }
        var k = j
        while k < chars.count && chars[k].isLetter {
            k += 1
        }
        let token = String(chars[j..<k])
        switch token {
        case "if", "ifdef", "ifndef":
            return .ifFamily
        case "endif":
            return .endif
        case "else", "elif":
            return .elseElif
        default:
            return .none
        }
    }
}

extension ShaderPolyfillSpecConstantEndifMismatch_PreservationTests {

    func test_scanner_sanity_orphan_endif_detected() {
        let snippet = """
        #if FOO
            int a = 1;
        #endif
        #endif
        #if BAR
            int b = 2;
        #endif
        """
        let result = Self.scanDirectiveDepth(snippet)
        XCTAssertTrue(result.depthWentNegativeAtAnyPoint,
                      "scanner should detect orphan #endif")
        XCTAssertEqual(result.ifFamilyCount, 2)
        XCTAssertEqual(result.endifCount, 3)
    }

    func test_scanner_sanity_balanced_passes() {
        let snippet = """
        #if FOO
            #if BAR
                int x = 1;
            #endif
        #else
            int y = 2;
        #endif
        """
        let result = Self.scanDirectiveDepth(snippet)
        XCTAssertFalse(result.depthWentNegativeAtAnyPoint)
        XCTAssertEqual(result.ifFamilyCount, 2)
        XCTAssertEqual(result.endifCount, 2)
    }

    func test_scanner_sanity_block_comment_excludes_directives() {
        let snippet = """
        /* example: #endif goes here */
        #if FOO
            int a = 1;
        #endif
        """
        let result = Self.scanDirectiveDepth(snippet)
        XCTAssertFalse(result.depthWentNegativeAtAnyPoint)
        XCTAssertEqual(result.ifFamilyCount, 1)
        XCTAssertEqual(result.endifCount, 1)
    }

    func test_scanner_sanity_line_comment_excludes_directives() {
        let snippet = """
        #if FOO
            int a = 1;
        #endif
        """
        let result = Self.scanDirectiveDepth(snippet)
        XCTAssertFalse(result.depthWentNegativeAtAnyPoint)
        XCTAssertEqual(result.ifFamilyCount, 1)
        XCTAssertEqual(result.endifCount, 1)
    }
}

extension ShaderPolyfillSpecConstantEndifMismatch_PreservationTests {

    static func balancedGen(maxDepth: Int = 4) -> Gen<String> {
        Gen<String> { rng in
            return balancedGenImpl(depth: 0, maxDepth: maxDepth, rng: &rng)
        }
    }

    private static let directiveConditions: [String] = [
        "FOO", "BAR", "BAZ == 1", "QUX != 0",
        "DEFORMITY == 3", "BAR_STYLE == 1",
        "SHAPE == 2", "TRANSFORM"
    ]

    private static let directiveOpeners: [String] = [
        "#if", "#ifdef", "#ifndef"
    ]

    private static func balancedGenImpl(
        depth: Int, maxDepth: Int,
        rng: inout any RandomNumberGenerator
    ) -> String {
        let forceLeaf = depth >= maxDepth || Bool.random(using: &rng)
        if forceLeaf {
            let n = Int.random(in: 0...3, using: &rng)
            var s = ""
            for i in 0..<n {
                s += "    int v_\(depth)_\(i) = \(i);\n"
            }
            return s
        }

        let opener = directiveOpeners[Int.random(in: 0..<directiveOpeners.count, using: &rng)]
        let cond = directiveConditions[Int.random(in: 0..<directiveConditions.count, using: &rng)]
        let inner = balancedGenImpl(depth: depth + 1, maxDepth: maxDepth, rng: &rng)

        var elseBranch = ""
        if Bool.random(using: &rng) {
            if Bool.random(using: &rng) {
                let inner2 = balancedGenImpl(depth: depth + 1, maxDepth: maxDepth, rng: &rng)
                elseBranch = "#else\n\(inner2)"
            } else {
                let cond2 = directiveConditions[Int.random(in: 0..<directiveConditions.count, using: &rng)]
                let inner2 = balancedGenImpl(depth: depth + 1, maxDepth: maxDepth, rng: &rng)
                elseBranch = "#elif \(cond2)\n\(inner2)"
            }
        }

        let condForDirective: String = (opener == "#if")
            ? cond
            : "FOO_\(depth)"
        return "\(opener) \(condForDirective)\n\(inner)\(elseBranch)#endif\n"
    }

    static func injectOrphanEndifs(_ balanced: String, count: Int) -> String {
        var s = balanced
        if !s.hasSuffix("\n") {
            s += "\n"
        }
        for _ in 0..<count {
            s += "#endif\n"
        }
        return s
    }

    func test_P1_orphan_endif_drives_depth_negative() {
        let gen = Self.balancedGen(maxDepth: 4).map { balanced -> String in
            let count = (balanced.count % 3) + 1
            return Self.injectOrphanEndifs(balanced, count: count)
        }
        forAllXCT(gen, iterations: 200) { source in
            let scan = Self.scanDirectiveDepth(source)
            XCTAssertTrue(
                scan.depthWentNegativeAtAnyPoint,
                "Generator regression: produced source has no orphan #endif (depth never went negative). Source:\n\(source)"
            )
            XCTAssertLessThan(
                scan.ifFamilyCount, scan.endifCount,
                "Generator regression: balanced or missing-side instead of orphan-side"
            )
            let baselineOutput = source       // identity
            let scanAfter = Self.scanDirectiveDepth(baselineOutput)
            XCTAssertTrue(
                scanAfter.depthWentNegativeAtAnyPoint,
                "Baseline preprocess unexpectedly eliminated orphan #endif"
            )
        }
    }
}

extension ShaderPolyfillSpecConstantEndifMismatch_PreservationTests {

    static let fixtureA: String = {
        let options = ["#define ANTIALIAS 1", "#define BAR_STYLE 1", "#define HID_BTM 0"]
        let branches = (0..<8).map { i in
            "#if BAR_STYLE == \(i)\n  offset += \(i).0;\n#endif"
        }
        return (options + ["void main() {", "  float offset = 0.0;"] + branches +
            ["#endif", "  gl_Position = vec4(offset,0,0,1);", "}"]).joined(separator: "\n")
    }()

}

extension ShaderPolyfillSpecConstantEndifMismatch_PreservationTests {

    static var fixtureB: String {
        var s = fixtureA
        s = s.replacingOccurrences(of: "#define ANTIALIAS 1", with: "#define ANTIALIAS 0")
        s = s.replacingOccurrences(of: "#define HID_BTM 0", with: "#define HID_BTM 1")
        return s
    }

    static var fixtureC: String {
        var s = fixtureA
        s = s.replacingOccurrences(of: "#define BAR_STYLE 1", with: "#define BAR_STYLE 2")
        return s
    }


    func test_P6_synthetic_fixtures_have_orphan_endif() {
        let fixtures: [(String, String)] = [
            (Self.fixtureA, "A (ANTIALIAS=1, BAR_STYLE=1, HID_BTM=0)"),
            (Self.fixtureB, "B (ANTIALIAS=0, BAR_STYLE=1, HID_BTM=1)"),
            (Self.fixtureC, "C (ANTIALIAS=1, BAR_STYLE=2, HID_BTM=0)"),
        ]
        for (text, label) in fixtures {
            let scan = Self.scanDirectiveDepth(text)
            XCTAssertTrue(
                scan.depthWentNegativeAtAnyPoint,
                "Fixture \(label): scanner did not detect orphan #endif"
            )
            XCTAssertEqual(
                scan.ifFamilyCount, 8,
                "Fixture \(label): expected 8 #if-family, got \(scan.ifFamilyCount)"
            )
            XCTAssertEqual(
                scan.endifCount, 9,
                "Fixture \(label): expected 9 #endif, got \(scan.endifCount)"
            )
        }

        XCTAssertEqual(Set(fixtures.map { $0.0 }).count, 3)

    }
}

extension ShaderPolyfillSpecConstantEndifMismatch_PreservationTests {

    func test_P2_fix_neutralizes_orphan_endif_depth_stays_nonnegative() {
        let gen = Self.balancedGen(maxDepth: 4).map { balanced -> String in
            let count = (balanced.count % 3) + 1
            return Self.injectOrphanEndifs(balanced, count: count)
        }
        forAllXCT(gen, iterations: 200) { source in
            let glsl_new = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(source)
            let scan = Self.scanDirectiveDepth(glsl_new)
            XCTAssertFalse(
                scan.depthWentNegativeAtAnyPoint,
                "Polyfill output still has orphan #endif. Source:\n\(source)\nOutput:\n\(glsl_new)"
            )
            XCTAssertEqual(
                scan.ifFamilyCount, scan.endifCount,
                "Polyfill output not balanced after fix. Source:\n\(source)\nOutput:\n\(glsl_new)"
            )
            XCTAssertTrue(
                glsl_new.contains(
                    "// orphan #endif neutralized by polyfillSpecConstantEndifMismatch:"
                ),
                "Polyfill output missing neutralization marker. Output:\n\(glsl_new)"
            )
        }
    }

    func test_P3_preservation_byte_equal_on_balanced_shaders() {
        forAllXCT(Self.balancedGen(maxDepth: 4), iterations: 200) { source in
            let scan = Self.scanDirectiveDepth(source)
            XCTAssertFalse(
                scan.depthWentNegativeAtAnyPoint,
                "Generator regression: balanced source has orphan #endif. Source:\n\(source)"
            )
            XCTAssertEqual(
                scan.ifFamilyCount, scan.endifCount,
                "Generator regression: balanced source has unequal #if/#endif counts"
            )
            let output = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(source)
            XCTAssertEqual(
                output, source,
                "Polyfill modified a balanced source (expected byte-equal no-op)"
            )
        }
    }

    func test_P4_preservation_comments_and_strings_exempted() {
        let shapeGen = Gen<Int>.int(in: 0...4)
        let gen: Gen<String> = shapeGen.map { shape -> String in
            switch shape {
            case 0:
                return """
                void main() {
                    // #endif in a line comment
                    gl_Position = vec4(0);
                }
                """
            case 1:
                return """
                void main() {
                    /* #endif inside block comment */
                    gl_Position = vec4(0);
                }
                """
            case 2:
                return """
                void main() {
                    /*
                       #endif
                       (this should not count)
                    */
                    gl_Position = vec4(0);
                }
                """
            case 3:
                return """
                void main() {
                    int x = 0; // #endif on tail
                    gl_Position = vec4(0);
                }
                """
            default:
                return """
                #if FOO
                    // #endif
                    int a = 1;
                #endif
                void main() {
                    gl_Position = vec4(0);
                }
                """
            }
        }
        forAllXCT(gen, iterations: 200) { source in
            let scan = Self.scanDirectiveDepth(source)
            XCTAssertFalse(
                scan.depthWentNegativeAtAnyPoint,
                "Generator regression: scanner counted comment `#endif` toward depth. Source:\n\(source)"
            )
            let output = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(source)
            XCTAssertEqual(
                output, source,
                "Polyfill modified comment-only source. Source:\n\(source)\nOutput:\n\(output)"
            )
        }
    }

    func test_P5_idempotent() {
        let gen = Self.balancedGen(maxDepth: 4).map { balanced -> String in
            let h = balanced.hashValue
            if h.isMultiple(of: 2) {
                return balanced
            } else {
                let count = (balanced.count % 3) + 1
                return Self.injectOrphanEndifs(balanced, count: count)
            }
        }
        forAllXCT(gen, iterations: 200) { source in
            let once = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(source)
            let twice = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(once)
            XCTAssertEqual(
                once, twice,
                "Polyfill not idempotent.\nOnce:\n\(once)\nTwice:\n\(twice)"
            )
        }
    }

    func test_P6_synthetic_fixtures_fix_neutralizes_orphan_endif() {
        let fixtures: [(String, String)] = [
            (Self.fixtureA, "A (ANTIALIAS=1, BAR_STYLE=1, HID_BTM=0)"),
            (Self.fixtureB, "B (ANTIALIAS=0, BAR_STYLE=1, HID_BTM=1)"),
            (Self.fixtureC, "C (ANTIALIAS=1, BAR_STYLE=2, HID_BTM=0)"),
        ]
        for (text, label) in fixtures {
            let glsl_new = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(text)
            let scan = Self.scanDirectiveDepth(glsl_new)
            XCTAssertFalse(
                scan.depthWentNegativeAtAnyPoint,
                "Fixture \(label): polyfill output still has orphan #endif"
            )
            XCTAssertEqual(
                scan.ifFamilyCount, scan.endifCount,
                "Fixture \(label): polyfill output not balanced (#if=\(scan.ifFamilyCount), #endif=\(scan.endifCount))"
            )
            XCTAssertTrue(
                glsl_new.contains(
                    "// orphan #endif neutralized by polyfillSpecConstantEndifMismatch: #endif"
                ),
                "Fixture \(label): polyfill output missing canonical neutralization marker"
            )
            XCTAssertFalse(
                glsl_new.contains("vec4 input = albedo;"),
                "Fixture \(label): unexpected `vec4 input = albedo;` reference (spec A frag fixture leaked into vert?)"
            )
        }
    }

    func test_P7_missing_endif_not_auto_completed() {
        let gen = Self.balancedGen(maxDepth: 3).map { balanced -> String in
            let depth = (balanced.count % 2) + 1
            var s = ""
            for d in 0..<depth {
                s += "#if MISSING_\(d)\n"
            }
            s += balanced
            return s
        }
        forAllXCT(gen, iterations: 200) { source in
            let scan = Self.scanDirectiveDepth(source)
            XCTAssertGreaterThan(
                scan.ifFamilyCount, scan.endifCount,
                "Generator regression: source not in missing-#endif direction. Source:\n\(source)"
            )
            let output = WPEShaderPreprocessor.polyfillSpecConstantEndifMismatch(source)
            XCTAssertEqual(
                output, source,
                "Polyfill modified missing-#endif source (must be no-op)"
            )
            XCTAssertFalse(
                output.contains("orphan #endif neutralized"),
                "Polyfill emitted neutralization marker on missing-#endif source"
            )
        }
    }
}
