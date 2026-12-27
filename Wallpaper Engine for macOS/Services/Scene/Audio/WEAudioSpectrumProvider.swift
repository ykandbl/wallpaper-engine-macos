//
//  WEAudioSpectrumProvider.swift
//  Wallpaper Engine for macOS
//
//  Captures system audio via a Core Audio process tap and produces FFT spectrum data
//  for shader uniforms. Lifecycle: created when audio wallpaper loads,
//  destroyed on unload.
//
//  Thread model:
//  - Core Audio dispatches its IOProc synchronously onto processingQueue
//  - FFT + smoothing runs on a dedicated serial queue (processingQueue)
//  - Render thread reads via currentSpectrum() (lock-protected, < 1μs)
//
//  Mirrors: Almamu/linux-wallpaperengine/src/WallpaperEngine/Audio/Drivers/Recorders/PulseAudioPlaybackRecorder.cpp
//
//  Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2, 2.3, 2.4, 2.5, 3.5, 6.1, 6.2, 6.3, 7.1, 7.2, 7.3, 7.4, 7.5, 8.1, 8.2, 8.3, 8.4
//

import Foundation
import CoreAudio
import Accelerate
import os.log
import QuartzCore

private struct WEAudioInputCalibrationState: Sendable {
    var volumePercent: Int
    var gain: Float

    init(volumePercent: Int) {
        let clamped = WEAudioSpectrumCalibration.clampedInputVolumePercent(
            volumePercent
        )
        self.volumePercent = clamped
        self.gain = WEAudioSpectrumCalibration.inputGain(
            forVolumePercent: clamped
        )
    }
}

