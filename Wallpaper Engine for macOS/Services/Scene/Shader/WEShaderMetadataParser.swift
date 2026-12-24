//
//  WEShaderMetadataParser.swift
//  Wallpaper Engine for macOS
//
//  Extracts uniform metadata and combo definitions from Wallpaper
//  Engine shader source code annotations.
//
//  WE shaders use two annotation formats:
//    - `// [COMBO] {"combo":"NAME", "default":0, ...}` — compile-time defines
//    - `uniform <type> <name>; // {"material":"name", "default":val, ...}` — uniform metadata
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 1.1, 1.2, 1.3, 1.4, 1.5, 1.6
//

import Foundation

public enum WEShaderMetadataParser {

    // MARK: - Public API

    public static func parse(source: String) -> WEShaderMetadata {
        var uniforms: [WEUniformDescriptor] = []
        var combos: [WEComboDescriptor] = []

        let lines = source.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Parse [COMBO] annotations
            if trimmed.hasPrefix("// [COMBO]") {
                let jsonStr = extractJSON(from: trimmed, after: "// [COMBO]")
                if let json = jsonStr, let combo = parseCombo(json: json) {
                    combos.append(combo)
                }
                i += 1
                continue
            }

            // Parse uniform annotations (trailing // {JSON} on uniform lines)
            if trimmed.contains("uniform ") {
                if let jsonStart = line.range(of: "// {") {
                    var jsonStr = String(line[jsonStart.lowerBound...])
                    // Remove leading "//"
                    jsonStr = String(jsonStr.dropFirst(3))

                    // Handle multi-line JSON (unclosed brace)
                    while !jsonStr.contains("}") && i + 1 < lines.count {
                        i += 1
                        jsonStr += lines[i]
                    }

                    if let uniform = parseUniform(line: line, json: jsonStr) {
                        uniforms.append(uniform)
                    }
                }
            }

            i += 1
        }

