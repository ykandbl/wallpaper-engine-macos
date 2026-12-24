//
//  ImportImagePanelConfiguration.swift
//  Wallpaper Engine for macOS
//
//  Pure value-type description of the `NSOpenPanel` configuration used
//  by the loose-image import flow (R3.1, R15.2). The AppKit factory
//  in `ContentView/ImportPanels.swift` reads this value and copies it
//  onto a real `NSOpenPanel`; the SPM property-test harness exercises
//  the configuration directly without needing AppKit.
//
//  R3.1 fixes four invariants:
//    - canChooseFiles            == true
//    - canChooseDirectories      == false
//    - allowsMultipleSelection   == false
//    - allowedContentTypes       == SupportedFormats.utTypes
//
//  We capture the first three as `Bool`s and the fourth as the
//  `[UTType.identifier]` array so the configuration value is
//  `Equatable`/`Sendable`/`Codable`-friendly and crisp to assert
//  against in tests.
//
//  Validates: Requirement R3.1 (panel configuration invariants).
//

import Foundation
import UniformTypeIdentifiers

/// Configuration applied to the `NSOpenPanel` used by the loose-image
/// import flow.
public struct ImportImagePanelConfiguration: Equatable, Sendable {
    public let canChooseFiles: Bool
    public let canChooseDirectories: Bool
    public let allowsMultipleSelection: Bool

    /// Stable identifier list parallel to `SupportedFormats.utTypes`.
    /// Stored as identifier strings so the value is Sendable and so
    /// tests can assert against a deterministic array without needing
    /// to construct `UTType` values themselves.
    public let allowedContentTypeIdentifiers: [String]

    public init(
        canChooseFiles: Bool,
        canChooseDirectories: Bool,
        allowsMultipleSelection: Bool,
        allowedContentTypeIdentifiers: [String]
    ) {
        self.canChooseFiles = canChooseFiles
        self.canChooseDirectories = canChooseDirectories
        self.allowsMultipleSelection = allowsMultipleSelection
        self.allowedContentTypeIdentifiers = allowedContentTypeIdentifiers
    }
}

/// Namespaced canonical configuration for the loose-image import
/// `NSOpenPanel`. The AppKit factory copies these flags onto the panel
/// in one place, and the unit test in `ImportPanelsTests` asserts the
/// invariants directly against this value.
public enum ImportImagePanel {
    /// Canonical configuration locked to R3.1.
    public static let configuration = ImportImagePanelConfiguration(
        canChooseFiles: true,
        canChooseDirectories: false,
        allowsMultipleSelection: false,
        allowedContentTypeIdentifiers: SupportedFormats.utTypes.map { $0.identifier }
    )
}
