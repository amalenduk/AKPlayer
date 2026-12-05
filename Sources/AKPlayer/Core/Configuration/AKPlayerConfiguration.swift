//
//   AKPlayerConfiguration.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import Foundation

// MARK: - AKPlayerConfiguration

/// Default concrete implementation of `AKPlayerConfigurationProtocol` providing
/// customizable playback, buffering, and audio session options.
public struct AKPlayerConfiguration: AKPlayerConfigurationProtocol, Sendable, Equatable, Hashable {
    // MARK: - Playback Observer Configurations

    /// The frequency interval at which periodic time observers trigger updates.
    /// Defaults to `.everyQuarterSecond`.
    public var periodicTimeInterval: AKTimeEventFrequency

    /// The offset multiplier applied when calculating boundary time observer
    /// positions relative to media duration. Defaults to `0.10`.
    public var boundaryTimeObserverMultiplier: Double

    /// The preferred timescale used when calculating time observations.
    /// Defaults to nanosecond precision (`NSEC_PER_SEC`).
    public var preferredTimeScale: CMTimeScale

    // MARK: - Buffer Management Configurations

    /// The maximum duration in seconds the player waits for buffering before
    /// triggering a timeout error. Defaults to `30` seconds.
    public var bufferObservingTimeout: TimeInterval

    /// The polling time interval in seconds used to check current buffer
    /// status. Defaults to `0.5` seconds.
    public var bufferObservingTimeInterval: TimeInterval

    // MARK: - Audio Session Configurations

    /// The configuration parameters applied to the system audio session
    /// service.
    public var audioSession: AKAudioSessionConfiguration

    // MARK: - Audio Processing Configurations

    /// The time-pitch algorithm used for pitch preservation and time stretching during
    /// variable-speed
    /// playback. Defaults to `.spectral`.
    public var audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm

    /// Indicates whether real-time audio tap processing is enabled for audio boost,
    /// Smart Speed silence skipping, and frequency spectrum visualization.
    /// Defaults to `true`.
    public var isAudioTapEnabled: Bool

    /// The audio volume boost multiplier (software gain) applied to quiet media.
    /// Ranges from `1.0` (100% standard hardware volume) up to `2.0` (200% volume boost).
    /// Defaults to `1.0`.
    public var audioBoost: Float

    /// Indicates whether Smart Speed (auto-skip / accelerate through silence) is enabled.
    /// Defaults to `false`.
    public var isSmartSpeedEnabled: Bool

    /// Indicates whether Dialogue Clarity (voice boost & background suppression) is enabled.
    /// Defaults to `false`.
    public var isDialogueClarityEnabled: Bool

    /// Indicates whether Dolby Atmos / Spatial Audio rendering is enabled on loaded items.
    /// Defaults to `true`.
    public var isSpatialAudioEnabled: Bool

    /// Indicates whether `AVPlayer` allows external AirPlay video playback
    /// (`allowsExternalPlayback`).
    /// Defaults to `true`.
    public var allowsExternalPlayback: Bool

    /// The playback rate multiplier applied during detected silent intervals when Smart Speed is
    /// enabled.
    /// Defaults to `2.0`.
    public var smartSpeedRate: Float

    /// The root-mean-square (RMS) energy threshold below which audio is classified as silence.
    /// Defaults to `0.01` (~ -40 dBFS).
    public var silenceThresholdRMS: Float

    /// The minimum duration of continuous silence (in seconds) required before Smart Speed rate
    /// acceleration activates.
    /// Defaults to `0.15` seconds.
    public var silenceDurationThreshold: TimeInterval

    // MARK: - Lifecycle Behavior Configurations

    /// Specifies whether playback automatically pauses when the application
    /// resigns active status. Defaults to `false`.
    public var playbackPausesWhenResigningActive: Bool

    /// Specifies whether playback automatically pauses when the application
    /// enters the background. Defaults to `false`.
    public var playbackPausesWhenBackgrounded: Bool

    /// Specifies whether playback automatically resumes when the application
    /// returns to active status. Defaults to `true`.
    public var playbackResumesWhenBecameActive: Bool

    /// Specifies whether playback automatically resumes when the application
    /// enters the foreground. Defaults to `true`.
    public var playbackResumesWhenEnteringForeground: Bool

    /// Specifies whether playback automatically resumes after an audio session
    /// interruption ends. Defaults to `true`.
    public var playbackResumesWhenAudioSessionInterruptionEnded: Bool

    /// Specifies whether playback freezes on the final video frame upon
    /// reaching media end instead of auto-resetting. Defaults to `true`.
    public var playbackFreezesAtEnd: Bool

    // MARK: - System Integration Configurations

