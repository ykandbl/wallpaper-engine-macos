//
//  SceneAudioStream.swift
//  Wallpaper Engine for macOS
//
//  Manages playback of a single sound object's audio files.
//  Sequential multi-file playback: when one file finishes, advances
//  to next, loops back to first (when playbackMode == .loop).
//
//  Mirrors catsout/wallpaper-scene-renderer/src/WPSoundParser.cpp
//  (WPSoundStream — sequential file playback with LoopIndex()).
//

import AVFoundation
import os.log

/// Manages playback of a single sound object's audio files.
/// Mirrors catsout/wallpaper-scene-renderer/src/WPSoundParser.cpp (WPSoundStream)
final class SceneAudioStream: NSObject, AVAudioPlayerDelegate {

    let descriptor: SoundObjectDescriptor
    private var player: AVAudioPlayer?
    private(set) var currentFileIndex: Int = 0
    private let audioDataCache: [Data]
    private let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "SceneAudio")
    private var isPaused: Bool = false

    private(set) var isPlaying: Bool = false

    var effectiveVolume: Float = 1.0 {
        didSet { player?.volume = effectiveVolume }
    }

    init(descriptor: SoundObjectDescriptor, audioData: [Data]) {
        self.descriptor = descriptor
        self.audioDataCache = audioData
        super.init()
    }

    func play() {
        guard !audioDataCache.isEmpty else { return }
        player?.stop()
        if descriptor.playbackMode == .random {
            currentFileIndex = Int.random(in: audioDataCache.indices)
        } else {
            currentFileIndex = 0
        }
        isPaused = false
        isPlaying = true
        startPlayback(at: currentFileIndex)
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        isPaused = true
        player?.pause()
    }

    func resume() {
        guard isPaused, player != nil else { return }
        isPaused = false
        isPlaying = true
        player?.play()
    }

    func stop() {
        isPlaying = false
        isPaused = false
        player?.stop()
        player = nil
        currentFileIndex = 0
    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard isPlaying else { return }
        // Advance to next file in the playlist.
        // Mirrors catsout/wallpaper-scene-renderer/src/WPSoundParser.cpp
        // WPSoundStream::Switch() — LoopIndex increments sequentially.
        switch descriptor.playbackMode {
        case .loop:
            currentFileIndex = (currentFileIndex + 1) % audioDataCache.count
            startPlayback(at: currentFileIndex)
        case .random:
            currentFileIndex = Int.random(in: audioDataCache.indices)
            startPlayback(at: currentFileIndex)
        case .single:
            isPlaying = false
            self.player = nil
        }
    }

    // MARK: - Private

    private func startPlayback(at index: Int) {
        guard index < audioDataCache.count else { return }
        do {
            let newPlayer = try AVAudioPlayer(data: audioDataCache[index])
            newPlayer.delegate = self
            newPlayer.volume = effectiveVolume
            // If single file + loop mode, use AVAudioPlayer's built-in loop
            if audioDataCache.count == 1 && descriptor.playbackMode == .loop {
                newPlayer.numberOfLoops = -1  // infinite loop
            }
            newPlayer.play()
            self.player = newPlayer
        } catch {
            isPlaying = false
            logger.warning("[SceneAudio] Failed to create player for file index \(index): \(error.localizedDescription, privacy: .private)")
        }
    }
}
