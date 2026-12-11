//
//   AKPlayer.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import GroupActivities
import Synchronization

// MARK: - AKPlayer

/// Primary high-level interface providing media playback control, state
/// inspection, and event broadcasting.
@MainActor
public class AKPlayer: NSObject, AKPlayerProtocol {
    // MARK: - Typealiases

    /// Typealias for the player engine configuration structure.
    public typealias Configuration = AKPlayerConfiguration

    // MARK: - Properties

    /// The underlying `AVPlayer` engine driving system media execution.
    public var player: AVPlayer {
        manager.player
    }

    /// The current concrete playback state of the player.
    public var state: AKPlayerState {
        manager.state
    }

    /// The default speed multiplier used when initiating normal playback.
    public var defaultRate: AKPlaybackRate {
        get { manager.defaultRate }
        set { manager.defaultRate = newValue }
    }

    /// The active playback rate speed multiplier.
    public var rate: AKPlaybackRate {
        get { manager.rate }
        set { manager.rate = newValue }
    }

    /// The currently active playable media item loaded into the player
    /// pipeline.
    public var currentMedia: (any AKPlayable)? {
        manager.currentMedia
    }

    /// The underlying `AVPlayerItem` associated with the current media item.
    public var currentItem: AVPlayerItem? {
        manager.currentItem
    }

    /// The total duration of the currently active media item.
    public var currentItemDuration: CMTime {
        manager.currentItemDuration
    }

    /// The current playback time position of the active media item.
    public var currentTime: CMTime {
        manager.currentTime
    }

    /// Returns the current playback position in the specified timeline coordinate space.
    /// - Parameter scope: The timeline coordinate space (`.primary` or `.integrated`).
    /// - Returns: The current playback position as `CMTime`.
    public func currentTime(in scope: AKSeekScope) -> CMTime {
        manager.currentTime(in: scope)
    }

    /// Returns the total duration in the specified timeline coordinate space.
    /// - Parameter scope: The timeline coordinate space (`.primary` or `.integrated`).
    /// - Returns: The total duration as `CMTime`.
    public func duration(in scope: AKSeekScope) -> CMTime {
        manager.duration(in: scope)
    }

    /// The remaining playback time duration for the active media item, if
    /// available.
    public var remainingTime: CMTime? {
        manager.remainingTime
    }

    /// Indicates whether playback will automatically start upon completing
    /// media load and buffering operations.
    public var autoPlay: Bool {
        manager.autoPlay
    }

    /// A boolean flag indicating whether a seek operation is currently in
    /// progress.
    public var isSeeking: Bool {
        manager.isSeeking
    }

    /// The target position of the most recent seek request.
    public var lastRequestedSeekPosition: AKSeekTarget? {
        manager.lastRequestedSeekPosition
    }

    /// The audio output playback volume level, ranging from 0.0 to 1.0.
    public var volume: Float {
        get { manager.volume }
        set { manager.volume = newValue }
    }

    /// A boolean flag indicating whether player audio output is muted.
    public var isMuted: Bool {
        get { manager.isMuted }
        set { manager.isMuted = newValue }
    }

    /// The most recent error encountered by the player state machine or
    /// underlying pipeline.
    public var error: AKPlayerError? {
        manager.error
    }

    /// Configuration options driving player behavior and timing defaults.
    public var configuration: any AKPlayerConfigurationProtocol {
        manager.configuration
    }

    /// The active time-pitch algorithm used for pitch preservation and time stretching.
    public var audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm {
        get { manager.audioTimePitchAlgorithm }
        set { manager.audioTimePitchAlgorithm = newValue }
    }

    /// Sets the active time-pitch algorithm used for pitch preservation during variable rate
    /// playback.
    public func setAudioTimePitchAlgorithm(_ algorithm: AKAudioTimePitchAlgorithm) {
        audioTimePitchAlgorithm = algorithm
    }

    /// Sets the software audio boost multiplier (1.0 ... 2.0).
    public func setAudioBoost(_ boost: Float) {
        audioBoost = boost
    }

    /// Sets whether Smart Speed (auto-skip silence) is enabled.
    public func setSmartSpeedEnabled(_ isEnabled: Bool) {
        isSmartSpeedEnabled = isEnabled
    }

