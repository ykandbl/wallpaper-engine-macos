//
//  Geometry.swift
//  Wallpaper Engine for macOS
//
//  Pure rectangle math used by aspect-fit and aspect-fill scaling
//  modes. Every function is deterministic and free of UIKit/AppKit
//  state, so the property tests can run them in the points domain
//  without any view-layer scaffolding.
//
//  Validates: Requirements R5.3, R5.4, R13.1, R13.2, R13.3, R13.4,
//  R13.5, R13.6
//

import Foundation
import CoreGraphics

/// Pure namespace for aspect-ratio math. The enum is uninhabited.
public enum Geometry {

    /// Returns the centered rectangle inscribed in `container` whose
    /// aspect ratio equals `imageSize.width / imageSize.height` and
    /// whose dimensions are maximized without exceeding `container`.
    ///
    /// For non-degenerate inputs the result is fully contained within
    /// `container`, centered on `container`'s midpoint to within 0.5 pt,
    /// and preserves the input aspect ratio to within 1e-6 (R13.3,
    /// R13.5).
    ///
    /// If any of `imageSize.width`, `imageSize.height`,
    /// `container.size.width`, or `container.size.height` is non-positive
    /// (zero or negative), `CGRect.zero` is returned (R13.6).
    public static func aspectFitRect(imageSize: CGSize, container: CGRect) -> CGRect {
        guard imageSize.width > 0,
              imageSize.height > 0,
              container.size.width > 0,
              container.size.height > 0
        else {
            return .zero
        }

        let scale = min(container.size.width / imageSize.width,
                        container.size.height / imageSize.height)
        let outW = imageSize.width * scale
        let outH = imageSize.height * scale
        let originX = container.midX - outW / 2
        let originY = container.midY - outH / 2
        return CGRect(x: originX, y: originY, width: outW, height: outH)
    }

    /// Returns the centered rectangle that fully covers `container`
    /// while preserving the aspect ratio of `imageSize`.
    ///
    /// For non-degenerate inputs the result fully contains `container`,
    /// is centered on `container`'s midpoint to within 0.5 pt, and
    /// preserves the input aspect ratio to within 1e-6 (R13.4, R13.5).
    ///
    /// If any of `imageSize.width`, `imageSize.height`,
    /// `container.size.width`, or `container.size.height` is non-positive
    /// (zero or negative), `CGRect.zero` is returned (R13.6).
    public static func aspectFillRect(imageSize: CGSize, container: CGRect) -> CGRect {
        guard imageSize.width > 0,
              imageSize.height > 0,
              container.size.width > 0,
              container.size.height > 0
        else {
            return .zero
        }

        let scale = max(container.size.width / imageSize.width,
                        container.size.height / imageSize.height)
        let outW = imageSize.width * scale
        let outH = imageSize.height * scale
        let originX = container.midX - outW / 2
        let originY = container.midY - outH / 2
        return CGRect(x: originX, y: originY, width: outW, height: outH)
    }
}
