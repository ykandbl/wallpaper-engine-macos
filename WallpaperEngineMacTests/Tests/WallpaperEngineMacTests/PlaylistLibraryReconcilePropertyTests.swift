//
//  PlaylistLibraryReconcilePropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based test for `PlaylistLibrary.reconciledForLaunch()`.
//
//    Property 12 — `reconciledForLaunch` idempotent + active-id integrity
//                  (Validates: Requirements 11.3)
//
//  R11.3 reconciles a persisted library at launch by clearing
//  `activePlaylistID` if it does not point at any playlist in
//  `playlists`. The post-condition is therefore that the result is
//  always **R11.3-clean** (active id is `nil` or in `playlists`),
//  and a second call should be a no-op (idempotency).
//
//  Generators
//  ----------
//  `Gen<PlaylistLibrary>.playlistLibrary` only emits R11.3-clean
//  values, so on its own it would never exercise the dangling-id
//  branch. We therefore pair it with a `Bool` toggle: when `true`,
//  we overwrite `activePlaylistID` with a fresh `UUID()` that is
//  guaranteed not to match any existing playlist (orphan branch);
//  when `false`, we pass the value through (clean branch). Both
//  branches must satisfy the property.
//
//  Iterations: 200 (matches the harness convention).
//

import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

final class PlaylistLibraryReconcilePropertyTests: XCTestCase {

    // MARK: - Generators

    /// `(library, overwriteActiveWithOrphan)` pairs. When the bool is
    /// `true`, the test body replaces `activePlaylistID` with a fresh
    /// `UUID()` not in `playlists.map(\.id)` to exercise the
    /// reconciliation branch.
    private struct Inputs: CustomStringConvertible {
        let library: PlaylistLibrary
        let overwriteWithOrphan: Bool

        var description: String {
            """
            (playlists.count=\(library.playlists.count), \
            activePlaylistID=\(String(describing: library.activePlaylistID)), \
            overwriteWithOrphan=\(overwriteWithOrphan))
            """
        }
    }

    private static var genInputs: Gen<Inputs> {
        Gen<Inputs> { rng in
            let lib = Gen<PlaylistLibrary>.playlistLibrary.run(&rng)
            let overwrite = Gen<Bool>.bool.run(&rng)
            return Inputs(library: lib, overwriteWithOrphan: overwrite)
        }
    }

    /// Build the test library: when `overwriteWithOrphan` is `true`,
    /// replace `activePlaylistID` with a brand-new UUID guaranteed
    /// not to collide with anything in `playlists`. Otherwise pass
    /// the generator-emitted value through.
    private func materialize(_ inputs: Inputs) -> PlaylistLibrary {
        guard inputs.overwriteWithOrphan else { return inputs.library }
        var copy = inputs.library
        // `UUID()` collisions with the up-to-four IDs already in the
        // library are astronomically unlikely; even so, the test only
        // requires that the active id is *not* in `playlists.map(\.id)`,
        // which is what `reconciledForLaunch` checks.
        copy.activePlaylistID = UUID()
        return copy
    }

    // MARK: - Property 12 — idempotent + active-id integrity

    // Validates: Property 12 (Requirements 11.3)
    //
    // For every input library `l` (clean or with an orphan active
    // id), the reconciled value must satisfy two clauses:
    //
    //   1. Idempotency: applying the function twice equals applying
    //      it once — `l.reconciledForLaunch().reconciledForLaunch() ==
    //      l.reconciledForLaunch()`.
    //   2. Active-id integrity: the result's `activePlaylistID` is
    //      either `nil` or contained in `playlists.map(\.id)`.
    func test_property12_reconciledForLaunchIdempotent() {
        forAllXCT(Self.genInputs, iterations: 200) { inputs in
            let l = self.materialize(inputs)
            let once = l.reconciledForLaunch()
            let twice = once.reconciledForLaunch()

            // Clause 1 — idempotency.
            if twice != once {
                struct IdempotencyViolation: Error, CustomStringConvertible {
                    let inputs: Inputs
                    let once: PlaylistLibrary
                    let twice: PlaylistLibrary
                    var description: String {
                        """
                        reconciledForLaunch not idempotent for \(inputs): \
                        once.activePlaylistID=\(String(describing: once.activePlaylistID)) \
                        twice.activePlaylistID=\(String(describing: twice.activePlaylistID))
                        """
                    }
                }
                throw IdempotencyViolation(
                    inputs: inputs,
                    once: once,
                    twice: twice
                )
            }

            // Clause 2 — active-id integrity.
            if let activeID = once.activePlaylistID {
                let knownIDs = Set(once.playlists.map(\.id))
                if !knownIDs.contains(activeID) {
                    struct IntegrityViolation: Error, CustomStringConvertible {
                        let inputs: Inputs
                        let result: PlaylistLibrary
                        var description: String {
                            """
                            reconciledForLaunch left dangling activePlaylistID \
                            \(String(describing: result.activePlaylistID)) for \(inputs)
                            """
                        }
                    }
                    throw IntegrityViolation(inputs: inputs, result: once)
                }
            }
        }
    }
}
