//
//  GeometryPropertyTests.swift
//  WallpaperEngineMacTests
//
//  Property-based tests for `Geometry.aspectFitRect` and
//  `Geometry.aspectFillRect`. The two properties share the same
//  (`CGSize`, `CGRect`) generator and the same degenerate-input
//  handling; they differ only in the containment direction.
//
//  Validates:
//    - Property 7 (Requirements R5.4, R13.1, R13.3, R13.5, R13.6)
//    - Property 8 (Requirements R5.3, R13.2, R13.4, R13.5, R13.6)
//

import XCTest
import CoreGraphics
import WallpaperEngineMacSourcesUnderTest

final class GeometryPropertyTests: XCTestCase {

    // Centering tolerance per spec (R13.3 / R13.4). 0.5 pt on each axis.
    private static let centeringTolerance: CGFloat = 0.5

    // Aspect-ratio tolerance per spec (R13.5).
    private static let aspectRatioTolerance: Double = 1e-6

    // Containment tolerance: `CGRect.contains(_:)` is exclusive on the
    // upper edges and returns `false` when the rectangles are exactly
    // equal (a common floating-point edge for fit/fill at unit aspect).
    // Use a tolerant min/max comparison instead, with epsilon scaled to
    // the container size so it stays compatible with the 0.5 pt
    // centering tolerance for any practical input.
    private static func containmentEpsilon(forContainer container: CGRect) -> CGFloat {
        let side = max(abs(container.width), abs(container.height), 1)
        // 1e-6 of the larger container side bounds floating-point drift
        // from the four arithmetic operations (mul, mul, sub, div) used
        // inside Geometry. Always strictly smaller than the 0.5 pt
        // centering tolerance for sides up to ~5×10^5 pt, well past any
        // realistic display.
        return 1e-6 * side
    }

    /// Returns `true` when `inner` is contained in `outer` to within
    /// `epsilon` on each side.
    private static func tolerantContains(
        _ outer: CGRect,
        _ inner: CGRect,
        epsilon eps: CGFloat
    ) -> Bool {
        return inner.minX >= outer.minX - eps
            && inner.maxX <= outer.maxX + eps
            && inner.minY >= outer.minY - eps
            && inner.maxY <= outer.maxY + eps
    }

    // Generator: `CGSize` from `Gen.cgSize(maxSide: 10_000)` zipped with
    // `Gen.cgRect()`. Both include zeros so the degenerate-input clause
    // (R13.6) is exercised on every run.
    private static var inputGen: Gen<(CGSize, CGRect)> {
        Gen<CGSize>.cgSize(maxSide: 10_000).zip(Gen<CGRect>.cgRect())
    }

    // MARK: - Property 7: aspectFitRect

    /// Validates: Property 7 (Requirements R5.4, R13.1, R13.3, R13.5, R13.6)
    func test_property07_aspectFitRect() {
        forAllXCT(Self.inputGen, iterations: 200) { (imageSize, container) in
            let r = Geometry.aspectFitRect(imageSize: imageSize, container: container)

            let degenerate = imageSize.width <= 0
                || imageSize.height <= 0
                || container.width <= 0
                || container.height <= 0

            if degenerate {
                if r != .zero {
                    struct DegenerateNotZero: Error, CustomStringConvertible {
                        let imageSize: CGSize
                        let container: CGRect
                        let result: CGRect
                        var description: String {
                            "aspectFitRect(\(imageSize), \(container)) = \(result), expected .zero"
                        }
                    }
                    throw DegenerateNotZero(
                        imageSize: imageSize,
                        container: container,
                        result: r
                    )
                }
                return
            }

            // 1. Containment within tolerance.
            let eps = Self.containmentEpsilon(forContainer: container)
            if !Self.tolerantContains(container, r, epsilon: eps) {
                struct NotContained: Error, CustomStringConvertible {
                    let imageSize: CGSize
                    let container: CGRect
                    let result: CGRect
                    let eps: CGFloat
                    var description: String {
                        "aspectFitRect: \(result) not contained in \(container) (eps=\(eps))"
                    }
                }
                throw NotContained(
                    imageSize: imageSize,
                    container: container,
                    result: r,
                    eps: eps
                )
            }

            // 2. Centering tolerance: |r.midX − c.midX| ≤ 0.5 pt and
            //    likewise for Y.
            let dx = abs(r.midX - container.midX)
            let dy = abs(r.midY - container.midY)
            if dx > Self.centeringTolerance || dy > Self.centeringTolerance {
                struct NotCentered: Error, CustomStringConvertible {
                    let dx: CGFloat
                    let dy: CGFloat
                    var description: String {
                        "aspectFitRect: not centered: dx=\(dx), dy=\(dy) (tol=0.5)"
                    }
                }
                throw NotCentered(dx: dx, dy: dy)
            }

            // 3. Aspect-ratio preservation: |r.w/r.h − i.w/i.h| ≤ 1e-6.
            //    Both denominators are positive here (degenerate guard
            //    above) so the divisions are safe.
            let actualRatio = Double(r.width / r.height)
            let expectedRatio = Double(imageSize.width / imageSize.height)
            let ratioDelta = abs(actualRatio - expectedRatio)
            if ratioDelta > Self.aspectRatioTolerance {
                struct RatioDrift: Error, CustomStringConvertible {
                    let actualRatio: Double
                    let expectedRatio: Double
                    let delta: Double
                    var description: String {
                        "aspectFitRect: ratio drift \(delta) > \(1e-6) (actual=\(actualRatio), expected=\(expectedRatio))"
                    }
                }
                throw RatioDrift(
                    actualRatio: actualRatio,
                    expectedRatio: expectedRatio,
                    delta: ratioDelta
                )
            }
        }
    }

