/// Pure audio spectrum computation functions.
/// SPM-testable — no Metal or platform capture-backend dependencies.

import Foundation
import Accelerate

// MARK: - Capture lifecycle state

/// Pure state machine used by `WEAudioSpectrumProvider` to serialize its
/// asynchronous system-audio capture lifecycle.
///
/// A generation is reserved before an asynchronous capture start. Results
/// from that start are accepted only while the same generation is still the
/// desired `.capturing` state. A later pause, resume, or stop invalidates the
/// old generation, preventing an in-flight start from resurrecting a stream
/// after the wallpaper has already been unloaded.
public enum WEAudioCaptureDesiredState: Equatable, Sendable {
    case idle
    case stopped
    case paused
    case capturing
}
public struct WEAudioCaptureLifecycle: Equatable, Sendable {
    public private(set) var generation: UInt64 = 0
    public private(set) var desiredState: WEAudioCaptureDesiredState = .idle

    public init() {}

    /// Reserve the initial capture generation. `start()` is deliberately a
    /// no-op after a pause: renderer resume must use `requestResume()` so a
    /// queued initial-start task cannot override a newer paused state.
    public mutating func requestStart() -> UInt64? {
        guard desiredState == .idle else { return nil }
        generation &+= 1
        desiredState = .capturing
        return generation
    }

    /// Invalidate any in-flight capture and make pause the desired state.
    /// This also supports a renderer that is already paused before its scene
    /// creates the provider.
    @discardableResult
    public mutating func requestPause() -> UInt64 {
        guard desiredState != .paused,
              desiredState != .stopped else {
            return generation
        }
        generation &+= 1
        desiredState = .paused
        return generation
    }

    /// Reserve a fresh generation for resume. The provider creates a new
    /// capture backend for this generation instead of reusing retired HAL resources.
    public mutating func requestResume() -> UInt64? {
        guard desiredState == .paused else { return nil }
        generation &+= 1
        desiredState = .capturing
        return generation
    }

    /// Invalidate every outstanding operation and make stop terminal until a
    /// new provider is constructed. This terminal state is important when a
    /// renderer unloads the provider before its queued start task begins.
    @discardableResult
    public mutating func requestStop() -> UInt64 {
        guard desiredState != .stopped else { return generation }
        generation &+= 1
        desiredState = .stopped
        return generation
    }

    /// Whether an async start result still belongs to the current desired
    /// capture generation.
    public func acceptsCaptureResult(generation candidate: UInt64) -> Bool {
        desiredState == .capturing && generation == candidate
    }
}

// MARK: - PCM decoding

/// Linear-PCM encodings accepted by the system-audio capture backends.
///
/// Core Audio taps normally deliver native-endian Float32 PCM. The integer
/// variants keep the decoder robust when an output device negotiates another
/// linear PCM layout.
public enum WEPCMEncoding: Equatable, Sendable {
    case float32
    case float64
    case signedInteger8
    case signedInteger16
    case signedInteger24
    case signedInteger32

    public init?(isFloat: Bool, isSignedInteger: Bool, bitsPerChannel: UInt32) {
        if isFloat {
            switch bitsPerChannel {
            case 32: self = .float32
            case 64: self = .float64
            default: return nil
            }
            return
        }

        guard isSignedInteger else { return nil }
        switch bitsPerChannel {
        case 8: self = .signedInteger8
        case 16: self = .signedInteger16
        case 24: self = .signedInteger24
        case 32: self = .signedInteger32
        default: return nil
        }
    }

    public var bytesPerSample: Int {
        switch self {
        case .float32, .signedInteger32: return 4
        case .float64: return 8
        case .signedInteger8: return 1
        case .signedInteger16: return 2
        case .signedInteger24: return 3
        }
    }
}

