// PBT harness — generators
//
// A minimal, dependency-free property-test generator harness for the
// static-image-wallpaper feature. Lives under the test target only;
// production code never imports this file.
//
// Design choice: hand-rolled generators (vs adding SwiftCheck) because the
// property domains here are small and concrete (`CGSize`, file names,
// "Testing Strategy → PBT Library Choice".

import Foundation
import CoreGraphics

/// A generator produces values of type `T` driven by an inout RNG so seeds
/// are deterministic and reproducible.
///
/// Generators are intentionally simple closures rather than protocols so
/// they compose cheaply without type erasure.
public struct Gen<T> {
    public let run: (inout any RandomNumberGenerator) -> T

    public init(run: @escaping (inout any RandomNumberGenerator) -> T) {
        self.run = run
    }
}

// MARK: - Core combinators

extension Gen {
    /// Always produces the same value.
    public static func always(_ value: T) -> Gen<T> {
        Gen { _ in value }
    }

    /// Maps the generated value through `transform`.
    public func map<U>(_ transform: @escaping (T) -> U) -> Gen<U> {
        Gen<U> { rng in transform(self.run(&rng)) }
    }

    /// Combines two generators into a tuple.
    public func zip<U>(_ other: Gen<U>) -> Gen<(T, U)> {
        Gen<(T, U)> { rng in
            let a = self.run(&rng)
            let b = other.run(&rng)
            return (a, b)
        }
    }

    /// Restricts the output to values satisfying `predicate`. Re-runs the
    /// underlying generator up to `maxAttempts` times before giving up.
    /// Filtering aggressively narrowing predicates can hurt determinism;
    /// prefer a positive constructive generator when possible.
    public func filter(_ predicate: @escaping (T) -> Bool, maxAttempts: Int = 100) -> Gen<T> {
        Gen { rng in
            for _ in 0..<maxAttempts {
                let candidate = self.run(&rng)
                if predicate(candidate) { return candidate }
            }
            // Fall back to the last value rather than crashing; tests will
            // observe the predicate failing if so.
            return self.run(&rng)
        }
    }
}

// MARK: - Primitive generators

extension Gen {
    /// Picks one element uniformly at random from `xs`. Precondition:
    /// `!xs.isEmpty`.
    public static func choose<U>(from xs: [U]) -> Gen<U> {
        precondition(!xs.isEmpty, "Gen.choose requires a non-empty array")
        return Gen<U> { rng in
            let idx = Int.random(in: 0..<xs.count, using: &rng)
            return xs[idx]
        }
    }

    /// One of the supplied generators, picked uniformly.
    public static func oneOf<U>(_ gens: [Gen<U>]) -> Gen<U> {
        precondition(!gens.isEmpty, "Gen.oneOf requires a non-empty array")
        return Gen<U> { rng in
            let idx = Int.random(in: 0..<gens.count, using: &rng)
            return gens[idx].run(&rng)
        }
    }
}

extension Gen where T == Int {
    /// Integer in the closed range.
    public static func int(in range: ClosedRange<Int>) -> Gen<Int> {
        Gen { rng in Int.random(in: range, using: &rng) }
    }
}

extension Gen where T == Double {
    /// Double in the closed range.
    public static func double(in range: ClosedRange<Double>) -> Gen<Double> {
        Gen { rng in Double.random(in: range, using: &rng) }
    }
}

extension Gen where T == Bool {
    /// Uniform Boolean.
    public static var bool: Gen<Bool> {
        Gen { rng in Bool.random(using: &rng) }
    }
}

extension Gen {
    /// Array of `count` values from `element`.
    public static func array<U>(of element: Gen<U>, count: Gen<Int>) -> Gen<[U]> {
        Gen<[U]> { rng in
            let n = max(0, count.run(&rng))
            var out: [U] = []
            out.reserveCapacity(n)
            for _ in 0..<n { out.append(element.run(&rng)) }
            return out
        }
    }

    /// Convenience: array of length uniformly drawn from `lengthRange`.
    public static func array<U>(of element: Gen<U>, length lengthRange: ClosedRange<Int>) -> Gen<[U]> {
        array(of: element, count: Gen<Int>.int(in: lengthRange))
    }
}

