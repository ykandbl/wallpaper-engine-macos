
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest

// MARK: - Seedable RNG (test-local)

/// A minimal `splitmix64`-based `RandomNumberGenerator` whose entire
/// state is the single `state: UInt64` field. Because the type is a
/// value type, copying it produces an exact state clone — exactly what
/// P8 (RNG determinism) needs to invoke `nextEntry` twice from
/// equivalent RNG states.
///
/// Reference: Vigna, "Better, faster, stronger pseudo-random number
/// generators". `splitmix64` is a standard, simple bit-mixer used as
/// a seed expander for higher-quality generators (e.g. Xoshiro). It is
/// adequate for this test's needs (we only require determinism, not
/// statistical quality) and avoids pulling in external dependencies.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z &>> 31)
    }
}

// MARK: - Test case

final class PlaylistSelectionPropertyTests: XCTestCase {

    // MARK: - Inputs to the selection function (helper struct)
    //
    // Bundling the inputs into a single struct keeps the `forAllXCT`
    // call sites readable and gives counter-examples a single, well-
    // formatted `description`.
    private struct SelectionInputs: CustomStringConvertible {
        let entryCount: Int
        let currentIndex: Int?
        let history: Set<Int>
        let mode: CycleMode
        let seed: UInt64

        var description: String {
            "(entryCount=\(entryCount), currentIndex=\(currentIndex as Any), "
                + "history=\(history.sorted()), mode=\(mode), seed=\(seed))"
        }
    }

    /// Generator producing `(entryCount, currentIndex, history, mode,
    /// seed)` quintuples in the property domain
    /// `entryCount ∈ [1, 16]`, `currentIndex ∈ {nil} ∪ [0, entryCount)`,
    /// `history ⊆ [0, entryCount)`, all four `CycleMode` cases, and a
    /// uniformly-random `UInt64` seed.
    private static var genInputs: Gen<SelectionInputs> {
        Gen<SelectionInputs> { rng in
            let entryCount = Gen<Int>.int(in: 1...16).run(&rng)
            // currentIndex: 1-in-(entryCount+1) chance of nil, otherwise
            // a uniform pick in [0, entryCount).
            let currentIndex: Int?
            if Bool.random(using: &rng) {
                currentIndex = Int.random(in: 0..<entryCount, using: &rng)
            } else {
                currentIndex = nil
            }
            let history = Gen<Set<Int>>
                .subsetOfRange(0..<entryCount)
                .run(&rng)
            let mode = Gen<CycleMode>.cycleMode.run(&rng)
            let seed = UInt64.random(in: 0...UInt64.max, using: &rng)
            return SelectionInputs(
                entryCount: entryCount,
                currentIndex: currentIndex,
                history: history,
                mode: mode,
                seed: seed
            )
        }
    }

    // MARK: - Property 1 — nextIndex range invariant

    /// Validates: Property 1 (Requirements 3.8, 13.2)
    ///
    /// For all valid inputs (`entryCount ∈ [1, 16]`, every cycle mode,
    /// optional `currentIndex`, arbitrary `history ⊆ [0, entryCount)`,
    /// any RNG seed), the returned `nextIndex` is non-nil and lies in
    /// `[0, entryCount)`.
    func test_property01_nextIndexInRange() {
        forAllXCT(Self.genInputs, iterations: 200) { inputs in
            var rng = SplitMix64(seed: inputs.seed)
            let result = PlaylistSelection.nextEntry(
                entryCount: inputs.entryCount,
                currentIndex: inputs.currentIndex,
                history: inputs.history,
                mode: inputs.mode,
                using: &rng
            )

            guard let (nextIndex, _) = result else {
                struct UnexpectedNil: Error, CustomStringConvertible {
                    let inputs: SelectionInputs
                    var description: String {
                        "nextEntry returned nil for non-empty playlist: \(inputs)"
                    }
                }
                throw UnexpectedNil(inputs: inputs)
            }

            if nextIndex < 0 || nextIndex >= inputs.entryCount {
                struct OutOfRange: Error, CustomStringConvertible {
                    let inputs: SelectionInputs
                    let nextIndex: Int
                    var description: String {
                        """
                        nextIndex=\(nextIndex) outside [0, \(inputs.entryCount)) \
                        for inputs \(inputs)
                        """
                    }
                }
                throw OutOfRange(inputs: inputs, nextIndex: nextIndex)
            }
        }
    }

    // MARK: - Property 2 — shuffleNoRepeat single-period permutation

