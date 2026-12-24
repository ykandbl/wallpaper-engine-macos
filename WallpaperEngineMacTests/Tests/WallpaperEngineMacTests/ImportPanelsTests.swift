//
//  ImportPanelsTests.swift
//  WallpaperEngineMacTests
//
//  Example-based tests for the loose-image-import `NSOpenPanel`
//  configuration. The four R3.1 invariants are captured in the pure
//  value type `ImportImagePanelConfiguration`; the AppKit factory
//  `AppDelegate.makeImportImageOpenPanel()` reads from
//  `ImportImagePanel.configuration` and copies the values onto a real
//  `NSOpenPanel`. Asserting against the configuration value is
//  observationally equivalent to asserting against the panel itself
//  for these flags, and lets the SPM harness check the contract
//  without touching AppKit.
//
//  Validates: Requirement R3.1 (panel configuration invariants).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class ImportPanelsTests: XCTestCase {

    /// Validates: Requirement R3.1
    ///
    /// `NSOpenPanel` for the loose-image-import flow is configured
    /// with:
    ///
    ///   - `canChooseFiles            == true`
    ///   - `canChooseDirectories      == false`
    ///   - `allowsMultipleSelection   == false`
    ///   - `allowedContentTypes       == SupportedFormats.utTypes`
    ///
    /// We assert the first three flags directly and the fourth via
    /// the parallel identifier list.
    func test_R3_1_openPanelConfiguration() {
        let cfg = ImportImagePanel.configuration

        XCTAssertTrue(
            cfg.canChooseFiles,
            "R3.1: panel must allow choosing files"
        )
        XCTAssertFalse(
            cfg.canChooseDirectories,
            "R3.1: panel must not allow choosing directories"
        )
        XCTAssertFalse(
            cfg.allowsMultipleSelection,
            "R3.1: panel must not allow multi-select"
        )

        let expectedIdentifiers = SupportedFormats.utTypes.map { $0.identifier }
        XCTAssertEqual(
            cfg.allowedContentTypeIdentifiers,
            expectedIdentifiers,
            "R3.1: allowedContentTypes must equal SupportedFormats.utTypes"
        )
    }

    /// Sanity examples — guards against accidental drift between the
    /// configuration value and the canonical UTType list. The list is
    /// expected to be (PNG, JPEG, HEIC, HEIF, WEBP) in that stable
    /// order; this test fixes the order so a future re-arrangement
    /// fails loudly rather than silently shifting picker semantics.
    func test_R3_1_allowedContentTypeIdentifiersHaveStableOrder() {
        let identifiers = ImportImagePanel.configuration.allowedContentTypeIdentifiers
        XCTAssertEqual(identifiers.count, 5)
        XCTAssertEqual(identifiers[0], "public.png")
        XCTAssertEqual(identifiers[1], "public.jpeg")
        XCTAssertEqual(identifiers[2], "public.heic")
        XCTAssertEqual(identifiers[3], "public.heif")
        XCTAssertEqual(identifiers[4], "org.webmproject.webp")
    }
}