    /// Sets whether Dialogue Clarity (voice boost & background suppression) is enabled.
    public func setDialogueClarityEnabled(_ isEnabled: Bool) {
        isDialogueClarityEnabled = isEnabled
    }

    /// Updates graphic equalizer processing settings on current and future playback items.
    public func setEqualizer(_ settings: AKEqualizerSettings) {
        equalizerSettings = settings
    }

    /// Sets whether Dolby Atmos / Spatial Audio rendering is enabled on loaded items.
    public func setSpatialAudioEnabled(_ isEnabled: Bool) {
        isSpatialAudioEnabled = isEnabled
    }

    /// Sets whether `AVPlayer` allows external AirPlay video playback (`allowsExternalPlayback`).
    public func setAllowsExternalPlayback(_ isAllowed: Bool) {
        allowsExternalPlayback = isAllowed
    }

    /// Sets whether wired HDMI/USB-C outputs advertise multichannel audio support.
    public func setSupportsMultichannelContent(_ isSupported: Bool) {
        supportsMultichannelContent = isSupported
    }

    /// Sets the Smart Speed rate multiplier applied during detected silent intervals.
    public func setSmartSpeedRate(_ rate: Float) {
        smartSpeedRate = rate
    }

    // MARK: - Audio Processing Properties

    /// The audio volume boost multiplier (software gain) applied to media (1.0 ... 2.0).
    public var audioBoost: Float {
        get { manager.audioBoost }
        set { manager.audioBoost = newValue }
    }

    /// Indicates whether Smart Speed (auto-skip / accelerate through silence) is enabled.
    public var isSmartSpeedEnabled: Bool {
        get { manager.isSmartSpeedEnabled }
        set { manager.isSmartSpeedEnabled = newValue }
    }

    /// Indicates whether Dialogue Clarity (voice boost & background suppression) is enabled.
    public var isDialogueClarityEnabled: Bool {
        get { manager.isDialogueClarityEnabled }
        set { manager.isDialogueClarityEnabled = newValue }
    }

    /// Graphic equalizer & preamp settings applied during playback.
    public var equalizerSettings: AKEqualizerSettings {
        get { manager.equalizerSettings }
        set { manager.equalizerSettings = newValue }
    }

    /// Indicates whether Dolby Atmos / Spatial Audio rendering is enabled on loaded items.
    public var isSpatialAudioEnabled: Bool {
        get { manager.isSpatialAudioEnabled }
        set { manager.isSpatialAudioEnabled = newValue }
    }

    /// Indicates whether `AVPlayer` allows external AirPlay video playback
    /// (`allowsExternalPlayback`).
    public var allowsExternalPlayback: Bool {
        get { manager.allowsExternalPlayback }
        set { manager.allowsExternalPlayback = newValue }
    }

    /// Indicates whether wired HDMI/USB-C outputs advertise multichannel audio support.
    public var supportsMultichannelContent: Bool {
        get { manager.supportsMultichannelContent }
        set { manager.supportsMultichannelContent = newValue }
    }

    /// The playback rate multiplier applied during detected silent intervals when Smart Speed is
    /// enabled.
    public var smartSpeedRate: Float {
        get { manager.smartSpeedRate }
        set { manager.smartSpeedRate = newValue }
    }

    /// Total cumulative time saved (in seconds) by Smart Speed skipping silence during playback.
    public var smartSpeedSavedTime: TimeInterval {
        manager.smartSpeedSavedTime
    }

    /// Real-time FFT frequency spectrum magnitudes across frequency bands, normalized between `0.0`
    /// and `1.0`.
    public var spectrumBands: [Float] {
        manager.spectrumBands
    }

    private let eventBroadcaster = AKEventBroadcaster<AKPlayerEvent>()

    /// Asynchronous stream of all player, media, service, and interstitial events for Swift
    /// Concurrency.
    public var events: AsyncStream<AKPlayerEvent> {
        eventBroadcaster.makeStream()
    }

    // MARK: - SharePlay

    /// Coordinator managing Apple SharePlay (`GroupActivities`) synchronization.
    public var sharePlay: (any AKSharePlayCoordinatorProtocol)? {
        manager.sharePlay
    }

    // MARK: - Live Stream Properties

