//
//   AKPlayerConfigurationProtocol.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import Foundation

#if os(iOS) || os(tvOS) || os(visionOS) || targetEnvironment(macCatalyst)

    // MARK: - AKAudioSessionConfiguration

    /// Represents audio session parameters used to configure `AVAudioSession`
    /// behavior.
    public struct AKAudioSessionConfiguration: Sendable {
        // MARK: - Properties

        /// The audio session category defining the general audio behavior of the
        /// app. Defaults to `.playback`.
        public var category: AVAudioSession.Category = .playback

        /// The options applied when activating or deactivating the audio session.
        /// Defaults to empty set `[]`.
        public var activeOptions: AVAudioSession.SetActiveOptions = []

        /// The audio session mode clarifying the intended use of the category.
        /// Defaults to `.default`.
        public var mode: AVAudioSession.Mode = .default

        /// Additional options refining the audio session category behavior.
        /// Defaults to empty set `[]`.
        public var categoryOptions: AVAudioSession.CategoryOptions = []

        /// The route sharing policy for AirPlay and multi-route audio routing.
        /// Defaults to `.default`.
        public var routeSharingPolicy: AVAudioSession.RouteSharingPolicy = .default

        /// Whether wired HDMI/USB-C outputs advertise multichannel audio support on iOS/iPadOS.
        /// Defaults to `true`.
        public var supportsMultichannelContent = true

        // MARK: - Initialization

        /// Initializes a new audio session configuration with customizable options.
        /// - Parameters:
        ///   - category: The audio session category. Defaults to `.playback`.
        ///   - activeOptions: Options applied during session activation/deactivation. Defaults to
        /// `[]`.
        ///   - mode: The intended operational audio session mode. Defaults to `.default`.
        ///   - categoryOptions: Options refining audio category behavior. Defaults to `[]`.
        ///   - routeSharingPolicy: Route sharing policy for AirPlay/multi-room audio. Defaults to
        /// `.default`.
        ///   - supportsMultichannelContent: Whether wired multichannel HDMI/USB-C output is
        /// enabled.
        /// Defaults to `true`.
        public init(
            category: AVAudioSession.Category = .playback,
            activeOptions: AVAudioSession.SetActiveOptions = [],
            mode: AVAudioSession.Mode = .default,
            categoryOptions: AVAudioSession.CategoryOptions = [],
            routeSharingPolicy: AVAudioSession.RouteSharingPolicy = .default,
            supportsMultichannelContent: Bool = true
        ) {
            self.category = category
            self.activeOptions = activeOptions
            self.mode = mode
            self.categoryOptions = categoryOptions
            self.routeSharingPolicy = routeSharingPolicy
            self.supportsMultichannelContent = supportsMultichannelContent
        }
    }

    // MARK: - Equatable & Hashable Conformance

    extension AKAudioSessionConfiguration: Equatable {
        /// Returns a boolean value indicating whether two audio session configurations are equal.
        public static func == (
            lhs: AKAudioSessionConfiguration,
            rhs: AKAudioSessionConfiguration
        ) -> Bool {
            lhs.category == rhs.category &&
                lhs.activeOptions.rawValue == rhs.activeOptions.rawValue &&
                lhs.mode == rhs.mode &&
                lhs.categoryOptions.rawValue == rhs.categoryOptions.rawValue &&
                lhs.routeSharingPolicy == rhs.routeSharingPolicy &&
                lhs.supportsMultichannelContent == rhs.supportsMultichannelContent
        }
    }

    extension AKAudioSessionConfiguration: Hashable {
        /// Hashes the essential components of this configuration into the given hasher.
        public func hash(into hasher: inout Hasher) {
            hasher.combine(category)
            hasher.combine(activeOptions.rawValue)
            hasher.combine(mode)
            hasher.combine(categoryOptions.rawValue)
            hasher.combine(routeSharingPolicy)
            hasher.combine(supportsMultichannelContent)
        }
    }
#elseif os(macOS)

    // MARK: - AKAudioSessionConfiguration (macOS)

    /// Represents audio session parameters on macOS where `AVAudioSession` is handled system-wide
    /// by CoreAudio.
    public struct AKAudioSessionConfiguration: Sendable, Equatable, Hashable {
        public init() {}
    }
#endif

// MARK: - AKPlayerConfigurationProtocol

/// Protocol defining configuration properties driving player behavior,
/// buffering, audio sessions, and lifecycle events.
public protocol AKPlayerConfigurationProtocol: Sendable {
    // MARK: - Playback Observer Configurations

    /// The frequency interval at which periodic time observers trigger updates.
    var periodicTimeInterval: AKTimeEventFrequency { get set }

    /// The offset multiplier applied when calculating boundary time observer
    /// positions relative to media duration.
    var boundaryTimeObserverMultiplier: Double { get set }

    /// The preferred timescale used when calculating time observations.
    var preferredTimeScale: CMTimeScale { get set }

    // MARK: - Buffer Management Configurations

    /// The maximum duration in seconds the player waits for buffering before
    /// triggering a timeout error.
    var bufferObservingTimeout: TimeInterval { get set }

    /// The polling time interval in seconds used to check current buffer
    /// status.
    var bufferObservingTimeInterval: TimeInterval { get set }

    // MARK: - Audio Session Configurations

    /// The configuration parameters applied to the system audio session
    /// service.
    var audioSession: AKAudioSessionConfiguration { get set }

    // MARK: - Audio Processing Configurations

    /// The time-pitch algorithm used for pitch preservation and time stretching during
    /// variable-speed
    /// playback (e.g., `.spectral` preserves voice pitch naturally for podcasts and audiobooks).
    var audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm { get set }

