//
//  ConditionEvaluator.swift
//  Wallpaper Engine for macOS
//
//  Evaluates Wallpaper Engine `properties[*].condition` expressions.
//  GUI-only behavior; no direct ref counterpart — see design.md §2.2
//  (linux-wallpaperengine-ref's UserSettingParser.cpp:14-46 evaluates
//  conditions at runtime DynamicValue layer, not as panel visibility).
//
//  Strict whitelist grammar (design.md §4.4):
//
//      expr     ::= empty                                  (* "" or nil → true *)
//                 | ("true" | "false")                     (* constant *)
//                 | ["!"] <key> "." "value"                (* truthy *)
//                 | ["!"] <key> "." "value"
//                   ("==" | "!=") <literal>                 (* equality *)
//      key      ::= [A-Za-z_][A-Za-z0-9_]*
//      literal  ::= [A-Za-z0-9_]+
//
//  Anything else → log warning (once per literal) + return true (safe
//  fallback, do not lock UI). Pure function; only side effect is os_log.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: bugfix.md §2.3, §2.4, §2.5, §3.4; design.md §4.4 / §6
//             Property 4 / 5 / 6.
//

import Foundation
import os.log

public enum ConditionEvaluator {

    /// Parsed form of a condition expression.
    /// `nil` represents "always visible" (empty string or unparseable).
    public indirect enum Parsed: Equatable {
        case truthy(key: String)
        case notTruthy(key: String)
        case equals(key: String, literal: String)
        case notEquals(key: String, literal: String)
        case constant(Bool)
        case all([Parsed])
        case any([Parsed])
        case comparison(key: String, op: String, bound: Double)

        var dependencies: Set<String> {
            switch self {
            case .truthy(let key), .notTruthy(let key), .equals(let key, _),
                 .notEquals(let key, _), .comparison(let key, _, _): return [key]
            case .all(let parts), .any(let parts):
                return parts.reduce(into: []) { $0.formUnion($1.dependencies) }
            case .constant: return []
            }
        }
    }

    /// Parse an expression. Returns nil on empty input or grammar
    /// mismatch (caller should treat nil as "always visible").
    /// Emits at most one warning per distinct invalid literal across
    /// the process lifetime.
    public static func parse(_ expr: String?) -> Parsed? {
        guard let raw = expr else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }

        guard trimmed.utf8.count <= 4096 else { return nil }
        return expression(trimmed, depth: 0)
    }

    // Whitelist only property comparisons. Do not evaluate author text as JS.
    private static func expression(_ raw: String, depth: Int) -> Parsed? {
        guard depth < 32 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("(") || trimmed.contains(")") || trimmed.contains("|") || trimmed.contains("&") {
            var level = 0
            var quote: Character?
            var ands: [String.Index] = [], ors: [String.Index] = []
            var i = trimmed.startIndex
            while i < trimmed.endIndex {
                let c = trimmed[i]
                if quote != nil {
                    if quote == c { quote = nil }
                } else if c == "'" || c == "\"" { quote = c }
                else if c == "(" { level += 1 }
                else if c == ")" { level -= 1; if level < 0 { return nil } }
                else if level == 0 && (c == "|" || c == "&") {
                    let next = trimmed.index(after: i)
                    guard next < trimmed.endIndex, trimmed[next] == c else { return nil }
                    if c == "|" { ors.append(i) } else { ands.append(i) }
                    i = next
                }
                i = trimmed.index(after: i)
            }
            guard level == 0, quote == nil else { return nil }
            let splits = ors.isEmpty ? ands : ors
            if !splits.isEmpty {
                var parts: [Parsed] = []
                var start = trimmed.startIndex
                for end in splits + [trimmed.endIndex] {
                    guard let part = expression(String(trimmed[start..<end]), depth: depth + 1) else { return nil }
                    parts.append(part)
                    if end != trimmed.endIndex { start = trimmed.index(end, offsetBy: 2) }
                }
                return ors.isEmpty ? .all(parts) : .any(parts)
            }
            if trimmed.first == "(", trimmed.last == ")" {
                return expression(String(trimmed.dropFirst().dropLast()), depth: depth + 1)
            }
        }
        if trimmed == "true" { return .constant(true) }
        if trimmed == "false" { return .constant(false) }

        var expression = trimmed
        var inverted = false
        if expression.hasPrefix("!") {
            inverted = true
            expression = String(expression.dropFirst())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Match the longest spelling first; otherwise !== leaves a stray "=" in the literal.
        let equalityRange = expression.range(of: "!==")
            ?? expression.range(of: "===")
            ?? expression.range(of: "!=")
            ?? expression.range(of: "==")
        if let equalityRange {
            let operatorText = String(expression[equalityRange])
            if operatorText.hasPrefix("!") { inverted.toggle() }
            let lhs = String(expression[..<equalityRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var rhs = String(expression[equalityRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let quoted = rhs.count >= 2 && (rhs.first == "'" || rhs.first == "\"") && rhs.first == rhs.last
            if quoted { rhs = String(rhs.dropFirst().dropLast()) }
            guard let key = parseKeyDotValue(lhs),
                  quoted || isValidLiteral(rhs)
            else {
                emitInvalidExprWarning(raw)
                return nil
            }
            return inverted
                ? .notEquals(key: key, literal: rhs)
                : .equals(key: key, literal: rhs)
        }

        for op in [">=", "<=", ">", "<"] {
            guard let range = expression.range(of: op) else { continue }
            let name = expression[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let number = expression[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !inverted, let key = parseKeyDotValue(name), let bound = Double(number),
                  bound.isFinite else { return nil }
            return .comparison(key: key, op: op, bound: bound)
        }

        // Truthy form — `<key>.value`
        if let key = parseKeyDotValue(expression) {
            return inverted ? .notTruthy(key: key) : .truthy(key: key)
        }

        emitInvalidExprWarning(raw)
        return nil
    }

    public static func evaluateParsed(
        _ parsed: Parsed,
        values: [String: WEPropertyValue]
    ) -> Bool {
        switch parsed {
        case .all(let parts): return parts.allSatisfy { evaluateParsed($0, values: values) }
        case .any(let parts): return parts.contains { evaluateParsed($0, values: values) }
        case .comparison(let key, let op, let bound):
            let number: Double
            switch values[key] {
            case .float(let v): number = v
            case .int(let v): number = Double(v)
            case .string(let v):
                guard let value = Double(v) else { return true }
                number = value
            default: return true
            }
            switch op {
            case ">": return number > bound
            case "<": return number < bound
            case ">=": return number >= bound
            case "<=": return number <= bound
            default: return true
            }
        case .truthy(let key):
            guard let v = values[key] else {
                emitMissingKeyWarning(key)
                return true
            }
            return truthy(v, key: key)

        case .notTruthy(let key):
            guard let v = values[key] else {
                emitMissingKeyWarning(key)
                return true
            }
            return !truthy(v, key: key)

        case .equals(let key, let literal):
            guard let v = values[key] else {
                emitMissingKeyWarning(key)
                return true
            }
            return equalsLiteral(v, literal: literal, key: key)

        case .notEquals(let key, let literal):
            guard let v = values[key] else {
                emitMissingKeyWarning(key)
                return true
            }
            return !equalsLiteral(v, literal: literal, key: key)

        case .constant(let value):
            return value
        }
    }

    /// Convenience: parse + evaluate. Returns true on parse failure.
    public static func evaluate(
        _ expr: String?,
        values: [String: WEPropertyValue]
    ) -> Bool {
        guard let parsed = parse(expr) else { return true }
        return evaluateParsed(parsed, values: values)
    }

    // MARK: - Truthiness Table (design.md §4.4)

    private static func truthy(_ value: WEPropertyValue, key: String) -> Bool {
        switch value {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .float(let d): return d != 0
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return false }
            if trimmed == "0" || trimmed.lowercased() == "false" { return false }
            return true
        case .color:
            // Colors should not be referenced in conditions.
            emitWrongTypeWarning(key: key, expected: "bool/int/float/string", got: "color")
            return true
        case .userShortcut(let isBound, _, _):
            return isBound
        }
    }

    // MARK: - Equality (string-of-value vs literal, exact)

    private static func equalsLiteral(_ value: WEPropertyValue, literal: String, key: String) -> Bool {
        let stringForm: String
        switch value {
        case .bool(let b): stringForm = b ? "true" : "false"
        case .int(let i): stringForm = String(i)
        case .float(let d):
            // Dump only shows integer literals ("0", "1") in equality
            // conditions. If a slider value somehow appears, format as
            // integer when value is integral, else default Double
            // formatting.
            if d.rounded() == d && abs(d) < 1e15 {
                stringForm = String(Int(d))
            } else {
                stringForm = String(d)
            }
        case .string(let s):
            stringForm = s
        case .color:
            emitWrongTypeWarning(key: key, expected: "bool/int/float/string", got: "color")
            return true
        case .userShortcut(let isBound, _, _):
            stringForm = isBound ? "true" : "false"
        }
        return stringForm == literal
    }

    // MARK: - Grammar Helpers

    /// Parse `<key>.value` form. Returns key on success, nil on
    /// mismatch.
    private static func parseKeyDotValue(_ s: String) -> String? {
        // Suffix must be ".value"
        let suffix = ".value"
        guard s.hasSuffix(suffix) else { return nil }
        let key = String(s.dropLast(suffix.count))
        guard isValidIdentifier(key) else { return nil }
        return key
    }

    /// `[A-Za-z_][A-Za-z0-9_]*`
    private static func isValidIdentifier(_ s: String) -> Bool {
        guard let first = s.first else { return false }
        guard first.isLetter || first == "_" else { return false }
        for c in s {
            if !(c.isLetter || c.isNumber || c == "_") { return false }
        }
        return true
    }

    /// `[A-Za-z0-9_]+` (must be non-empty; supports literals like "0",
    /// "1", "foo" observed in dump).
    private static func isValidLiteral(_ s: String) -> Bool {
        if s.isEmpty { return false }
        for c in s {
            if !(c.isLetter || c.isNumber || c == "_") { return false }
        }
        return true
    }

    // MARK: - Warning Deduplication

    private static let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "ConditionEvaluator")
    private static let warningLock = NSLock()
    nonisolated(unsafe) private static var warnedInvalidExprs = Set<String>()
    nonisolated(unsafe) private static var warnedMissingKeys = Set<String>()
    nonisolated(unsafe) private static var warnedWrongTypeKeys = Set<String>()

    private static func emitInvalidExprWarning(_ expr: String) {
        warningLock.lock()
        let isNew = warnedInvalidExprs.insert(expr).inserted
        warningLock.unlock()
        if isNew {
            logger.warning("invalid condition expression: \(expr, privacy: .public)")
        }
    }

    private static func emitMissingKeyWarning(_ key: String) {
        warningLock.lock()
        let isNew = warnedMissingKeys.insert(key).inserted
        warningLock.unlock()
        if isNew {
            logger.warning("condition references missing key: \(key, privacy: .public)")
        }
    }

    private static func emitWrongTypeWarning(key: String, expected: String, got: String) {
        warningLock.lock()
        let isNew = warnedWrongTypeKeys.insert(key).inserted
        warningLock.unlock()
        if isNew {
            logger.warning("condition references key '\(key, privacy: .public)' of unexpected type \(got, privacy: .public) (expected \(expected, privacy: .public))")
        }
    }

    // MARK: - Test-only reset (do not call from production)

    #if DEBUG
    /// Reset deduplication state. Test fixtures call this in setUp so
    /// independent tests start with clean slate.
    public static func _resetWarningDedupForTesting() {
        warningLock.lock()
        warnedInvalidExprs.removeAll()
        warnedMissingKeys.removeAll()
        warnedWrongTypeKeys.removeAll()
        warningLock.unlock()
    }
    #endif
}