    /// Indicates whether the active media is a live broadcast stream.
    public var isLive: Bool {
        manager.isLive
    }

    /// Indicates whether playback is currently synced with the live edge (drift <= threshold).
    public var isAtLiveEdge: Bool {
        manager.isAtLiveEdge
    }

    // MARK: - Playback Looping (A-B Looping)

    /// Active loop range if segment/A-B looping is enabled, or `nil` if looping is disabled.
    public var loopRange: AKLoopRange? {
        manager.loopRange
    }

    // MARK: - Manager & Services

    /// The player manager instance handling core state machine lifecycle and
    /// engine operations.
    private var manager: AKPlayerManagerProtocol

    /// The active Now Playing info and remote command center session.
    public var nowPlayingManager: (any AKNowPlayingManagerProtocol)? {
        manager.nowPlayingManager
    }

    /// The service managing sequential seeking actions through media queues.
    public var playerSeekingThroughMediaService: AKPlayerSeekingThroughMediaServiceProtocol {
        manager.playerSeekingThroughMediaService
    }

    /// The service managing scheduled interstitial (ad) events and playback timelines.
    public var interstitialService: AKPlayerInterstitialServiceProtocol {
        manager.interstitialService
    }

    /// Task managing the asynchronous event stream from the player controller.
    private var playerEventsTask: Task<Void, Never>?
    /// Task managing the asynchronous event stream from the interstitial service.
    private var interstitialEventsTask: Task<Void, Never>?
    /// Tasks observing the active media item and its child services.
    private let activeMediaTasks = Mutex<[Task<Void, Never>]>([])

    // MARK: - Initialization & Teardown

    /// Initializes a new `AKPlayer` instance configured with player
    /// dependencies.
    /// - Parameters:
    ///   - player: The underlying `AVPlayer` instance. Defaults to a new
    /// instance.
    ///   - configuration: Configuration options driving player behavior.
    /// Defaults to `AKPlayerConfiguration.default`.
    ///   - audioSessionService: The audio session management service instance.
    /// Defaults to `AKAudioSessionService()`.
    public init(
        player: AVPlayer = AVPlayer(),
        configuration: AKPlayerConfigurationProtocol = AKPlayerConfiguration
            .default,
        audioSessionService: AKAudioSessionServiceProtocol =
            AKAudioSessionService()
    ) {
        defer {
            AKLogger.logInit(self)
        }
        manager = AKPlayerManager(
            player: player,
            configuration: configuration,
            audioSessionService: audioSessionService
        )
        super.init()

        startObservingPlayerEvents()
        startObservingInterstitialEvents()
    }

    deinit {
        defer {
            AKLogger.logDeinit(
                String(describing: Self.self),
                pointer: Unmanaged.passUnretained(self)
            )
        }
        playerEventsTask?.cancel()
        playerEventsTask = nil
        interstitialEventsTask?.cancel()
        interstitialEventsTask = nil
        let tasks = activeMediaTasks.withLock { t -> [Task<Void, Never>] in
            let copy = t
            t.removeAll()
            return copy
        }
        for task in tasks {
            task.cancel()
        }
        eventBroadcaster.finish()
    }

    // MARK: - Setup

    /// Prepares the player pipeline and configures initial system audio session
    /// settings.
    /// - Throws: An error if setting up the underlying audio session fails.
    public func prepare() async throws {
        try await manager.prepare()
    }

    /// Configures boundary observers to trigger notifications when specific
    /// media playback times are reached.
    /// - Parameter times: An array of target boundary time points represented
    /// as `CMTime`.
    public func addBoundaryTimeObserver(for times: [CMTime]) {
        manager.addBoundaryTimeObserver(for: times)
    }

    /// Removes active boundary time observers from the media pipeline.
    public func removeBoundaryTimeObserver() {
        manager.removeBoundaryTimeObserver()
    }

    // MARK: - Loading Media

    /// Loads a new playable media item into the player pipeline.
    /// - Parameters:
    ///   - media: The target media item conforming to `AKPlayable`.
    ///   - autoPlay: Controls whether playback automatically begins when media
    /// loading and buffering complete.
    ///   - position: An optional initial seek target position to apply upon
    /// load completion.
    public func load(
        media: any AKPlayable,
        autoPlay: Bool,
        at position: AKSeekTarget?
    ) {
        manager.load(
            media: media,
            autoPlay: autoPlay,
            at: position
        )
    }