    /// Indicates whether real-time audio tap processing is enabled for audio boost,
    /// Smart Speed silence skipping, and frequency spectrum visualization. Defaults to `true`.
    var isAudioTapEnabled: Bool { get set }

    /// The audio volume boost multiplier (software gain) applied to quiet media.
    /// Ranges from `1.0` (100% standard hardware volume) up to `2.0` (200% volume boost). Defaults
    /// to `1.0`.
    var audioBoost: Float { get set }

    /// Indicates whether Smart Speed (auto-skip / accelerate through silence) is enabled. Defaults
    /// to `false`.
    var isSmartSpeedEnabled: Bool { get set }

    /// Indicates whether Dialogue Clarity (voice boost & background suppression) is enabled.
    /// Defaults
    /// to `false`.
    var isDialogueClarityEnabled: Bool { get set }

    /// Indicates whether Dolby Atmos / Spatial Audio rendering is enabled on loaded items.
    /// Defaults to `true`.
    var isSpatialAudioEnabled: Bool { get set }

    /// Indicates whether `AVPlayer` allows external AirPlay video playback
    /// (`allowsExternalPlayback`).
    /// Defaults to `true`.
    var allowsExternalPlayback: Bool { get set }

    /// The playback rate multiplier applied during detected silent intervals when Smart Speed is
    /// enabled. Defaults to `2.0`.
    var smartSpeedRate: Float { get set }

    /// The root-mean-square (RMS) energy threshold below which audio is classified as silence.
    /// Defaults to `0.01` (~ -40 dBFS).
    var silenceThresholdRMS: Float { get set }

    /// The minimum duration of continuous silence (in seconds) required before Smart Speed rate
    /// acceleration activates. Defaults to `0.15`.
    var silenceDurationThreshold: TimeInterval { get set }

    // MARK: - Lifecycle Behavior Configurations

    /// Pauses playback automatically when the application resigns active
    /// status.
    var playbackPausesWhenResigningActive: Bool { get set }

    /// Pauses playback automatically when the application enters the
    /// background.
    var playbackPausesWhenBackgrounded: Bool { get set }

    /// Resumes playback automatically when the application returns to active
    /// status.
    var playbackResumesWhenBecameActive: Bool { get set }

    /// Resumes playback automatically when the application enters the
    /// foreground.
    var playbackResumesWhenEnteringForeground: Bool { get set }

    /// Resumes playback automatically after an audio session interruption ends.
    var playbackResumesWhenAudioSessionInterruptionEnded: Bool { get set }

    /// Playback freezes on the last frame when true and does not reset seek
    /// position timestamp upon completion.
    var playbackFreezesAtEnd: Bool { get set }

    // MARK: - System Integration Configurations

    /// Indicates whether Now Playing metadata integration with
    /// `MPNowPlayingInfoCenter` and remote commands is enabled.
    var isNowPlayingEnabled: Bool { get set }

    /// Indicates whether Apple SharePlay (`GroupActivities`) integration is enabled.
    /// Defaults to `true`.
    var isSharePlayEnabled: Bool { get set }

    /// The configuration parameters applied to Apple SharePlay (`GroupActivities`) coordination.
    var sharePlay: AKSharePlayConfiguration { get set }

    /// The list of player states during which the system idle timer (screen
    /// sleep) is disabled.
    var idleTimerDisabledForStates: [AKPlayerState] { get set }

    // MARK: - Speed Configurations

    /// The default speed multiplier used when fast-forwarding playback.
    var fastForwardRate: AKPlaybackRate { get set }

    /// The default speed multiplier used when rewinding playback.
    var rewindRate: AKPlaybackRate { get set }

    // MARK: - Network & Stall Resilience Configurations

    /// The maximum number of consecutive buffer stall retry attempts before declaring failure.
    var maxBufferRetryCount: Int { get set }

    /// The initial base backoff cooldown in seconds when waiting for network reconnection.
    var waitingForNetworkBaseCooldown: TimeInterval { get set }

    /// The exponential multiplier applied to retry delay intervals during repeated network recovery
    /// cycles.
    var backoffMultiplier: Double { get set }

    /// The maximum ceiling in seconds for exponential backoff network delay.
    var maxWaitingForNetworkCooldown: TimeInterval { get set }

    /// The consecutive threshold count of stalled buffer observation ticks required to trigger a
    /// stall state transition.
    var bufferStallTickLimit: Int { get set }

    // MARK: - Live Stream Configurations

    /// Controls whether AVPlayer automatically preserves time offset from live edge. Defaults to
    /// `true`.
    var automaticallyPreservesTimeOffsetFromLive: Bool { get set }
}

// MARK: - Protocol Extension

public extension AKPlayerConfigurationProtocol {
    /// Calculates and returns the periodic time observer interval represented
    /// as a `CMTime` struct.
    /// - Returns: A `CMTime` computed from the current `periodicTimeInterval`
    /// and `preferredTimeScale`.
    func getPeriodicTimeInterval() -> CMTime {
        CMTimeMakeWithSeconds(
            periodicTimeInterval.value,
            preferredTimescale: preferredTimeScale
        )
    }
}

// MARK: - AKTimeEventFrequency

/// Defines predefined time event frequency options for periodic time observers.
public enum AKTimeEventFrequency: Sendable, Hashable, Equatable, CaseIterable {
    /// Fires time events every second (1.0 second).
    case everySecond

    /// Fires time events every half second (0.5 seconds).
    case everyHalfSecond

    /// Fires time events every quarter second (0.25 seconds).
    case everyQuarterSecond

    /// The floating-point time interval value in seconds corresponding to the
    /// frequency choice.
    public var value: Double {
        switch self {
        case .everySecond:
            1.0
        case .everyHalfSecond:
            0.5
        case .everyQuarterSecond:
            0.25
        }
    }
}
