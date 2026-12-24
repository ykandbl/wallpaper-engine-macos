//
//  WEPropertyStore.swift
//  Wallpaper Engine for macOS
//
//  Persists user-customized wallpaper property values per wallpaper.
//  Storage format: single JSON file keyed by wallpaper ID.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirements 4.1-4.6, 6.1-6.6
//

import Foundation
import CoreFoundation
import os.log

public final class WEPropertyStore {

    // MARK: - Init

    public init(directory: URL) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("wallpaper-properties.json")
    }

    /// Convenience: uses the default Application Support directory.
    public convenience init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent(Bundle.main.bundleIdentifier ?? "org.openwallpaperengine.mac")
        self.init(directory: dir)
    }

    // MARK: - Public API

    /// Load persisted values for a wallpaper. Returns empty dict if none exist.
    public func load(wallpaperID: String) -> [String: WEPropertyValue] {
        guard let allData = readFile() else { return [:] }
        guard let wallpaperDict = allData[wallpaperID] as? [String: Any] else { return [:] }
        return deserializeValues(wallpaperDict)
    }

    /// Save values for a wallpaper.
    public func save(wallpaperID: String, values: [String: WEPropertyValue]) {
        var allData = readFile() ?? [:]
        allData[wallpaperID] = serializeValues(values)
        writeFile(allData)
    }

    /// Remove persisted values for a wallpaper (reset to defaults).
    public func remove(wallpaperID: String) {
        var allData = readFile() ?? [:]
        allData.removeValue(forKey: wallpaperID)
        writeFile(allData)
    }

    // MARK: - Clamping

    /// Clamp a property value to its descriptor's valid range.
    public static func clamp(value: WEPropertyValue, descriptor: WEPropertyDescriptor) -> WEPropertyValue {
        guard descriptor.type == .slider else {
            return value
        }
        return normalize(value: value, descriptor: descriptor) ?? value
    }

    /// Coerces a persisted value according to the property descriptor.
    ///
    /// Legacy property files did not store a value type. JSON integral numbers
    /// can therefore arrive as `.int` even when the descriptor is a slider, or
    /// as a numeric 0/1 for a bool/combo. Keeping this migration at the
    /// descriptor boundary avoids guessing from the raw JSON shape while also
    /// giving callers a single place to reject stale or incompatible values.
    ///
    /// Returns `nil` when the persisted value cannot safely represent the
    /// descriptor's type. Callers should then use the project default.
    public static func normalize(
        value: WEPropertyValue,
        descriptor: WEPropertyDescriptor
    ) -> WEPropertyValue? {
        switch descriptor.type {
        case .slider:
            let number: Double
            switch value {
            case .float(let v): number = v
            case .int(let v): number = Double(v)
            default: return nil
            }
            guard number.isFinite else { return nil }
            let minimum = descriptor.sliderMin ?? number
            let maximum = descriptor.sliderMax ?? number
            var normalized = Swift.max(minimum, Swift.min(maximum, number))
            if let step = descriptor.sliderStep,
               step.isFinite,
               step > 0 {
                normalized = minimum
                    + ((normalized - minimum) / step).rounded() * step
                normalized = Swift.max(minimum, Swift.min(maximum, normalized))
            }
            return .float(normalized)

        case .bool:
            switch value {
            case .bool:
                return value
            case .int(let v) where v == 0 || v == 1:
                return .bool(v == 1)
            case .float(let v) where v == 0 || v == 1:
                return .bool(v == 1)
            default:
                return nil
            }

        case .combo:
            let stringValue: String
            switch value {
            case .string(let v):
                stringValue = v
            case .int(let v):
                stringValue = String(v)
            case .float(let v) where v.isFinite && v.rounded() == v:
                stringValue = String(format: "%.0f", v)
            default:
                return nil
            }
            if let options = descriptor.comboOptions,
               !options.isEmpty,
               !options.contains(where: { $0.value == stringValue }) {
                return nil
            }
            return .string(stringValue)

        case .color:
            guard case .color = value else { return nil }
            return value

        case .textinput:
            guard case .string = value else { return nil }
            return value

        case .scenetexture:
            guard descriptor.sceneTextureIsPicker,
                  case .string = value else {
                return nil
            }
            return value

        case .usershortcut:
            guard case .userShortcut = value else { return nil }
            return value

        case .group, .text:
            // These descriptors do not have a user-editable persisted value.
            return nil
        }
    }

    // MARK: - Private

    private let directory: URL
    private let fileURL: URL
    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "PropertyStore")

    private func readFile() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            logger.warning("Failed to read property store: \(error.localizedDescription)")
            return nil
        }
    }

    private func writeFile(_ dict: [String: Any]) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to write property store: \(error.localizedDescription)")
        }
    }

    // MARK: - Serialization

    /// Explicit on-disk discriminator used by all newly written values.
    ///
    /// The previous primitive-only format was ambiguous: JSON `0`/`1` bridges
    /// to both NSNumber and Bool, integral slider values lose their float
    /// identity, and a three-number text input is indistinguishable from the
    /// old string-encoded color representation.
    private enum StoredValueType: String {
        case float, color, int, bool, string, userShortcut
    }

    private func serializeValues(_ values: [String: WEPropertyValue]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in values {
            switch value {
            case .float(let v):
                result[key] = ["type": StoredValueType.float.rawValue, "value": v]
            case .color(let r, let g, let b):
                result[key] = [
                    "type": StoredValueType.color.rawValue,
                    "value": [r, g, b],
                ]
            case .int(let v):
                result[key] = ["type": StoredValueType.int.rawValue, "value": v]
            case .bool(let v):
                result[key] = ["type": StoredValueType.bool.rawValue, "value": v]
            case .string(let v):
                result[key] = ["type": StoredValueType.string.rawValue, "value": v]
            case .userShortcut(let isBound, let commandType, let file):
                result[key] = [
                    "type": StoredValueType.userShortcut.rawValue,
                    "value": [
                        "isbound": isBound,
                        "commandtype": commandType,
                        "file": file,
                    ],
                ]
            }
        }
        return result
    }

    private func deserializeValues(_ dict: [String: Any]) -> [String: WEPropertyValue] {
        var result: [String: WEPropertyValue] = [:]
        for (key, value) in dict {
            if let decoded = deserializeValue(value) {
                result[key] = decoded
            }
        }
        return result
    }

    private func deserializeValue(_ value: Any) -> WEPropertyValue? {
        if let tagged = value as? [String: Any],
           let rawType = tagged["type"] as? String,
           let type = StoredValueType(rawValue: rawType),
           let payload = tagged["value"] {
            return deserializeTaggedValue(type: type, payload: payload)
        }

        // Backward compatibility with the primitive-only format. A genuine
        // JSON boolean is identified through CFBoolean's type id before the
        // NSNumber path; all legacy JSON numbers become floats because their
        // original WEPropertyValue numeric case cannot be recovered safely.
        if let boolean = strictBoolean(value) {
            return .bool(boolean)
        }
        if let number = numericDouble(value) {
            return .float(number)
        }
        if let string = value as? String {
            // Legacy strings stay strings. Only an explicitly tagged color is
            // decoded as `.color`, so text input such as "1 2 3" is lossless.
            return .string(string)
        }
        return nil
    }

    private func deserializeTaggedValue(
        type: StoredValueType,
        payload: Any
    ) -> WEPropertyValue? {
        switch type {
        case .float:
            guard let number = numericDouble(payload) else { return nil }
            return .float(number)

        case .color:
            guard let components = payload as? [Any], components.count == 3,
                  let r = numericDouble(components[0]),
                  let g = numericDouble(components[1]),
                  let b = numericDouble(components[2]) else {
                return nil
            }
            return .color(r: r, g: g, b: b)

        case .int:
            guard let number = payload as? NSNumber,
                  !Self.isBooleanNSNumber(number),
                  let integer = Int(number.stringValue) else {
                return nil
            }
            return .int(integer)

        case .bool:
            guard let boolean = strictBoolean(payload) else { return nil }
            return .bool(boolean)

        case .string:
            guard let string = payload as? String else { return nil }
            return .string(string)

        case .userShortcut:
            guard let shortcut = payload as? [String: Any],
                  let isBound = strictBoolean(shortcut["isbound"] as Any),
                  let commandType = shortcut["commandtype"] as? String,
                  let file = shortcut["file"] as? String else {
                return nil
            }
            return .userShortcut(
                isBound: isBound,
                commandType: commandType,
                file: file
            )
        }
    }

    private func strictBoolean(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber,
              Self.isBooleanNSNumber(number) else {
            return nil
        }
        return number.boolValue
    }

    private func numericDouble(_ value: Any) -> Double? {
        guard let number = value as? NSNumber,
              !Self.isBooleanNSNumber(number) else {
            return nil
        }
        return number.doubleValue
    }

    private static func isBooleanNSNumber(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
