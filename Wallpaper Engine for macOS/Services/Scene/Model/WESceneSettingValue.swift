//
//  WESceneSettingValue.swift
//  Wallpaper Engine for macOS
//
//  A loosely-typed JSON value wrapper for Wallpaper Engine scene
//  settings. Scene JSON contains heterogeneous fields (bool, int,
//  float, string, vec2/3, nested objects, arrays) that must
//  round-trip without loss.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 3.2
//

import Foundation

public enum WESceneSettingValue: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case object([String: WESceneSettingValue])
    case array([WESceneSettingValue])
    case null
}

extension WESceneSettingValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
            return
        }
        // Try bool first (before int/double, since JSON bools decode as int)
        if let b = try? container.decode(Bool.self) {
            self = .bool(b)
            return
        }
        if let i = try? container.decode(Int.self) {
            self = .int(i)
            return
        }
        if let d = try? container.decode(Double.self) {
            self = .double(d)
            return
        }
        if let s = try? container.decode(String.self) {
            self = .string(s)
            return
        }
        if let obj = try? container.decode([String: WESceneSettingValue].self) {
            self = .object(obj)
            return
        }
        if let arr = try? container.decode([WESceneSettingValue].self) {
            self = .array(arr)
            return
        }
        self = .null
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }
}

extension WESceneSettingValue {
    /// Parses Wallpaper Engine numeric vector strings used by shader
    /// `constantshadervalues`. Workshop content uses both whitespace and
    /// commas as separators (for example `"0 0.5"` and `"0.0, 1.0"`).
    /// Keeping this conversion in the pure data layer prevents the legacy
    /// and packed uniform binders from drifting apart.
    public static func parseFloatComponents(_ string: String) -> [Float] {
        string
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { Float($0) }
    }

    /// Extract a single `Float` from this value when it can be represented
    /// as a number. Used by particle material parsing to read e.g.
    /// `constantshadervalues.ui_editor_properties_refract_amount`.
    ///
    /// Returns:
    /// - `.int(i)`    → `Float(i)`
    /// - `.double(d)` → `Float(d)`
    /// - `.string(s)` → `Float(s)` if convertible, else `nil`
    /// - other cases  → `nil`
    ///
    /// _Validates: Requirements 1.2 (particle-refract-shader-support)._
    public func asFloat() -> Float? {
        switch self {
        case .int(let v): return Float(v)
        case .double(let v): return Float(v)
        case .string(let s): return Float(s)
        default: return nil
        }
    }
}

// MARK: - Wallpaper Engine user-setting envelopes

/// A source reference carried by Wallpaper Engine's recursive
/// `{ "user": ..., "value": ... }` setting envelope.
///
/// `condition == nil` is a direct value binding. A non-nil condition is the
/// scene-object shorthand used by combo-controlled visibility, where the
/// source value must equal the literal condition (for example language ==
/// "3"). This is intentionally separate from project-property UI conditions
/// such as `language.value == 3`.
public struct WEUserPropertyReference: Equatable, Sendable {
    public let name: String
    public let condition: WESceneSettingValue?

    public init(name: String, condition: WESceneSettingValue? = nil) {
        self.name = name
        self.condition = condition
    }
}

extension WESceneSettingValue {
    /// Returns the user-property source declared by this value when it is a
    /// Wallpaper Engine setting envelope.
    public var userPropertyReference: WEUserPropertyReference? {
        guard case .object(let envelope) = self,
              let rawUser = envelope["user"] else {
            return nil
        }

        switch rawUser {
        case .string(let name):
            return name.isEmpty ? nil : WEUserPropertyReference(name: name)

        case .object(let descriptor):
            guard case .string(let name)? = descriptor["name"],
                  !name.isEmpty,
                  let condition = descriptor["condition"] else {
                return nil
            }
            return WEUserPropertyReference(
                name: name,
                condition: condition
            )

        default:
            return nil
        }
    }

    /// The recursive fallback carried by a setting envelope.
    public var wrappedFallbackValue: WESceneSettingValue? {
        guard case .object(let envelope) = self else { return nil }
        return envelope["value"]
    }

