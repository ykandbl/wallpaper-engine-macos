//
//  WECullMode.swift
//  Wallpaper Engine for macOS
//
//  Maps WE material pass cullmode strings to integer values
//  (corresponding to MTLCullMode at render time).
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: Requirement 5.3
//

import Foundation

public enum WECullMode: Int, Equatable, Sendable {
    case none = 0   // MTLCullMode.none
    case front = 1  // MTLCullMode.front
    case back = 2   // MTLCullMode.back

    public init(from string: String?) {
        switch string?.lowercased() {
        case "nocull", nil:  self = .none
        case "front":        self = .front
        case "back":         self = .back
        default:             self = .none
        }
    }
}
