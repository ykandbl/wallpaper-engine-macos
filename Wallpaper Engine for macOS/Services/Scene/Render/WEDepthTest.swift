//
//  WEDepthTest.swift
//  Wallpaper Engine for macOS
//
//  Maps WE material pass depthtest strings to integer values
//  (corresponding to MTLCompareFunction at render time).
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 5.4
//

import Foundation

public enum WEDepthTest: Int, Equatable, Sendable {
    case disabled = 0     // No depth test
    case less = 1         // MTLCompareFunction.less
    case lessEqual = 2    // MTLCompareFunction.lessEqual
    case equal = 3        // MTLCompareFunction.equal

    public init(from string: String?) {
        switch string?.lowercased() {
        case "disabled", nil:  self = .disabled
        case "less":           self = .less
        case "lequal":         self = .lessEqual
        case "equal":          self = .equal
        default:               self = .disabled
        }
    }

    /// Whether depth testing is enabled.
    public var isEnabled: Bool { self != .disabled }
}