    /// Indicates whether Now Playing metadata integration with
    /// `MPNowPlayingInfoCenter` and remote commands is enabled. Defaults to
    /// `true`.
    public var isNowPlayingEnabled: Bool

    /// Indicates whether Apple SharePlay (`GroupActivities`) integration is enabled. Defaults to
    /// `true`.
    public var isSharePlayEnabled: Bool

    /// The configuration parameters applied to Apple SharePlay (`GroupActivities`) coordination.
    public var sharePlay: AKSharePlayConfiguration

    /// The list of player states during which the system idle timer (screen
    /// sleep) is disabled. Defaults to `[.buffering, .playing]`.
    public var idleTimerDisabledForStates: [AKPlayerState]

    // MARK: - Speed Configurations

    /// The default speed multiplier used when fast-forwarding playback.
    /// Defaults to `.superfast`.
    public var fastForwardRate: AKPlaybackRate

    /// The default speed multiplier used when rewinding playback. Defaults to
    /// `.slowest`.
    public var rewindRate: AKPlaybackRate

    // MARK: - Network & Stall Resilience Configurations

    /// The maximum number of consecutive buffer stall retry attempts before declaring failure.
    /// Defaults to `4`.
    public var maxBufferRetryCount: Int

    /// The initial base backoff cooldown in seconds when waiting for network reconnection.
    /// Defaults to `1.0` seconds.
    public var waitingForNetworkBaseCooldown: TimeInterval

    /// The exponential multiplier applied to retry delay intervals during repeated network recovery
    /// cycles.
    /// Defaults to `1.8`.
    public var backoffMultiplier: Double

    /// The maximum ceiling in seconds for exponential backoff network delay.
    /// Defaults to `20.0` seconds.
    public var maxWaitingForNetworkCooldown: TimeInterval

    /// The consecutive threshold count of stalled buffer observation ticks required to trigger a
    /// stall state transition.
    /// Defaults to `12` (12 ticks * 0.5s = 6.0 seconds).
    public var bufferStallTickLimit: Int

    // MARK: - Live Stream Configurations

    /// Controls whether AVPlayer automatically preserves time offset from live edge. Defaults to
    /// `true`.
    public var automaticallyPreservesTimeOffsetFromLive: Bool

    // MARK: - Static Default Instance

    /// A shared default configuration instance initialized with standard preset settings.
    public static let `default` = AKPlayerConfiguration()

    // MARK: - Initialization

