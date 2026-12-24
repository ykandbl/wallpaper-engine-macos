//
//  WESamplerPool.swift
//  Wallpaper Engine for macOS
//
//  Pre-creates the 4 sampler state combinations used by WE shaders
//  (clamp/repeat × linear/nearest). Per-pass rendering looks up the
//  correct sampler from this pool without creating new states.
//
//  Metal-dependent — Xcode target only, not in SPM harness.
//
//  Validates: Requirements 11.5, 11.6
//

import Foundation
import Metal

@MainActor
public final class WESamplerPool {

    // MARK: - Types

    public enum AddressMode: Int, CaseIterable, Sendable {
        case clampToEdge = 0
        case `repeat` = 1
        /// `clampToBorderColor` with `MTLSamplerBorderColor.transparentBlack`
        /// (= (0,0,0,0)). Used to make UV displacement that goes outside
        /// [0,1] return fully transparent instead of clamping to the FBO
        /// edge texel — see `effect-quad-edge-seam-fix` design.md C3.
        ///
        /// Note: kde-wallpaper-plugin-ref does NOT configure CLAMP_TO_BORDER
        /// (its `Vulkan/TextureCache.cpp:38-46 ToVkType` enum only handles
        /// CLAMP_TO_EDGE / REPEAT). kde's seam-free behavior comes from
        /// uploading the full POT-padded texture and using mapRate to keep
        /// quad UV inside the content region. Our CGImage upload path
        /// crops to imageW × imageH, so we cannot use mapRate (would clip
        /// visible content) — clampToBorder + transparentBlack is the
        /// equivalent mechanism for our specific upload path.
        case clampToBorderTransparent = 2
    }

    public enum FilterMode: Int, CaseIterable, Sendable {
        case linear = 0
        case nearest = 1
    }

    // MARK: - Init

    public init(device: MTLDevice) {
        var pool: [Int: MTLSamplerState] = [:]
        for address in AddressMode.allCases {
            for filter in FilterMode.allCases {
                let desc = MTLSamplerDescriptor()
                switch address {
                case .clampToEdge:
                    desc.sAddressMode = .clampToEdge
                    desc.tAddressMode = .clampToEdge
                case .repeat:
                    desc.sAddressMode = .repeat
                    desc.tAddressMode = .repeat
                case .clampToBorderTransparent:
                    desc.sAddressMode = .clampToBorderColor
                    desc.tAddressMode = .clampToBorderColor
                    desc.borderColor = .transparentBlack
                }
                switch filter {
                case .linear:
                    desc.minFilter = .linear
                    desc.magFilter = .linear
                    desc.mipFilter = .linear
                case .nearest:
                    desc.minFilter = .nearest
                    desc.magFilter = .nearest
                    desc.mipFilter = .notMipmapped
                }
                let key = Self.key(address: address, filter: filter)
                pool[key] = device.makeSamplerState(descriptor: desc)
            }
        }
        self.samplers = pool
    }

    // MARK: - Public

    /// Returns the pre-created sampler state for the given combination.
    /// Always returns the same instance for the same parameters (idempotent).
    public func sampler(address: AddressMode, filter: FilterMode) -> MTLSamplerState {
        let key = Self.key(address: address, filter: filter)
        // Force-unwrap safe: all 4 combinations are pre-created in init.
        return samplers[key]!
    }

    /// Convenience: determine address mode from WE texture clampUVs flag.
    public func sampler(clampUVs: Bool, filter: FilterMode = .linear) -> MTLSamplerState {
        let address: AddressMode = clampUVs ? .clampToEdge : .repeat
        return sampler(address: address, filter: filter)
    }

    // MARK: - Private

    private let samplers: [Int: MTLSamplerState]

    private static func key(address: AddressMode, filter: FilterMode) -> Int {
        return address.rawValue * 2 + filter.rawValue
    }
}
