//
//  WECoreAudioTapCaptureBackend.swift
//  Wallpaper Engine for macOS
//
//  System-audio capture backend that uses a private Core Audio process tap.
//  Unlike ScreenCaptureKit, this does not create a display-sharing session.
//

import CoreAudio
import Foundation
import os.log

/// Availability-neutral surface used by the macOS 13-deployable provider.
/// The concrete Core Audio tap implementation is available on macOS 14.2+.
protocol WEAudioCaptureBackend: AnyObject {
    var format: AudioStreamBasicDescription { get }

    func start() throws
    func stop()
}

struct WECoreAudioTapBackendError: LocalizedError {
    let operation: String
    let status: OSStatus

    var errorDescription: String? {
        "\(operation) failed with OSStatus \(status)"
    }
}

/// Captures the unmuted stereo mix of every process, including this app.
///
/// Mirrors Apple's "Capturing system audio with Core Audio taps" sample:
/// a process tap becomes the input of a private HAL aggregate device, and an
/// AudioDevice IOProc receives that input as an AudioBufferList.
@available(macOS 14.2, *)
final class WECoreAudioTapCaptureBackend: WEAudioCaptureBackend, @unchecked Sendable {
    typealias AudioHandler = (
        UnsafePointer<AudioBufferList>,
        AudioStreamBasicDescription
    ) -> Void

    private let logger = Logger(
        subsystem: "org.openwallpaperengine.mac",
        category: "AudioSpectrum"
    )

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var isStarted = false

    private(set) var format = AudioStreamBasicDescription()

    init(
        callbackQueue: DispatchQueue,
        audioHandler: @escaping AudioHandler
    ) throws {
        do {
            try configure(
                callbackQueue: callbackQueue,
                audioHandler: audioHandler
            )
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
    }

    func start() throws {
        guard !isStarted else { return }
        guard aggregateDeviceID != kAudioObjectUnknown,
              let ioProcID else {
            throw WECoreAudioTapBackendError(
                operation: "Start Core Audio tap without configured IOProc",
                status: kAudioHardwareBadObjectError
            )
        }

        // The first start is where macOS requests System Audio Capture access.
        // Do not use kAudioAggregateDeviceTapAutoStartKey: it would wait for a
        // process to emit sound before returning from AudioDeviceStart.
        let status = AudioDeviceStart(aggregateDeviceID, ioProcID)
        guard status == noErr else {
            throw WECoreAudioTapBackendError(
                operation: "AudioDeviceStart",
                status: status
            )
        }
        isStarted = true
    }

    /// Idempotent reverse-order teardown of every successfully-created layer.
    func stop() {
        if isStarted,
           aggregateDeviceID != kAudioObjectUnknown,
           let ioProcID {
            logCleanupFailure(
                operation: "AudioDeviceStop",
                status: AudioDeviceStop(aggregateDeviceID, ioProcID)
            )
        }
        isStarted = false

        if aggregateDeviceID != kAudioObjectUnknown,
           let ioProcID {
            logCleanupFailure(
                operation: "AudioDeviceDestroyIOProcID",
                status: AudioDeviceDestroyIOProcID(
                    aggregateDeviceID,
                    ioProcID
                )
            )
        }
        ioProcID = nil

        if aggregateDeviceID != kAudioObjectUnknown {
            logCleanupFailure(
                operation: "AudioHardwareDestroyAggregateDevice",
                status: AudioHardwareDestroyAggregateDevice(
                    aggregateDeviceID
                )
            )
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != kAudioObjectUnknown {
            logCleanupFailure(
                operation: "AudioHardwareDestroyProcessTap",
                status: AudioHardwareDestroyProcessTap(tapID)
            )
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func configure(
        callbackQueue: DispatchQueue,
        audioHandler: @escaping AudioHandler
    ) throws {
        // CoreAudio/CATapDescription.h: global stereo tap excluding an empty
        // process list means every process is included. `.unmuted` preserves
        // normal speaker playback while the tap observes the same samples.
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: []
        )
        description.name = "Wallpaper Engine for macOS · Audio Visualizer"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(
            description,
            &newTapID
        )
        guard status == noErr else {
            throw WECoreAudioTapBackendError(
                operation: "AudioHardwareCreateProcessTap",
                status: status
            )
        }
        tapID = newTapID
        format = try Self.readTapFormat(tapID: tapID)

        // CoreAudio/AudioHardware.h kAudioAggregateDeviceTapListKey expects
        // an array of sub-tap dictionaries at creation time. A unique UID is
        // required because aggregate destruction completes asynchronously and
        // pause/resume may create the next generation immediately.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey:
                "Wallpaper Engine for macOS · Audio Tap",
            kAudioAggregateDeviceUIDKey:
                "org.openwallpaperengine.mac.audio-tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString]
            ]
        ]

        var newAggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &newAggregateDeviceID
        )
        guard status == noErr else {
            throw WECoreAudioTapBackendError(
                operation: "AudioHardwareCreateAggregateDevice",
                status: status
            )
        }
        aggregateDeviceID = newAggregateDeviceID

        // AudioHardware.h specifies synchronous dispatch onto this queue. The
        // AudioBufferList is therefore valid for the entire handler call and
        // is never retained past the IOProc callback.
        let callbackFormat = format
        let ioBlock: AudioDeviceIOBlock = {
            _, inputData, _, _, _ in
            audioHandler(inputData, callbackFormat)
        }

        var newIOProcID: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(
            &newIOProcID,
            aggregateDeviceID,
            callbackQueue,
            ioBlock
        )
        guard status == noErr, let newIOProcID else {
            throw WECoreAudioTapBackendError(
                operation: "AudioDeviceCreateIOProcIDWithBlock",
                status: status == noErr
                    ? kAudioHardwareUnspecifiedError
                    : status
            )
        }
        ioProcID = newIOProcID
    }

    private static func readTapFormat(
        tapID: AudioObjectID
    ) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(
            tapID,
            &address,
            0,
            nil,
            &size,
            &format
        )
        guard status == noErr else {
            throw WECoreAudioTapBackendError(
                operation: "Read kAudioTapPropertyFormat",
                status: status
            )
        }
        return format
    }

    private func logCleanupFailure(operation: String, status: OSStatus) {
        guard status != noErr else { return }
        logger.warning(
            "[AudioVisDiag] \(operation, privacy: .public) failed during cleanup: OSStatus=\(status)"
        )
    }
}