/// Captures system audio and produces FFT spectrum data for shader uniforms.
///
/// Thread safety: background processing queue writes back buffer, then swaps
/// under OSAllocatedUnfairLock. Render thread reads front buffer under same
/// lock (< 1μs hold time — struct copy only).
public final class WEAudioSpectrumProvider: NSObject, @unchecked Sendable {

    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "AudioSpectrum")
    private let processingQueue = DispatchQueue(label: "com.openWE.audioSpectrum", qos: .userInteractive)
    private let inputCalibrationLock: OSAllocatedUnfairLock<WEAudioInputCalibrationState>

    // HAL can block while Core Audio negotiates a device or asks for
    // permission. Never run that work on the main or audio callback queue.
    private static let deviceQueue = DispatchQueue(
        label: "com.openWE.audioDevice", qos: .userInitiated
    )

    private static func retire(_ backend: WEAudioCaptureBackend?) {
        guard let backend else { return }
        deviceQueue.async { backend.stop() }
    }

    @available(macOS 14.2, *)
    private func openTap(generation: UInt64) async throws -> WECoreAudioTapCaptureBackend {
        let gate = activeCaptureGenerationLock
        let callbacks = processingQueue
        return try await withCheckedThrowingContinuation { continuation in
            Self.deviceQueue.async { [weak self] in
                do {
                    guard gate.withLock({ $0 == generation }) else {
                        throw CancellationError()
                    }
                    let backend = try WECoreAudioTapCaptureBackend(
                        callbackQueue: callbacks
                    ) { [weak self] bufferList, format in
                        self?.processAudioBufferList(
                            bufferList, format: format, generation: generation
                        )
                    }
                    guard gate.withLock({ $0 == generation }) else {
                        backend.stop()
                        throw CancellationError()
                    }
                    do {
                        try backend.start()
                    } catch {
                        backend.stop()
                        throw error
                    }
                    continuation.resume(returning: backend)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // System audio capture (Core Audio process tap on macOS 14.2+)
    private var captureBackend: WEAudioCaptureBackend?

    // FFT state (accessed only on processingQueue)
    private let bufferSize = 1024
    private var sampleRing = [Float](repeating: 0, count: 1024)
    private var ringWriteIndex = 0
    private let fftWorkspace = WEAudioSpectrumFFTWorkspace()
    private let disableReusableFFTWorkspace = ProcessInfo.processInfo.arguments.contains(
        "-disableReusableAudioFFTWorkspace"
    )

    // Smoothed spectrum (written on processingQueue)
    private var smoothed64 = [Float](repeating: 0, count: 64)
    private var smoothed32 = [Float](repeating: 0, count: 32)
    private var smoothed16 = [Float](repeating: 0, count: 16)

    // Thread-safe front buffer (read by render thread)
    private let bufferLock = OSAllocatedUnfairLock(initialState: WEAudioSpectrumData.zero)

    // State
    private var lifecycle = WEAudioCaptureLifecycle()
    private var isCapturing = false
    private var isDegraded = false
    var onAvailabilityChange: ((SceneDiagnostics.Code?) -> Void)?
    private var isPaused = false
    private var didLogFirstNonZero = false
    private var didLogUnsupportedPCM = false
    private var didLogPCMExtractionFailure = false
    private let mockCaptureLock = OSAllocatedUnfairLock(initialState: false)
    private let activeCaptureGenerationLock = OSAllocatedUnfairLock<UInt64?>(
        initialState: nil
    )

    public init(inputVolumePercent: Int) {
        self.inputCalibrationLock = OSAllocatedUnfairLock(
            initialState: WEAudioInputCalibrationState(
                volumePercent: inputVolumePercent
            )
        )
        super.init()
    }

    // MARK: - Public Interface

    /// Read current spectrum data (thread-safe, < 1μs).
    /// Returns .zero until the capture backend has produced data.
    public func currentSpectrum() -> WEAudioSpectrumData {
        if Self.useMockSpectrum, mockCaptureLock.withLock({ $0 }) {
            return generateMockSpectrum()
        }
        return bufferLock.withLock { $0 }
    }

    /// Update the global recording-volume calibration without rebuilding the
    /// capture stream. The audio queue snapshots one gain per FFT block, so a
    /// settings change cannot mix two gains within one spectrum calculation.
    public func setInputVolumePercent(_ rawValue: Int) {
        inputCalibrationLock.withLock {
            $0 = WEAudioInputCalibrationState(volumePercent: rawValue)
        }
    }

    /// When true, generates fake pulsing spectrum data for testing shader integration
    /// without System Audio Capture permission. Set via launch arg `-audioMockSpectrum`.
    public static var useMockSpectrum: Bool = ProcessInfo.processInfo.arguments.contains(
        "-audioMockSpectrum"
    )

    /// Generate a time-varying mock spectrum that simulates music.
    private func generateMockSpectrum() -> WEAudioSpectrumData {
        let time = CACurrentMediaTime()
        var audio64 = [Float](repeating: 0, count: 64)
        var audio32 = [Float](repeating: 0, count: 32)
        var audio16 = [Float](repeating: 0, count: 16)

        // Simulate gentle music — low amplitude so bars are visible but not overwhelming
        let beat = Float(0.3 + 0.2 * sin(time * 2.0 * .pi * 1.5))

        for i in 0..<64 {
            let freq = Float(i) / 63.0
            let base = max(0, 0.6 - freq * 0.8) * beat
            audio64[i] = min(0.5, max(0.0, base))
        }
        for i in 0..<32 { audio32[i] = audio64[i * 2] }
        for i in 0..<16 { audio16[i] = audio64[i * 4] }

        return WEAudioSpectrumData(audio16: audio16, audio32: audio32, audio64: audio64)
    }

    /// Start audio capture. Call from main thread.
    @MainActor
    public func start() async {
        guard let generation = lifecycle.requestStart() else { return }
        isPaused = false

        await startCapture(generation: generation)
    }

    /// Create and start the capture backend for one reserved lifecycle
    /// generation. Every suspension point is followed by a generation check;
    /// a stale local stream is stopped before returning and is never published
    /// to the provider's active properties.
    @MainActor
    private func startCapture(generation: UInt64) async {
        guard lifecycle.acceptsCaptureResult(generation: generation) else { return }

        // Mock mode: skip Core Audio capture entirely (no permission dialog).
        // Mock spectrum is generated on-demand in currentSpectrum().
        if Self.useMockSpectrum {
            mockCaptureLock.withLock { $0 = true }
            isDegraded = false
            isCapturing = true
            logger.info("[AudioVisDiag] Mock spectrum mode active — skipping Core Audio tap")
            return
        }

        // Core Audio process taps are the first Apple API that can capture
        // system output without creating a screen-sharing session. Do not
        // silently fall back to ScreenCaptureKit on older systems.
        guard #available(macOS 14.2, *) else {
            isDegraded = true
            onAvailabilityChange?(.audioUnsupported)
            logger.info("[AudioVisDiag] macOS < 14.2 — Core Audio taps unavailable; audio visualization is disabled without requesting Screen Recording")
            return
        }

        guard !Task.isCancelled else { return }
        // HAL may deliver a buffer synchronously from AudioDeviceStart.
        activeCaptureGenerationLock.withLock { $0 = generation }
        do {
            let backend = try await openTap(generation: generation)
            guard lifecycle.acceptsCaptureResult(generation: generation),
                  !Task.isCancelled else {
                activeCaptureGenerationLock.withLock {
                    if $0 == generation { $0 = nil }
                }
                Self.retire(backend)
                return
            }

            self.captureBackend = backend
            self.isCapturing = true
            self.isDegraded = false

            let inputVolumePercent = inputCalibrationLock.withLock {
                $0.volumePercent
            }
            onAvailabilityChange?(nil)
            logger.info("[AudioVisDiag] Audio capture started: backend=CoreAudioTap sampleRate=\(backend.format.mSampleRate) bufferSize=1024 channelCount=\(backend.format.mChannelsPerFrame) excludesSelf=false inputVolumePercent=\(inputVolumePercent)")

        } catch {
            activeCaptureGenerationLock.withLock {
                if $0 == generation { $0 = nil }
            }
            guard lifecycle.acceptsCaptureResult(generation: generation),
                  !Task.isCancelled else { return }
            isDegraded = true
            onAvailabilityChange?(.audioCapture)
            logger.warning("[AudioVisDiag] Audio capture failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Stop capture and release resources.
    @MainActor
    public func stop() {
        lifecycle.requestStop()
        let activeBackend = captureBackend
        captureBackend = nil
        isCapturing = false
        isPaused = false
        isDegraded = false
        mockCaptureLock.withLock { $0 = false }
        activeCaptureGenerationLock.withLock { $0 = nil }

        Self.retire(activeBackend)

        // Clear spectrum
        bufferLock.withLock { $0 = .zero }
        resetProcessingState()

        logger.info("[AudioVisDiag] Audio capture stopped")
    }

    /// Pause capture (app background / renderer pause). Resume creates a fresh
    /// private tap generation, and the old generation is invalidated before
    /// its HAL resources are torn down.
    @MainActor
    public func pause() {
        lifecycle.requestPause()
        let activeBackend = captureBackend
        captureBackend = nil
        isCapturing = false
        isPaused = true
        isDegraded = false
        mockCaptureLock.withLock { $0 = false }
        activeCaptureGenerationLock.withLock { $0 = nil }
        bufferLock.withLock { $0 = .zero }
        resetProcessingState()

        Self.retire(activeBackend)
        logger.info("[AudioVisDiag] Audio capture paused")
    }

    /// Resume capture with a fresh stream generation.
    @MainActor
    public func resume() async {
        guard let generation = lifecycle.requestResume() else { return }
        isPaused = false
        isDegraded = false
        await startCapture(generation: generation)

        if lifecycle.acceptsCaptureResult(generation: generation), isCapturing {
            logger.info("[AudioVisDiag] Audio capture resumed")
        }
    }

    /// Serialize reset behind already-enqueued callbacks from the retired
    /// backend. New taps use a new generation, so their callbacks cannot be
    /// confused with work ahead of this reset on the processing queue.
    private func resetProcessingState() {
        processingQueue.async { [self] in
            sampleRing = [Float](repeating: 0, count: bufferSize)
            smoothed64 = [Float](repeating: 0, count: 64)
            smoothed32 = [Float](repeating: 0, count: 32)
            smoothed16 = [Float](repeating: 0, count: 16)
            ringWriteIndex = 0
            bufferLock.withLock { $0 = .zero }
        }
    }

    // MARK: - Internal: Process audio samples

    /// Called from the Core Audio IOProc synchronously on processingQueue.
    fileprivate func processAudioBufferList(
        _ audioBufferList: UnsafePointer<AudioBufferList>,
        format asbd: AudioStreamBasicDescription,
        generation: UInt64
    ) {
        guard activeCaptureGenerationLock.withLock({ $0 == generation }) else {
            return
        }
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              let encoding = WEPCMEncoding(
                isFloat: asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                isSignedInteger: asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
                bitsPerChannel: asbd.mBitsPerChannel
              ) else {
            if !didLogUnsupportedPCM {
                didLogUnsupportedPCM = true
                logger.warning(
                    "[AudioVisDiag] Unsupported PCM format: formatID=\(asbd.mFormatID) flags=\(asbd.mFormatFlags) bits=\(asbd.mBitsPerChannel)"
                )
            }
            return
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: audioBufferList)
        )
        guard !bufferList.isEmpty else { return }

        let isNonInterleaved = asbd.mFormatFlags
            & kAudioFormatFlagIsNonInterleaved != 0
        let streamChannels = max(1, Int(asbd.mChannelsPerFrame))
        let declaredFrameStride = Int(asbd.mBytesPerFrame)

        var frameCount = Int.max
        for buffer in bufferList {
            guard buffer.mData != nil else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let minimumStride = channels * encoding.bytesPerSample
            let frameStride = isNonInterleaved
                ? max(encoding.bytesPerSample, declaredFrameStride)
                : max(minimumStride, declaredFrameStride)
            guard frameStride >= minimumStride else { continue }
            frameCount = min(
                frameCount,
                Int(buffer.mDataByteSize) / frameStride
            )
        }
        guard frameCount != Int.max, frameCount > 0 else {
            if !didLogPCMExtractionFailure {
                didLogPCMExtractionFailure = true
                logger.warning("[AudioVisDiag] PCM buffer extraction failed: no readable Core Audio tap frames")
            }
            return
        }

        for frame in 0..<frameCount {
            var sum: Float = 0
            var channelCount = 0

            for buffer in bufferList {
                guard let data = buffer.mData else { continue }
                let channels = Int(buffer.mNumberChannels)
                guard channels > 0 else { continue }

                let minimumStride = channels * encoding.bytesPerSample
                let frameStride = isNonInterleaved
                    ? max(encoding.bytesPerSample, declaredFrameStride)
                    : max(minimumStride, declaredFrameStride)
                guard frameStride >= minimumStride else { continue }

                // Core Audio tap buffers are packed linear PCM. Interleaved
                // buffers expose all stream channels in one frame; planar
                // buffers normally expose one channel per AudioBuffer.
                let availableChannels = isNonInterleaved
                    ? channels
                    : min(channels, streamChannels)
                for channel in 0..<availableChannels {
                    let offset = frame * frameStride
                        + channel * encoding.bytesPerSample
                    sum += decodeNormalizedPCMSample(
                        from: UnsafeRawPointer(data),
                        byteOffset: offset,
                        encoding: encoding
                    )
                    channelCount += 1
                }
            }

            guard channelCount > 0 else { continue }
            appendMonoSample(
                sum / Float(channelCount),
                generation: generation
            )
        }
    }

    @inline(__always)
    private func appendMonoSample(_ sample: Float, generation: UInt64) {
        sampleRing[ringWriteIndex] = sample
        ringWriteIndex += 1
        if ringWriteIndex >= bufferSize {
            ringWriteIndex = 0
            processFullBuffer(generation: generation)
        }
    }

    /// Process a full 1024-sample buffer: FFT → bands → smooth → swap.
    /// Mirrors: Almamu/linux-wallpaperengine/src/WallpaperEngine/Audio/Drivers/Recorders/PulseAudioPlaybackRecorder.cpp:207-252
    private func processFullBuffer(generation: UInt64) {
        guard activeCaptureGenerationLock.withLock({ $0 == generation }) else {
            return
        }
        // Compute raw spectrum
        let inputGain = inputCalibrationLock.withLock { $0.gain }
        let raw: WEAudioSpectrumData
        if disableReusableFFTWorkspace {
            raw = computeSpectrumBands(
                samples: sampleRing,
                inputGain: inputGain
            )
        } else {
            raw = fftWorkspace.computeSpectrumBands(
                samples: sampleRing,
                inputGain: inputGain
            )
        }

        // Apply movetowards smoothing (factor 0.3, matching ref)
        // Mirrors: linux PulseAudioPlaybackRecorder.cpp:207-215
        let smoothFactor: Float = 0.3
        for i in 0..<64 {
            smoothed64[i] = audioMovetowards(smoothed64[i], raw.audio64[i], smoothFactor)
        }
        for i in 0..<32 {
            smoothed32[i] = audioMovetowards(smoothed32[i], raw.audio32[i], smoothFactor)
        }
        for i in 0..<16 {
            smoothed16[i] = audioMovetowards(smoothed16[i], raw.audio16[i], smoothFactor)
        }

        // Swap to front buffer
        let newData = WEAudioSpectrumData(audio16: smoothed16, audio32: smoothed32, audio64: smoothed64)
        guard activeCaptureGenerationLock.withLock({ $0 == generation }) else {
            return
        }
        bufferLock.withLock { $0 = newData }

        // Diagnostic: log first non-zero spectrum (audio signal detected)
        if !didLogFirstNonZero {
            let hasSignal = smoothed64.contains(where: { $0 > 0.001 })
            if hasSignal {
                didLogFirstNonZero = true
                let peak = smoothed64.max() ?? 0
                logger.info("[AudioVisDiag] First non-zero spectrum detected: peak64=\(peak)")
            }
        }
    }

}
