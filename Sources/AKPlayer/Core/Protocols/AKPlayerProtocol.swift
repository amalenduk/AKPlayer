//
//   AKPlayerProtocol.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import Foundation
import GroupActivities

// MARK: - AKPlayerProtocol

/// Protocol defining the main player instance properties, playback metrics, and
/// boundary observation capabilities.
@MainActor
public protocol AKPlayerProtocol: AnyObject, Sendable, AKPlayerActionsProtocol,
    AKPlayerLoopProtocol
{
    // MARK: - Core Properties

    /// The underlying `AVPlayer` instance managing media playback.
    var player: AVPlayer { get }

    /// The current playback state of the player (e.g., idle, playing, paused,
    /// stopped, failed).
    var state: AKPlayerState { get }

    /// The default playback rate used when initiating or resuming normal
    /// playback.
    var defaultRate: AKPlaybackRate { get set }

    /// The active playback rate speed multiplier (1.0 = normal, 0.0 = paused).
    var rate: AKPlaybackRate { get set }

    /// The currently active playable media item conforming to `AKPlayable`.
    var currentMedia: (any AKPlayable)? { get }

    /// The currently active `AVPlayerItem` loaded in the player queue.
    var currentItem: AVPlayerItem? { get }

    /// The total duration of the currently loaded media item as `CMTime`.
    var currentItemDuration: CMTime { get }

    /// The current playback position in time as `CMTime`.
    var currentTime: CMTime { get }

    /// The remaining playback time duration of the active item, if available.
    var remainingTime: CMTime? { get }

    /// Flag indicating whether media playback starts automatically upon
    /// loading.
    var autoPlay: Bool { get }

    /// Flag indicating whether a seek action is currently in progress.
    var isSeeking: Bool { get }

    /// The most recent seek target requested by the caller.
    var lastRequestedSeekPosition: AKSeekTarget? { get }

    /// The current audio output volume level, ranging from `0.0` (silent) to
    /// `1.0` (maximum).
    var volume: Float { get set }

    /// Flag indicating whether player audio output is muted.
    var isMuted: Bool { get set }

    /// Contains error details if a failure occurs during initialization or
    /// playback.
    var error: AKPlayerError? { get }

    /// Player configuration specifying timing, audio session, and buffering policies.
    var configuration: any AKPlayerConfigurationProtocol { get }

    /// The time-pitch algorithm used for pitch preservation and time stretching during
    /// variable-speed
    /// playback.
    var audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm { get set }

    // MARK: - Audio Processing Properties

    /// The audio volume boost multiplier (software gain) applied to media.
    /// Ranges from `1.0` (100% standard hardware volume) up to `2.0` (200% volume boost).
    var audioBoost: Float { get set }

    /// Indicates whether Smart Speed (auto-skip / accelerate through silence) is enabled.
    var isSmartSpeedEnabled: Bool { get set }

    /// Indicates whether Dialogue Clarity (voice boost & background suppression) is enabled.
    var isDialogueClarityEnabled: Bool { get set }

    /// Graphic equalizer & preamp settings applied during playback.
    var equalizerSettings: AKEqualizerSettings { get set }

    /// Indicates whether Dolby Atmos / Spatial Audio rendering is enabled on loaded items.
    var isSpatialAudioEnabled: Bool { get set }

    /// Indicates whether `AVPlayer` allows external AirPlay video playback
    /// (`allowsExternalPlayback`).
    var allowsExternalPlayback: Bool { get set }

    /// Indicates whether wired HDMI/USB-C outputs advertise multichannel audio support on
    /// iOS/iPadOS/tvOS/visionOS.
    var supportsMultichannelContent: Bool { get set }

    /// The playback rate multiplier applied during detected silent intervals when Smart Speed is
    /// enabled.
    var smartSpeedRate: Float { get set }

    /// Total cumulative time saved (in seconds) by Smart Speed skipping silence during playback.
    var smartSpeedSavedTime: TimeInterval { get }

    /// Real-time FFT frequency spectrum magnitudes across frequency bands, normalized between `0.0`
    /// and `1.0`.
    var spectrumBands: [Float] { get }

    /// An asynchronous sequence of player lifecycle and playback events.
    var events: AsyncStream<AKPlayerEvent> { get }

    // MARK: - SharePlay

    /// Coordinator managing Apple SharePlay (`GroupActivities`) synchronization and sessions.
    var sharePlay: (any AKSharePlayCoordinatorProtocol)? { get }

    // MARK: - Live Stream Properties

    /// Indicates whether the active media is a live broadcast stream.
    var isLive: Bool { get }

    /// Indicates whether playback is currently synced with the live edge (drift <= threshold).
    var isAtLiveEdge: Bool { get }

    // MARK: - Scoped Time Queries

    /// Returns the current playback position in the specified timeline coordinate space.
    /// - Parameter scope: The timeline coordinate space (`.primary` or `.integrated`).
    /// - Returns: The current playback position as `CMTime`.
    func currentTime(in scope: AKSeekScope) -> CMTime

    /// Returns the total duration in the specified timeline coordinate space.
    /// - Parameter scope: The timeline coordinate space (`.primary` or `.integrated`).
    /// - Returns: The total duration as `CMTime`.
    func duration(in scope: AKSeekScope) -> CMTime

    // MARK: - Boundary Time Observers

    /// Registers a boundary time observer to trigger notifications when
    /// playback reaches explicit time markers.
    /// - Parameter times: An array of target `CMTime` markers to observe during
    /// playback.
    func addBoundaryTimeObserver(for times: [CMTime])

    /// Removes the currently registered boundary time observer from the
    /// underlying player instance.
    func removeBoundaryTimeObserver()
}