    /// Resolves recursive Wallpaper Engine user-setting envelopes against one
    /// immutable property snapshot. Direct bindings substitute the property
    /// value. Conditional bindings produce a Bool equality result. Missing
    /// properties recursively fall back through `value` envelopes.
    public func resolvingUserProperties(
        _ overrides: [String: WESceneSettingValue]
    ) -> WESceneSettingValue {
        Self.resolveUserProperties(self, overrides: overrides, depth: 0)
    }

    /// Boolean coercion used by visibility/effect switches after recursive
    /// user-setting resolution.
    public var resolvedBoolValue: Bool? {
        coercedBoolValue(depth: 0)
    }

    private func coercedBoolValue(depth: Int) -> Bool? {
        guard depth < 64 else { return nil }
        switch self {
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let value):
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        case .object:
            return wrappedFallbackValue?.coercedBoolValue(depth: depth + 1)
        default:
            return nil
        }
    }

    /// Numeric coercion used by scalar runtime fields such as object alpha.
    public var resolvedDoubleValue: Double? {
        coercedDoubleValue(depth: 0)
    }

    /// String coercion used by runtime text bindings. Primitive property values
    /// follow JavaScript's ordinary textual representation; recursive setting
    /// envelopes continue through their authored fallback.
    public var resolvedStringValue: String? {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value ? "true" : "false"
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .object:
            return wrappedFallbackValue?.resolvedStringValue
        default:
            return nil
        }
    }

    /// Vector coercion used by two-axis runtime fields such as parallax depth.
    /// Wallpaper Engine broadcasts scalar slider values to every vector lane.
    public var resolvedVector2Value: SIMD2<Float>? {
        switch self {
        case .string(let value):
            return try? WEVectorParser.parseVec2(value)
        case .array(let values) where values.count >= 2:
            guard let x = values[0].resolvedDoubleValue,
                  let y = values[1].resolvedDoubleValue else {
                return nil
            }
            return SIMD2<Float>(Float(x), Float(y))
        case .object:
            return wrappedFallbackValue?.resolvedVector2Value
        default:
            guard let scalar = resolvedDoubleValue else { return nil }
            return SIMD2<Float>(repeating: Float(scalar))
        }
    }

    /// Vector coercion used by runtime scene transforms. Property scripts may
    /// return the editor's usual whitespace string or a numeric JS array.
    public var resolvedVector3Value: SIMD3<Float>? {
        switch self {
        case .string(let value):
            return try? WEVectorParser.parseVec3(value)
        case .array(let values) where values.count >= 3:
            guard let x = values[0].resolvedDoubleValue,
                  let y = values[1].resolvedDoubleValue,
                  let z = values[2].resolvedDoubleValue else {
                return nil
            }
            return SIMD3<Float>(Float(x), Float(y), Float(z))
        case .object:
            return wrappedFallbackValue?.resolvedVector3Value
        default:
            guard let scalar = resolvedDoubleValue else { return nil }
            return SIMD3<Float>(repeating: Float(scalar))
        }
    }

    private func coercedDoubleValue(depth: Int) -> Double? {
        guard depth < 64 else { return nil }
        switch self {
        case .bool(let value): return value ? 1 : 0
        case .int(let value): return Double(value)
        case .double(let value): return value
        case .string(let value): return Double(value)
        case .object:
            return wrappedFallbackValue?.coercedDoubleValue(depth: depth + 1)
        default:
            return nil
        }
    }

    /// Scalar equality for nested `user.condition` literals. Combo values are
    /// commonly strings while hand-authored scenes may use numeric JSON, so
    /// numeric strings compare numerically without coercing them to Bool.
    public static func userPropertyValuesEqual(
        _ lhs: WESceneSettingValue,
        _ rhs: WESceneSettingValue
    ) -> Bool {
        if lhs == rhs { return true }

        if let leftNumber = lhs.scalarNumber,
           let rightNumber = rhs.scalarNumber {
            return leftNumber == rightNumber
        }

        if let leftBool = lhs.scalarBool,
           let rightBool = rhs.scalarBool {
            return leftBool == rightBool
        }

        if let leftString = lhs.scalarString,
           let rightString = rhs.scalarString {
            return leftString == rightString
        }

        return false
    }

    private static func resolveUserProperties(
        _ value: WESceneSettingValue,
        overrides: [String: WESceneSettingValue],
        depth: Int
    ) -> WESceneSettingValue {
        // Malformed recursive envelopes must not hang scene loading.
        guard depth < 64 else { return value.wrappedFallbackValue ?? value }

        if let reference = value.userPropertyReference {
            if let runtime = overrides[reference.name] {
                let resolvedRuntime = resolveUserProperties(
                    runtime,
                    overrides: overrides,
                    depth: depth + 1
                )
                if let condition = reference.condition {
                    let resolvedCondition = resolveUserProperties(
                        condition,
                        overrides: overrides,
                        depth: depth + 1
                    )
                    return .bool(userPropertyValuesEqual(
                        resolvedRuntime,
                        resolvedCondition
                    ))
                }
                return resolvedRuntime
            }

            if let fallback = value.wrappedFallbackValue {
                return resolveUserProperties(
                    fallback,
                    overrides: overrides,
                    depth: depth + 1
                )
            }
            return value
        }

        // A wrapper without a valid user descriptor still preserves the
        // established recursive fallback behavior.
        if case .object = value,
           let fallback = value.wrappedFallbackValue {
            return resolveUserProperties(
                fallback,
                overrides: overrides,
                depth: depth + 1
            )
        }

        return value
    }

    private var scalarNumber: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    private var scalarBool: Bool? {
        switch self {
        case .bool(let value): return value
        case .string(let value):
            switch value.lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        default: return nil
        }
    }

    private var scalarString: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }
}