    /// Validates: Property 2 (Requirements 3.7, 3.9, 3.10, 13.3)
    ///
    /// Threading `nextEntry` `entryCount` times in `.shuffleNoRepeat`
    /// from `history = []` yields a sequence whose set of indices is
    /// exactly `Set(0..<entryCount)`.
    func test_property02_shuffleNoRepeatSinglePeriodPermutation() {
        let gen = Gen<Int>.int(in: 1...16).zip(
            Gen<UInt64>.init { rng in
                UInt64.random(in: 0...UInt64.max, using: &rng)
            }
        )

        forAllXCT(gen, iterations: 200) { tuple in
            let (entryCount, seed) = tuple
            var rng = SplitMix64(seed: seed)
            var history = Set<Int>()
            var currentIndex: Int? = nil
            var collected: [Int] = []
            collected.reserveCapacity(entryCount)

            for tick in 0..<entryCount {
                guard let result = PlaylistSelection.nextEntry(
                    entryCount: entryCount,
                    currentIndex: currentIndex,
                    history: history,
                    mode: .shuffleNoRepeat,
                    using: &rng
                ) else {
                    struct UnexpectedNil: Error, CustomStringConvertible {
                        let tick: Int
                        let entryCount: Int
                        let seed: UInt64
                        var description: String {
                            "nextEntry returned nil at tick=\(tick) for entryCount=\(entryCount), seed=\(seed)"
                        }
                    }
                    throw UnexpectedNil(tick: tick, entryCount: entryCount, seed: seed)
                }
                collected.append(result.nextIndex)
                history = result.newHistory
                currentIndex = result.nextIndex
            }

            let collectedSet = Set(collected)
            let expected = Set(0..<entryCount)
            if collectedSet != expected {
                struct PermutationViolation: Error, CustomStringConvertible {
                    let entryCount: Int
                    let seed: UInt64
                    let collected: [Int]
                    var description: String {
                        """
                        Expected single-period permutation of 0..<\(entryCount); \
                        got \(collected) (seed=\(seed))
                        """
                    }
                }
                throw PermutationViolation(
                    entryCount: entryCount,
                    seed: seed,
                    collected: collected
                )
            }
        }
    }

    // MARK: - Property 3 — shuffleNoRepeat cycle reset across two periods

    /// Validates: Property 3 (Requirements 3.7, 13.4)
    ///
    /// Threading `nextEntry` `2 * entryCount` times in
    /// `.shuffleNoRepeat` from `history = []` yields two consecutive
    /// permutations of `0..<entryCount`: each half independently has
    /// the same set of indices as the universe.
    func test_property03_shuffleNoRepeatTwoPeriodPermutation() {
        let gen = Gen<Int>.int(in: 1...16).zip(
            Gen<UInt64>.init { rng in
                UInt64.random(in: 0...UInt64.max, using: &rng)
            }
        )

        forAllXCT(gen, iterations: 200) { tuple in
            let (entryCount, seed) = tuple
            var rng = SplitMix64(seed: seed)
            var history = Set<Int>()
            var currentIndex: Int? = nil
            var collected: [Int] = []
            collected.reserveCapacity(2 * entryCount)

            for _ in 0..<(2 * entryCount) {
                guard let result = PlaylistSelection.nextEntry(
                    entryCount: entryCount,
                    currentIndex: currentIndex,
                    history: history,
                    mode: .shuffleNoRepeat,
                    using: &rng
                ) else {
                    struct UnexpectedNil: Error, CustomStringConvertible {
                        let entryCount: Int
                        let seed: UInt64
                        var description: String {
                            "nextEntry returned nil for entryCount=\(entryCount), seed=\(seed)"
                        }
                    }
                    throw UnexpectedNil(entryCount: entryCount, seed: seed)
                }
                collected.append(result.nextIndex)
                history = result.newHistory
                currentIndex = result.nextIndex
            }

            let firstHalf = Set(collected.prefix(entryCount))
            let secondHalf = Set(collected.suffix(entryCount))
            let expected = Set(0..<entryCount)

            if firstHalf != expected || secondHalf != expected {
                struct TwoPeriodViolation: Error, CustomStringConvertible {
                    let entryCount: Int
                    let seed: UInt64
                    let collected: [Int]
                    var description: String {
                        """
                        Expected each half of \(collected) to be a permutation \
                        of 0..<\(entryCount); seed=\(seed)
                        """
                    }
                }
                throw TwoPeriodViolation(
                    entryCount: entryCount,
                    seed: seed,
                    collected: collected
                )
            }
        }
    }

    // MARK: - Property 4 — sequential determinism

