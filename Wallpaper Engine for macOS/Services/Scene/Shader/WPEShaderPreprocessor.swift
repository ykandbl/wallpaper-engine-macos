//
//  WPEShaderPreprocessor.swift
//  Wallpaper Engine for macOS
//
//  Preprocesses Wallpaper Engine HLSL-dialect shaders into
//  standard GLSL 330 suitable for glslang compilation.
//
//  Steps:
//    1. Strip WPE metadata comments (// [COMBO] {...}, // {...} on uniform lines)
//    2. Expand #include directives via a caller-provided resolver
//    3. Replace `gl_FragColor` → `out_FragColor`
//    4. Prepend a standard header with:
//       - #version 330
//       - WPE→GLSL macro defines (texSample2D, CAST2/3/4, frac, mul, etc.)
//       - Stage-specific defines (attribute→in, varying→out/in, out_FragColor)
//       - User combo #defines
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 5.6
//

import Foundation

public enum WPEShaderPreprocessor {

    // MARK: - Public types

    public enum ShaderStage: Sendable {
        case vertex
        case fragment
    }

    public struct Input: Sendable {
        public let source: String
        public let stage: ShaderStage
        public let defines: [String: Int]
        /// Resolves `#include "path"` by returning the file contents.
        /// The caller typically wires this to `AssetResolver.read`.
        public let resolveInclude: @Sendable (String) throws -> String

        public init(
            source: String,
            stage: ShaderStage,
            defines: [String: Int] = [:],
            resolveInclude: @escaping @Sendable (String) throws -> String
        ) {
            self.source = source
            self.stage = stage
            self.defines = defines
            self.resolveInclude = resolveInclude
        }
    }

    public struct Output: Equatable, Sendable {
        /// Fully preprocessed GLSL 330 source, ready for glslang.
        public let glsl330: String
    }

    public enum PreprocessError: Error, LocalizedError, Equatable {
        case includeFailed(path: String, detail: String)
        case includeDepthExceeded(path: String)

        public var errorDescription: String? {
            switch self {
            case .includeFailed(let p, let d):
                return "Shader #include failed for '\(p)': \(d)"
            case .includeDepthExceeded(let p):
                return "Shader #include depth exceeded for '\(p)'"
            }
        }
    }

    // MARK: - Public API

    public static func preprocess(_ input: Input) throws -> Output {
        var source = input.source

        // Step 1: Strip WPE metadata comments
        source = stripWPEMetadata(source)

        // Step 2: Expand #include directives
        source = try expandIncludes(source, resolver: input.resolveInclude)

        // Step 2.5: Patch HLSL-style implicit float→int casts in for-loop
        // headers. Some Workshop shaders write
        //     for (int i = u_MinFreqRange; i < u_MaxFreqRange; i++)
        // where u_MinFreqRange / u_MaxFreqRange are `uniform float`.
        // GLSL is strict — wrap each side with int(...) when it's a bare
        // identifier referring to a float uniform.
        source = patchForLoopFloatToIntCast(source)

        source = polyfillFloatAsBoolTernary(source)

        source = polyfillInputReservedWord(source)
        source = polyfillActiveReservedWord(source)

        source = polyfillSpecConstantEndifMismatch(source)
        source = polyfillDirectiveTrailingSemicolon(source)

        // Step 2.9: Make HLSL-style modulo assignments to scalar
        // integer declarations explicit. Workshop shaders can rely on
        // HLSL's numeric conversions, for example:
        //
        //     uint band = frequency % RESOLUTION;       // float % int
        //     uint next = (band + 1) % RESOLUTION;      // uint + int
        //
        // Strict GLSL rejects both expressions. Infer the conversion
        // from the declared destination type, without keying the fix to
        // a wallpaper or material name. The implementation is
        // deliberately limited to a one-line `int`/`uint` declaration
        // with one modulo operator; more complex expressions continue
        // to fail visibly instead of being guessed at.
        source = polyfillHLSLIntegerModuloAssignments(source)

        // Steps 2.10–2.11: Preserve integer `step()` gates as integers while
        // making HLSL's implicit result casts, bool-to-number compound
        // conversions, and float-subscript array indices explicit.
        // All rules share one scoped lexical pass in production.
        source = polyfillHLSLNumericCompatibility(
            source,
            convertIntegerStepGates: true,
            convertBooleanCompounds: true,
            convertFloatSubscripts: true
        )

        // Step 2.12: HLSL broadcasts a leading scalar in max(scalar,
        // vector). GLSL only provides max(vector, scalar). Rewrite only
        // calls whose second argument is a statically recognizable vector
        // swizzle, keeping overload resolution unchanged for every other
        // max call.
        source = polyfillHLSLScalarFirstVectorMax(source)

        // Step 2.13: HLSL permits a pixel shader to treat interpolated
        // inputs as mutable local values. GLSL `in` variables are read-only,
        // so make a local copy only for fragment inputs that are actually
        // assigned inside main(). The rewrite is lexical and scope-limited:
        // unrelated read-only inputs and helper functions remain untouched.
        if input.stage == .fragment {
            source = polyfillMutableFragmentInputs(source)
            source = packFragmentScalars(source)
        }

        // Step 3: Replace gl_FragColor → out_FragColor
        if input.stage == .fragment {
            source = source.replacingOccurrences(of: "gl_FragColor", with: "out_FragColor")
        }

        // Step 4: Prepend header
        let header = generateHeader(stage: input.stage, defines: input.defines)
        return Output(glsl330: header + source)
    }

    // SPIRV-Cross otherwise emits a separate Metal buffer for each scalar.
    // Only coalesce plain, unconditional declarations; never move a uniform
    // across a preprocessor branch or merge two existing uniform blocks.
    static func packFragmentScalars(_ source: String) -> String {
        guard source.contains("uniform float"), !source.contains("std140"),
              let declaration = try? NSRegularExpression(
                pattern: #"(?m)^[ \t]*uniform[ \t]+float[ \t]+([a-zA-Z_]\w*)[ \t]*;[ \t]*(?://[^\r\n]*)?\r?$"#
              ) else { return source }
        let text = source as NSString
        let matches = declaration.matches(in: source, range: NSRange(location: 0, length: text.length))
        guard matches.count > 31, let first = matches.first, let last = matches.last,
              !text.substring(with: NSUnionRange(first.range, last.range)).contains("#") else { return source }
        let fields = matches.map { "float " + text.substring(with: $0.range(at: 1)) + ";" }
        let output = NSMutableString(string: source)
        for match in matches.reversed() { output.deleteCharacters(in: match.range) }
        output.insert("layout(std140) uniform WEFragmentParameters { " +
                      fields.joined(separator: " ") + " };", at: first.range.location)
        return output as String
    }

    // MARK: - Internal steps (visible for testing)

    /// Retry only shaders rejected for these HLSL conversions. Leave working
    /// GLSL, including author-defined overloads, on its original compile path.
    static func compatibilityRetry(_ source: String, diagnostics: String, lighting: String? = nil) -> String? {
        let version = "#version 330\n"
        guard source.hasPrefix(version) else { return nil }
        if diagnostics.contains("'PerformLighting_V1' : no matching overloaded function"),
           let lighting, source.contains("vec3 ComputePBRLightShadow("),
           !source.contains("vec3 PerformLighting_V1("), let main = source.range(of: "void main()") {
            return String(source[..<main.lowerBound]) + lighting + source[main.lowerBound...]
        }
        // HLSL can pass packed UVs to a two-component helper and discard
        // texture alpha on assignment. Only narrow the rejected expression.
        for error in diagnostics.components(separatedBy: "\n") where error.hasPrefix("ERROR:") {
            let rotate = error.contains("'rotateVec2' : no matching overloaded function")
            let sample = error.contains("'='") && error.contains("cannot convert from")
                && error.contains("4-component vector of float' to ' temp 3-component vector of float'")
            guard rotate || sample,
                  let location = error.components(separatedBy: rotate ? ": 'rotateVec2'" : ": '='").first,
                  let number = Int(location.split(separator: ":").last ?? ""), number > 0 else { continue }
            var lines = source.components(separatedBy: "\n")
            guard number <= lines.count else { continue }
            let line = lines[number - 1]
            if rotate {
                guard source.range(of: #"(?m)^\s*vec2\s+rotateVec2\s*\(\s*vec2\s+\w+\s*,\s*float\s+\w+\s*\)"#,
                                   options: .regularExpression) != nil,
                      let call = line.range(of: #"^\s*vec2\s+\w+\s*=\s*rotateVec2\s*\(\s*[a-zA-Z_]\w*(?=\s*,)"#,
                                            options: .regularExpression),
                      let name = line[call].split(separator: "(").last?.trimmingCharacters(in: .whitespaces),
                      source.range(of: #"(?m)^[ \t]*(?:varying|in)\s+vec4\s+"# + name + #"\s*;"#,
                                   options: .regularExpression) != nil else { continue }
                lines[number - 1].insert(contentsOf: ".xy", at: call.upperBound)
            } else {
                // Do not append a swizzle to a sum, a user function or a
                // subsequent statement on the same source line.
                let pattern = #"^([ \t]*vec3\s+\w+\s*=\s*(?:texSample2D|texture)\s*\(\s*\w+\s*,\s*(?:\w+(?:\.\w+)?|\w+\(\s*\w+(?:\.\w+)?\s*\))\s*\))(\s*;[ \t]*(?://[^\r\n]*)?\r?)$"#
                let updated = line.replacingOccurrences(of: pattern, with: "$1.rgb$2", options: .regularExpression)
                guard line != updated else { continue }
                lines[number - 1] = updated
            }
            return lines.joined(separator: "\n")
        }
        // HLSL's optional loop hint is not GLSL. Do not touch array subscripts.
        if diagnostics.contains("syntax error"), source.contains("[loop]") {
            let cleaned = source.replacingOccurrences(
                of: #"(?m)^[\t ]*\[loop\][\t ]*(?:\r?\n[\t ]*)?(?=(?:for|while)\s*\()"#,
                with: "", options: .regularExpression
            )
            if cleaned != source { return cleaned }
        }
        // Only lower the expression rejected by glslang. HLSL permits a
        // comparison as a numeric mask and truncates a wider vector to xy.
        for diagnostic in diagnostics.components(separatedBy: "\n")
            where diagnostic.hasPrefix("ERROR:") && diagnostic.contains("wrong operand types: no operation '*'") {
            let parts = diagnostic.components(separatedBy: ": '*'")
            guard let location = parts.first?.split(separator: ":").last,
                  let number = Int(location), number > 0 else { continue }
            var lines = source.components(separatedBy: "\n")
            guard number <= lines.count else { continue }
            let pattern: String
            let replacement: String
            if diagnostic.contains("bool' and a right operand of type ' const float'") {
                pattern = #"^([ \t]*\w+[ \t]*\*=[ \t]*)(\(\s*\w+\s*(?:<=|>=|<|>)\s*\w+\s*\))(?=\s*\*\s*[0-9])"#
                replacement = "$1float$2"
            } else if diagnostic.contains("4-component vector of float' and a right operand of type ' uniform 2-component vector of float'") {
                pattern = #"^([ \t]*vec2\s+\w+\s*=\s*)(\w+)(?=\s*\*\s*\w+\b)"#
                replacement = "$1$2.xy"
            } else { continue }
            let line = lines[number - 1]
            lines[number - 1] = line.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
            if lines[number - 1] != line { return lines.joined(separator: "\n") }
        }
        let scalar = diagnostics.contains("'scalar swizzle'")
        let mixed = diagnostics.contains("'mix' : no matching overloaded function")
        let reciprocalRoot = diagnostics.contains("'rsqrt' : no matching overloaded function")
        guard scalar || mixed || reciprocalRoot else { return nil }
        var extra = ""
        if scalar {
            extra += "#extension GL_ARB_shading_language_420pack : require\n"
        }
        if reciprocalRoot {
            // Only retry a missing HLSL intrinsic. The initial compile still
            // takes precedence for shaders declaring their own rsqrt overload.
            extra += "#define rsqrt inversesqrt\n"
        }
        if mixed {
            for width in 2...4 {
                let v = "vec\(width)"
                extra += "\(v) mix(float a, \(v) b, float t) { return mix(\(v)(a), b, t); }\n"
                extra += "\(v) mix(\(v) a, float b, float t) { return mix(a, \(v)(b), t); }\n"
            }
        }
        return version + extra + source.dropFirst(version.count)
    }

    private struct FragmentInputDeclaration: Equatable {
        let typeName: String
        let name: String
    }

    private struct ShaderMainBody {
        let openBrace: Int
        let closeBrace: Int

        var contents: Range<Int> {
            (openBrace + 1)..<closeBrace
        }
    }

