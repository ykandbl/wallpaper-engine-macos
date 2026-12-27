//
//  SceneAudioManager.swift
//  Wallpaper Engine for macOS
//
//  Top-level audio manager for scene wallpapers.
//  Mirrors catsout/wallpaper-scene-renderer/src/Audio/SoundManager.cpp
//
//  Lifecycle: created with SceneWallpaperViewModel, streams mounted on
//  scene load, unmounted on scene unload.
//

import AVFoundation
import os.log

/// Top-level audio manager for scene wallpapers.
/// Mirrors catsout/wallpaper-scene-renderer/src/Audio/SoundManager.cpp
@MainActor
public final class SceneAudioManager {

    // MARK: - Public Interface

    /// Master volume [0.0, 1.0]. Multiplied with per-stream volume.
    public var masterVolume: Float = 1.0 {
        didSet { applyVolume() }
    }

    /// Whether audio is muted (driven by PowerControlBindings / playVolume).
    public var isMuted: Bool = false {
        didSet {
            if isMuted { pauseAll() }
            else { resumeAll() }
        }
    }

    /// Number of active streams (for diagnostics).
    public var activeStreamCount: Int { streams.count }

    /// Load and prepare audio streams for the given sound objects.
    /// Called after scene load completes.
    /// Mirrors catsout/wallpaper-scene-renderer/src/Audio/SoundManager.cpp
    /// SoundManager::MountAll — iterates descriptors, reads audio data, creates streams.
    public func loadSoundObjects(
        _ descriptors: [SoundObjectDescriptor],
        contentReader: WEContentReader
    ) {
        stopAll()

        let effectiveDescriptors = Array(descriptors.prefix(Self.maxStreams))
        if descriptors.count > Self.maxStreams {
            logger.warning("[SceneAudio] Sound object count \(descriptors.count) exceeds max \(Self.maxStreams), truncating")
        }

        for descriptor in effectiveDescriptors {
            var audioData: [Data] = []
            for filePath in descriptor.soundFiles {
                if filePath.lowercased().hasSuffix(".ogg") {
                    logger.warning("[SceneAudio] Skipping unsupported .ogg file: \(filePath, privacy: .private)")
                    continue
                }
                do {
                    let data = try contentReader.read(filePath)
                    audioData.append(data)
                } catch {
                    logger.warning("[SceneAudio] Failed to read audio file: \(filePath, privacy: .private) error: \(error.localizedDescription, privacy: .private)")
                }
            }

            guard !audioData.isEmpty else { continue }

            let stream = SceneAudioStream(descriptor: descriptor, audioData: audioData)
            stream.effectiveVolume = effectiveVolume(for: descriptor)
            streams.append(stream)
        }

        // Start playback if not muted
        if !isMuted {
            for stream in streams where !stream.descriptor.startSilent {
                logger.info("[SceneAudioActionDiag] action=autostart objectId=\(stream.descriptor.objectId) name=\(stream.descriptor.objectName ?? "", privacy: .private)")
                stream.play()
            }
        }
        logger.info("[SceneAudioActionDiag] action=mounted streams=\(self.streams.count) startSilent=\(self.streams.filter(\.descriptor.startSilent).count)")
    }

    /// Plays a named sound layer from a scene script (`thisScene.getLayer(...).play()`).
    public func playSound(named name: String) {
        guard !isMuted,
              let stream = streams.first(where: {
                  $0.descriptor.objectName == name
              }) else { return }
        logger.info("[SceneAudioActionDiag] action=scriptPlay objectId=\(stream.descriptor.objectId) name=\(name, privacy: .private)")
        stream.play()
    }

    public func pauseSound(named name: String) {
        streams.first(where: { $0.descriptor.objectName == name })?.pause()
    }

    public func stopSound(named name: String) {
        streams.first(where: { $0.descriptor.objectName == name })?.stop()
    }

    /// Applies live project-property values to user-bound sound volumes.
    public func applyUserPropertyOverrides(
        _ overrides: [String: WESceneSettingValue]
    ) {
        userPropertyOverrides = overrides
        applyVolume()
    }

    /// Stop all streams and release resources.
    /// Mirrors catsout/wallpaper-scene-renderer/src/Audio/SoundManager.cpp
    /// SoundManager::UnMountAll.
    public func stopAll() {
        for stream in streams {
            stream.stop()
        }
        streams.removeAll()
    }

    // MARK: - Private

    private var streams: [SceneAudioStream] = []
    private var userPropertyOverrides: [String: WESceneSettingValue] = [:]
    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "SceneAudio")
    private static let maxStreams = 8

    private func applyVolume() {
        for stream in streams {
            stream.effectiveVolume = effectiveVolume(for: stream.descriptor)
        }
    }

    private func effectiveVolume(for descriptor: SoundObjectDescriptor) -> Float {
        let authoredVolume: Float
        if let name = descriptor.volumeUserPropertyName,
           let value = userPropertyOverrides[name]?.resolvedDoubleValue,
           value.isFinite {
            authoredVolume = Float(value)
        } else {
            authoredVolume = descriptor.volume
        }
        return min(max(masterVolume * authoredVolume, 0), 1)
    }

    private func pauseAll() {
        for stream in streams {
            stream.pause()
        }
    }

    private func resumeAll() {
        for stream in streams {
            stream.resume()
        }
    }
}