        return WEShaderMetadata(uniforms: uniforms, combos: combos)
    }

    // MARK: - Combo parsing

    private static func parseCombo(json: String) -> WEComboDescriptor? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = obj["combo"] as? String else {
            return nil
        }

        let defaultValue: Int
        if let d = obj["default"] as? Int {
            defaultValue = d
        } else if let d = obj["default"] as? Double {
            defaultValue = Int(d)
        } else {
            defaultValue = 0
        }

        var options: [String: Int]? = nil
        if let opts = obj["options"] as? [String: Any] {
            var parsed: [String: Int] = [:]
            for (k, v) in opts {
                if let iv = v as? Int { parsed[k] = iv }
                else if let dv = v as? Double { parsed[k] = Int(dv) }
            }
            if !parsed.isEmpty { options = parsed }
        }

        return WEComboDescriptor(name: name, defaultValue: defaultValue, options: options)
    }

    // MARK: - Uniform parsing

    private static func parseUniform(line: String, json: String) -> WEUniformDescriptor? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Extract uniform name from the line: "uniform <type> <name>;"
        let uniformName = extractUniformName(from: line) ?? ""
        guard !uniformName.isEmpty else { return nil }

        let materialName = obj["material"] as? String ?? uniformName
        let hidden = obj["hidden"] as? Bool ?? false

        // Determine type
        let type: WEUniformType
        if let typeStr = obj["type"] as? String {
            switch typeStr {
            case "color": type = .color3
            case "sampler": type = .sampler
            default: type = .float
            }
        } else if line.contains("sampler2D") || line.contains("sampler2DComparison") {
            type = .sampler
        } else if line.contains("vec4") {
            type = .color4
        } else if line.contains("vec3") {
            type = .color3
        } else if line.contains("vec2") {
            type = .vec2
        } else {
            type = .float
        }

        // Parse default value
        let defaultValue: WEUniformDefault
        if let def = obj["default"] {
            defaultValue = parseDefault(def, type: type)
        } else {
            defaultValue = .none
        }

        // Parse range
        var range: (Float, Float)? = nil
        if let r = obj["range"] as? [Any], r.count == 2 {
            let min = (r[0] as? Double).map { Float($0) } ?? 0
            let max = (r[1] as? Double).map { Float($0) } ?? 1
            range = (min, max)
        }

        return WEUniformDescriptor(
            name: uniformName,
            materialName: materialName,
            type: type,
            defaultValue: defaultValue,
            range: range,
            hidden: hidden
        )
    }

    private static func parseDefault(_ value: Any, type: WEUniformType) -> WEUniformDefault {
        if let f = value as? Double {
            return .float(Float(f))
        }
        if let i = value as? Int {
            return .float(Float(i))
        }
        if let s = value as? String {
            // Tolerate both space- and comma-separated vector defaults.
            // Wallpaper Engine shader metadata commonly writes vec2 / vec3
            // defaults as "0.0, 1.0" (comma-separated) — see audio bars
            // `u_BarBounds; // {"default":"0.0, 1.0"}`. The previous
            // split-on-space-only path produced empty parts and silently
            // fell through to .string, which downstream treats as zero,
            // collapsing barHeight (and effect-pass output) to fully
            // transparent.
            let parts = s
                .replacingOccurrences(of: ",", with: " ")
                .split(separator: " ")
                .compactMap { Float($0) }
            switch parts.count {
            case 2: return .vec2(parts[0], parts[1])
            case 3: return .vec3(parts[0], parts[1], parts[2])
            case 4: return .vec4(parts[0], parts[1], parts[2], parts[3])
            default: return .string(s)
            }
        }
        return .none
    }

    private static func extractUniformName(from line: String) -> String? {
        // Match: uniform <type> <name>; or uniform <type> <name> ;
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let uniformRange = trimmed.range(of: "uniform ") else { return nil }
        let afterUniform = trimmed[uniformRange.upperBound...]

        // Skip type (first word after "uniform ")
        let parts = afterUniform.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }

        // Name is second part, strip trailing semicolon and array brackets
        var name = String(parts[1])
        if let semi = name.firstIndex(of: ";") { name = String(name[..<semi]) }
        if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
        return name.isEmpty ? nil : name
    }

    // MARK: - JSON extraction

    private static func extractJSON(from line: String, after prefix: String) -> String? {
        guard let range = line.range(of: prefix) else { return nil }
        let rest = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("{") else { return nil }
        return rest
    }

    // MARK: - Public types

    public struct WEShaderMetadata: Equatable, Sendable {
        public var uniforms: [WEUniformDescriptor]
        public var combos: [WEComboDescriptor]

        public init(uniforms: [WEUniformDescriptor] = [], combos: [WEComboDescriptor] = []) {
            self.uniforms = uniforms
            self.combos = combos
        }
    }

    public struct WEUniformDescriptor: Equatable, Sendable {
        public var name: String
        public var materialName: String
        public var type: WEUniformType
        public var defaultValue: WEUniformDefault
        public var range: (Float, Float)?
        public var hidden: Bool

        public init(name: String, materialName: String, type: WEUniformType,
                    defaultValue: WEUniformDefault, range: (Float, Float)? = nil, hidden: Bool = false) {
            self.name = name
            self.materialName = materialName
            self.type = type
            self.defaultValue = defaultValue
            self.range = range
            self.hidden = hidden
        }

        public static func == (lhs: WEUniformDescriptor, rhs: WEUniformDescriptor) -> Bool {
            lhs.name == rhs.name && lhs.materialName == rhs.materialName &&
            lhs.type == rhs.type && lhs.defaultValue == rhs.defaultValue && lhs.hidden == rhs.hidden
        }
    }

    public enum WEUniformType: String, Equatable, Sendable {
        case float
        case vec2
        case color3   // vec3
        case color4   // vec4
        case sampler
    }

    public enum WEUniformDefault: Equatable, Sendable {
        case float(Float)
        case vec2(Float, Float)
        case vec3(Float, Float, Float)
        case vec4(Float, Float, Float, Float)
        case string(String)
        case none
    }

    public struct WEComboDescriptor: Equatable, Sendable {
        public var name: String
        public var defaultValue: Int
        public var options: [String: Int]?

        public init(name: String, defaultValue: Int, options: [String: Int]? = nil) {
            self.name = name
            self.defaultValue = defaultValue
            self.options = options
        }
    }
}