    // MARK: - Property 8: aspectFillRect

    /// Validates: Property 8 (Requirements R5.3, R13.2, R13.4, R13.5, R13.6)
    func test_property08_aspectFillRect() {
        forAllXCT(Self.inputGen, iterations: 200) { (imageSize, container) in
            let r = Geometry.aspectFillRect(imageSize: imageSize, container: container)

            let degenerate = imageSize.width <= 0
                || imageSize.height <= 0
                || container.width <= 0
                || container.height <= 0

            if degenerate {
                if r != .zero {
                    struct DegenerateNotZero: Error, CustomStringConvertible {
                        let imageSize: CGSize
                        let container: CGRect
                        let result: CGRect
                        var description: String {
                            "aspectFillRect(\(imageSize), \(container)) = \(result), expected .zero"
                        }
                    }
                    throw DegenerateNotZero(
                        imageSize: imageSize,
                        container: container,
                        result: r
                    )
                }
                return
            }

            // 1. Reverse containment: r contains container within
            //    tolerance.
            let eps = Self.containmentEpsilon(forContainer: container)
            if !Self.tolerantContains(r, container, epsilon: eps) {
                struct ContainerNotCovered: Error, CustomStringConvertible {
                    let imageSize: CGSize
                    let container: CGRect
                    let result: CGRect
                    let eps: CGFloat
                    var description: String {
                        "aspectFillRect: \(result) does not cover \(container) (eps=\(eps))"
                    }
                }
                throw ContainerNotCovered(
                    imageSize: imageSize,
                    container: container,
                    result: r,
                    eps: eps
                )
            }

            // 2. Centering.
            let dx = abs(r.midX - container.midX)
            let dy = abs(r.midY - container.midY)
            if dx > Self.centeringTolerance || dy > Self.centeringTolerance {
                struct NotCentered: Error, CustomStringConvertible {
                    let dx: CGFloat
                    let dy: CGFloat
                    var description: String {
                        "aspectFillRect: not centered: dx=\(dx), dy=\(dy) (tol=0.5)"
                    }
                }
                throw NotCentered(dx: dx, dy: dy)
            }

            // 3. Aspect-ratio preservation.
            let actualRatio = Double(r.width / r.height)
            let expectedRatio = Double(imageSize.width / imageSize.height)
            let ratioDelta = abs(actualRatio - expectedRatio)
            if ratioDelta > Self.aspectRatioTolerance {
                struct RatioDrift: Error, CustomStringConvertible {
                    let actualRatio: Double
                    let expectedRatio: Double
                    let delta: Double
                    var description: String {
                        "aspectFillRect: ratio drift \(delta) > \(1e-6) (actual=\(actualRatio), expected=\(expectedRatio))"
                    }
                }
                throw RatioDrift(
                    actualRatio: actualRatio,
                    expectedRatio: expectedRatio,
                    delta: ratioDelta
                )
            }
        }
    }
}
