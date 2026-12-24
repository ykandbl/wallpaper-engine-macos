//
//  WEPropertyValueConversion.swift
//  Wallpaper Engine for macOS
//
//  Converts between WEPropertyValue (user-facing) and
//  WESceneSettingValue (renderer-facing) types.
//
//  Validates: Requirements 3.2-3.6
//

import Foundation

extension WEPropertyValue {
    /// Convert to WESceneSettingValue for use in WEUniformBinder's constantValues.
    public func toSceneSettingValue() -> WESceneSettingValue {
        switch self {
        case .float(let v):
            return .double(v)
        case .color(let r, let g, let b):
            return .string("\(r) \(g) \(b)")
        case .int(let v):
            return .int(v)
        case .bool(let v):
            return .double(v ? 1.0 : 0.0)
        case .string(let v):
            return .string(v)
        case .userShortcut(let isBound, let commandType, let file):
            return .object([
                "isbound": .bool(isBound),
                "commandtype": .string(commandType),
                "file": .string(file),
            ])
        }
    }
}

extension Dictionary where Key == String, Value == WEPropertyValue {
    /// Convert all values to WESceneSettingValue for renderer consumption.
    public func toSceneSettingValues() -> [String: WESceneSettingValue] {
        mapValues { $0.toSceneSettingValue() }
    }
}
