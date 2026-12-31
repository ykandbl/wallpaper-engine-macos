//
//  WEPropertyParser.swift
//  Wallpaper Engine for macOS
//
//  Parses wallpaper property definitions from project.json.
//  Each property maps to a user-adjustable parameter (slider, color,
//  combo, bool) that controls a shader uniform via materialName.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 1.1-1.10
//

import Foundation
import os.log

// MARK: - Types

public enum WEPropertyType: String, Codable, Equatable, Sendable {
    case slider
    case color
    case combo
    case bool
    // NEW (wallpaper-properties-display-fix Step 4): 4 types added.
    // Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/PropertyParser.cpp:7-42
    // (PropertyParser::parse). Ref returns nullptr for "group" (logical
    // group, no rendering); we deviate to render group as section header
    // — see design.md §2.3.
    case group        // section header, value-less
    case text         // static text block, value-less
    case textinput    // single-line TextField
    case scenetexture
    case usershortcut
}

public enum WEPropertyValue: Codable, Equatable, Sendable {
    case float(Double)
    case color(r: Double, g: Double, b: Double)
    case int(Int)
    case bool(Bool)
    case string(String)
    case userShortcut(isBound: Bool, commandType: String, file: String)
}

public struct WEComboOption: Codable, Equatable, Sendable, Identifiable {
    public var id: String { value }
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct WEPropertyDescriptor: Equatable, Sendable, Identifiable {
    public let id: String              // property key (e.g. "speeduv")
    public let type: WEPropertyType
    public let text: String            // display label
    public let order: Int?
    public let defaultValue: WEPropertyValue

    // Type-specific metadata
    public let sliderMin: Double?
    public let sliderMax: Double?
    public let sliderStep: Double?
    public let sliderPrecision: Int?
    public let comboOptions: [WEComboOption]?
    public let sceneTextureIsPicker: Bool
    public let sceneTextureLink: String?

    public let condition: String?

    public init(
        id: String, type: WEPropertyType, text: String, order: Int?,
        defaultValue: WEPropertyValue,
        sliderMin: Double? = nil, sliderMax: Double? = nil,
        sliderStep: Double? = nil, sliderPrecision: Int? = nil,
        comboOptions: [WEComboOption]? = nil,
        sceneTextureIsPicker: Bool = false,
        sceneTextureLink: String? = nil,
        condition: String? = nil
    ) {
        self.id = id
        self.type = type
        self.text = text
        self.order = order
        self.defaultValue = defaultValue
        self.sliderMin = sliderMin
        self.sliderMax = sliderMax
        self.sliderStep = sliderStep
        self.sliderPrecision = sliderPrecision
        self.comboOptions = comboOptions
        self.sceneTextureIsPicker = sceneTextureIsPicker
        self.sceneTextureLink = sceneTextureLink
        self.condition = condition
    }
}


// MARK: - Parser

public enum WEPropertyParser {

    private static let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "PropertyParser")

    /// Phase 0 add-on Tag 8 (scene-3219908811-effect-material-shader-hlsl-fix
    /// task 3.3 Step 1.1): `-scenePropertyDumpEnabled` no-arg launch toggle.
    /// When true, `parse(projectData:)` emits one `[ScenePropertyDecodeDiag]`
    /// line per parsed `WEPropertyDescriptor`, surfacing the decoded value of
    /// `project.json::general.properties` at parse time.
    ///
    /// Tag-name history (task 3.2 Step 1.0 finding — design.md §3.3 / §3.4):
    /// the tag string and toggle name retain the historical `Scene…` prefix
    /// for tasks.md / design.md naming stability. Actual data source is
    /// `project.json::general.properties`, NOT `scene.json::userproperties`
    /// — the latter does not exist in our project.json schema (kde grep
    /// `userproperty` 0 matches; user-property is a Wallpaper Engine GUI
    /// behaviour mirroring linux-wallpaperengine-ref `PropertyParser.cpp`,
    /// not present in kde scene.json). Rename rejected to keep the task
    /// list stable.
    ///
    /// Diagnostic value (task 3.2 Step 1.0 (g1)/(g2) elimination): Tag 8's
    /// original design goal was to validate `scene.json` literal != magenta;
    /// task 3.2 architecturally excluded that goal because `g_Color4` takes
    /// the standard-uniform hard-coded `(1,1,1,1)` path in
    /// `WEUniformBinder.standardUniformBytes`, bypassing user-property /
    /// constantValues entirely. Tag 8 retains a weaker but still useful
    /// value: documenting the user-set property values to confirm our
    /// ViewModel does not silently mutate user input to magenta even though
    /// the decode path does not reach `g_Color4`.
    ///
    /// Default false → 0 overhead, byte-identical to baseline (design.md §6
    /// Property 3 + project convention — strings emitted with privacy: .public).
    public static var scenePropertyDumpEnabled: Bool = false