    /// Validates: Property 4 (Requirements 3.4, 3.5, 13.5)
    ///
    /// Threading `nextEntry` `k` times in `.sequential` from
    /// `currentIndex = nil` produces the sequence
    /// `[0, 1, ..., k - 1].map { $0 % entryCount }`.
    func test_property04_sequentialDeterminism() {
        // Generate `entryCount ∈ [1, 16]` and `k ∈ [0, 4 * entryCount]`
        // jointly so `k` is correlated with `entryCount`. A separate
        // generator pair would be valid but would generate fewer
        // wrap-around cases for small `entryCount`.
        let gen = Gen<(Int, Int, UInt64)> { rng in
            let entryCount = Gen<Int>.int(in: 1...16).run(&rng)
            let k = Int.random(in: 0...(4 * entryCount), using: &rng)
            let seed = UInt64.random(in: 0...UInt64.max, using: &rng)
            return (entryCount, k, seed)
        }

        forAllXCT(gen, iterations: 200) { tuple in
            let (entryCount, k, seed) = tuple
            var rng = SplitMix64(seed: seed)
            var currentIndex: Int? = nil
            var collected: [Int] = []
            collected.reserveCapacity(k)

            for _ in 0..<k {
                guard let result = PlaylistSelection.nextEntry(
                    entryCount: entryCount,
                    currentIndex: currentIndex,
                    history: [],
                    mode: .sequential,
                    using: &rng
                ) else {
                    struct UnexpectedNil: Error, CustomStringConvertible {
                        let entryCount: Int
                        var description: String {
                            "sequential branch returned nil for entryCount=\(entryCount)"
                        }
                    }
                    throw UnexpectedNil(entryCount: entryCount)
                }
                collected.append(result.nextIndex)
                currentIndex = result.nextIndex
            }

            let expected = (0..<k).map { $0 % entryCount }
            if collected != expected {
                struct SequentialMismatch: Error, CustomStringConvertible {
                    let entryCount: Int
                    let k: Int
                    let collected: [Int]
                    let expected: [Int]
                    var description: String {
                        """
                        sequential threading mismatch for entryCount=\(entryCount), k=\(k):
                          got:      \(collected)
                          expected: \(expected)
                        """
                    }
                }
                throw SequentialMismatch(
                    entryCount: entryCount,
                    k: k,
                    collected: collected,
                    expected: expected
                )
            }
        }
    }

    // MARK: - Property 8 — RNG determinism

    /// Validates: Property 8 (Requirements 3.11, 13.9)
    ///
    /// `nextEntry` is a pure function of its inputs and the RNG state.
    /// Calling it twice with equal inputs and equal RNG states (cloned
    /// via the `SplitMix64` value-type copy semantics) returns equal
    /// `(nextIndex, newHistory)` tuples.
    func test_property08_rngDeterminism() {
        forAllXCT(Self.genInputs, iterations: 200) { inputs in
            var rng1 = SplitMix64(seed: inputs.seed)
            var rng2 = rng1   // value-type copy = bit-for-bit clone

            let r1 = PlaylistSelection.nextEntry(
                entryCount: inputs.entryCount,
                currentIndex: inputs.currentIndex,
                history: inputs.history,
                mode: inputs.mode,
                using: &rng1
            )
            let r2 = PlaylistSelection.nextEntry(
                entryCount: inputs.entryCount,
                currentIndex: inputs.currentIndex,
                history: inputs.history,
                mode: inputs.mode,
                using: &rng2
            )

            switch (r1, r2) {
            case (nil, nil):
                return
            case let (a?, b?):
                if a.nextIndex != b.nextIndex || a.newHistory != b.newHistory {
                    struct DeterminismViolation: Error, CustomStringConvertible {
                        let inputs: SelectionInputs
                        let a: (Int, Set<Int>)
                        let b: (Int, Set<Int>)
                        var description: String {
                            """
                            nextEntry produced distinct outputs for equal inputs+RNG:
                              call1: nextIndex=\(a.0), newHistory=\(a.1.sorted())
                              call2: nextIndex=\(b.0), newHistory=\(b.1.sorted())
                              inputs: \(inputs)
                            """
                        }
                    }
                    throw DeterminismViolation(
                        inputs: inputs,
                        a: (a.nextIndex, a.newHistory),
                        b: (b.nextIndex, b.newHistory)
                    )
                }
            default:
                struct NilMismatch: Error, CustomStringConvertible {
                    let inputs: SelectionInputs
                    var description: String {
                        "one call returned nil and the other did not for inputs \(inputs)"
                    }
                }
                throw NilMismatch(inputs: inputs)
            }
        }
    }
}
