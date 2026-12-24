//
//  PlaylistDecodeClampTests.swift
//  WallpaperEngineMacTests
//
//  Example-style decode-clamp tests for the Wallpaper_Playlist data
//  model. Where the round-trip PBT in
//  `PlaylistRoundTripPropertyTests` deliberately stays inside the
//  legal in-memory domain, this file feeds out-of-range values
//  directly into `JSONDecoder` (via JSON-literal blobs) and asserts
//  that the decoded value lands inside the legal range:
//
//    - `Playlist.interval` clamps to `[1, 86_400]` per R1.9; `NaN`
//      and ±∞ fall back to `300`.
//    - `Playlist.advanced.maxRetriesPerTick` clamps to `[-1, 1000]`
//      per R1.10; negative values other than `-1` clamp to `-1`,
//      values above `1000` clamp to `1000`.
//
//  Validates: Requirements 1.9, 1.10
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistDecodeClampTests: XCTestCase {

    // MARK: - R1.9 — interval clamp

    /// Each row exercises a representative out-of-range or non-finite
    /// `interval` value and the expected clamped result.
    private struct IntervalCase {
        let raw: String         // JSON literal as written into the blob
        let expected: TimeInterval
        let label: String
    }

    private static let intervalCases: [IntervalCase] = [
        // Below the lower bound clamps to 1.
        IntervalCase(raw: "-1.0",   expected: 1,   label: "negative"),
        IntervalCase(raw: "0.0",    expected: 1,   label: "zero"),
        IntervalCase(raw: "0.5",    expected: 1,   label: "below-min-fractional"),
        // NaN / ±Inf fall back to the default 300.
        IntervalCase(raw: "\"-Infinity\"", expected: 300, label: "neg-infinity"),
        IntervalCase(raw: "\"Infinity\"",  expected: 300, label: "pos-infinity"),
        IntervalCase(raw: "\"NaN\"",       expected: 300, label: "nan"),
        // Above the upper bound clamps to 86_400.
        IntervalCase(raw: "86400.5", expected: 86_400, label: "just-above-max"),
        IntervalCase(raw: "1e10",    expected: 86_400, label: "far-above-max")
    ]

    /// Validates: Requirement 1.9
    ///
    /// Splice each `IntervalCase.raw` directly into a `Playlist` JSON
    /// blob; assert the decoded `interval` equals the expected clamp
    /// target.
    ///
    /// `Foundation.JSONDecoder` does not natively decode the JSON
    /// strings `"NaN"` / `"Infinity"` / `"-Infinity"` into a
    /// `TimeInterval` field by default (RFC 8259 forbids them as bare
    /// numerics). We configure the decoder with
    /// `nonConformingFloatDecodingStrategy = .convertFromString(...)`
    /// so the three non-finite cases land in the decoder as `Double`s
    /// — which then trip the `!raw.isFinite` branch in
    /// `Playlist.clampInterval(_:)`.
    func test_R1_9_intervalClampOnDecode() throws {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )

        for testCase in Self.intervalCases {
            let json = """
            {
                "id": "00000000-0000-0000-0000-000000000001",
                "name": "Clamp \(testCase.label)",
                "entries": [],
                "interval": \(testCase.raw),
                "cycleMode": "sequential",
                "pauseOnFocusLost": "useGlobal",
                "advanced": {
                    "pausePriority": "powerFirst",
                    "autoResumeOnLaunch": false,
                    "maxRetriesPerTick": -1,
                    "manualOverrideBehavior": "keepRhythm"
                }
            }
            """
            let data = Data(json.utf8)

            let decoded = try decoder.decode(Playlist.self, from: data)

            XCTAssertEqual(
                decoded.interval,
                testCase.expected,
                """
                interval clamp mismatch for \(testCase.label) raw=\(testCase.raw): \
                expected \(testCase.expected), got \(decoded.interval)
                """
            )
            XCTAssertGreaterThanOrEqual(
                decoded.interval, Playlist.minIntervalSeconds,
                "decoded interval below minIntervalSeconds for \(testCase.label)"
            )
            XCTAssertLessThanOrEqual(
                decoded.interval, Playlist.maxIntervalSeconds,
                "decoded interval above maxIntervalSeconds for \(testCase.label)"
            )
        }
    }

    // MARK: - R1.10 — maxRetriesPerTick clamp

    /// Each row exercises a representative out-of-range
    /// `maxRetriesPerTick` value and the expected clamped result.
    private struct RetriesCase {
        let raw: Int
        let expected: Int
        let label: String
    }

    private static let retriesCases: [RetriesCase] = [
        // Negative values other than -1 collapse to the auto sentinel.
        RetriesCase(raw: -1000, expected: -1,   label: "very-negative"),
        RetriesCase(raw: -2,    expected: -1,   label: "neg-two"),
        // Above the upper bound clamps to 1000.
        RetriesCase(raw: 1001,   expected: 1000, label: "just-above-max"),
        RetriesCase(raw: 50_000, expected: 1000, label: "far-above-max")
    ]

    /// Validates: Requirement 1.10
    ///
    /// Splice each `RetriesCase.raw` directly into a `Playlist` JSON
    /// blob's `advanced.maxRetriesPerTick`; assert the decoded value
    /// lands at the expected clamp target and within `[-1, 1000]`.
    func test_R1_10_maxRetriesPerTickClampOnDecode() throws {
        let decoder = JSONDecoder()

        for testCase in Self.retriesCases {
            let json = """
            {
                "id": "00000000-0000-0000-0000-000000000002",
                "name": "Retries clamp \(testCase.label)",
                "entries": [],
                "interval": 300,
                "cycleMode": "sequential",
                "pauseOnFocusLost": "useGlobal",
                "advanced": {
                    "pausePriority": "powerFirst",
                    "autoResumeOnLaunch": false,
                    "maxRetriesPerTick": \(testCase.raw),
                    "manualOverrideBehavior": "keepRhythm"
                }
            }
            """
            let data = Data(json.utf8)

            let decoded = try decoder.decode(Playlist.self, from: data)

            XCTAssertEqual(
                decoded.advanced.maxRetriesPerTick,
                testCase.expected,
                """
                maxRetriesPerTick clamp mismatch for \(testCase.label) raw=\(testCase.raw): \
                expected \(testCase.expected), got \(decoded.advanced.maxRetriesPerTick)
                """
            )
            XCTAssertGreaterThanOrEqual(
                decoded.advanced.maxRetriesPerTick,
                AdvancedPreferences.maxRetriesPerTickAuto,
                "decoded maxRetriesPerTick below -1 for \(testCase.label)"
            )
            XCTAssertLessThanOrEqual(
                decoded.advanced.maxRetriesPerTick,
                AdvancedPreferences.maxRetriesPerTickUpperBound,
                "decoded maxRetriesPerTick above 1000 for \(testCase.label)"
            )
        }
    }
}