    /// Parse properties from project.json data.
    /// Returns empty array on missing/invalid input.
    ///
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/PropertyParser.cpp:7-42
    /// dispatch order. Adds Wallpaper Engine GUI behavior on top of ref:
    /// `condition` field extraction (ref reads it in UserSettingParser
    /// only) + HTML stripping for `type == .text` blocks.
    public static func parse(projectData: Data) -> [WEPropertyDescriptor] {
        parse(projectData: projectData, languages: Locale.preferredLanguages)
    }

    static func parse(projectData: Data, languages: [String]) -> [WEPropertyDescriptor] {
        guard let root = try? JSONSerialization.jsonObject(with: projectData) as? [String: Any],
              let general = root["general"] as? [String: Any],
              let properties = general["properties"] as? [String: Any] else {
            return []
        }

        let tables = general["localization"] as? [String: Any] ?? [:]
        let keys = tables.keys.sorted()
        var translations: [[String: Any]] = []
        for locale in languages + ["en-us", "en-gb"] {
            let tag = locale.lowercased().replacingOccurrences(of: "_", with: "-")
            let lang = tag.split(separator: "-").first.map(String.init) ?? tag
            var candidates = [tag]
            if lang == "zh" {
                let traditional = ["hant", "tw", "hk", "mo", "cht"].contains { tag.contains("-" + $0) }
                candidates += traditional ? ["zh-cht", "zh-hant", "zh-tw"] : ["zh-chs", "zh-hans", "zh-cn"]
            }
            candidates += [lang] + keys.filter { $0.lowercased().hasPrefix(lang + "-") }
            if let key = candidates.lazy.compactMap({ candidate in
                keys.first { $0.lowercased() == candidate }
            }).first, let table = tables[key] as? [String: Any] {
                translations.append(table)
            }
        }
        func translated(_ original: String) -> String {
            for table in translations {
                if let label = table[original] as? String, !label.isEmpty { return label }
            }
            return original
        }

        var descriptors: [WEPropertyDescriptor] = []

        for (key, value) in properties {
            guard let propDict = value as? [String: Any],
                  let typeStr = propDict["type"] as? String else {
                continue
            }

            guard let type = WEPropertyType(rawValue: typeStr) else {
                logger.warning("Skipping property '\(key, privacy: .public)' with unrecognized type '\(typeStr, privacy: .public)'")
                continue
            }

            let rawText = translated(propDict["text"] as? String ?? key)
            let strippedRawText = HTMLStripper.strip(rawText)
            var text = parseText(displayLabel(strippedRawText))
            if type == .group, let separator = text.firstIndex(of: "/") {
                let left = String(text[..<separator]).trimmingCharacters(in: .whitespaces)
                let right = String(text[text.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
                if left.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
                   right.range(of: #"^[A-Za-z][A-Za-z &-]*$"#, options: .regularExpression) != nil {
                    text = languages.first?.lowercased().hasPrefix("zh") == true ? left : right
                }
            }

            let order = propDict["order"] as? Int

            let condition = (propDict["condition"] as? String).flatMap { raw -> String? in
                // Some exports omit .value on a single control. Only expand a
                // declared name, never arbitrary free text or part of a literal.
                let expr = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !expr.isEmpty else { return nil }
                let name = String(expr.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
                guard !name.isEmpty, name != "true", name != "false",
                      properties[name] != nil else { return expr }
                let rest = expr.dropFirst(name.count)
                let op = rest.trimmingCharacters(in: .whitespaces)
                guard op.isEmpty || ["!=", "==", ">", "<"].contains(where: { op.hasPrefix($0) })
                else { return expr }
                return name + ".value" + rest
            }

            let defaultValue: WEPropertyValue
            let sliderMin: Double?
            let sliderMax: Double?
            var sliderStep: Double? = nil
            var sliderPrecision: Int? = nil
            var comboOptions: [WEComboOption]? = nil
            var sceneTextureIsPicker = false
            var sceneTextureLink: String?

            switch type {
            case .slider:
                let val = parseDouble(propDict["value"]) ?? 0
                sliderMin = parseDouble(propDict["min"]) ?? 0
                sliderMax = parseDouble(propDict["max"]) ?? 1
                if let step = parseDouble(propDict["step"]), step > 0 {
                    sliderStep = step
                }
                if let precision = parseInt(propDict["precision"]) {
                    sliderPrecision = min(max(precision, 0), 8)
                }
                defaultValue = .float(val)

            case .color:
                let colorStr = propDict["value"] as? String ?? "1 1 1"
                let components = colorStr.split(separator: " ").compactMap { Double($0) }
                let r = components.count > 0 ? components[0] : 0
                let g = components.count > 1 ? components[1] : 0
                let b = components.count > 2 ? components[2] : 0
                defaultValue = .color(r: r, g: g, b: b)
                sliderMin = nil
                sliderMax = nil

            case .combo:
                let val = propDict["value"] as? String
                    ?? (propDict["value"] as? NSNumber)?.stringValue ?? "0"
                defaultValue = .string(val)
                sliderMin = nil
                sliderMax = nil
                if let opts = propDict["options"] as? [[String: Any]] {
                    comboOptions = opts.compactMap { opt in
                        guard let label = opt["label"] as? String,
                              let value = opt["value"] as? String ?? (opt["value"] as? Int).map({ String($0) }) else {
                            return nil
                        }
                        return WEComboOption(label: displayLabel(HTMLStripper.strip(translated(label))), value: value)
                    }
                }

            case .bool:
                let val = parseBool(propDict["value"])
                defaultValue = .bool(val)
                sliderMin = nil
                sliderMax = nil

            // NEW (Step 4): 4 new types from
            // Almamu/linux-wallpaperengine/src/WallpaperEngine/Data/Parsers/PropertyParser.cpp.
            // group / text / scenetexture are value-less in our model;
            // textinput carries a string value. We use .string("") for
            // value-less types per design.md §4.2 decision (avoid
            // breaking v1 store serialization with a new .empty case).

            case .group:
                // Mirrors PropertyParser.cpp:39-42 logical group;
                // ref returns nullptr (no rendering), we deviate to
                // render as section header (design.md §2.3).
                defaultValue = .string("")
                sliderMin = nil
                sliderMax = nil

            case .text:
                // Mirrors PropertyParser.cpp:119-124 (parseText). Static
                // text block; rawText already stripped above.
                defaultValue = .string("")
                sliderMin = nil
                sliderMax = nil

            case .textinput:
                // Mirrors PropertyParser.cpp:144-152 (parseTextInput).
                // Ref uses it.require for value (throws on missing); we
                // fall back to "" (design.md §8 — defensive) so a
                // malformed property does not block sibling parsing.
                let val = propDict["value"] as? String ?? ""
                defaultValue = .string(val)
                sliderMin = nil
                sliderMax = nil

            case .scenetexture:
                // A plain label is a user-selectable scene texture. Workshop
                // authors also use this type as an HTML image/link block;
                // retain that distinction so promotional rich content is not
                // presented as a file control.
                let lowercasedText = rawText.lowercased()
                sceneTextureIsPicker = !lowercasedText.contains("<img")
                    && !lowercasedText.contains("<a")
                sceneTextureLink = firstHTMLLink(in: rawText)
                defaultValue = .string(propDict["value"] as? String ?? "")
                sliderMin = nil
                sliderMax = nil

            case .usershortcut:
                let shortcut = propDict["value"] as? [String: Any]
                let file = shortcut?["file"] as? String
                    ?? propDict["file"] as? String
                    ?? propDict["value"] as? String
                    ?? ""
                let commandType = shortcut?["commandtype"] as? String
                    ?? propDict["commandtype"] as? String
                    ?? ""
                let isBound = shortcut?["isbound"].map(parseBool)
                    ?? propDict["isbound"].map(parseBool)
                    ?? !file.isEmpty
                defaultValue = .userShortcut(
                    isBound: isBound,
                    commandType: commandType,
                    file: file
                )
                sliderMin = nil
                sliderMax = nil
            }

            descriptors.append(WEPropertyDescriptor(
                id: key, type: type, text: text, order: order,
                defaultValue: defaultValue,
                sliderMin: sliderMin, sliderMax: sliderMax,
                sliderStep: sliderStep,
                sliderPrecision: sliderPrecision,
                comboOptions: comboOptions,
                sceneTextureIsPicker: sceneTextureIsPicker,
                sceneTextureLink: sceneTextureLink,
                condition: condition
            ))
        }

        // Sort: ordered properties first (ascending), then unordered
        let sorted = descriptors.sorted { a, b in
            switch (a.order, b.order) {
            case let (ao?, bo?): return ao == bo ? a.id < b.id : ao < bo
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.id < b.id
            }
        }

        if scenePropertyDumpEnabled {
            for descriptor in sorted {
                logger.info(
                    "[ScenePropertyDecodeDiag] propertyName=\"\(descriptor.id, privacy: .private)\" type=\"\(descriptor.type.rawValue, privacy: .private)\" defaultValue=\"\(String(describing: descriptor.defaultValue), privacy: .private)\""
                )
            }
        }

        return sorted
    }

    // MARK: - Helpers

    // Keep labels readable without sending project text to a browser.
    private static func displayLabel(_ text: String) -> String {
        guard text.contains("**") || text.contains("](") else { return text }
        return text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"\[([^\]\r\n]+)\]\(https?://[^\s)]+\)"#,
                                  with: "$1", options: .regularExpression)
    }

    private static func parseText(_ raw: String) -> String {
        if raw.hasPrefix("ui_browse_properties_") {
            let remainder = String(raw.dropFirst("ui_browse_properties_".count))
            return remainder.replacingOccurrences(of: "_", with: " ").capitalized
        }
        return raw
    }

    private static func parseDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func parseInt(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? Double, value.isFinite {
            return Int(value)
        }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private static func parseBool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let i = value as? Int { return i != 0 }
        if let d = value as? Double { return d != 0 }
        return false
    }

    private static func firstHTMLLink(in html: String) -> String? {
        let pattern = #"(?:href|src)\s*=\s*['\"]([^'\"]+)['\"]"#
        guard let expression = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = expression.firstMatch(
            in: html,
            options: [],
            range: range
        ),
        let valueRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[valueRange])
    }
}