// MARK: - Audio Processing Methods Extension

public extension AKPlayerProtocol {
    /// Sets the time-pitch algorithm used for pitch preservation.
    func setAudioTimePitchAlgorithm(_ algorithm: AKAudioTimePitchAlgorithm) {
        audioTimePitchAlgorithm = algorithm
    }

    /// Sets the software audio boost multiplier (1.0 ... 2.0).
    func setAudioBoost(_ boost: Float) {
        audioBoost = boost
    }

    /// Sets whether Smart Speed (auto-skip silence) is enabled.
    func setSmartSpeedEnabled(_ isEnabled: Bool) {
        isSmartSpeedEnabled = isEnabled
    }

    /// Sets whether Dialogue Clarity (voice boost & background suppression) is enabled.
    func setDialogueClarityEnabled(_ isEnabled: Bool) {
        isDialogueClarityEnabled = isEnabled
    }

    /// Sets whether Dolby Atmos / Spatial Audio rendering is enabled for current and future items.
    func setSpatialAudioEnabled(_ isEnabled: Bool) {
        isSpatialAudioEnabled = isEnabled
    }

    /// Sets whether `AVPlayer` allows external AirPlay video playback (`allowsExternalPlayback`).
    func setAllowsExternalPlayback(_ isAllowed: Bool) {
        allowsExternalPlayback = isAllowed
    }

    /// Sets whether wired HDMI/USB-C outputs advertise multichannel content support.
    func setSupportsMultichannelContent(_ isSupported: Bool) {
        supportsMultichannelContent = isSupported
    }

    /// Default no-op fallback for audio-session-agnostic protocol conformers.
    var supportsMultichannelContent: Bool {
        get { false }
        set {}
    }

    /// Sets the Smart Speed rate multiplier applied during detected silent intervals.
    func setSmartSpeedRate(_ rate: Float) {
        smartSpeedRate = rate
    }

    /// Graphic equalizer settings applied via `AKAudioTapProcessor`.
    var equalizerSettings: AKEqualizerSettings {
        get { AKEqualizerSettings() }
        set {}
    }

    /// Updates graphic equalizer processing settings on current and future playback items.
    func setEqualizer(_ settings: AKEqualizerSettings) {
        equalizerSettings = settings
    }
}

// MARK: - Scoped Time Queries Extension

public extension AKPlayerProtocol {
    /// Returns the current playback position in the specified timeline coordinate space.
    /// Defaults to returning `currentTime`.
    func currentTime(in _: AKSeekScope) -> CMTime {
        currentTime
    }

    /// Returns the total duration in the specified timeline coordinate space.
    /// Defaults to returning `currentItemDuration`.
    func duration(in _: AKSeekScope) -> CMTime {
        currentItemDuration
    }
}

// MARK: - Playback State Convenience Extension

public extension AKPlayerProtocol {
    /// Indicates whether the player is actively playing media.
    var isPlaying: Bool {
        state.isPlaying
    }

    /// Indicates whether the player is currently paused.
    var isPaused: Bool {
        state.isPaused
    }

    /// Indicates whether the player is currently buffering media content.
    var isBuffering: Bool {
        state.isBuffering
    }

    /// Indicates whether the player is currently loading initial media assets.
    var isLoading: Bool {
        state.isLoading
    }

    /// Indicates whether the player is currently in an idle state.
    var isIdle: Bool {
        state.isIdle
    }

    /// Indicates whether playback has encountered a fatal error.
    var isFailed: Bool {
        state.isFailed
    }
}

// MARK: - SharePlay Actions Extension

public extension AKPlayerProtocol {
    /// Initiates a SharePlay group session for the currently active media (or explicit media item).
    /// - Parameter media: The media item to share. Defaults to `currentMedia`.
    /// - Returns: A boolean indicating whether activation was initiated.
    @discardableResult
    func startSharePlay(for media: (any AKPlayable)? = nil) async throws -> Bool {
        guard let targetMedia = media ?? currentMedia else {
            throw AKPlayerError.noItemToPlay
        }
        guard let coordinator = sharePlay else {
            throw AKPlayerError.sharePlay(reason: .notEligibleForSharePlay)
        }
        return try await coordinator.activate(for: targetMedia)
    }

    /// Prepares the group activity for activation, displaying system SharePlay confirmation if
    /// required.
    /// - Parameter media: The media item to prepare. Defaults to `currentMedia`.
    /// - Returns: The system activation result.
    func prepareSharePlay(for media: (any AKPlayable)? = nil) async
        -> GroupActivityActivationResult?
    {
        guard let targetMedia = media ?? currentMedia else { return nil }
        return await sharePlay?.prepareForActivation(for: targetMedia)
    }

    /// Leaves the active SharePlay session for the local user.
    func leaveSharePlay() {
        sharePlay?.leave()
    }

    /// Terminates the active SharePlay session for all participants in the group.
    func endSharePlay() {
        sharePlay?.end()
    }
}