extension Gen where T == String {
    /// Random string drawn character-by-character from `alphabet`.
    /// `alphabet` must be non-empty.
    public static func string(alphabet: String, length: ClosedRange<Int>) -> Gen<String> {
        precondition(!alphabet.isEmpty, "Gen.string requires a non-empty alphabet")
        let chars = Array(alphabet)
        return Gen<String> { rng in
            let n = Int.random(in: length, using: &rng)
            var out = ""
            out.reserveCapacity(n)
            for _ in 0..<n {
                out.append(chars[Int.random(in: 0..<chars.count, using: &rng)])
            }
            return out
        }
    }
}

// MARK: - CoreGraphics helpers (used by Property 7 / 8 in later tasks)

extension Gen where T == CGSize {
    /// `CGSize` whose width/height are drawn uniformly from `0...maxSide`.
    /// Inclusive of zero so degenerate-input clauses can be exercised.
    public static func cgSize(maxSide: CGFloat = 10_000) -> Gen<CGSize> {
        Gen { rng in
            let w = CGFloat.random(in: 0...maxSide, using: &rng)
            let h = CGFloat.random(in: 0...maxSide, using: &rng)
            return CGSize(width: w, height: h)
        }
    }
}

extension Gen where T == CGRect {
    /// `CGRect` with origin drawn from `originRange × originRange` and
    /// size drawn from `sizeRange × sizeRange`.
    public static func cgRect(
        originRange: ClosedRange<CGFloat> = -1_000.0...1_000.0,
        sizeRange: ClosedRange<CGFloat> = 0.0...10_000.0
    ) -> Gen<CGRect> {
        Gen { rng in
            let x = CGFloat.random(in: originRange, using: &rng)
            let y = CGFloat.random(in: originRange, using: &rng)
            let w = CGFloat.random(in: sizeRange, using: &rng)
            let h = CGFloat.random(in: sizeRange, using: &rng)
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }
}

// MARK: - Filename helpers (used by Properties 1, 2, 5 in later tasks)

/// Per-character case mutation strategies for filename generation.
public enum FilenameCaseStrategy {
    /// Lower-case as written.
    case lower
    /// Upper-case as written.
    case upper
    /// Each character independently flipped to upper or lower at random.
    case random
}

extension Gen where T == String {
    /// Generates a filename `<stem>.<ext>` where `stem` is drawn from a
    /// safe alphabet and `ext` is sampled from `extensions`. `caseStrategy`
    /// controls case folding of the extension so callers can probe
    /// case-insensitive matching.
    public static func filename(
        extensions: [String],
        caseStrategy: FilenameCaseStrategy = .lower,
        stemLength: ClosedRange<Int> = 1...12
    ) -> Gen<String> {
        precondition(!extensions.isEmpty, "Gen.filename requires extensions")
        let stemAlphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        let stem = Gen<String>.string(alphabet: stemAlphabet, length: stemLength)
        return Gen<String> { rng in
            var s = stem.run(&rng)
            if s.isEmpty { s = "f" }
            let extRaw = extensions[Int.random(in: 0..<extensions.count, using: &rng)]
            let ext: String
            switch caseStrategy {
            case .lower: ext = extRaw.lowercased()
            case .upper: ext = extRaw.uppercased()
            case .random:
                ext = String(extRaw.map { ch -> Character in
                    Bool.random(using: &rng)
                        ? Character(ch.uppercased())
                        : Character(ch.lowercased())
                })
            }
            return "\(s).\(ext)"
        }
    }
}

// MARK: - WEProject / WEWallpaper generator stub
//
// Property 14 (round-trip) needs a `WEWallpaper` generator. The production
// `WEProject` / `WEWallpaper` types are not yet imported into this SPM
// package; that wiring lands in task 3. This stub keeps the public surface
// of `Gen.swift` stable so later tasks can fill in the body without
// breaking imports.
//
// Intentionally not implementing the body here: see tasks 3.3 / P14.

/// Placeholder generator surface for future `WEWallpaper` round-trip tests.
/// Will be replaced in task 3 once production sources are wired in.
public enum WEWallpaperGenStub {
    /// Calling this is a programmer error until task 3 implements it.
    public static func notYetImplemented() -> Never {
        fatalError("WEWallpaper generator implemented in task 3 (P14)")
    }
}
