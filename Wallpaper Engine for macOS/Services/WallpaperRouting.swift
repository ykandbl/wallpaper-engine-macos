//
//  WallpaperRouting.swift
//  Wallpaper Engine for macOS
//
//  Foundation-only routing helper for `WallpaperView`. Mirrors the
//  type-switch in `WallpaperView.body` so the routing logic — which
//  is a pure function of `wallpaper.project.type.lowercased()` — can
//  be exercised by the SPM property-test harness, where SwiftUI is
//  unavailable.
//
//  Two responsibilities:
//
//   1. `WallpaperRouteKind` enumerates the four cases of the switch
//      (`image`, `video`, `web`, `empty`). The SwiftUI
//      `WallpaperView` re-exposes this as a nested `RouteKind`
//      typealias so callers inside the app keep the original API.
//
//   2. `WallpaperRouting.identityKey(directoryPath:type:)` returns
//      the `String` key used by SwiftUI's `.id(...)` modifier to
//      force re-identification of the wallpaper subtree on type or
//      directory changes (R4.3, R4.4 release semantics).
//
//  Keep this file free of AppKit/SwiftUI imports so the symbolic
//  link into `WallpaperEngineMacSourcesUnderTest/` keeps compiling.
//
//  Validates: Requirements R4.1, R4.2, R4.3, R4.4, R11.4, R15.1
//

import Foundation

/// Enumerates the four routing outcomes of `WallpaperView`'s
/// type switch. `Sendable` so test runners can pass values across
/// task boundaries without warnings.
public enum WallpaperRouteKind: String, Equatable, Sendable {
    case image
    case video
    case web
    case scene
    case empty
}

/// Pure routing helpers used by both the production SwiftUI
/// `WallpaperView` and the SPM-hosted property tests.
public enum WallpaperRouting {
    /// Maps a raw `project.type` string (any case) to its routing
    /// kind. Mirrors the switch in `WallpaperView.body`.
    ///
    /// Routing is a function of `type.lowercased()` only — it does
    /// not consider any other field of the project, the wallpaper
    /// directory, or filesystem state. This invariant is the
    /// subject of Property 6.
    public static func routeKind(forType type: String) -> WallpaperRouteKind {
        switch type.lowercased() {
        case "image": return .image
        case "video": return .video
        case "web":   return .web
        case "scene": return .scene
        default:      return .empty
        }
    }

    /// Builds the identity key used by `WallpaperView`'s
    /// `.id(...)` modifier. Combining the directory path with the
    /// lower-cased type ensures the SwiftUI subtree is rebuilt
    /// whenever either changes, releasing AVPlayer / WKWebView /
    /// decoded bitmap resources held by the previous renderer
    /// (R4.3, R4.4).
    ///
    /// The separator (`"::"`) is chosen to be a string that cannot
    /// appear in a normalised file URL path, so distinct
    /// `(directoryPath, type)` pairs always map to distinct keys.
    public static func identityKey(directoryPath: String, type: String) -> String {
        directoryPath + "::" + type.lowercased()
    }
}

// MARK: - Scene transition state

/// Stable token carried by one scene-load attempt. The identity prevents a
/// completion from an older wallpaper from replacing a newer pending scene,
/// even if task cancellation arrives late.
public struct WallpaperTransitionToken: Equatable, Hashable, Sendable {
    public let generation: UInt64
    public let identity: String
}

/// Foundation-only state machine for a live scene handoff.
///
/// The visible token is deliberately independent from the pending token. A
/// new selection never retires the visible wallpaper during IO or Metal
/// preparation. Only a successful first GPU frame commits the pending token;
/// failures and superseded loads leave the visible token untouched.
public struct WallpaperTransitionState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case loading
        case awaitingFirstFrame
    }

    public struct Pending: Equatable, Sendable {
        public let token: WallpaperTransitionToken
        public fileprivate(set) var phase: Phase
    }

    public struct BeginResult: Equatable, Sendable {
        public let token: WallpaperTransitionToken
        public let supersededPending: WallpaperTransitionToken?
    }

    public struct Commit: Equatable, Sendable {
        public let presented: WallpaperTransitionToken
        public let retiredVisible: WallpaperTransitionToken?
    }

    public private(set) var visibleToken: WallpaperTransitionToken?
    public private(set) var pending: Pending?
    private var nextGeneration: UInt64 = 0

    public init() {}

    public var hasVisibleWallpaper: Bool { visibleToken != nil }

    public mutating func begin(identity: String) -> BeginResult {
        nextGeneration &+= 1
        // Reserve zero as the never-started value even after an astronomically
        // unlikely UInt64 wrap.
        if nextGeneration == 0 { nextGeneration = 1 }
        let token = WallpaperTransitionToken(
            generation: nextGeneration,
            identity: identity
        )
        let superseded = pending?.token
        pending = Pending(token: token, phase: .loading)
        return BeginResult(token: token, supersededPending: superseded)
    }

    @discardableResult
    public mutating func didLoad(_ token: WallpaperTransitionToken) -> Bool {
        guard pending?.token == token, pending?.phase == .loading else {
            return false
        }
        pending?.phase = .awaitingFirstFrame
        return true
    }

    public mutating func didPresentFirstFrame(
        _ token: WallpaperTransitionToken
    ) -> Commit? {
        guard pending?.token == token,
              pending?.phase == .awaitingFirstFrame else {
            return nil
        }
        let commit = Commit(presented: token, retiredVisible: visibleToken)
        visibleToken = token
        pending = nil
        return commit
    }

    public mutating func didFail(
        _ token: WallpaperTransitionToken
    ) -> WallpaperTransitionToken? {
        guard pending?.token == token else { return nil }
        pending = nil
        return token
    }

    public func isCurrent(_ token: WallpaperTransitionToken) -> Bool {
        pending?.token == token
    }

    /// Invalidates all visible and pending generations and returns the tokens
    /// whose owned resources the caller should retire.
    public mutating func invalidate() -> [WallpaperTransitionToken] {
        nextGeneration &+= 1
        if nextGeneration == 0 { nextGeneration = 1 }
        var retired: [WallpaperTransitionToken] = []
        if let visibleToken { retired.append(visibleToken) }
        if let pendingToken = pending?.token,
           pendingToken != visibleToken {
            retired.append(pendingToken)
        }
        visibleToken = nil
        pending = nil
        return retired
    }
}
