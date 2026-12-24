//
//  WEBlendMode.swift
//  Wallpaper Engine for macOS
//
//  Blend mode enum for WE material passes. Maps JSON string values
//  to Metal blend factors.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 5.2
//

import Foundation

public enum WEBlendMode: String, Equatable, Sendable, CaseIterable {
    case normal
    case translucent
    case additive
    case disabled

    public init(from string: String?) {
        switch string?.lowercased() {
        case "normal", nil:     self = .normal
        case "translucent":     self = .translucent
        case "additive":        self = .additive
        case "disabled":        self = .disabled
        default:                self = .normal
        }
    }

    /// Source RGB blend factor.
    /// Mirrors Almamu/linux-wallpaperengine/src/WallpaperEngine/Render/Objects/Effects/CPass.cpp:112-124
    /// and catsout/wallpaper-scene-renderer/src/VulkanRender/PassCommon.hpp:18-35.
    public var sourceRGB: WEBlendFactor {
        switch self {
        case .normal:       return .sourceAlpha
        case .translucent:  return .sourceAlpha  // ref: GL_SRC_ALPHA / VK_BLEND_FACTOR_SRC_ALPHA
        case .additive:     return .sourceAlpha
        case .disabled:     return .one
        }
    }

    /// Destination RGB blend factor.
    public var destinationRGB: WEBlendFactor {
        switch self {
        case .normal:       return .oneMinusSourceAlpha
        case .translucent:  return .oneMinusSourceAlpha
        case .additive:     return .one
        case .disabled:     return .zero
        }
    }

    /// Source alpha blend factor.
    public var sourceAlpha: WEBlendFactor {
        switch self {
        case .normal:       return .one
        case .translucent:  return .one
        case .additive:     return .one
        case .disabled:     return .one
        }
    }

    /// Destination alpha blend factor.
    public var destinationAlpha: WEBlendFactor {
        switch self {
        case .normal:       return .oneMinusSourceAlpha
        case .translucent:  return .oneMinusSourceAlpha
        case .additive:     return .one
        case .disabled:     return .zero
        }
    }

    /// Whether blending is enabled for this mode.
    public var isBlendingEnabled: Bool {
        self != .disabled
    }
}

/// Platform-independent blend factor enum (maps to MTLBlendFactor at render time).
public enum WEBlendFactor: Int, Equatable, Sendable {
    case zero = 0
    case one = 1
    case sourceAlpha = 4
    case oneMinusSourceAlpha = 5
}
