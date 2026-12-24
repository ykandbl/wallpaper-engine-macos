//
//  SoundObjectDescriptor.swift
//  Wallpaper Engine for macOS
//
//  Lightweight value type carrying parsed sound object metadata.
//  Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPSoundObject.h
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//

import Foundation

/// Lightweight value type carrying parsed sound object metadata.
/// Mirrors catsout/wallpaper-scene-renderer/src/wpscene/WPSoundObject.h
public struct SoundObjectDescriptor: Equatable, Sendable {
    public let objectId: Int
    public let objectName: String?
    public let soundFiles: [String]
    public let playbackMode: PlaybackMode
    public let volume: Float  // [0.0, 1.0]
    public let volumeUserPropertyName: String?
    public let startSilent: Bool

    public enum PlaybackMode: String, Equatable, Sendable {
        case loop = "loop"
        case random = "random"
        case single = "single"
    }

    /// Constructs from a WESceneObject that has a non-nil, non-empty sound array.
    /// Returns nil if the object has no sound files.
    /// Mirrors catsout/wallpaper-scene-renderer/src/WPSoundParser.cpp:20-35
    public init?(from object: WESceneObject) {
        guard let sounds = object.sound, !sounds.isEmpty else { return nil }
        self.objectId = object.id
        self.objectName = object.name
        self.soundFiles = sounds
        self.playbackMode = PlaybackMode(rawValue: object.playbackmode ?? "loop") ?? .loop
        self.volume = object.soundVolume ?? 1.0
        self.volumeUserPropertyName = object.soundVolumeUserPropertyName
        self.startSilent = object.startSilent
    }

    /// Direct initializer for testing.
    public init(
        objectId: Int,
        objectName: String? = nil,
        soundFiles: [String],
        playbackMode: PlaybackMode = .loop,
        volume: Float = 1.0,
        volumeUserPropertyName: String? = nil,
        startSilent: Bool = false
    ) {
        self.objectId = objectId
        self.objectName = objectName
        self.soundFiles = soundFiles
        self.playbackMode = playbackMode
        self.volume = volume
        self.volumeUserPropertyName = volumeUserPropertyName
        self.startSilent = startSilent
    }
}