extension Dictionary where Key == String, Value == WESceneSettingValue {
    /// Resolves every recursive user-setting envelope while retaining the
    /// original material/uniform keys.
    public func resolvingUserProperties(
        _ overrides: [String: WESceneSettingValue]
    ) -> [String: WESceneSettingValue] {
        mapValues { $0.resolvingUserProperties(overrides) }
    }
}

// MARK: - Immutable uniform lookup planning

/// Load-time description of the two constant keys a reflected uniform may
/// read. The runtime value is still resolved from the current dictionary on
/// every bind; `baselineValue` only proves when prebuilt bytes are reusable.
struct WEUniformConstantLookupPlan: Equatable, Sendable {
    let uniformName: String
    let materialName: String?
    let baselineValue: WESceneSettingValue?

    init(
        uniformName: String,
        materialName: String?,
        constantValues: [String: WESceneSettingValue]
    ) {
        self.uniformName = uniformName
        self.materialName = materialName == uniformName ? nil : materialName
        self.baselineValue = Self.resolve(
            uniformName: uniformName,
            materialName: self.materialName,
            constantValues: constantValues
        )?.resolvingUserProperties([:])
    }

    func resolve(
        in constantValues: [String: WESceneSettingValue]
    ) -> WESceneSettingValue? {
        Self.resolve(
            uniformName: uniformName,
            materialName: materialName,
            constantValues: constantValues
        )
    }

    private static func resolve(
        uniformName: String,
        materialName: String?,
        constantValues: [String: WESceneSettingValue]
    ) -> WESceneSettingValue? {
        if let direct = constantValues[uniformName] {
            return direct
        }
        if let materialName {
            return constantValues[materialName]
        }
        return nil
    }
}

enum WEUniformBindingNamePlan {
    /// Parses exact Wallpaper Engine texture bindings such as `g_Texture12`.
    /// Prefix/suffix variants stay unknown and retain the renderer fallback.
    static func textureSlot(_ name: String) -> Int? {
        guard name.hasPrefix("g_Texture") else { return nil }
        let suffix = name.dropFirst("g_Texture".count)
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else {
            return nil
        }
        return Int(suffix)
    }
}

/// Load-time lookup metadata for one reflected effect texture binding.
///
/// The texture objects and user-property values remain dynamic. This plan only
/// freezes immutable relationships between a reflection name, its logical
/// Wallpaper Engine slot, the authored user-texture property, and clamp mode.
struct WEEffectTextureBindingLookupPlan: Equatable, Sendable {
    let bindingName: String
    let logicalSlot: Int?
    let userPropertyName: String?
    let clampsUVs: Bool