    // MARK: - Controlling Playback

    /// Commands the player to begin media playback at the current default rate.
    public func play() {
        manager.play()
    }

    /// Commands the player to begin media playback at a specified speed
    /// multiplier.
    /// - Parameter rate: The target playback rate multiplier.
    public func play(at rate: AKPlaybackRate) {
        manager.play(at: rate)
    }

    /// Commands the player to pause active media playback.
    public func pause() {
        manager.pause()
    }

    /// Toggles between play and pause states based on current active playback
    /// status.
    public func togglePlayPause() {
        manager.togglePlayPause()
    }

    /// Stops playback and tears down active player pipeline operations.
    public func stop() {
        stopObservingActiveMedia()
        manager.stop()
    }

    // MARK: - Seeking Through Media

    /// Asynchronously seeks to a designated target position within the current
    /// media.
    /// - Parameters:
    ///   - target: The target position (`.time`, `.seconds`, `.offset`,
    /// `.percentage`, or `.date`).
    ///   - scope: The timeline coordinate scope (`.primary` or `.integrated`).
    /// - Returns: `true` if the seek command was accepted and successfully
    /// executed; `false` otherwise.
    @discardableResult
    public func seek(to target: AKSeekTarget, scope: AKSeekScope) async -> Bool {
        await manager.seek(to: target, scope: scope)
    }

    /// Asynchronously seeks to a designated target position with explicit
    /// tolerance parameters.
    /// - Parameters:
    ///   - target: The target position (`.time`, `.seconds`, `.offset`,
    /// `.percentage`, or `.date`).
    ///   - scope: The timeline coordinate space targeted (`.primary` or `.integrated`).
    ///   - toleranceBefore: Acceptable time offset tolerance before the target
    /// position.
    ///   - toleranceAfter: Acceptable time offset tolerance after the target
    /// position.
    /// - Returns: `true` if the seek command was accepted and successfully
    /// executed; `false` otherwise.
    @discardableResult
    public func seek(
        to target: AKSeekTarget,
        scope: AKSeekScope,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime
    ) async -> Bool {
        await manager.seek(
            to: target,
            scope: scope,
            toleranceBefore: toleranceBefore,
            toleranceAfter: toleranceAfter
        )
    }

    /// Seeks to a designated target position with a completion callback.
    /// - Parameters:
    ///   - target: The target position (`.time`, `.seconds`, `.offset`,
    /// `.percentage`, or `.date`).
    ///   - scope: The timeline coordinate space targeted (`.primary` or `.integrated`).
    ///   - completionHandler: A callback invoked when the seek operation
    /// completes or is canceled, receiving a boolean indicating success.
    public func seek(
        to target: AKSeekTarget,
        scope: AKSeekScope,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        manager.seek(to: target, scope: scope, completionHandler: completionHandler)
    }

    /// Seeks to a designated target position with custom tolerance bounds and a
    /// completion callback.
    /// - Parameters:
    ///   - target: The target position (`.time`, `.seconds`, `.offset`,
    /// `.percentage`, or `.date`).
    ///   - scope: The timeline coordinate space targeted (`.primary` or `.integrated`).
    ///   - toleranceBefore: Acceptable time offset tolerance before the target
    /// position.
    ///   - toleranceAfter: Acceptable time offset tolerance after the target
    /// position.
    ///   - completionHandler: A callback invoked when the seek operation
    /// completes or is canceled, receiving a boolean indicating success.
    public func seek(
        to target: AKSeekTarget,
        scope: AKSeekScope,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        manager.seek(
            to: target,
            scope: scope,
            toleranceBefore: toleranceBefore,
            toleranceAfter: toleranceAfter,
            completionHandler: completionHandler
        )
    }

    // MARK: - Media Navigation

    /// Steps frame-by-frame through video media by a specified frame count
    /// offset.
    /// - Parameter count: The frame offset count (positive for forward,
    /// negative for reverse).
    public func step(by count: Int) {
        manager.step(by: count)
    }

