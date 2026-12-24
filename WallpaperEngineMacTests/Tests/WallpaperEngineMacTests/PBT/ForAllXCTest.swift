// PBT harness — XCTest-aware overload of `forAll`.
//
// Lives in the test target only and provides an overload that funnels
// failure reports into `XCTFail`, so a property failing fails the test
// at the call site (correct file/line). Production code never depends
// on this file.

#if canImport(XCTest)
import XCTest
import Foundation

/// XCTest-aware convenience wrapper around the framework-agnostic
/// `forAll`. Prefer this overload from inside `XCTestCase` methods so
/// failures route through `XCTFail` (proper file/line annotation in
/// Xcode and `swift test`).
public func forAllXCT<T>(
    _ gen: Gen<T>,
    iterations: Int = 100,
    seed: UInt64? = nil,
    file: StaticString = #file,
    line: UInt = #line,
    _ body: (T) throws -> Void
) {
    forAll(
        gen,
        iterations: iterations,
        seed: seed,
        file: file,
        line: line,
        reporter: { message, f, l in
            XCTFail(message, file: f, line: l)
        },
        body
    )
}
#endif