    /// Rewrites one-line HLSL `max(<numeric literal>, <vector swizzle>)`
    /// calls to GLSL's vector-first overload. A numeric constructor keeps an
    /// unsuffixed integer literal from selecting an incompatible int overload:
    ///
    ///     max(0, albedo.rgb)  ->  max(albedo.rgb, float(0))
    ///
    /// This deliberately does not add a user-defined `max` overload. In GLSL,
    /// defining any overload can hide the built-in overload family and break
    /// otherwise valid scalar and vector calls in unrelated shaders.
    public static func polyfillHLSLScalarFirstVectorMax(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        var inBlockComment = false

        for lineIndex in lines.indices {
            let original = Array(lines[lineIndex])
            let visible = maskCommentsPreservingColumns(
                in: original,
                inBlockComment: &inBlockComment
            )
            var replacements: [(range: Range<Int>, text: [Character])] = []
            var cursor = 0

            while cursor < visible.count {
                guard visible[cursor] == "m",
                      cursor + 3 <= visible.count,
                      String(visible[cursor..<(cursor + 3)]) == "max",
                      (cursor == 0 || !isIdentContChar(visible[cursor - 1])),
                      (cursor + 3 == visible.count || !isIdentContChar(visible[cursor + 3])) else {
                    cursor += 1
                    continue
                }

                var probe = skippingWhitespace(in: visible, from: cursor + 3)
                guard probe < visible.count, visible[probe] == "(",
                      let closeParen = matchingDelimiter(
                        in: visible,
                        openingAt: probe,
                        open: "(",
                        close: ")",
                        upperBound: visible.count
                      ) else {
                    cursor += 3
                    continue
                }
                probe += 1

                var comma: Int?
                var nestedDepth = 0
                var argumentCursor = probe
                while argumentCursor < closeParen {
                    let character = visible[argumentCursor]
                    if character == "(" || character == "[" { nestedDepth += 1 }
                    if character == ")" || character == "]" { nestedDepth -= 1 }
                    if character == ",", nestedDepth == 0 {
                        comma = argumentCursor
                        break
                    }
                    argumentCursor += 1
                }
                guard let comma,
                      let scalarRange = trimmedCharacterRange(
                        in: visible,
                        lowerBound: probe,
                        upperBound: comma
                      ),
                      let vectorRange = trimmedCharacterRange(
                        in: visible,
                        lowerBound: comma + 1,
                        upperBound: closeParen
                      ) else {
                    cursor = closeParen + 1
                    continue
                }

                let scalar = String(visible[scalarRange])
                let vector = String(visible[vectorRange])
                guard isNumericLiteral(scalar),
                      isVectorSwizzleExpression(vector) else {
                    cursor = closeParen + 1
                    continue
                }

                let originalScalar = String(original[scalarRange])
                let originalVector = String(original[vectorRange])
                let replacement = Array(
                    "max(\(originalVector), float(\(originalScalar)))"
                )
                replacements.append((cursor..<(closeParen + 1), replacement))
                cursor = closeParen + 1
            }

            guard !replacements.isEmpty else { continue }
            var rewritten = original
            for replacement in replacements.reversed() {
                rewritten.replaceSubrange(replacement.range, with: replacement.text)
            }
            lines[lineIndex] = String(rewritten)
        }

        return lines.joined(separator: "\n")
    }

    private static func isNumericLiteral(_ text: String) -> Bool {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.last == "f" || normalized.last == "F" {
            normalized.removeLast()
        }
        return !normalized.isEmpty && Double(normalized) != nil
    }

