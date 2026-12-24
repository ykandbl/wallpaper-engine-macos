// Smoke tests for the PBT harness itself.
//
// Validates: harness sanity (no production requirement)
//
// Two assertions:
//
//   1. A trivially-true property runs the full iteration count without
//      reporting failure.
//   2. A trivially-false property reports a failure that names a seed
//      AND a (smaller) shrunk counter-example.

import XCTest

final class PBTHarnessTests: XCTestCase {

    // 1.4 — The trivially-true property must run all iterations without
    // calling the failure reporter.
    func test_forAll_runsToCompletion_onTriviallyTrueProperty() {
        var failureMessages: [String] = []
        let recorder: FailureReporter = { message, _, _ in
            failureMessages.append(message)
        }

        forAll(
            Gen<Int>.int(in: 0...100),
            iterations: 100,
            reporter: recorder
        ) { _ in
            // Always passes.
        }

        XCTAssertTrue(
            failureMessages.isEmpty,
            "Expected no failures; got: \(failureMessages)"
        )
    }

    // 1.4 — A failing predicate must print a seed and a shrunk
    // counter-example.
    func test_forAll_reportsSeedAndShrunkCounterExample_onFailure() {
        var failureMessages: [String] = []
        let recorder: FailureReporter = { message, _, _ in
            failureMessages.append(message)
        }

        forAll(
            Gen<Int>.int(in: 1...1_000_000),
            iterations: 100,
            reporter: recorder
        ) { value in
            // Fails for every positive integer, so the first iteration
            // will fail. The harness then attempts shrinking via halving.
            struct Boom: Error {}
            throw Boom()
        }

        XCTAssertEqual(failureMessages.count, 1, "Expected exactly one reported failure")
        guard let report = failureMessages.first else { return }

        XCTAssertTrue(
            report.contains("seed:"),
            "Expected reported failure to include 'seed:'; got:\n\(report)"
        )
        XCTAssertTrue(
            report.contains("counter-example:"),
            "Expected reported failure to include 'counter-example:'; got:\n\(report)"
        )
        XCTAssertTrue(
            report.contains("shrunk:"),
            "Expected reported failure to include 'shrunk:'; got:\n\(report)"
        )

        // The shrunk value should be strictly smaller (or equal when
        // already minimal). Parse the two integers and confirm.
        if let original = Self.extractIntField(report, key: "counter-example:"),
           let shrunk = Self.extractIntField(report, key: "shrunk:") {
            XCTAssertLessThanOrEqual(
                shrunk, original,
                "Shrunk value (\(shrunk)) must be ≤ original (\(original)); got:\n\(report)"
            )
        } else {
            XCTFail("Could not parse counter-example/shrunk integer fields from report:\n\(report)")
        }
    }

    // Sanity check that `forAllXCT` is available and routes through
    // XCTest. We don't trigger a failure here — just confirm the trivial
    // case compiles and runs.
    func test_forAllXCT_triviallyTrueProperty() {
        forAllXCT(Gen<Int>.int(in: -10...10), iterations: 25) { _ in
            // pass
        }
    }

    // MARK: - Helpers

    private static func extractIntField(_ report: String, key: String) -> Int? {
        guard let range = report.range(of: key) else { return nil }
        let tail = report[range.upperBound...]
        // Take up to the end of line.
        let line = tail.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? String(tail)
        // Pull out first integer literal.
        let digits = line.drop(while: { !$0.isNumber && $0 != "-" })
        let intToken = digits.prefix(while: { $0.isNumber || $0 == "-" })
        return Int(intToken)
    }
}
