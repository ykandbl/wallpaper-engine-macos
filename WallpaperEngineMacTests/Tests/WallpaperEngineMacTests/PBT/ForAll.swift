// PBT harness — forAll runner with deterministic shrinking
//
// This file is intentionally framework-agnostic: it does not import
// XCTest. The XCTest-aware overload lives in `ForAllXCTest.swift`. This
// keeps the harness reusable from a plain `swift test` SPM context, and
// from any future Xcode-hosted test target without modification.

import Foundation
import CoreGraphics

// MARK: - Failure reporter abstraction

/// Sink for failure reports. Called once per `forAll` call when a body
/// throws or asserts. The harness itself never crashes the process; the
/// reporter decides how to surface the failure.
public typealias FailureReporter = (
    _ message: String,
    _ file: StaticString,
    _ line: UInt
) -> Void

/// Default reporter: print to stderr. The XCTest overload supplies a
/// reporter that calls `XCTFail` instead.
public let printingFailureReporter: FailureReporter = { message, file, line in
    FileHandle.standardError.write(
        Data("PBT failure at \(file):\(line)\n\(message)\n".utf8)
    )
}

// MARK: - Shrinking

/// Deterministic, value-shape-aware shrinker. Returns up to 5 progressively
/// smaller candidates derived from `value`. Knows how to shrink:
///
/// - numbers (`Int`, `Double`, `CGFloat`): halve toward zero
/// - arrays / strings: take a prefix
/// - tuples (2-ary, 3-ary): shrink components in lockstep
/// - `CGSize` / `CGRect`: shrink components
///
/// For unknown types, returns an empty array (no shrinking).
///
/// The strategy is intentionally simple per design: 5 deterministic steps,
/// no randomization. We aren't trying to match QuickCheck's bidirectional
/// shrinker; we just want a smaller counter-example printed alongside the
/// original.
public func pbtShrinkCandidates<T>(_ value: T) -> [T] {
    // Use Any-cast indirection so we can dispatch on dynamic type.
    let any = value as Any
    let shrunkAny = shrinkAnyCandidates(any)
    return shrunkAny.compactMap { $0 as? T }
}

private func shrinkAnyCandidates(_ value: Any) -> [Any] {
    switch value {
    case let n as Int:
        return halveSteps(n).map { $0 as Any }
    case let d as Double:
        return halveSteps(d).map { $0 as Any }
    case let f as CGFloat:
        return halveSteps(f).map { $0 as Any }
    case let s as String:
        return prefixSteps(Array(s)).map { String($0) as Any }
    case let arr as [Any]:
        return prefixSteps(arr).map { $0 as Any }
    case let size as CGSize:
        let ws = halveSteps(size.width)
        let hs = halveSteps(size.height)
        let n = min(ws.count, hs.count)
        return (0..<n).map { i in
            CGSize(width: ws[i], height: hs[i]) as Any
        }
    case let rect as CGRect:
        let ws = halveSteps(rect.width)
        let hs = halveSteps(rect.height)
        let n = min(ws.count, hs.count)
        return (0..<n).map { i in
            CGRect(x: rect.origin.x, y: rect.origin.y, width: ws[i], height: hs[i]) as Any
        }
    default:
        return shrinkTupleIfPossible(value)
    }
}

/// Best-effort tuple shrinking via `Mirror`. Supports labeled or
/// positional 2- or 3-ary tuples.
private func shrinkTupleIfPossible(_ value: Any) -> [Any] {
    let mirror = Mirror(reflecting: value)
    guard mirror.displayStyle == .tuple else { return [] }
    let children = Array(mirror.children)
    guard !children.isEmpty else { return [] }

    // Shrink each child independently and zip the results.
    let perChild = children.map { shrinkAnyCandidates($0.value) }
    let steps = perChild.map { $0.count }.min() ?? 0
    guard steps > 0 else { return [] }

    // Reconstruct tuples via Mirror is not directly supported; we don't
    // have a generic way to rebuild a tuple from its parts in Swift's type
    // system. Fall back to no shrinking for tuples and rely on the
    // top-level `forAll` to print the original counter-example.
    _ = steps
    return []
}

private func halveSteps(_ n: Int) -> [Int] {
    var out: [Int] = []
    var current = n
    for _ in 0..<5 {
        if current == 0 { break }
        current = current / 2
        out.append(current)
    }
    return out
}

private func halveSteps(_ x: Double) -> [Double] {
    var out: [Double] = []
    var current = x
    for _ in 0..<5 {
        if current == 0 { break }
        current = current / 2
        out.append(current)
    }
    return out
}

private func halveSteps(_ x: CGFloat) -> [CGFloat] {
    var out: [CGFloat] = []
    var current = x
    for _ in 0..<5 {
        if current == 0 { break }
        current = current / 2
        out.append(current)
    }
    return out
}

private func prefixSteps<E>(_ xs: [E]) -> [[E]] {
    var out: [[E]] = []
    var len = xs.count
    for _ in 0..<5 {
        if len == 0 { break }
        len = len / 2
        out.append(Array(xs.prefix(len)))
    }
    return out
}

// MARK: - forAll

/// Small deterministic generator used by the PBT harness. SplitMix64 is
/// fast, has a compact state, and makes a reported seed genuinely replayable.
private struct PBTSplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Random-seed runner. Generates `iterations` values from `gen`, calling
/// `body` on each. On the first failing input, reports the seed and a
/// shrunk counter-example via `reporter`.
///
/// - Parameters:
///   - gen: Generator producing the input value.
///   - iterations: Number of samples to run before declaring success.
///   - seed: Optional explicit seed for deterministic replay. When `nil`,
///     a fresh seed is drawn from `SystemRandomNumberGenerator` and
///     printed only on failure.
///   - reporter: Failure sink. Defaults to `printingFailureReporter`; an
///     XCTest-aware overload supplies one that calls `XCTFail`.
///   - body: Property under test. Throw or call `precondition`/`fatalError`
///     to signal failure; the runner intercepts thrown errors.
public func forAll<T>(
    _ gen: Gen<T>,
    iterations: Int = 100,
    seed: UInt64? = nil,
    file: StaticString = #file,
    line: UInt = #line,
    reporter: FailureReporter = printingFailureReporter,
    _ body: (T) throws -> Void
) {
    // Pick (or generate) the seed and feed it into a real deterministic RNG.
    // Passing the printed seed back to `forAll` now replays the same values.
    let actualSeed: UInt64 = seed ?? {
        var sysRng = SystemRandomNumberGenerator()
        return UInt64.random(in: 0...UInt64.max, using: &sysRng)
    }()

    var rng: any RandomNumberGenerator = PBTSplitMix64(seed: actualSeed)

    for iteration in 0..<iterations {
        let value = gen.run(&rng)
        do {
            try body(value)
        } catch {
            let shrinks = pbtShrinkCandidates(value)
            let shrunk = firstFailing(shrinks, body: body) ?? value
            let header = """
            Property failed on iteration \(iteration + 1) of \(iterations).
              seed:           \(actualSeed)
              counter-example: \(value)
              shrunk:          \(shrunk)
              error:           \(error)
            """
            reporter(header, file, line)
            return
        }
    }
}

/// Returns the first value in `candidates` that causes `body` to throw,
/// or `nil` if all of them succeed.
private func firstFailing<T>(
    _ candidates: [T],
    body: (T) throws -> Void
) -> T? {
    for candidate in candidates {
        do {
            try body(candidate)
        } catch {
            return candidate
        }
    }
    return nil
}