/// Decode one native/little-endian packed linear-PCM sample and normalize it
/// to `[-1, 1]`. Invalid floating-point values are treated as silence.
///
/// `loadUnaligned` matters here: Core Media is allowed to expose buffers whose
/// channel stride doesn't preserve the natural alignment of every sample
/// (notably packed 24-bit PCM).
@inline(__always)
public func decodeNormalizedPCMSample(
    from baseAddress: UnsafeRawPointer,
    byteOffset: Int,
    encoding: WEPCMEncoding
) -> Float {
    let decoded: Float

    switch encoding {
    case .float32:
        decoded = baseAddress.loadUnaligned(fromByteOffset: byteOffset, as: Float.self)

    case .float64:
        let value = baseAddress.loadUnaligned(fromByteOffset: byteOffset, as: Double.self)
        decoded = Float(value)

    case .signedInteger8:
        let value = baseAddress.loadUnaligned(fromByteOffset: byteOffset, as: Int8.self)
        decoded = Float(value) / 128.0

    case .signedInteger16:
        let raw = baseAddress.loadUnaligned(fromByteOffset: byteOffset, as: Int16.self)
        decoded = Float(Int16(littleEndian: raw)) / 32_768.0

    case .signedInteger24:
        let byte0 = Int32(baseAddress.load(fromByteOffset: byteOffset, as: UInt8.self))
        let byte1 = Int32(baseAddress.load(fromByteOffset: byteOffset + 1, as: UInt8.self))
        let byte2 = Int32(baseAddress.load(fromByteOffset: byteOffset + 2, as: UInt8.self))
        var value = byte0 | (byte1 << 8) | (byte2 << 16)
        if value & 0x0080_0000 != 0 {
            value |= ~0x00FF_FFFF
        }
        decoded = Float(value) / 8_388_608.0

    case .signedInteger32:
        let raw = baseAddress.loadUnaligned(fromByteOffset: byteOffset, as: Int32.self)
        decoded = Float(Int32(littleEndian: raw)) / 2_147_483_648.0
    }

    guard decoded.isFinite else { return 0 }
    return min(1, max(-1, decoded))
}

// MARK: - movetowards

/// Linearly move `current` toward `target` by at most `maxDelta`.
/// Mirrors: Almamu/linux-wallpaperengine/src/WallpaperEngine/Audio/Drivers/Recorders/PulseAudioPlaybackRecorder.cpp:7-14
@inline(__always)
public func audioMovetowards(_ current: Float, _ target: Float, _ maxDelta: Float) -> Float {
    if abs(target - current) <= maxDelta {
        return target
    }
    return current + (target > current ? 1.0 : -1.0) * maxDelta
}

// MARK: - Input-volume calibration

/// Global audio-recording-volume calibration inferred from Wallpaper Engine's
/// documented default and percentage-multiplier controls.
///
/// The Windows application is closed source, but its official UI exposes a
/// default of 50 and describes 200 as a 200% boost. The corresponding linear
/// `percent / 100` mapping is therefore the strongest available compatibility
/// inference, not a claim about unpublished Windows code. Keeping the
/// conversion here makes the capture backend independent from settings
/// persistence and, importantly, applies gain before the logarithmic transfer
/// curve instead of scaling an already-clamped shader value.
public enum WEAudioSpectrumCalibration {
    public static let minimumInputVolumePercent = 0
    public static let defaultInputVolumePercent = 50
    public static let maximumInputVolumePercent = 200

    @inline(__always)
    public static func clampedInputVolumePercent(_ rawValue: Int) -> Int {
        min(
            maximumInputVolumePercent,
            max(minimumInputVolumePercent, rawValue)
        )
    }

    @inline(__always)
    public static func inputGain(forVolumePercent rawValue: Int) -> Float {
        Float(clampedInputVolumePercent(rawValue)) / 100.0
    }
}

// MARK: - FFT + Band Computation

/// Derive the lower-resolution arrays from the authored 64-band spectrum.
///
/// Wallpaper Engine's official native `sendAudioData` path copies its 64-band
/// input, then max-pools adjacent values for 32 bands and repeats that process
/// for 16 bands. This preserves a peak anywhere in a coarser band's frequency
/// range instead of reweighting or selecting only the last source value.
func makeSpectrumData(fromAudio64 audio64: [Float]) -> WEAudioSpectrumData {
    precondition(audio64.count == 64, "makeSpectrumData requires exactly 64 bands")

    var audio32 = [Float](repeating: 0, count: 32)
    for band in audio32.indices {
        audio32[band] = max(audio64[band * 2], audio64[band * 2 + 1])
    }

    var audio16 = [Float](repeating: 0, count: 16)
    for band in audio16.indices {
        audio16[band] = max(audio32[band * 2], audio32[band * 2 + 1])
    }

    return WEAudioSpectrumData(audio16: audio16, audio32: audio32, audio64: audio64)
}