    /// Fast-forwards playback using the default fast-forward speed defined in
    /// player configuration.
    public func fastForward() {
        manager.fastForward()
    }

    /// Fast-forwards playback at a custom speed multiplier.
    /// - Parameter rate: The target fast-forward playback rate multiplier.
    public func fastForward(at rate: AKPlaybackRate) {
        manager.fastForward(at: rate)
    }

    /// Rewinds playback using the default rewind speed defined in player
    /// configuration.
    public func rewind() {
        manager.rewind()
    }

    /// Rewinds playback at a custom speed multiplier.
    /// - Parameter rate: The target rewind playback rate multiplier.
    public func rewind(at rate: AKPlaybackRate) {
        manager.rewind(at: rate)
    }

    // MARK: - Live Stream Navigation

    /// Seeks immediately to the live edge of the current broadcast stream.
    /// - Returns: `true` if the seek command was accepted and executed successfully; `false`
    /// otherwise.
    @discardableResult
    public func jumpToLive() async -> Bool {
        await manager.jumpToLive()
    }

    /// Seeks immediately to the live edge with a completion callback.
    /// - Parameter completionHandler: A callback invoked with the success status of the operation.
    public func jumpToLive(completionHandler: @escaping @Sendable (Bool) -> Void) {
        manager.jumpToLive(completionHandler: completionHandler)
    }

    // MARK: - Playback Looping Commands

    /// Enables continuous playback looping between specified start and end time boundaries within
    /// a targeted timeline coordinate space.
    /// - Parameters:
    ///   - startTime: The loop start boundary as `CMTime`.
    ///   - endTime: The loop end boundary as `CMTime`.
    ///   - scope: The timeline coordinate space targeted (`.primary` or `.integrated`).
    /// - Returns: `true` if the loop was valid and successfully activated; `false` otherwise.
    @discardableResult
    public func setLoopRange(
        startTime: CMTime,
        endTime: CMTime,
        scope: AKSeekScope
    ) -> Bool {
        manager.setLoopRange(
            startTime: startTime,
            endTime: endTime,
            scope: scope
        )
    }

    /// Enables continuous playback looping between specified start and end time boundaries.
    /// - Parameters:
    ///   - startTime: The loop start boundary as `CMTime`.
    ///   - endTime: The loop end boundary as `CMTime`.
    /// - Returns: `true` if the loop was valid and successfully activated; `false` otherwise.
    @discardableResult
    public func setLoopRange(
        startTime: CMTime,
        endTime: CMTime
    ) -> Bool {
        manager.setLoopRange(
            startTime: startTime,
            endTime: endTime
        )
    }

    /// Disables active segment looping.
    public func clearLoop() {
        manager.clearLoop()
    }

    // MARK: - Private Event Handling

    private func startObservingPlayerEvents() {
        playerEventsTask?.cancel()
        let managerEvents = manager.events

        playerEventsTask = Task { [weak self] in
            for await event in managerEvents {
                guard !Task.isCancelled, let self else { break }

                eventBroadcaster.send(event)

                if case let .mediaDidChange(media) = event {
                    startObservingActiveMedia(media)
                }
            }
        }
    }

    private func startObservingInterstitialEvents() {
        interstitialEventsTask?.cancel()
        let interstitialEvents = interstitialService.events

        interstitialEventsTask = Task { [weak self] in
            for await event in interstitialEvents {
                guard !Task.isCancelled, let self else { break }

                eventBroadcaster.send(.interstitial(event))
            }
        }
    }

    private func startObservingActiveMedia(_ media: any AKPlayable) {
        stopObservingActiveMedia()

        // Media item lifecycle, tracks, ranges, notifications, metadata, chapters
        // are all unified and emitted through media.events by AKMediaManager.
        let mediaEvents = media.events
        let mediaTask = Task { [weak self] in
            for await event in mediaEvents {
                guard !Task.isCancelled, let self else { break }
                eventBroadcaster.send(.media(event))
            }
        }

        activeMediaTasks.withLock {
            $0 = [mediaTask]
        }
    }

    private func stopObservingActiveMedia() {
        let tasks = activeMediaTasks.withLock { t -> [Task<Void, Never>] in
            let copy = t
            t.removeAll()
            return copy
        }
        for task in tasks {
            task.cancel()
        }
    }
}