    /// Creates a new player configuration instance with optional custom parameters.
    /// - Parameters:
    ///   - periodicTimeInterval: The frequency interval at which periodic time observers trigger
    /// updates.
    ///   - boundaryTimeObserverMultiplier: The offset multiplier applied when calculating boundary
    /// time observer positions.
    ///   - preferredTimeScale: The preferred timescale used when calculating time observations.
    ///   - bufferObservingTimeout: The maximum duration in seconds the player waits for buffering
    /// before timing out.
    ///   - bufferObservingTimeInterval: The polling interval in seconds used to check buffer
    /// progress.
    ///   - audioSession: The configuration parameters applied to the audio session service.
    ///   - audioTimePitchAlgorithm: The time-pitch algorithm used for pitch preservation during
    /// variable-speed playback.
    ///   - playbackPausesWhenResigningActive: Whether playback pauses when application resigns
    /// active status.
    ///   - playbackPausesWhenBackgrounded: Whether playback pauses when application enters
    /// background.
    ///   - playbackResumesWhenBecameActive: Whether playback resumes when application becomes
    /// active.
    ///   - playbackResumesWhenEnteringForeground: Whether playback resumes when application enters
    /// foreground.
    ///   - playbackResumesWhenAudioSessionInterruptionEnded: Whether playback resumes after audio
    /// interruption ends.
    ///   - playbackFreezesAtEnd: Whether playback freezes on the final frame upon completion.
    ///   - isNowPlayingEnabled: Whether Now Playing system integration is enabled.
    ///   - isSharePlayEnabled: Whether Apple SharePlay (GroupActivities) support is enabled.
    ///   - sharePlay: SharePlay configuration options and policies.
    ///   - idleTimerDisabledForStates: The list of player states during which screen sleep is
    /// disabled.
    ///   - fastForwardRate: The default speed multiplier used when fast-forwarding.
    ///   - rewindRate: The default speed multiplier used when rewinding.
    ///   - maxBufferRetryCount: The maximum number of buffer stall retries before failing.
    ///   - waitingForNetworkBaseCooldown: The initial base backoff cooldown in seconds when waiting
    /// for network.
    ///   - backoffMultiplier: The exponential multiplier applied to retry delay intervals.
    ///   - maxWaitingForNetworkCooldown: The maximum ceiling in seconds for exponential backoff
    /// network delay.
    ///   - bufferStallTickLimit: The consecutive threshold count of stalled buffer ticks before
    /// transitioning state.
    ///   - automaticallyPreservesTimeOffsetFromLive: Whether AVPlayer automatically preserves time
    /// offset from live edge.
    public init(
        periodicTimeInterval: AKTimeEventFrequency = .everyQuarterSecond,
        boundaryTimeObserverMultiplier: Double = 0.10,
        preferredTimeScale: CMTimeScale = .init(NSEC_PER_SEC),
        bufferObservingTimeout: TimeInterval = 30,
        bufferObservingTimeInterval: TimeInterval = 0.5,
        audioSession: AKAudioSessionConfiguration = .init(),
        audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm = .spectral,
        isAudioTapEnabled: Bool = true,
        audioBoost: Float = 1.0,
        isSmartSpeedEnabled: Bool = false,
        isDialogueClarityEnabled: Bool = false,
        isSpatialAudioEnabled: Bool = true,
        allowsExternalPlayback: Bool = true,
        smartSpeedRate: Float = 2.0,
        silenceThresholdRMS: Float = 0.01,
        silenceDurationThreshold: TimeInterval = 0.15,
        playbackPausesWhenResigningActive: Bool = false,
        playbackPausesWhenBackgrounded: Bool = false,
        playbackResumesWhenBecameActive: Bool = true,
        playbackResumesWhenEnteringForeground: Bool = true,
        playbackResumesWhenAudioSessionInterruptionEnded: Bool = true,
        playbackFreezesAtEnd: Bool = true,
        isNowPlayingEnabled: Bool = true,
        isSharePlayEnabled: Bool = true,
        sharePlay: AKSharePlayConfiguration = .default,
        idleTimerDisabledForStates: [AKPlayerState] = [.buffering, .playing],
        fastForwardRate: AKPlaybackRate = .superfast,
        rewindRate: AKPlaybackRate = .slowest,
        maxBufferRetryCount: Int = 4,
        waitingForNetworkBaseCooldown: TimeInterval = 1.0,
        backoffMultiplier: Double = 1.8,
        maxWaitingForNetworkCooldown: TimeInterval = 20.0,
        bufferStallTickLimit: Int = 12,
        automaticallyPreservesTimeOffsetFromLive: Bool = true
    ) {
        self.periodicTimeInterval = periodicTimeInterval
        self.boundaryTimeObserverMultiplier = boundaryTimeObserverMultiplier
        self.preferredTimeScale = preferredTimeScale
        self.bufferObservingTimeout = bufferObservingTimeout
        self.bufferObservingTimeInterval = bufferObservingTimeInterval
        self.audioSession = audioSession
        self.audioTimePitchAlgorithm = audioTimePitchAlgorithm
        self.isAudioTapEnabled = isAudioTapEnabled
        self.audioBoost = audioBoost
        self.isSmartSpeedEnabled = isSmartSpeedEnabled
        self.isDialogueClarityEnabled = isDialogueClarityEnabled
        self.isSpatialAudioEnabled = isSpatialAudioEnabled
        self.allowsExternalPlayback = allowsExternalPlayback
        self.smartSpeedRate = smartSpeedRate
        self.silenceThresholdRMS = silenceThresholdRMS
        self.silenceDurationThreshold = silenceDurationThreshold
        self.playbackPausesWhenResigningActive = playbackPausesWhenResigningActive
        self.playbackPausesWhenBackgrounded = playbackPausesWhenBackgrounded
        self.playbackResumesWhenBecameActive = playbackResumesWhenBecameActive
        self.playbackResumesWhenEnteringForeground = playbackResumesWhenEnteringForeground
        self
            .playbackResumesWhenAudioSessionInterruptionEnded =
            playbackResumesWhenAudioSessionInterruptionEnded
        self.playbackFreezesAtEnd = playbackFreezesAtEnd
        self.isNowPlayingEnabled = isNowPlayingEnabled
        self.isSharePlayEnabled = isSharePlayEnabled
        self.sharePlay = sharePlay
        self.idleTimerDisabledForStates = idleTimerDisabledForStates
        self.fastForwardRate = fastForwardRate
        self.rewindRate = rewindRate
        self.maxBufferRetryCount = maxBufferRetryCount
        self.waitingForNetworkBaseCooldown = waitingForNetworkBaseCooldown
        self.backoffMultiplier = backoffMultiplier
        self.maxWaitingForNetworkCooldown = maxWaitingForNetworkCooldown
        self.bufferStallTickLimit = bufferStallTickLimit
        self.automaticallyPreservesTimeOffsetFromLive = automaticallyPreservesTimeOffsetFromLive
    }
}