    init(
        bindingName: String,
        userTexturePropertiesBySlot: [Int: String],
        clampUVsByName: [String: Bool]
    ) {
        self.bindingName = bindingName
        let logicalSlot = WEUniformBindingNamePlan.textureSlot(bindingName)
        self.logicalSlot = logicalSlot
        self.userPropertyName = logicalSlot.flatMap {
            userTexturePropertiesBySlot[$0]
        }
        self.clampsUVs = clampUVsByName[bindingName] == true
    }
}

/// Load-time classification of reflected standard-uniform names.
///
/// Reflection names are immutable for the lifetime of a pipeline. Keeping the
/// classification beside the reflected binding removes repeated String
/// comparisons from every draw while leaving the value itself dynamic.
enum WEStandardUniformBindingPlan: Equatable, Sendable {
    case modelViewProjectionMatrix
    case modelViewProjectionMatrixInverse
    case viewProjectionMatrix
    case modelMatrix
    case effectTextureProjectionMatrix
    case time
    case daytime
    case pointerPosition
    case color4
    case eyePosition
    case orientationUp
    case orientationRight
    case orientationForward
    case viewUp
    case viewRight
    case renderVar0
    case renderVar1
    case texture0Rotation
    case texture0Translation
    case textureResolution(Int)
    case audioSpectrum16
    case audioSpectrum32
    case audioSpectrum64
    /// Preserves the legacy behavior for unknown names sharing the audio
    /// prefix: a missing spectrum binds zeroes, while a present spectrum lets
    /// the constant/default fallback continue.
    case unknownAudioSpectrum
    case none

    init(name: String) {
        switch name {
        case "g_ModelViewProjectionMatrix":
            self = .modelViewProjectionMatrix
        case "g_ModelViewProjectionMatrixInverse":
            self = .modelViewProjectionMatrixInverse
        case "g_ViewProjectionMatrix":
            self = .viewProjectionMatrix
        case "g_ModelMatrix":
            self = .modelMatrix
        case "g_EffectTextureProjectionMatrix",
             "g_EffectTextureProjectionMatrixInverse":
            self = .effectTextureProjectionMatrix
        case "g_Time":
            self = .time
        case "g_Daytime":
            self = .daytime
        case "g_PointerPosition":
            self = .pointerPosition
        case "g_Color4":
            self = .color4
        case "g_EyePosition":
            self = .eyePosition
        case "g_OrientationUp":
            self = .orientationUp
        case "g_OrientationRight":
            self = .orientationRight
        case "g_OrientationForward":
            self = .orientationForward
        case "g_ViewUp":
            self = .viewUp
        case "g_ViewRight":
            self = .viewRight
        case "g_RenderVar0":
            self = .renderVar0
        case "g_RenderVar1":
            self = .renderVar1
        case "g_Texture0Rotation":
            self = .texture0Rotation
        case "g_Texture0Translation":
            self = .texture0Translation
        case "g_AudioSpectrum16Left", "g_AudioSpectrum16Right":
            self = .audioSpectrum16
        case "g_AudioSpectrum32Left", "g_AudioSpectrum32Right":
            self = .audioSpectrum32
        case "g_AudioSpectrum64Left", "g_AudioSpectrum64Right":
            self = .audioSpectrum64
        default:
            if name.hasPrefix("g_Texture"), name.hasSuffix("Resolution") {
                let middle = name
                    .dropFirst("g_Texture".count)
                    .dropLast("Resolution".count)
                if let slot = Int(middle) {
                    self = .textureResolution(slot)
                    return
                }
            }
            if name.hasPrefix("g_AudioSpectrum") {
                self = .unknownAudioSpectrum
            } else {
                self = .none
            }
        }
    }
}

enum WEImmutableUniformBindingPlan {
    static let isEnabled = !ProcessInfo.processInfo.arguments.contains(
        "-disableImmutableUniformBindingPlan"
    )
}

enum WEPreparedStandardUniformBindingPlan {
    static let isEnabled = !ProcessInfo.processInfo.arguments.contains(
        "-disablePreparedStandardUniformBindingPlan"
    )
}

enum WEPreparedEffectTextureBindingPlan {
    static let isEnabled = !ProcessInfo.processInfo.arguments.contains(
        "-disablePreparedEffectTextureBindingPlan"
    )
}