/// Mutable FFT setup and scratch storage for one serial audio processing queue.
/// Each provider owns its own workspace, so no lock or cross-scene state is
/// introduced on the real-time capture path.
final class WEAudioSpectrumFFTWorkspace {
    private static let sampleCount = 1024
    private static let complexCount = sampleCount / 2
    private let log2n = vDSP_Length(log2(Float(sampleCount)))

    private var fftSetup: FFTSetup?
    private var realPart = [Float](repeating: 0, count: complexCount)
    private var imagPart = [Float](repeating: 0, count: complexCount)

    init() {
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

    /// Compute 16/32/64-band audio spectrum from 1024 PCM float samples.
    /// The 64-band transfer curve mirrors Wallpaper Engine's official Android
    /// recorder; lower-resolution arrays mirror the official native engine.
    ///
    /// This method is intentionally not thread-safe. Its provider calls it
    /// only from the dedicated serial audio processing queue.
    func computeSpectrumBands(
        samples: [Float],
        inputGain: Float = 1.0
    ) -> WEAudioSpectrumData {
        precondition(
            samples.count == Self.sampleCount,
            "computeSpectrumBands requires exactly 1024 samples"
        )

        // Match the old per-call path's recovery behavior if setup allocation
        // ever fails transiently.
        if fftSetup == nil {
            fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        }
        guard let fftSetup else { return .zero }

        let safeInputGain = inputGain.isFinite ? max(0, inputGain) : 0

        // Convert interleaved real data to split complex.
        samples.withUnsafeBufferPointer { samplesPtr in
            samplesPtr.baseAddress!.withMemoryRebound(
                to: DSPComplex.self,
                capacity: Self.complexCount
            ) { complexPtr in
                realPart.withUnsafeMutableBufferPointer { realBuf in
                    imagPart.withUnsafeMutableBufferPointer { imagBuf in
                        var splitComplex = DSPSplitComplex(
                            realp: realBuf.baseAddress!,
                            imagp: imagBuf.baseAddress!
                        )
                        vDSP_ctoz(
                            complexPtr,
                            2,
                            &splitComplex,
                            1,
                            vDSP_Length(Self.complexCount)
                        )
                    }
                }
            }
        }

        realPart.withUnsafeMutableBufferPointer { realBuf in
            imagPart.withUnsafeMutableBufferPointer { imagBuf in
                var splitComplex = DSPSplitComplex(
                    realp: realBuf.baseAddress!,
                    imagp: imagBuf.baseAddress!
                )
                vDSP_fft_zrip(
                    fftSetup,
                    &splitComplex,
                    1,
                    log2n,
                    FFTDirection(kFFTDirection_Forward)
                )
            }
        }

        var destination64 = [Float](repeating: 0, count: 64)

        for band in destination64.indices {
            let index = band * 2

            // vDSP's forward real FFT is unnormalized and returns values at
            // twice the conventional DFT amplitude. In the packed real-FFT
            // layout imagPart[0] stores the Nyquist-bin real value, not DC's
            // imaginary component, and must not leak into band 0.
            let f1 = realPart[index] * 0.5 * safeInputGain
            let f2 = index == 0 ? 0.0 : imagPart[index] * 0.5 * safeInputGain
            let magnitude = f1 * f1 + f2 * f2

            var logMag: Float = 0.0
            if magnitude > 0.0 {
                logMag = 0.35 * log10(magnitude)
            }

            let weight64 = Float(
                2.0 - exp(
                    Double((1.0 - Float(band) / 63.0) * 1.0 - 0.5)
                )
            )
            destination64[band] = min(
                1.0,
                max(0.0, logMag * weight64)
            )
        }

        return makeSpectrumData(fromAudio64: destination64)
    }
}

/// Stateless compatibility entry point used by isolated callers and tests.
/// The runtime provider retains its own workspace across capture callbacks.
public func computeSpectrumBands(
    samples: [Float],
    inputGain: Float = 1.0
) -> WEAudioSpectrumData {
    WEAudioSpectrumFFTWorkspace().computeSpectrumBands(
        samples: samples,
        inputGain: inputGain
    )
}