    private static func isVectorSwizzleExpression(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace }
        let components = compact.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2,
              let swizzle = components.last,
              (2...4).contains(swizzle.count),
              swizzle.allSatisfy({ "xyzwrgba stpq".contains($0) }) else {
            return false
        }
        return components.dropLast().allSatisfy { component in
            guard let first = component.first, isIdentStartChar(first) else { return false }
            return component.dropFirst().allSatisfy(isIdentContChar)
        }
    }

    /// Converts HLSL-style writes to fragment inputs into writes to local
    /// copies. For example:
    ///
    ///     varying vec2 v_TexCoord;
    ///     void main() { v_TexCoord = v_TexCoord.yx; }
    ///
    /// becomes:
    ///
    ///     void main() {
    ///         vec2 __we_mutable_v_TexCoord = v_TexCoord;
    ///         __we_mutable_v_TexCoord = __we_mutable_v_TexCoord.yx;
    ///     }
    ///
    /// The transform intentionally accepts only unconditional, top-level,
    /// single-name `varying`/`in` declarations and direct lvalue writes in
    /// `main`. Ambiguous declarations or mutation through `out`/`inout`
    /// calls are left for glslang diagnostics instead of being guessed at.
    public static func polyfillMutableFragmentInputs(_ source: String) -> String {
        let sourceCharacters = Array(source)
        let visibleCharacters = maskShaderCommentsAndDirectives(in: source)
        guard let mainBody = findMainBody(in: visibleCharacters) else {
            return source
        }

        let declarations = collectFragmentInputDeclarations(in: source)
        guard !declarations.isEmpty else { return source }

        let allIdentifierRanges = identifierTokenRanges(
            in: visibleCharacters,
            range: mainBody.contents
        )
        var mutableDeclarations: [FragmentInputDeclaration] = []

        for declaration in declarations {
            let alias = mutableFragmentInputAlias(for: declaration.name)
            guard !containsIdentifier(alias, in: visibleCharacters),
                  !hasLocalDeclaration(
                    named: declaration.name,
                    typeName: declaration.typeName,
                    identifierRanges: allIdentifierRanges,
                    characters: visibleCharacters
                  ),
                  isFragmentInputMutated(
                    declaration.name,
                    identifierRanges: allIdentifierRanges,
                    characters: visibleCharacters,
                    bodyRange: mainBody.contents
                  ) else {
                continue
            }
            mutableDeclarations.append(declaration)
        }

        guard !mutableDeclarations.isEmpty else { return source }

        let aliases = Dictionary(uniqueKeysWithValues: mutableDeclarations.map {
            ($0.name, mutableFragmentInputAlias(for: $0.name))
        })
        var replacements: [(range: Range<Int>, text: [Character])] = []
        for range in allIdentifierRanges {
            let name = String(visibleCharacters[range])
            guard let alias = aliases[name],
                  !isMemberIdentifier(
                    at: range.lowerBound,
                    characters: visibleCharacters,
                    lowerBound: mainBody.contents.lowerBound
                  ) else {
                continue
            }
            replacements.append((range, Array(alias)))
        }

        var rewritten = sourceCharacters
        for replacement in replacements.sorted(by: {
            $0.range.lowerBound > $1.range.lowerBound
        }) {
            rewritten.replaceSubrange(replacement.range, with: replacement.text)
        }

        let localCopies = mutableDeclarations.map { declaration in
            "    \(declaration.typeName) \(mutableFragmentInputAlias(for: declaration.name)) = \(declaration.name);"
        }.joined(separator: "\n")
        let needsTrailingNewline = mainBody.openBrace + 1 < sourceCharacters.count
            && sourceCharacters[mainBody.openBrace + 1] != "\n"
            && sourceCharacters[mainBody.openBrace + 1] != "\r"
        let insertion = "\n\(localCopies)" + (needsTrailingNewline ? "\n" : "")
        rewritten.insert(contentsOf: insertion, at: mainBody.openBrace + 1)
        return String(rewritten)
    }

    private static func collectFragmentInputDeclarations(
        in source: String
    ) -> [FragmentInputDeclaration] {
        let lines = source.components(separatedBy: "\n")
        let declarationQualifiers: Set<String> = [
            "centroid", "flat", "highp", "invariant", "lowp", "mediump",
            "noperspective", "sample", "smooth"
        ]
        var declarations: [FragmentInputDeclaration] = []
        var seenNames: Set<String> = []
        var inBlockComment = false
        var braceDepth = 0
        var conditionalDepth = 0

        for line in lines {
            let visible = maskCommentsPreservingColumns(
                in: Array(line),
                inBlockComment: &inBlockComment
            )
            guard let firstCode = visible.firstIndex(where: { !$0.isWhitespace }) else {
                continue
            }

            if visible[firstCode] == "#" {
                let directive = String(visible[firstCode...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if directive.hasPrefix("#if ")
                    || directive.hasPrefix("#if\t")
                    || directive.hasPrefix("#ifdef")
                    || directive.hasPrefix("#ifndef") {
                    conditionalDepth += 1
                } else if directive.hasPrefix("#endif") {
                    conditionalDepth = max(0, conditionalDepth - 1)
                }
                continue
            }

            if braceDepth == 0, conditionalDepth == 0 {
                let statement = String(visible)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if statement.hasSuffix(";"),
                   !statement.contains("(") && !statement.contains("=")
                    && !statement.contains("[") && !statement.contains(",") {
                    let body = statement.dropLast()
                    let tokens = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                    if let storageIndex = tokens.firstIndex(where: {
                        $0 == "varying" || $0 == "in"
                    }), tokens.count >= storageIndex + 3,
                       tokens[..<storageIndex].allSatisfy({ declarationQualifiers.contains($0) }) {
                        let afterStorage = Array(tokens[(storageIndex + 1)...])
                        if afterStorage.count >= 2,
                           afterStorage.dropLast(2).allSatisfy({ declarationQualifiers.contains($0) }) {
                            let typeName = afterStorage[afterStorage.count - 2]
                            let name = afterStorage[afterStorage.count - 1]
                            if isGLSLIdentifier(typeName), isGLSLIdentifier(name),
                               seenNames.insert(name).inserted {
                                declarations.append(.init(typeName: typeName, name: name))
                            }
                        }
                    }
                }
            }

            for character in visible {
                if character == "{" { braceDepth += 1 }
                if character == "}" { braceDepth = max(0, braceDepth - 1) }
            }
        }

        return declarations
    }

    /// Masks comments and preprocessor directive lines while preserving one
    /// Character per source Character, so lexical ranges can be applied to
    /// the original source without offset conversion.
    private static func maskShaderCommentsAndDirectives(in source: String) -> [Character] {
        let original = Array(source)
        var visible = original
        var inBlockComment = false
        var inLineComment = false
        var inDirective = false
        var hasCodeOnLine = false
        var cursor = 0

        while cursor < original.count {
            let character = original[cursor]
            if character.isNewline {
                inLineComment = false
                inDirective = false
                hasCodeOnLine = false
                cursor += 1
                continue
            }
            if inLineComment || inDirective {
                visible[cursor] = " "
                cursor += 1
                continue
            }
            if inBlockComment {
                visible[cursor] = " "
                if cursor + 1 < original.count,
                   original[cursor] == "*", original[cursor + 1] == "/" {
                    visible[cursor + 1] = " "
                    inBlockComment = false
                    cursor += 2
                } else {
                    cursor += 1
                }
                continue
            }
            if cursor + 1 < original.count,
               original[cursor] == "/", original[cursor + 1] == "/" {
                visible[cursor] = " "
                visible[cursor + 1] = " "
                inLineComment = true
                cursor += 2
                continue
            }
            if cursor + 1 < original.count,
               original[cursor] == "/", original[cursor + 1] == "*" {
                visible[cursor] = " "
                visible[cursor + 1] = " "
                inBlockComment = true
                cursor += 2
                continue
            }
            if !hasCodeOnLine {
                if character.isWhitespace {
                    cursor += 1
                    continue
                }
                if character == "#" {
                    visible[cursor] = " "
                    inDirective = true
                    cursor += 1
                    continue
                }
                hasCodeOnLine = true
            }
            cursor += 1
        }

        return visible
    }

    private static func findMainBody(in characters: [Character]) -> ShaderMainBody? {
        var cursor = 0
        var braceDepth = 0

        while cursor < characters.count {
            if characters[cursor] == "{" {
                braceDepth += 1
                cursor += 1
                continue
            }
            if characters[cursor] == "}" {
                braceDepth = max(0, braceDepth - 1)
                cursor += 1
                continue
            }
            guard braceDepth == 0, isIdentStartChar(characters[cursor]) else {
                cursor += 1
                continue
            }

            let firstRange = identifierRange(in: characters, startingAt: cursor)
            guard String(characters[firstRange]) == "void" else {
                cursor = firstRange.upperBound
                continue
            }
            var probe = skippingWhitespace(in: characters, from: firstRange.upperBound)
            guard probe < characters.count, isIdentStartChar(characters[probe]) else {
                cursor = firstRange.upperBound
                continue
            }
            let nameRange = identifierRange(in: characters, startingAt: probe)
            guard String(characters[nameRange]) == "main" else {
                cursor = nameRange.upperBound
                continue
            }
            probe = skippingWhitespace(in: characters, from: nameRange.upperBound)
            guard probe < characters.count, characters[probe] == "(",
                  let closeParen = matchingDelimiter(
                    in: characters,
                    openingAt: probe,
                    open: "(",
                    close: ")",
                    upperBound: characters.count
                  ) else {
                cursor = nameRange.upperBound
                continue
            }
            probe = skippingWhitespace(in: characters, from: closeParen + 1)
            guard probe < characters.count, characters[probe] == "{",
                  let closeBrace = matchingDelimiter(
                    in: characters,
                    openingAt: probe,
                    open: "{",
                    close: "}",
                    upperBound: characters.count
                  ) else {
                cursor = nameRange.upperBound
                continue
            }
            return ShaderMainBody(openBrace: probe, closeBrace: closeBrace)
        }

        return nil
    }

    private static func identifierTokenRanges(
        in characters: [Character],
        range: Range<Int>
    ) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var cursor = range.lowerBound
        while cursor < range.upperBound {
            guard isIdentStartChar(characters[cursor]) else {
                cursor += 1
                continue
            }
            let tokenRange = identifierRange(in: characters, startingAt: cursor)
            result.append(tokenRange)
            cursor = tokenRange.upperBound
        }
        return result
    }

    private static func identifierRange(
        in characters: [Character],
        startingAt start: Int
    ) -> Range<Int> {
        var end = start + 1
        while end < characters.count, isIdentContChar(characters[end]) {
            end += 1
        }
        return start..<end
    }

    private static func skippingWhitespace(
        in characters: [Character],
        from start: Int,
        upperBound: Int? = nil
    ) -> Int {
        let limit = upperBound ?? characters.count
        var cursor = start
        while cursor < limit, characters[cursor].isWhitespace { cursor += 1 }
        return cursor
    }

    private static func matchingDelimiter(
        in characters: [Character],
        openingAt start: Int,
        open: Character,
        close: Character,
        upperBound: Int
    ) -> Int? {
        var depth = 0
        for index in start..<upperBound {
            if characters[index] == open { depth += 1 }
            if characters[index] == close {
                depth -= 1
                if depth == 0 { return index }
                if depth < 0 { return nil }
            }
        }
        return nil
    }

    private static func containsIdentifier(
        _ identifier: String,
        in characters: [Character]
    ) -> Bool {
        var cursor = 0
        while cursor < characters.count {
            guard isIdentStartChar(characters[cursor]) else {
                cursor += 1
                continue
            }
            let range = identifierRange(in: characters, startingAt: cursor)
            if String(characters[range]) == identifier { return true }
            cursor = range.upperBound
        }
        return false
    }

    private static func mutableFragmentInputAlias(for name: String) -> String {
        "__we_mutable_\(name)"
    }

    private static func hasLocalDeclaration(
        named name: String,
        typeName: String,
        identifierRanges: [Range<Int>],
        characters: [Character]
    ) -> Bool {
        let scalarAndAggregateTypes: Set<String> = [
            "bool", "bvec2", "bvec3", "bvec4", "double", "dvec2", "dvec3", "dvec4",
            "float", "int", "ivec2", "ivec3", "ivec4", "mat2", "mat2x2", "mat2x3",
            "mat2x4", "mat3", "mat3x2", "mat3x3", "mat3x4", "mat4", "mat4x2",
            "mat4x3", "mat4x4", "uint", "uvec2", "uvec3", "uvec4", "vec2", "vec3",
            "vec4", typeName
        ]

        for (index, range) in identifierRanges.enumerated()
        where String(characters[range]) == name && index > 0 {
            let previousRange = identifierRanges[index - 1]
            guard scalarAndAggregateTypes.contains(String(characters[previousRange])),
                  characters[previousRange.upperBound..<range.lowerBound].allSatisfy({ $0.isWhitespace }) else {
                continue
            }
            let following = skippingWhitespace(in: characters, from: range.upperBound)
            if following >= characters.count
                || ["=", ";", "[", ","].contains(characters[following]) {
                return true
            }
        }
        return false
    }

    private static func isFragmentInputMutated(
        _ name: String,
        identifierRanges: [Range<Int>],
        characters: [Character],
        bodyRange: Range<Int>
    ) -> Bool {
        for range in identifierRanges where String(characters[range]) == name {
            guard !isMemberIdentifier(
                at: range.lowerBound,
                characters: characters,
                lowerBound: bodyRange.lowerBound
            ) else {
                continue
            }
            if hasPrefixIncrementOrDecrement(
                before: range.lowerBound,
                characters: characters,
                lowerBound: bodyRange.lowerBound
            ) {
                return true
            }

            var cursor = skippingWhitespace(
                in: characters,
                from: range.upperBound,
                upperBound: bodyRange.upperBound
            )
            while cursor < bodyRange.upperBound {
                if characters[cursor] == "." {
                    cursor = skippingWhitespace(
                        in: characters,
                        from: cursor + 1,
                        upperBound: bodyRange.upperBound
                    )
                    guard cursor < bodyRange.upperBound,
                          isIdentStartChar(characters[cursor]) else {
                        break
                    }
                    cursor = identifierRange(in: characters, startingAt: cursor).upperBound
                    cursor = skippingWhitespace(
                        in: characters,
                        from: cursor,
                        upperBound: bodyRange.upperBound
                    )
                    continue
                }
                if characters[cursor] == "[",
                   let closeBracket = matchingDelimiter(
                    in: characters,
                    openingAt: cursor,
                    open: "[",
                    close: "]",
                    upperBound: bodyRange.upperBound
                   ) {
                    cursor = skippingWhitespace(
                        in: characters,
                        from: closeBracket + 1,
                        upperBound: bodyRange.upperBound
                    )
                    continue
                }
                break
            }

            if isMutationOperator(
                in: characters,
                at: cursor,
                upperBound: bodyRange.upperBound
            ) {
                return true
            }
        }
        return false
    }

    private static func isMemberIdentifier(
        at start: Int,
        characters: [Character],
        lowerBound: Int
    ) -> Bool {
        var cursor = start
        while cursor > lowerBound {
            cursor -= 1
            if characters[cursor].isWhitespace { continue }
            return characters[cursor] == "."
        }
        return false
    }

    private static func hasPrefixIncrementOrDecrement(
        before start: Int,
        characters: [Character],
        lowerBound: Int
    ) -> Bool {
        var significant: [Character] = []
        var cursor = start
        while cursor > lowerBound, significant.count < 2 {
            cursor -= 1
            if !characters[cursor].isWhitespace {
                significant.append(characters[cursor])
            }
        }
        return significant == ["+", "+"] || significant == ["-", "-"]
    }

    private static func isMutationOperator(
        in characters: [Character],
        at start: Int,
        upperBound: Int
    ) -> Bool {
        guard start < upperBound else { return false }
        let first = characters[start]
        let second = start + 1 < upperBound ? characters[start + 1] : "\0"
        let third = start + 2 < upperBound ? characters[start + 2] : "\0"

        if first == "=" { return second != "=" }
        if ["+", "-"].contains(first), second == first { return true }
        if ["+", "-", "*", "/", "%", "&", "|", "^"].contains(first), second == "=" {
            return true
        }
        return ["<", ">"].contains(first) && second == first && third == "="
    }

    /// Removes `// [COMBO] {...}` lines and trailing `// {...}` on uniform lines.
    static func stripWPEMetadata(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            // Remove entire line if it's a [COMBO] comment
            if trimmed.hasPrefix("// [COMBO]") {
                lines[i] = ""
                continue
            }
            // Remove WPE-specific #require directives (not valid GLSL)
            if trimmed.hasPrefix("#require") {
                lines[i] = ""
                continue
            }
            // Strip trailing // {...} JSON metadata on uniform/sampler lines
            if let uniformRange = lines[i].range(of: "uniform ") {
                // Find trailing // { ... }
                if let commentStart = findTrailingJSONComment(lines[i]) {
                    lines[i] = String(lines[i][..<commentStart])
                        .trimmingCharacters(in: .whitespaces)
                }
                _ = uniformRange // suppress unused warning
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Patches a Workshop-shader pattern that GLSL rejects but HLSL
    /// silently accepts: a `for (int i = u_X; i <op> u_Y; ...)` loop
    /// header where `u_X` / `u_Y` are declared `uniform float`. GLSL is
    /// strict — implicit `float -> int` conversions are illegal at the
    /// assignment / comparison / argument level.
    ///
    /// Wraps each side of the for-init / for-test that's a bare
    /// identifier matching a known `uniform float` declaration with
    /// `int(...)`. Conservative on purpose:
    ///   - only the `for (int <name> = <bareIdent>; <name> <op> <bareIdent>; ...)`
    ///     shape is touched
    ///   - the third clause (increment) and any other expression in the
    ///     shader is left alone
    ///   - identifiers that are not declared `uniform float` are left
    ///     alone (so `for (int i = 0; ...)` is unaffected)
    ///
    /// This is NOT in `linux-wallpaperengine-ref`. The C++ reference
    /// uses glslang via library and gets the same hard error; Workshop
    /// users on Windows test against the proprietary WE which has more
    /// permissive HLSL-style rules. Per scene-renderer-m6 spec we patch
    /// at preprocess time so these third-party effects compile.
    public static func patchForLoopFloatToIntCast(_ source: String) -> String {
        let floatUniforms = collectFloatUniformNames(in: source)
        if floatUniforms.isEmpty { return source }

        // Identifier character set per GLSL: [A-Za-z_][A-Za-z_0-9]*.
        let identStart = CharacterSet.letters.union(CharacterSet(charactersIn: "_"))
        let identCont = identStart.union(CharacterSet.decimalDigits)

        var output = ""
        output.reserveCapacity(source.count + 32)
        var iter = source.startIndex
        while iter < source.endIndex {
            // Look for "for" keyword followed by whitespace and `(`.
            // Must be word-isolated (no leading identifier char).
            if source[iter] == "f",
               let forEnd = source.index(iter, offsetBy: 3, limitedBy: source.endIndex),
               String(source[iter..<forEnd]) == "for",
               isWordBoundary(before: iter, in: source, identCont: identCont),
               forEnd < source.endIndex,
               !identCont.contains(unicode(source[forEnd])) {
                // Skip whitespace until `(`.
                var p = forEnd
                while p < source.endIndex, source[p].isWhitespace { p = source.index(after: p) }
                guard p < source.endIndex, source[p] == "(" else {
                    output.append(source[iter])
                    iter = source.index(after: iter)
                    continue
                }
                let openParen = p
                // Find the matching close paren on the same logical
                // for-header (no nesting expected in `for (..; ..; ..)`
                // but we still balance to be safe).
                guard let closeParen = matchingCloseParen(in: source, after: openParen) else {
                    output.append(source[iter])
                    iter = source.index(after: iter)
                    continue
                }
                let header = String(source[source.index(after: openParen)..<closeParen])
                let patched = patchForHeaderClauses(header, floatUniforms: floatUniforms,
                                                    identStart: identStart, identCont: identCont)
                output.append("for (")
                output.append(patched)
                output.append(")")
                iter = source.index(after: closeParen)
                continue
            }

            output.append(source[iter])
            iter = source.index(after: iter)
        }
        return output
    }

    /// Collect every name declared as `uniform float NAME;` (single-
    /// scalar; no arrays, no `vec2/vec3/vec4`). Conservative: only
    /// patches loops referencing scalar float uniforms.
    public static func collectFloatUniformNames(in source: String) -> Set<String> {
        var names: Set<String> = []
        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // Match `uniform float <name>` (no array brackets).
            guard line.hasPrefix("uniform ") else { continue }
            let after = line.dropFirst("uniform ".count).trimmingCharacters(in: .whitespaces)
            guard after.hasPrefix("float ") else { continue }
            let nameAndRest = after.dropFirst("float ".count).trimmingCharacters(in: .whitespaces)
            // Take chars up to the first non-identifier char (`;`, ` `,
            // `[`, `=`, `,`).
            var name = ""
            for ch in nameAndRest {
                if ch.isLetter || ch.isNumber || ch == "_" { name.append(ch) }
                else { break }
            }
            // Reject array declarations: name immediately followed by `[`.
            let afterName = nameAndRest.dropFirst(name.count)
            if afterName.first == "[" { continue }
            if !name.isEmpty { names.insert(name) }
        }
        return names
    }

    /// Splits a for-header by `;` into init / test / step clauses, then
    /// rewrites init and test if they reference a single bare float-
    /// uniform identifier.
    private static func patchForHeaderClauses(
        _ header: String,
        floatUniforms: Set<String>,
        identStart: CharacterSet,
        identCont: CharacterSet
    ) -> String {
        let parts = header.split(separator: ";", maxSplits: 2,
                                 omittingEmptySubsequences: false)
        guard parts.count == 3 else { return header }

        var init_ = String(parts[0])
        var test = String(parts[1])
        let step = String(parts[2])

        // Init clause shape: `int <var> = <expr>` (with optional
        // whitespace). Patch only the RHS of `=` if RHS is a bare
        // identifier in floatUniforms.
        init_ = rewriteAssignmentRHSIfFloatIdent(init_, uniforms: floatUniforms,
                                                  identStart: identStart, identCont: identCont)
        // Test clause shape: `<var> <op> <expr>` where <op> is one of
        // <, <=, >, >=, !=, ==. Patch only the RHS if it's a bare ident.
        test = rewriteComparisonRHSIfFloatIdent(test, uniforms: floatUniforms,
                                                 identStart: identStart, identCont: identCont)

        return init_ + ";" + test + ";" + step
    }

    /// Rewrite `<lhs> = <rhs>` so that `<rhs>` becomes `int(<rhs>)` iff
    /// `<rhs>` is a bare identifier in `uniforms`. Returns the original
    /// string for any other shape.
    private static func rewriteAssignmentRHSIfFloatIdent(
        _ clause: String,
        uniforms: Set<String>,
        identStart: CharacterSet,
        identCont: CharacterSet
    ) -> String {
        guard let eq = clause.firstIndex(of: "=") else { return clause }
        let prev = clause.index(before: eq)
        // Skip `==`, `<=`, `>=`, `!=`, `+=`, `-=`, `*=`, `/=`. We only
        // patch a single `=` (assignment).
        if prev >= clause.startIndex {
            let pc = clause[prev]
            if pc == "=" || pc == "<" || pc == ">" || pc == "!"
                || pc == "+" || pc == "-" || pc == "*" || pc == "/" {
                return clause
            }
        }
        let lhs = clause[..<eq]
        let rhs = clause[clause.index(after: eq)...]
        let rhsTrimmed = rhs.trimmingCharacters(in: .whitespaces)
        guard !rhsTrimmed.isEmpty,
              isBareIdentifier(rhsTrimmed, identStart: identStart, identCont: identCont),
              uniforms.contains(rhsTrimmed) else {
            return clause
        }
        return "\(lhs)= int(\(rhsTrimmed))"
    }

    /// Rewrite `<lhs> <op> <rhs>` so that `<rhs>` becomes `int(<rhs>)`
    /// iff `<rhs>` is a bare identifier in `uniforms`.
    private static func rewriteComparisonRHSIfFloatIdent(
        _ clause: String,
        uniforms: Set<String>,
        identStart: CharacterSet,
        identCont: CharacterSet
    ) -> String {
        // Find the comparison operator. Order matters: 2-char ops first.
        let twoCharOps = ["<=", ">=", "==", "!="]
        let oneCharOps: [Character] = ["<", ">"]

        var opRange: Range<String.Index>? = nil
        for op in twoCharOps {
            if let r = clause.range(of: op) { opRange = r; break }
        }
        if opRange == nil {
            for op in oneCharOps {
                if let r = clause.firstIndex(of: op) {
                    opRange = r..<clause.index(after: r); break
                }
            }
        }
        guard let opR = opRange else { return clause }

        let rhs = clause[opR.upperBound...]
        let rhsTrimmed = rhs.trimmingCharacters(in: .whitespaces)
        guard !rhsTrimmed.isEmpty,
              isBareIdentifier(rhsTrimmed, identStart: identStart, identCont: identCont),
              uniforms.contains(rhsTrimmed) else {
            return clause
        }
        let prefix = clause[..<opR.upperBound]
        return "\(prefix) int(\(rhsTrimmed))"
    }

    private static func isBareIdentifier(_ s: String,
                                         identStart: CharacterSet,
                                         identCont: CharacterSet) -> Bool {
        guard let first = s.first else { return false }
        guard identStart.contains(unicode(first)) else { return false }
        for ch in s.dropFirst() {
            if !identCont.contains(unicode(ch)) { return false }
        }
        return true
    }

    /// True iff the position immediately before `idx` is either the
    /// start of the source or a non-identifier character. Prevents
    /// matches like `for_each` (which contains `for` as a substring).
    private static func isWordBoundary(before idx: String.Index, in source: String,
                                       identCont: CharacterSet) -> Bool {
        if idx == source.startIndex { return true }
        let prev = source.index(before: idx)
        return !identCont.contains(unicode(source[prev]))
    }

    /// Find the matching `)` for an opening `(` at `open`. Tracks nesting.
    private static func matchingCloseParen(in source: String,
                                           after open: String.Index) -> String.Index? {
        var depth = 1
        var i = source.index(after: open)
        while i < source.endIndex {
            let c = source[i]
            if c == "(" { depth += 1 }
            else if c == ")" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = source.index(after: i)
        }
        return nil
    }

    private static func unicode(_ ch: Character) -> Unicode.Scalar {
        ch.unicodeScalars.first ?? Unicode.Scalar(0)
    }

    public static func polyfillFloatAsBoolTernary(_ source: String) -> String {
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
                if !isIdentContChar(prev) { break }
                idStart = output.index(before: idStart)
            }
            // Step 3: validate identifier.
            guard idStart < idEnd else {
                output.append("?")
                iter = source.index(after: iter)
                continue
            }
            let id = String(output[idStart..<idEnd])
            guard let firstCh = id.first, isIdentStartChar(firstCh) else {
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
                    isClean = true
                case "\n", ";", ",", "(", "{", "}", ":":
                    isClean = true
                case "=":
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

    /// Some WE shaders use 'active' as a local. glslang reserves the token.
    /// Leave uniform metadata and unrelated identifiers intact.
    static func polyfillActiveReservedWord(_ source: String) -> String {
        guard source.contains("active") else { return source }
        var name = "_we_active"
        while source.contains(name) { name += "_" }
        let pattern = #"(?s)/\*.*?\*/|//[^\r\n]*|"[^"\r\n]*"|\bactive\b"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return source }
        let text = source as NSString
        var result = ""
        var start = 0
        for match in re.matches(in: source, range: NSRange(location: 0, length: text.length))
            where text.substring(with: match.range) == "active" {
            result += text.substring(with: NSRange(location: start, length: match.range.location - start))
            result += name
            start = NSMaxRange(match.range)
        }
        return result + text.substring(from: start)
    }

    public static func polyfillInputReservedWord(_ source: String) -> String {
        // Identifier character set per GLSL: [A-Za-z_][A-Za-z_0-9]*.
        let identStart = CharacterSet.letters.union(CharacterSet(charactersIn: "_"))
        let identCont = identStart.union(CharacterSet.decimalDigits)

        var output = ""
        output.reserveCapacity(source.count + 32)
        var iter = source.startIndex
        while iter < source.endIndex {
            // Look for word-isolated 5-char keyword "input".
            if source[iter] == "i",
               let endIdx = source.index(iter, offsetBy: 5, limitedBy: source.endIndex),
               String(source[iter..<endIdx]) == "input",
               isWordBoundary(before: iter, in: source, identCont: identCont),
               // Trailing word boundary: end-of-source or non-ident-cont char.
               (endIdx == source.endIndex
                || !identCont.contains(unicode(source[endIdx]))) {
                output.append("_input")
                iter = endIdx
                continue
            }

            output.append(source[iter])
            iter = source.index(after: iter)
        }
        return output
    }

    public static func polyfillSpecConstantEndifMismatch(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        var depth = 0
        var inBlockComment = false

        for lineIdx in 0..<lines.count {
            let line = lines[lineIdx]
            let (kind, newInBlock) = parseDirectiveAtLineStart(
                line, inBlockComment: inBlockComment
            )
            switch kind {
            case .ifFamily:
                depth += 1
            case .endif:
                if depth > 0 {
                    depth -= 1
                } else {
                    // ORPHAN — neutralize this line (preserve line
                    // number; just prefix as a line comment).
                    lines[lineIdx] =
                        "// orphan #endif neutralized by polyfillSpecConstantEndifMismatch: "
                        + line
                    // depth stays 0 — orphan does not change depth.
                }
            case .elseElif, .none:
                break
            }
            inBlockComment = newInBlock
        }

        return lines.joined(separator: "\n")
    }

    /// Strips a trailing semicolon on `#if` / `#elif` preprocessor lines
    /// (for example `#elif AUDIOSAMPLES == 32;`) that DirectX HLSL tolerates
    /// or skips in inactive branches, while GLSL rejects as unexpected tokens
    /// following a preprocessor directive.
    public static func polyfillDirectiveTrailingSemicolon(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        var inBlockComment = false

        for lineIndex in lines.indices {
            let original = Array(lines[lineIndex])
            let visible = maskCommentsPreservingColumns(
                in: original,
                inBlockComment: &inBlockComment
            )
            guard let firstCode = visible.firstIndex(where: { !$0.isWhitespace }),
                  visible[firstCode] == "#" else {
                continue
            }
            var j = firstCode + 1
            while j < visible.count && (visible[j] == " " || visible[j] == "\t") {
                j += 1
            }
            var k = j
            while k < visible.count && visible[k].isLetter {
                k += 1
            }
            let directive = String(visible[j..<k])
            guard directive == "if" || directive == "elif" else { continue }
            var end = visible.count
            while end > k && visible[end - 1].isWhitespace {
                end -= 1
            }
            guard end > k, visible[end - 1] == ";" else { continue }
            var rewritten = original
            rewritten.remove(at: end - 1)
            lines[lineIndex] = String(rewritten)
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Polyfill: HLSL numeric conversions around `%` (Step 2.9)

    /// Rewrites a conservative HLSL-dialect declaration shape that
    /// strict GLSL cannot type-check:
    ///
    ///     uint result = <lhs> % <rhs>;
    ///     int result = <lhs> % <rhs>;
    ///
    /// The operands are explicitly converted to the declared integer
    /// type. For an unsigned destination, unsuffixed integer literals
    /// inside either operand also receive a `u` suffix so expressions
    /// such as `(previous + 1)` do not fail before the outer `uint(...)`
    /// conversion is applied.
    ///
    /// The transform is intentionally syntax-scoped rather than a
    /// general expression parser:
    ///   - exactly one `%` operator on the declaration line
    ///   - a plain scalar `int` or `uint` declaration on the LHS
    ///   - a terminating semicolon on the same line
    ///   - preprocessor directives and comment-only occurrences ignored
    ///
    /// This covers shared Workshop materials such as
    /// `Simple_Audio_Bars` while preserving unrelated legal GLSL and
    /// leaving ambiguous cases for glslang diagnostics.
    public static func polyfillHLSLIntegerModuloAssignments(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        var inBlockComment = false

        for lineIndex in lines.indices {
            let original = Array(lines[lineIndex])
            let visible = maskCommentsPreservingColumns(
                in: original,
                inBlockComment: &inBlockComment
            )

            guard let firstCode = visible.firstIndex(where: { !$0.isWhitespace }),
                  visible[firstCode] != "#" else {
                continue
            }

            let moduloOperators = visible.indices.filter { idx in
                guard visible[idx] == "%" else { return false }
                let previous = idx > visible.startIndex ? visible[idx - 1] : "\0"
                let next = idx + 1 < visible.endIndex ? visible[idx + 1] : "\0"
                return previous != "%" && next != "%" && next != "="
            }
            guard moduloOperators.count == 1,
                  let modulo = moduloOperators.first,
                  let semicolon = visible[(modulo + 1)...].firstIndex(of: ";") else {
                continue
            }

            guard let assignment = visible[..<modulo].indices.reversed().first(where: { idx in
                isPlainAssignmentOperator(in: visible, at: idx)
            }) else {
                continue
            }

            let declarationText = String(visible[..<assignment])
                .trimmingCharacters(in: .whitespaces)
            let declarationTokens = declarationText
                .components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty }
            guard declarationTokens.count >= 2 else { continue }

            let targetType = declarationTokens[declarationTokens.count - 2]
            let variableName = declarationTokens[declarationTokens.count - 1]
            let allowedQualifiers: Set<String> = ["const", "highp", "mediump", "lowp", "static"]
            guard targetType == "int" || targetType == "uint",
                  isGLSLIdentifier(variableName),
                  declarationTokens.dropLast(2).allSatisfy({ allowedQualifiers.contains($0) }) else {
                continue
            }

            guard let leftRange = trimmedCharacterRange(
                in: visible,
                lowerBound: assignment + 1,
                upperBound: modulo
            ), let rightRange = trimmedCharacterRange(
                in: visible,
                lowerBound: modulo + 1,
                upperBound: semicolon
            ) else {
                continue
            }

            let leftOriginal = String(original[leftRange])
            let rightOriginal = String(original[rightRange])
            if isEntireTypeConstructor(leftOriginal, type: targetType),
               isEntireTypeConstructor(rightOriginal, type: targetType) {
                continue
            }

            let normalizedLeft = targetType == "uint"
                ? suffixUnsignedIntegerLiterals(in: leftOriginal)
                : leftOriginal
            let normalizedRight = targetType == "uint"
                ? suffixUnsignedIntegerLiterals(in: rightOriginal)
                : rightOriginal
            let replacement = Array(
                "\(targetType)(\(normalizedLeft)) % \(targetType)(\(normalizedRight))"
            )

            var rewritten = original
            rewritten.replaceSubrange(leftRange.lowerBound..<rightRange.upperBound,
                                      with: replacement)
            lines[lineIndex] = String(rewritten)
        }

        return lines.joined(separator: "\n")
    }

    /// Replaces comment characters with spaces while preserving the
    /// original character count, allowing integer offsets to be reused
    /// against the untouched source line. Carries block-comment state
    /// between lines.
    private static func maskCommentsPreservingColumns(
        in line: [Character],
        inBlockComment: inout Bool
    ) -> [Character] {
        var result = line
        var i = 0
        while i < line.count {
            if inBlockComment {
                result[i] = " "
                if i + 1 < line.count, line[i] == "*", line[i + 1] == "/" {
                    result[i + 1] = " "
                    inBlockComment = false
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if i + 1 < line.count, line[i] == "/", line[i + 1] == "/" {
                for j in i..<line.count { result[j] = " " }
                break
            }
            if i + 1 < line.count, line[i] == "/", line[i + 1] == "*" {
                result[i] = " "
                result[i + 1] = " "
                inBlockComment = true
                i += 2
                continue
            }
            i += 1
        }
        return result
    }

    private static func isPlainAssignmentOperator(
        in characters: [Character],
        at index: Int
    ) -> Bool {
        guard characters[index] == "=" else { return false }
        let previous = index > characters.startIndex ? characters[index - 1] : "\0"
        let next = index + 1 < characters.endIndex ? characters[index + 1] : "\0"
        let compoundPrefixes: Set<Character> = ["=", "!", "<", ">", "+", "-", "*", "/", "%", "&", "|", "^"]
        return !compoundPrefixes.contains(previous) && next != "="
    }

    private static func trimmedCharacterRange(
        in characters: [Character],
        lowerBound: Int,
        upperBound: Int
    ) -> Range<Int>? {
        guard lowerBound <= upperBound else { return nil }
        var lower = lowerBound
        var upper = upperBound
        while lower < upper, characters[lower].isWhitespace { lower += 1 }
        while upper > lower, characters[upper - 1].isWhitespace { upper -= 1 }
        return lower < upper ? lower..<upper : nil
    }

    private static func isGLSLIdentifier(_ text: String) -> Bool {
        guard let first = text.first, isIdentStartChar(first) else { return false }
        return text.dropFirst().allSatisfy(isIdentContChar)
    }

    /// True only when `expression` is exactly `type(...)`, with the
    /// outer constructor's closing parenthesis at the end. Used to make
    /// the production transform idempotent.
    private static func isEntireTypeConstructor(_ expression: String, type: String) -> Bool {
        let chars = Array(expression.trimmingCharacters(in: .whitespaces))
        let prefix = Array(type + "(")
        guard chars.count > prefix.count,
              Array(chars.prefix(prefix.count)) == prefix else {
            return false
        }
        var depth = 0
        for index in type.count..<chars.count {
            if chars[index] == "(" { depth += 1 }
            if chars[index] == ")" {
                depth -= 1
                if depth == 0 { return index == chars.count - 1 }
                if depth < 0 { return false }
            }
        }
        return false
    }

    /// Adds `u` to unsuffixed integer literals in a uint operand while
    /// leaving identifiers, floating-point literals, existing suffixes,
    /// and comments unchanged. This is intentionally a small lexical
    /// pass, not an expression rewrite.
    private static func suffixUnsignedIntegerLiterals(in expression: String) -> String {
        let chars = Array(expression)
        var output = ""
        output.reserveCapacity(expression.count + 4)
        var i = 0
        var inBlockComment = false

        while i < chars.count {
            if inBlockComment {
                output.append(chars[i])
                if i + 1 < chars.count, chars[i] == "*", chars[i + 1] == "/" {
                    output.append(chars[i + 1])
                    inBlockComment = false
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            if i + 1 < chars.count, chars[i] == "/", chars[i + 1] == "*" {
                output.append(chars[i])
                output.append(chars[i + 1])
                inBlockComment = true
                i += 2
                continue
            }
            if i + 1 < chars.count, chars[i] == "/", chars[i + 1] == "/" {
                output.append(contentsOf: chars[i...])
                break
            }

            let previousIsIdentifierOrDot: Bool
            if i == 0 {
                previousIsIdentifierOrDot = false
            } else {
                previousIsIdentifierOrDot = isIdentContChar(chars[i - 1]) || chars[i - 1] == "."
            }
            guard chars[i].isNumber, !previousIsIdentifierOrDot else {
                output.append(chars[i])
                i += 1
                continue
            }

            let start = i
            var isFloatingPoint = false
            if chars[i] == "0", i + 1 < chars.count,
               chars[i + 1] == "x" || chars[i + 1] == "X" {
                i += 2
                while i < chars.count, chars[i].isHexDigit { i += 1 }
            } else {
                while i < chars.count, chars[i].isNumber { i += 1 }
                if i < chars.count, chars[i] == "." {
                    isFloatingPoint = true
                    i += 1
                    while i < chars.count, chars[i].isNumber { i += 1 }
                }
                if i < chars.count, chars[i] == "e" || chars[i] == "E" {
                    isFloatingPoint = true
                    i += 1
                    if i < chars.count, chars[i] == "+" || chars[i] == "-" { i += 1 }
                    while i < chars.count, chars[i].isNumber { i += 1 }
                }
            }

            output.append(contentsOf: chars[start..<i])
            let hasUnsignedSuffix = i < chars.count && (chars[i] == "u" || chars[i] == "U")
            let hasFloatSuffix = i < chars.count && (chars[i] == "f" || chars[i] == "F")
            if !isFloatingPoint && !hasUnsignedSuffix && !hasFloatSuffix {
                output.append("u")
            }
            if hasUnsignedSuffix || hasFloatSuffix {
                output.append(chars[i])
                i += 1
            }
        }
        return output
    }

    // MARK: - Polyfill: HLSL integer `step` assignments (Step 2.10)

    /// Preserves HLSL-style local integer gates initialized from `step()` as
    /// integers by making the implicit assignment conversion explicit. This
    /// matters beyond the declaration: the value can later be used as an
    /// array index or in integer division, where promoting the declaration to
    /// float changes the shader's semantics.
    ///
    /// Supported forms are intentionally narrow:
    ///
    ///     int gate = step(a, b);          -> int gate = int(step(a, b));
    ///     gate *= 1.0 - step(c, d);       -> gate = int(float(gate) *
    ///                                                float(1.0 - step(c, d)));
    ///     gate *= enabled;                -> gate *= int(enabled);
    ///
    /// Compound arithmetic is rewritten only when `gate` resolves to an
    /// integer-step declaration in the current lexical brace scope. Proven
    /// integer operands stay in the integer domain; other scalar arithmetic
    /// uses an explicit float operation followed by the HLSL-style assignment
    /// cast back to int. Ordinary integer declarations, float `step()` math,
    /// and unrelated variables in another scope are unchanged.
    public static func polyfillHLSLIntegerStepAssignments(_ source: String) -> String {
        polyfillHLSLNumericCompatibility(
            source,
            convertIntegerStepGates: true,
            convertBooleanCompounds: false,
            convertFloatSubscripts: false
        )
    }

    // MARK: - Polyfill: HLSL boolean/numeric compound assignments (Step 2.11)

    /// Makes HLSL's implicit bool-to-number conversion explicit for numeric
    /// compound assignments whose destination type can be proven from a local
    /// declaration in the current lexical scope:
    ///
    ///     vec2 coordinate;
    ///     coordinate.x += endAngle < startAngle;
    ///
    /// becomes:
    ///
    ///     coordinate.x += float(endAngle < startAngle);
    ///
    /// Plain scalar destinations (`float`, `int`, `uint`) and one-component
    /// swizzles of their corresponding vector types are supported. The RHS
    /// must be either a scoped scalar `bool` identifier or an expression with
    /// an explicit comparison/logical operator. Ambiguous declarations,
    /// whole-vector destinations, function calls of unknown return type,
    /// array elements, and ordinary numeric RHS expressions are preserved.
    public static func polyfillHLSLBooleanNumericCompoundAssignments(
        _ source: String
    ) -> String {
        polyfillHLSLNumericCompatibility(
            source,
            convertIntegerStepGates: false,
            convertBooleanCompounds: true,
            convertFloatSubscripts: false
        )
    }

    /// Makes HLSL's implicit float-to-int array subscript conversion explicit
    /// when the subscript expression is a bare identifier proven to resolve to
    /// a `float` variable or `uniform float` in the current lexical scope:
    ///
    ///     float i = floor(v_TexCoord.x * len);
    ///     float l = mix(left[i], right[i], 0.5);
    ///
    /// becomes:
    ///
    ///     float l = mix(left[int(i)], right[int(i)], 0.5);
    public static func polyfillHLSLFloatSubscriptIndices(_ source: String) -> String {
        polyfillHLSLNumericCompatibility(
            source,
            convertIntegerStepGates: false,
            convertBooleanCompounds: false,
            convertFloatSubscripts: true
        )
    }

    /// Shared lexical pass for Steps 2.10, 2.11, and float array subscripts.
    /// Keeping the public entry points is useful for focused regression tests,
    /// while production enables all options here so comments, declarations, and
    /// brace scopes are scanned only once.
    private static func polyfillHLSLNumericCompatibility(
        _ source: String,
        convertIntegerStepGates: Bool,
        convertBooleanCompounds: Bool,
        convertFloatSubscripts: Bool = false
    ) -> String {
        let floatUniforms = convertFloatSubscripts
            ? collectFloatUniformNames(in: source)
            : []
        let originalLines = source.components(separatedBy: "\n").map(Array.init)
        var visibleLines: [[Character]] = []
        visibleLines.reserveCapacity(originalLines.count)
        var inBlockComment = false
        for line in originalLines {
            visibleLines.append(maskCommentsPreservingColumns(
                in: line,
                inBlockComment: &inBlockComment
            ))
        }

        let scopePaths = lexicalScopePaths(for: visibleLines)
        let numericTypes: Set<String> = [
            "float", "int", "uint",
            "vec2", "vec3", "vec4",
            "ivec2", "ivec3", "ivec4",
            "uvec2", "uvec3", "uvec4",
        ]
        var implicitIntegerStepDeclarations: [Int: HLSLDeclaration] = [:]
        var integerStepBindings: [HLSLScopedBinding] = []
        var numericBindings: [HLSLScopedBinding] = []
        var boolBindings: [HLSLScopedBinding] = []

        for lineIndex in visibleLines.indices {
            let visible = visibleLines[lineIndex]
            if let declaration = parsePlainDeclaration(
                in: visible,
                allowedTypes: numericTypes.union(["bool"])
            ) {
                let scopePath = scopePaths[lineIndex]
                if declaration.type == "bool" {
                    boolBindings.append(HLSLScopedBinding(
                        scopePath: scopePath,
                        name: declaration.name,
                        type: declaration.type,
                        declaredAtLine: lineIndex
                    ))
                    continue
                }

                if convertIntegerStepGates,
                   declaration.type == "int",
                   let initializerRange = declaration.initializerRange {
                    let initializerKind = integerStepInitializerKind(
                        String(visible[initializerRange]),
                        targetType: declaration.type
                    )
                    if initializerKind == .implicit {
                        implicitIntegerStepDeclarations[lineIndex] = declaration
                    }
                    if initializerKind != .none {
                        integerStepBindings.append(HLSLScopedBinding(
                            scopePath: scopePath,
                            name: declaration.name,
                            type: declaration.type,
                            declaredAtLine: lineIndex
                        ))
                    }
                }
                numericBindings.append(HLSLScopedBinding(
                    scopePath: scopePath,
                    name: declaration.name,
                    type: declaration.type,
                    declaredAtLine: lineIndex
                ))
            }
        }

        var outputLines = originalLines
        for lineIndex in visibleLines.indices {
            let visible = visibleLines[lineIndex]
            let scopePath = scopePaths[lineIndex]
            var replacements: [(range: Range<Int>, text: String)] = []

            if let declaration = implicitIntegerStepDeclarations[lineIndex],
               let initializerRange = declaration.initializerRange {
                let originalInitializer = String(
                    originalLines[lineIndex][initializerRange]
                )
                replacements.append((
                    initializerRange,
                    "int(\(originalInitializer))"
                ))
            }

            for statement in semicolonTerminatedStatementRanges(in: visible) {
                guard let compound = parseNumericCompoundAssignment(
                    in: visible,
                    statementRange: statement
                ) else {
                    continue
                }

                let visibleRHS = String(visible[compound.rhsRange])
                let boolIdentifier = visibleRHS
                    .trimmingCharacters(in: .whitespaces)
                let directBool = isGLSLIdentifier(boolIdentifier)
                    && resolveScopedBinding(
                        named: boolIdentifier,
                        at: scopePath,
                        through: lineIndex,
                        from: boolBindings
                    ) != nil
                let booleanRHS = directBool || isSyntacticBooleanExpression(visibleRHS)
                let resolvedIntegerStep = resolveScopedBinding(
                    named: compound.baseVariableName,
                    at: scopePath,
                    through: lineIndex,
                    from: integerStepBindings
                )
                let nearestNumericTargets = nearestScopedBindings(
                    named: compound.baseVariableName,
                    at: scopePath,
                    through: lineIndex,
                    from: numericBindings
                )
                let nearestTargetIncludesIntegerStep = resolvedIntegerStep.map {
                    nearestNumericTargets.contains($0)
                } ?? false
                let isIntegerStepTarget = convertIntegerStepGates
                    && compound.component == nil
                    && nearestTargetIncludesIntegerStep

                // HLSL compound assignment converts the result back to the
                // destination type. A shader may declare the same variable as
                // float and int in mutually-exclusive #if branches (the AA
                // paths in Simple_Audio_Bars do exactly this), so an inline
                // `int(...)` result cast would corrupt the active float path.
                // Route through scalar overloads: GLSL selects the int/float
                // implementation after preprocessing the combo branch.
                if isIntegerStepTarget {
                    let integerRHS = !booleanRHS
                        && isProvablySignedIntegerScalarExpression(
                            visibleRHS,
                            at: scopePath,
                            through: lineIndex,
                            from: numericBindings
                        )
                    if integerRHS { continue }

                    let originalLHS = String(
                        originalLines[lineIndex][compound.lhsRange]
                    )
                    let originalRHS = String(
                        originalLines[lineIndex][compound.rhsRange]
                    )
                    let helperName = hlslCompoundHelperName(
                        for: compound.operatorSymbol
                    )
                    let helperRHS = booleanRHS
                        ? originalRHS
                        : "float(\(originalRHS))"
                    replacements.append((
                        compound.assignmentRange,
                        "\(originalLHS) = \(helperName)(\(originalLHS), \(helperRHS))"
                    ))
                    continue
                }

                guard booleanRHS else { continue }

                var inferredTypes: [String] = []
                if convertBooleanCompounds,
                   let targetType = resolvedNumericScalarType(
                    for: compound,
                    at: scopePath,
                    through: lineIndex,
                    from: numericBindings
                   ) {
                    inferredTypes.append(targetType)
                }
                guard let targetType = inferredTypes.first,
                      inferredTypes.allSatisfy({ $0 == targetType }),
                      !isEntireFunctionCall(visibleRHS, named: targetType) else {
                    continue
                }

                let originalRHS = String(originalLines[lineIndex][compound.rhsRange])
                replacements.append((
                    compound.rhsRange,
                    "\(targetType)(\(originalRHS))"
                ))
            }

            if convertFloatSubscripts,
               let firstCode = visible.firstIndex(where: { !$0.isWhitespace }),
               visible[firstCode] != "#" {
                var cursor = firstCode
                while cursor < visible.count {
                    guard visible[cursor] == "[",
                          let closeBracket = matchingDelimiter(
                            in: visible,
                            openingAt: cursor,
                            open: "[",
                            close: "]",
                            upperBound: visible.count
                          ) else {
                        cursor += 1
                        continue
                    }
                    var prev = cursor
                    while prev > firstCode && visible[prev - 1].isWhitespace {
                        prev -= 1
                    }
                    let isSubscript = prev > firstCode && (
                        isIdentContChar(visible[prev - 1])
                            || visible[prev - 1] == "]"
                            || visible[prev - 1] == ")"
                    )
                    if isSubscript,
                       let innerRange = trimmedCharacterRange(
                        in: visible,
                        lowerBound: cursor + 1,
                        upperBound: closeBracket
                       ) {
                        let candidate = String(visible[innerRange])
                        if isGLSLIdentifier(candidate) {
                            let nearest = nearestScopedBindings(
                                named: candidate,
                                at: scopePath,
                                through: lineIndex,
                                from: numericBindings
                            )
                            let isScopedFloat = !nearest.isEmpty
                                && nearest.allSatisfy { $0.type == "float" }
                            let isUniformFloat = nearest.isEmpty
                                && floatUniforms.contains(candidate)
                            if (isScopedFloat || isUniformFloat)
                                && !replacements.contains(where: {
                                    $0.range.overlaps(innerRange)
                                }) {
                                let originalIdent = String(
                                    originalLines[lineIndex][innerRange]
                                )
                                replacements.append((
                                    innerRange,
                                    "int(\(originalIdent))"
                                ))
                            }
                        }
                    }
                    cursor += 1
                }
            }

            for replacement in replacements.sorted(by: {
                $0.range.lowerBound > $1.range.lowerBound
            }) {
                outputLines[lineIndex].replaceSubrange(
                    replacement.range,
                    with: Array(replacement.text)
                )
            }
        }

        return outputLines.map { String($0) }.joined(separator: "\n")
    }

    private struct HLSLScopedBinding: Equatable {
        let scopePath: [Int]
        let name: String
        let type: String
        let declaredAtLine: Int
    }

    private struct HLSLDeclaration {
        let type: String
        let name: String
        let initializerRange: Range<Int>?
    }

    private struct HLSLCompoundAssignment {
        let baseVariableName: String
        let component: Character?
        let operatorSymbol: Character
        let lhsRange: Range<Int>
        let rhsRange: Range<Int>
        let assignmentRange: Range<Int>
    }

    private enum HLSLIntegerStepInitializerKind {
        case none
        case implicit
        case explicit
    }

    /// Assigns a stable identity to every lexical brace scope. Preprocessor
    /// directive lines are ignored so macro bodies cannot manufacture scopes.
    /// Matches supported by this polyfill occupy ordinary one-line statements;
    /// lines that also open/close a brace are conservatively left unmatched by
    /// the declaration/assignment parsers.
    private static func lexicalScopePaths(for lines: [[Character]]) -> [[Int]] {
        var paths: [[Int]] = []
        paths.reserveCapacity(lines.count)
        var stack = [0]
        var nextScopeID = 1

        for line in lines {
            paths.append(stack)
            guard let firstCode = line.firstIndex(where: { !$0.isWhitespace }),
                  line[firstCode] != "#" else {
                continue
            }
            for character in line {
                if character == "}" {
                    if stack.count > 1 { stack.removeLast() }
                } else if character == "{" {
                    stack.append(nextScopeID)
                    nextScopeID += 1
                }
            }
        }
        return paths
    }

    /// Parses a conservative, one-line local declaration with an optional
    /// initializer. Arrays, comma-separated declarations, function
    /// parameters/prototypes, and lines containing braces are rejected.
    private static func parsePlainDeclaration(
        in characters: [Character],
        allowedTypes: Set<String>
    ) -> HLSLDeclaration? {
        guard let firstCode = characters.firstIndex(where: { !$0.isWhitespace }),
              characters[firstCode] != "#",
              !characters.contains("{"), !characters.contains("}"),
              let semicolon = characters.firstIndex(of: ";"),
              characters[(semicolon + 1)...].allSatisfy(\.isWhitespace) else {
            return nil
        }

        let assignment = characters[..<semicolon].indices.first(where: {
            isPlainAssignmentOperator(in: characters, at: $0)
        })
        let declarationEnd = assignment ?? semicolon
        var tokenRanges: [Range<Int>] = []
        var cursor = firstCode
        while cursor < declarationEnd {
            while cursor < declarationEnd, characters[cursor].isWhitespace { cursor += 1 }
            guard cursor < declarationEnd else { break }
            let tokenStart = cursor
            while cursor < declarationEnd, !characters[cursor].isWhitespace { cursor += 1 }
            tokenRanges.append(tokenStart..<cursor)
        }
        guard tokenRanges.count >= 2 else { return nil }

        let typeRange = tokenRanges[tokenRanges.count - 2]
        let nameRange = tokenRanges[tokenRanges.count - 1]
        let type = String(characters[typeRange])
        let name = String(characters[nameRange])
        let qualifierTokens = tokenRanges.dropLast(2).map { String(characters[$0]) }
        let qualifiers: Set<String> = ["const", "highp", "mediump", "lowp", "static"]
        guard allowedTypes.contains(type),
              isGLSLIdentifier(name),
              qualifierTokens.allSatisfy({ qualifiers.contains($0) }) else {
            return nil
        }

        let initializerRange = assignment.flatMap {
            trimmedCharacterRange(
                in: characters,
                lowerBound: $0 + 1,
                upperBound: semicolon
            )
        }
        if assignment != nil && initializerRange == nil { return nil }

        return HLSLDeclaration(
            type: type,
            name: name,
            initializerRange: initializerRange
        )
    }

    private static func integerStepInitializerKind(
        _ expression: String,
        targetType: String
    ) -> HLSLIntegerStepInitializerKind {
        if isEntireFunctionCall(expression, named: "step") {
            return .implicit
        }
        guard let inner = unwrapEntireFunctionCall(expression, named: targetType),
              isEntireFunctionCall(inner, named: "step") else {
            return .none
        }
        return .explicit
    }

    private static func semicolonTerminatedStatementRanges(
        in characters: [Character]
    ) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = characters.startIndex
        for index in characters.indices where characters[index] == ";" {
            ranges.append(start..<index)
            start = index + 1
        }
        return ranges
    }

    private static func parseNumericCompoundAssignment(
        in characters: [Character],
        statementRange: Range<Int>
    ) -> HLSLCompoundAssignment? {
        guard !characters[statementRange].contains("{") &&
                !characters[statementRange].contains("}") else {
            return nil
        }

        let supportedOperators: Set<Character> = ["+", "-", "*", "/", "%"]
        var operatorIndex: Int?
        for index in statementRange where supportedOperators.contains(characters[index]) {
            if index + 1 < statementRange.upperBound,
               characters[index + 1] == "=" {
                guard operatorIndex == nil else { return nil }
                operatorIndex = index
            }
        }
        guard let operatorIndex,
              let lhsRange = trimmedCharacterRange(
                  in: characters,
                  lowerBound: statementRange.lowerBound,
                  upperBound: operatorIndex
              ), let rhsRange = trimmedCharacterRange(
                  in: characters,
                  lowerBound: operatorIndex + 2,
                  upperBound: statementRange.upperBound
              ) else {
            return nil
        }

        let lhsParts = String(characters[lhsRange])
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard lhsParts.count == 1 || lhsParts.count == 2,
              isGLSLIdentifier(lhsParts[0]) else {
            return nil
        }

        var component: Character?
        if lhsParts.count == 2 {
            guard lhsParts[1].count == 1,
                  let candidate = lhsParts[1].first,
                  swizzleComponentIndex(candidate) != nil else {
                return nil
            }
            component = candidate
        }
        return HLSLCompoundAssignment(
            baseVariableName: lhsParts[0],
            component: component,
            operatorSymbol: characters[operatorIndex],
            lhsRange: lhsRange,
            rhsRange: rhsRange,
            assignmentRange: lhsRange.lowerBound..<rhsRange.upperBound
        )
    }

    /// Recognizes the small set of RHS forms whose signed-integer type can be
    /// proven without a full GLSL parser. Those forms are already legal for an
    /// `int` compound assignment and should not take a float round-trip. Every
    /// ambiguous expression on a proven integer-step target instead uses the
    /// explicit HLSL result-cast reconstruction above.
    private static func isProvablySignedIntegerScalarExpression(
        _ expression: String,
        at scopePath: [Int],
        through lineIndex: Int,
        from bindings: [HLSLScopedBinding]
    ) -> Bool {
        let trimmed = expression.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }

        if isEntireFunctionCall(trimmed, named: "int") {
            return true
        }
        if isSignedIntegerLiteral(trimmed) {
            return true
        }
        if isGLSLIdentifier(trimmed),
           resolveScopedBinding(
            named: trimmed,
            at: scopePath,
            through: lineIndex,
            from: bindings
           )?.type == "int" {
            return true
        }
        return false
    }

    private static func isSignedIntegerLiteral(_ expression: String) -> Bool {
        var characters = Array(expression)
        if characters.first == "+" || characters.first == "-" {
            characters.removeFirst()
        }
        guard !characters.isEmpty else { return false }

        if characters.count > 2,
           characters[0] == "0",
           characters[1] == "x" || characters[1] == "X" {
            return characters.dropFirst(2).allSatisfy(\.isHexDigit)
        }
        return characters.allSatisfy(\.isNumber)
    }

    private static func resolvedNumericScalarType(
        for assignment: HLSLCompoundAssignment,
        at scopePath: [Int],
        through lineIndex: Int,
        from bindings: [HLSLScopedBinding]
    ) -> String? {
        let candidates = bindings.filter { binding in
            binding.name == assignment.baseVariableName
                && binding.declaredAtLine <= lineIndex
                && binding.scopePath.count <= scopePath.count
                && Array(scopePath.prefix(binding.scopePath.count)) == binding.scopePath
        }
        guard let nearestDepth = candidates.map(\.scopePath.count).max() else {
            return nil
        }
        let nearest = candidates.filter { $0.scopePath.count == nearestDepth }
        let scalarTypes = nearest.compactMap {
            numericScalarType(for: $0.type, component: assignment.component)
        }
        guard scalarTypes.count == nearest.count,
              Set(scalarTypes).count == 1 else {
            return nil
        }
        return scalarTypes[0]
    }

    private static func numericScalarType(
        for declaredType: String,
        component: Character?
    ) -> String? {
        guard let component else {
            return ["float", "int", "uint"].contains(declaredType)
                ? declaredType
                : nil
        }

        let vectorInfo: (scalar: String, width: Int)?
        switch declaredType {
        case "vec2": vectorInfo = ("float", 2)
        case "vec3": vectorInfo = ("float", 3)
        case "vec4": vectorInfo = ("float", 4)
        case "ivec2": vectorInfo = ("int", 2)
        case "ivec3": vectorInfo = ("int", 3)
        case "ivec4": vectorInfo = ("int", 4)
        case "uvec2": vectorInfo = ("uint", 2)
        case "uvec3": vectorInfo = ("uint", 3)
        case "uvec4": vectorInfo = ("uint", 4)
        default: vectorInfo = nil
        }
        guard let vectorInfo,
              let componentIndex = swizzleComponentIndex(component),
              componentIndex < vectorInfo.width else {
            return nil
        }
        return vectorInfo.scalar
    }

    private static func swizzleComponentIndex(_ component: Character) -> Int? {
        switch component {
        case "x", "r", "s": return 0
        case "y", "g", "t": return 1
        case "z", "b", "p": return 2
        case "w", "a", "q": return 3
        default: return nil
        }
    }

    private static func resolveScopedBinding(
        named name: String,
        at scopePath: [Int],
        through lineIndex: Int,
        from bindings: [HLSLScopedBinding]
    ) -> HLSLScopedBinding? {
        bindings
            .filter { binding in
                binding.name == name
                    && binding.declaredAtLine <= lineIndex
                    && binding.scopePath.count <= scopePath.count
                    && Array(scopePath.prefix(binding.scopePath.count)) == binding.scopePath
            }
            .max(by: { $0.scopePath.count < $1.scopePath.count })
    }

    /// Returns every visible declaration at the nearest lexical depth. More
    /// than one binding is possible when mutually-exclusive preprocessor
    /// branches declare the same name with different scalar types.
    private static func nearestScopedBindings(
        named name: String,
        at scopePath: [Int],
        through lineIndex: Int,
        from bindings: [HLSLScopedBinding]
    ) -> [HLSLScopedBinding] {
        let visible = bindings.filter { binding in
            binding.name == name
                && binding.declaredAtLine <= lineIndex
                && binding.scopePath.count <= scopePath.count
                && Array(scopePath.prefix(binding.scopePath.count)) == binding.scopePath
        }
        guard let nearestDepth = visible.map(\.scopePath.count).max() else {
            return []
        }
        return visible.filter { $0.scopePath.count == nearestDepth }
    }

    private static func hlslCompoundHelperName(for operatorSymbol: Character) -> String {
        switch operatorSymbol {
        case "+": return "we_hlsl_compound_add"
        case "-": return "we_hlsl_compound_sub"
        case "*": return "we_hlsl_compound_mul"
        case "/": return "we_hlsl_compound_div"
        case "%": return "we_hlsl_compound_rem"
        default: preconditionFailure("Unsupported compound operator")
        }
    }

    /// Conservative recognition of a whole boolean RHS. It intentionally
    /// requires an explicit logical/comparison operator and is only consulted
    /// for variables proven to originate from an `int gate = step(...)`
    /// declaration. This covers WE circle clipping while avoiding arithmetic
    /// or `smoothstep()` expressions.
    private static func isSyntacticBooleanExpression(_ expression: String) -> Bool {
        let characters = Array(expression)
        var depth = 0
        var index = 0
        while index < characters.count {
            if characters[index] == "(" { depth += 1 }
            if characters[index] == ")" { depth -= 1 }
            if depth == 0 {
                if index + 1 < characters.count {
                    let pair = String(characters[index...index + 1])
                    if pair == "&&" || pair == "||" || pair == "==" || pair == "!=" ||
                        pair == "<=" || pair == ">=" {
                        return true
                    }
                }
                if characters[index] == "<" || characters[index] == ">" {
                    return true
                }
            }
            index += 1
        }
        return false
    }

    private static func isEntireFunctionCall(
        _ expression: String,
        named name: String
    ) -> Bool {
        unwrapEntireFunctionCall(expression, named: name) != nil
    }

    private static func unwrapEntireFunctionCall(
        _ expression: String,
        named name: String
    ) -> String? {
        let characters = Array(expression.trimmingCharacters(in: .whitespaces))
        let nameCharacters = Array(name)
        guard characters.count > nameCharacters.count,
              Array(characters.prefix(nameCharacters.count)) == nameCharacters else {
            return nil
        }

        var openParen = nameCharacters.count
        while openParen < characters.count, characters[openParen].isWhitespace {
            openParen += 1
        }
        guard openParen < characters.count, characters[openParen] == "(" else {
            return nil
        }

        var depth = 0
        for index in openParen..<characters.count {
            if characters[index] == "(" { depth += 1 }
            if characters[index] == ")" {
                depth -= 1
                if depth == 0 {
                    guard index == characters.count - 1 else { return nil }
                    return String(characters[(openParen + 1)..<index])
                }
                if depth < 0 { return nil }
            }
        }
        return nil
    }

    /// Identifies the leading directive on a line, skipping line and
    /// block comments. Returns the directive kind plus the updated
    /// `inBlockComment` state after processing this line (so callers
    /// can correctly track multi-line `/* */` blocks).
    ///
    /// Used by `polyfillSpecConstantEndifMismatch` (Step 2.8).
    private enum SpecConstantDirective {
        case ifFamily, endif, elseElif, none
    }

    private static func parseDirectiveAtLineStart(
        _ line: String, inBlockComment: Bool
    ) -> (SpecConstantDirective, Bool) {
        var inBlock = inBlockComment
        var directive: SpecConstantDirective? = nil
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
            // /* block comment start
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                inBlock = true
                i += 2
                continue
            }
            // // line comment — rest of line ignored
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                break
            }
            // skip leading whitespace
            if ch.isWhitespace {
                i += 1
                continue
            }
            // first effective char on the line
            if directive == nil {
                if ch == "#" {
                    directive = parseDirectiveTokenAfterHash(
                        chars, hashIdx: i
                    )
                } else {
                    directive = .none
                }
            }
            i += 1
        }
        return (directive ?? .none, inBlock)
    }

    private static func parseDirectiveTokenAfterHash(
        _ chars: [Character], hashIdx: Int
    ) -> SpecConstantDirective {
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

    private static func isIdentStartChar(_ ch: Character) -> Bool {
        ch.isLetter || ch == "_"
    }

    private static func isIdentContChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    /// Expands `#include "path"` directives by collecting all top-level
    /// includes into a single string and inserting that string immediately
    /// after the latest `attribute`/`varying`/`uniform` declaration before
    /// `main()`, hoisted out of any enclosing `#if` block.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Shaders/ShaderUnit.cpp:130-298
    /// preprocessIncludes() byte-for-byte:
    ///
    ///   - Phase A: scan source for `#include "x"`, replace the leading
    ///     "#i" with "//" (preserving line length so error line numbers
    ///     stay aligned), accumulate each file's contents (wrapped with
    ///     "// begin of include from file …" / "// end of included from
    ///     file …") into `includes`. Missing files become a one-line
    ///     comment, never an error.
    ///   - Phase B: recursively expand `#include` directives that appear
    ///     inside the accumulated `includes` string (in-place replacement
    ///     of the whole `#include "x"` line, not just two characters).
    ///   - Phase C: locate the first ` main` followed by space or '('.
    ///     Find the latest `attribute`/`varying`/`uniform` line above it,
    ///     using rfind to walk backwards. Then walk a `#if`/`#endif` stack
    ///     and, if the chosen insertion point falls inside any matched
    ///     conditional block, hoist it to the line BEFORE that `#if` so
    ///     all conditional branches see the include contents (e.g.
    ///     genericropeparticle.vert wraps two `main()` definitions in a
    ///     `#if GS_ENABLED` block). Insert `includes + '\n'` at the
    ///     resolved position.
    ///
    /// The previous implementation did in-place line-by-line replacement,
    /// which paste include content above any uniform sampler declarations
    /// that appear after `#include` in the original source —
    /// blur_precise_gaussian.frag has exactly this layout, leading to
    /// `g_Texture0 : undeclared identifier` glslang errors observed in
    /// scene-renderer-m6 Phase 0 diagnostic.
    static func expandIncludes(
        _ source: String,
        resolver: @Sendable (String) throws -> String,
        depth: Int = 0
    ) throws -> String {
        // Phase A — collect top-level #include contents into `includes`.
        var preprocessed = source
        var includes = ""
        try collectAndCommentOutIncludes(
            preprocessed: &preprocessed,
            includes: &includes,
            resolver: resolver,
            wrapWithBeginEndComments: true
        )

        // Phase B — recursively expand #include directives that appear
        // inside the accumulated `includes` string. Uses in-place line
        // replacement (not the //-prefix trick from Phase A) and a depth
        // limit. Mirrors ShaderUnit.cpp:169-204.
        try expandNestedIncludesInPlace(
            includes: &includes,
            resolver: resolver,
            depth: depth + 1,
            maxDepth: 16
        )

        // No top-level #include and no nested ones either — nothing to
        // hoist. Return the original (with any `//#include` rewrites from
        // Phase A intact, but those are only made when an include matched
        // so this branch implies includes is empty too).
        if includes.isEmpty {
            return preprocessed
        }

        // Phase C — find ` main` then walk back for last attribute/varying
        // /uniform line, then hoist out of any enclosing #if block. Mirror
        // of ShaderUnit.cpp:207-298. If we cannot find a main function,
        // fall back to prepending — ref throws sLog.exception there, but
        // we keep it fail-soft so unrelated shaders don't crash the load.
        guard let split = findIncludeInsertionSplit(in: preprocessed) else {
            return includes + "\n" + preprocessed
        }
        return split.prefix + includes + "\n" + split.suffix
    }

    /// Phase A helper. Scans `preprocessed` for `#include "x"` directives
    /// at the top level, comments out the leading `#i` (preserving line
    /// length) and accumulates file contents into `includes`. Mirrors
    /// ShaderUnit.cpp:131-166.
    private static func collectAndCommentOutIncludes(
        preprocessed: inout String,
        includes: inout String,
        resolver: @Sendable (String) throws -> String,
        wrapWithBeginEndComments: Bool
    ) throws {
        var searchStart = preprocessed.startIndex
        while let includeRange = preprocessed.range(of: "#include", range: searchStart..<preprocessed.endIndex) {
            // Find the quoted filename. ref uses find_first_of('"') then
            // find_first_of('"') again — a simple pair match. We mirror.
            guard let openQuote = preprocessed.range(of: "\"", range: includeRange.upperBound..<preprocessed.endIndex) else {
                // Malformed — skip past this `#include` to avoid infinite loop.
                searchStart = includeRange.upperBound
                continue
            }
            guard let closeQuote = preprocessed.range(of: "\"", range: openQuote.upperBound..<preprocessed.endIndex) else {
                searchStart = openQuote.upperBound
                continue
            }
            let filename = String(preprocessed[openQuote.upperBound..<closeQuote.lowerBound])

            var content = ""
            do {
                let body = try resolver(filename)
                if wrapWithBeginEndComments {
                    content += "// begin of include from file "
                    content += filename
                    content += "\n"
                    content += body
                    content += "\n// end of included from file "
                    content += filename
                    content += "\n"
                } else {
                    content = body
                }
            } catch {
                // Mirror ref's AssetLoadException catch: emit one comment
                // line, do not abort the whole preprocess. Wallpaper
                // shaders frequently reference includes that are inside
                // commented-out regions or missing on this build.
                content = "// tried including file " + filename + " but was not found\n"
            }

            // Replace the first two letters (`#i`) with `//` so the line
            // becomes `//nclude "x"` — preserves total length and stops
            // glslang from seeing the directive again.
            let twoCharsEnd = preprocessed.index(includeRange.lowerBound, offsetBy: 2)
            preprocessed.replaceSubrange(includeRange.lowerBound..<twoCharsEnd, with: "//")

            includes += content

            // ref sets `end = start;` (not `end = quoteEnd;`) so the next
            // iteration searches from the same `#include` position; the
            // previous match no longer matches because `#i` is now `//`.
            // We mirror by resuming from the start of what was matched.
            searchStart = includeRange.lowerBound
        }
    }

    /// Phase B helper. Recursively expands `#include` lines that appear
    /// within the accumulated `includes` string. Uses full-line
    /// replacement (start of `#include` to end-of-line) — not the
    /// 2-character `//` trick — because ref does it that way. Mirrors
    /// ShaderUnit.cpp:169-204.
    ///
    /// ref's loop has no termination guard against an include resolver
    /// that returns content containing the same `#include` directive (a
    /// trivially recursive case would hang the C++ build identically).
    /// We add an iteration cap of `maxDepth` substitutions so cycles
    /// throw `includeDepthExceeded` instead of hanging.
    private static func expandNestedIncludesInPlace(
        includes: inout String,
        resolver: @Sendable (String) throws -> String,
        depth: Int,
        maxDepth: Int
    ) throws {
        guard depth < maxDepth else {
            throw PreprocessError.includeDepthExceeded(path: "(depth \(depth))")
        }

        var substitutions = 0
        var searchStart = includes.startIndex
        while let includeRange = includes.range(of: "#include", range: searchStart..<includes.endIndex) {
            // Find end-of-line and the quoted filename.
            // Swift treats CRLF as one Character. Searching for a bare LF
            // could consume the rest of a Windows-authored include file.
            let lineEnd = includes[includeRange.upperBound...].firstIndex(where: \.isNewline)
                ?? includes.endIndex
            guard let openQuote = includes.range(of: "\"", range: includeRange.upperBound..<lineEnd) else {
                searchStart = lineEnd
                continue
            }
            guard let closeQuote = includes.range(of: "\"", range: openQuote.upperBound..<lineEnd) else {
                searchStart = lineEnd
                continue
            }
            let filename = String(includes[openQuote.upperBound..<closeQuote.lowerBound])

            // Cycle guard. ref doesn't have one; we add it because the
            // SPM test suite intentionally exercises a self-recursive
            // resolver and we'd otherwise hang. The cap is generous
            // (maxDepth = 16) — real shaders use 1-2 levels of include
            // nesting.
            substitutions += 1
            if substitutions >= maxDepth {
                throw PreprocessError.includeDepthExceeded(path: filename)
            }

            var content = ""
            do {
                let body = try resolver(filename)
                content = "// begin of include from file " + filename + "\n"
                content += body
                content += "\n// end of included from file " + filename + "\n"
            } catch {
                content = "// tried including file " + filename + " but was not found\n"
            }

            // Replace from start of `#include` to end of line.
            includes.replaceSubrange(includeRange.lowerBound..<lineEnd, with: content)
            // Resume from the start of the replaced range so any nested
            // `#include` lines in the just-inserted content are caught.
            searchStart = includeRange.lowerBound
        }
    }

    /// Phase C helper. Returns a tuple `(prefix, suffix)` where
    /// `includes + "\n"` should be inserted between them, OR returns
    /// nil to fall back to prepending. Mirrors ShaderUnit.cpp:207-298 but
    /// is line-based to avoid Swift String.Index hazards across copies.
    private static func findIncludeInsertionSplit(in source: String) -> (prefix: String, suffix: String)? {
        let lines = source.components(separatedBy: "\n")

        // Find the first ` main` followed by space or '('. Track which
        // line it lives on; ref scans byte-by-byte but per-line is
        // equivalent for shaders (main always sits on its own line).
        var mainLine: Int? = nil
        for (idx, line) in lines.enumerated() {
            if let m = line.range(of: " main") {
                let after = line.index(m.lowerBound, offsetBy: 5)
                if after < line.endIndex {
                    let c = line[after]
                    if c == " " || c == "(" {
                        mainLine = idx
                        break
                    }
                }
            }
        }
        guard let mainLineIdx = mainLine else { return nil }

        // Find the latest line above main that opens with attribute /
        // varying / uniform (after stripping leading whitespace).
        var latestDeclLine: Int? = nil
        for idx in 0..<mainLineIdx {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("attribute ") || trimmed.hasPrefix("attribute\t")
               || trimmed.hasPrefix("varying ") || trimmed.hasPrefix("varying\t")
               || trimmed.hasPrefix("uniform ") || trimmed.hasPrefix("uniform\t") {
                latestDeclLine = idx
            }
        }

        // Insert AFTER `latestDeclLine` (or AT the line just before main
        // if no decl was found). Then walk #if/#endif pairs to hoist
        // outside any enclosing conditional block.
        var insertLine = latestDeclLine.map { $0 + 1 } ?? mainLineIdx

        // Walk #if/#endif and hoist. We compute matched-pair (open, close)
        // line indices and, if our chosen insertLine lies inside any pair
        // (open < insertLine <= close), move insertLine to `open` so
        // includes are visible to all branches of the conditional.
        var ifdefStack: [Int] = []
        for idx in 0..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#endif") {
                guard let openIdx = ifdefStack.popLast() else { continue }
                if insertLine > openIdx && insertLine <= idx {
                    insertLine = openIdx
                }
            } else if trimmed.hasPrefix("#if") {
                ifdefStack.append(idx)
            }
        }

        // Build prefix and suffix from the line array directly. This is
        // immune to String.Index hazards: we never touch indices, only
        // re-join the slices.
        let clamped = max(0, min(insertLine, lines.count))
        let prefixLines = lines.prefix(clamped)
        let suffixLines = lines.suffix(from: clamped)
        // Re-add the newline separator between prefix and suffix when
        // prefix is non-empty (it would naturally be there in the source).
        let prefix = prefixLines.joined(separator: "\n") + (prefixLines.isEmpty ? "" : "\n")
        let suffix = suffixLines.joined(separator: "\n")
        return (prefix, suffix)
    }

    /// Generates the GLSL 330 header with WPE compatibility macros.
    /// Emit type constructors and intrinsic aliases in deterministic order.
    static func generateHeader(stage: ShaderStage, defines: [String: Int]) -> String {
        var h = "#version 330\n"
        h += "precision highp float;\n"

        // Group aliases by their purpose. Matrix multiplication uses
        // reversed arguments because the source uses row vectors.
        func macro(_ key: String, _ expression: String) {
            h += "#define \(key) \(expression)\n"
        }
        macro("GLSL", "1")
        macro("HLSL", "0")
        h += "#define highp\n"
        for (alias, native) in [
            ("atan2", "atan"), ("ddx", "dFdx"), ("frac", "fract"),
            ("lerp", "mix"), ("texSample2D", "texture"), ("texSample2DLod", "textureLod")
        ] {
            macro(alias, native)
        }
        macro("saturate(x)", "(clamp(x, 0.0, 1.0))")
        macro("float1", "float")
        for width in 2...4 {
            let vector = "vec\(width)"
            macro("float\(width)", vector)
            macro("CAST\(width)(x)", "(\(vector)(x))")
        }
        macro("CAST3X3(x)", "(mat3(x))")
        macro("mul(x, y)", "((y) * (x))")
        macro("ddy(value)", "(-dFdy(value))")
        macro("fmod(a,b)", "((a) - trunc((a)/(b)) * (b))")
        macro("log10(v)", "(0.301029995663981 * log2(v))")

        // Only the first three components survive a mixed-width interpolation.
        for (lhs, rhs) in [("vec4", "vec3"), ("vec3", "vec4")] {
            h += "vec3 mix(\(lhs) u, \(rhs) v, float k) { return mix(u.xyz, v.xyz, k); }\n"
        }
        h += "float mix(int a, float b, float t) { return mix(float(a), b, t); }\n"
        h += "float mix(float a, int b, float t) { return mix(a, float(b), t); }\n"
        h += "float mix(int a, int b, float t) { return mix(float(a), float(b), t); }\n"

        // HLSL compound assignment converts the arithmetic result back to
        // the LHS type. These overloads defer that choice until GLSL has
        // selected active #if branches, which is necessary when one branch
        // declares an AA coverage value as float and another as an int gate.
        // The functions are scalar and are expected to inline completely.
        for (name, symbol) in [
            ("add", "+"), ("sub", "-"), ("mul", "*"), ("div", "/"),
        ] {
            h += "int we_hlsl_compound_\(name)(int lhs, float rhs) " +
                "{ return int(float(lhs) \(symbol) rhs); }\n"
            h += "float we_hlsl_compound_\(name)(float lhs, float rhs) " +
                "{ return lhs \(symbol) rhs; }\n"
            h += "uint we_hlsl_compound_\(name)(uint lhs, float rhs) " +
                "{ return uint(float(lhs) \(symbol) rhs); }\n"
            h += "int we_hlsl_compound_\(name)(int lhs, bool rhs) " +
                "{ return we_hlsl_compound_\(name)(lhs, bool(rhs) ? 1.0 : 0.0); }\n"
            h += "float we_hlsl_compound_\(name)(float lhs, bool rhs) " +
                "{ return we_hlsl_compound_\(name)(lhs, bool(rhs) ? 1.0 : 0.0); }\n"
            h += "uint we_hlsl_compound_\(name)(uint lhs, bool rhs) " +
                "{ return we_hlsl_compound_\(name)(lhs, bool(rhs) ? 1.0 : 0.0); }\n"
        }
        h += "float we_hlsl_frem(float lhs, float rhs) " +
            "{ return lhs - rhs * trunc(lhs / rhs); }\n"
        h += "int we_hlsl_compound_rem(int lhs, float rhs) " +
            "{ return int(we_hlsl_frem(float(lhs), rhs)); }\n"
        h += "float we_hlsl_compound_rem(float lhs, float rhs) " +
            "{ return we_hlsl_frem(lhs, rhs); }\n"
        h += "uint we_hlsl_compound_rem(uint lhs, float rhs) " +
            "{ return uint(we_hlsl_frem(float(lhs), rhs)); }\n"
        h += "int we_hlsl_compound_rem(int lhs, bool rhs) " +
            "{ return we_hlsl_compound_rem(lhs, bool(rhs) ? 1.0 : 0.0); }\n"
        h += "float we_hlsl_compound_rem(float lhs, bool rhs) " +
            "{ return we_hlsl_compound_rem(lhs, bool(rhs) ? 1.0 : 0.0); }\n"
        h += "uint we_hlsl_compound_rem(uint lhs, bool rhs) " +
            "{ return we_hlsl_compound_rem(lhs, bool(rhs) ? 1.0 : 0.0); }\n"

        // Stage-specific defines
        switch stage {
        case .vertex:
            h += "#define attribute in\n"
            h += "#define varying out\n"
        case .fragment:
            h += "out vec4 out_FragColor;\n"
            h += "#define varying in\n"
        }

        // User combo defines
        for (name, value) in defines.sorted(by: { $0.key < $1.key }) {
            h += "#define \(name) \(value)\n"
        }

        h += "\n"
        return h
    }

    // MARK: - Private helpers

    /// Finds the start index of a trailing `// {` JSON comment on a line.
    private static func findTrailingJSONComment(_ line: String) -> String.Index? {
        // Look for `// {` pattern (comment followed by JSON object)
        guard let range = line.range(of: "// {") else { return nil }
        // Make sure it's after a semicolon or at least after some code
        let before = line[..<range.lowerBound]
        if before.contains(";") || before.contains("//") == false {
            return range.lowerBound
        }
        return range.lowerBound
    }

    /// Extracts the path from `#include "path"` or `#include "shaders/path"`.
    private static func extractIncludePath(_ line: String) -> String? {
        // Match #include "..." (with quotes)
        guard let openQuote = line.firstIndex(of: "\"") else { return nil }
        let afterOpen = line.index(after: openQuote)
        guard afterOpen < line.endIndex,
              let closeQuote = line[afterOpen...].firstIndex(of: "\"") else { return nil }
        let path = String(line[afterOpen..<closeQuote])
        return path.isEmpty ? nil : path
    }
}
