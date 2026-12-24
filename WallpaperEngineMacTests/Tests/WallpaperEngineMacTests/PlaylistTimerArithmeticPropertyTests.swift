//
//  PlaylistTimerArithmeticPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `PlaylistTimerArithmetic.remainingAfterPause(...)`.
//
//    Property 11 — timer arithmetic sleep/wake invariant
//                  (Validates: Requirements 10.1, 10.2, 10.3)
//
//  The function records, on a `.running → paused` transition, how
//  much of the current tick interval has not yet elapsed so the
//  scheduler can re-arm with that remainder once the pause clears.
//  R10.1 / R10.2 / R10.3 require the result to be **saturating**:
//  it must lie in `[0, armedInterval]` regardless of clock skew or
//  delivery latency, and within that range it must equal
//  `max(0, armedInterval - (pausedAt - armedAt))`.
//
//  Generators
//  ----------
//  * `armedAt` — drawn from a finite Unix-time window of
//    `0 ... 1_000_000_000` seconds since 1970 (~1970 → 2001). A
//    bounded window keeps `Date` arithmetic comfortably away from
//    `Double` precision-loss territory while still spanning many
//    decades.
//  * `armedInterval` — drawn uniformly from `[0, 86_400]`, the
//    same legal range used by the rest of the playlist domain
//    (one day max per `Playlist.clampInterval`).
//  * `elapsedOffset` — drawn from `[0, 100_000]` so `pausedAt`
//    can fall before the tick (small offset), at the tick
//    boundary, or well after it (saturation branch).
//
//  Iterations: 200 (matches the harness convention used by the
//  other Wallpaper_Playlist PBT files).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistTimerArithmeticPropertyTests: XCTestCase {

    // MARK: - Generators

    /// Bundle the three inputs into a printable struct so a counter
    /// example surfaces all three values together.
    private struct Inputs: CustomStringConvertible {
        let armedAt: Date
        let armedInterval: TimeInterval
        let elapsedOffset: TimeInterval

        var pausedAt: Date {
            armedAt.addingTimeInterval(elapsedOffset)
        }

        var description: String {
            """
            (armedAt=\(armedAt.timeIntervalSince1970), \
            armedInterval=\(armedInterval), \
            elapsedOffset=\(elapsedOffset))
            """
        }
    }

    private static var genInputs: Gen<Inputs> {
        Gen<Inputs> { rng in
            // Bounded Unix-time window — see file header.
            let armedAtSeconds = Gen<Double>.double(in: 0...1_000_000_000).run(&rng)
            let armedAt = Date(timeIntervalSince1970: armedAtSeconds)
            let armedInterval = Gen<Double>.double(in: 0...86_400).run(&rng)
            let elapsedOffset = Gen<Double>.double(in: 0...100_000).run(&rng)
            return Inputs(
                armedAt: armedAt,
                armedInterval: armedInterval,
                elapsedOffset: elapsedOffset
            )
        }
    }

    // MARK: - Property 11 — saturating remaining-time invariant

    // Validates: Property 11 (Requirements 10.1, 10.2, 10.3)
    //
    // For every `(armedAt, armedInterval, pausedAt)` triple,
    // `remainingAfterPause` returns a value `r` satisfying:
    //
    //   1. `0 <= r <= armedInterval` (saturation), and
    //   2. `r == max(0, armedInterval - pausedAt.timeIntervalSince(armedAt))`
    //      within `1e-9` tolerance.
    //
    // Note that clause 2 is the *closed-form* expectation rather
    // than a re-statement of the implementation: the `min(armedInterval, ...)`
    // clamp in the implementation is redundant when `pausedAt >=
    // armedAt` (which holds for every value generated here, since
    // `elapsedOffset >= 0`), so the closed form below is mathematically
    // equivalent and exercises the saturation guarantee independently
    // of the implementation's local form.
    func test_property11_remainingAfterPauseSaturating() {
        forAllXCT(Self.genInputs, iterations: 200) { inputs in
            let r = PlaylistTimerArithmetic.remainingAfterPause(
                armedAt: inputs.armedAt,
                armedInterval: inputs.armedInterval,
                pausedAt: inputs.pausedAt
            )

            // Clause 1 — saturating range.
            if !(r >= 0) || !(r <= inputs.armedInterval) {
                struct SaturationViolation: Error, CustomStringConvertible {
                    let inputs: Inputs
                    let r: TimeInterval
                    var description: String {
                        """
                        remaining=\(r) outside [0, armedInterval=\(inputs.armedInterval)] \
                        for inputs \(inputs)
                        """
                    }
                }
                throw SaturationViolation(inputs: inputs, r: r)
            }

            // Clause 2 — closed-form value (within float tolerance).
            let elapsed = inputs.pausedAt.timeIntervalSince(inputs.armedAt)
            let expected = max(0, inputs.armedInterval - elapsed)
            if abs(r - expected) > 1e-9 {
                struct ClosedFormMismatch: Error, CustomStringConvertible {
                    let inputs: Inputs
                    let r: TimeInterval
                    let expected: TimeInterval
                    var description: String {
                        """
                        remaining=\(r) expected=\(expected) (delta=\(abs(r - expected))) \
                        for inputs \(inputs)
                        """
                    }
                }
                throw ClosedFormMismatch(
                    inputs: inputs,
                    r: r,
                    expected: expected
                )
            }
        }
    }
}
