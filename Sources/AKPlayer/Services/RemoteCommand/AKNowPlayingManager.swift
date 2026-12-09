//
//   AKNowPlayingManager.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import Foundation
import ImageIO
import MediaPlayer
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

extension MPNowPlayingInfoLanguageOptionGroup: @retroactive @unchecked Sendable {}
extension MPNowPlayingInfoLanguageOption: @retroactive @unchecked Sendable {}

// MARK: - Queue Metadata Provider

/// Optional interface allowing players (such as AKQueuePlayer) to supply queue index and count
/// info.
@MainActor
public protocol AKNowPlayingQueueInfoProvider: AnyObject, Sendable {
    /// Total count of items in the active playback queue.
    var queueCount: Int { get }
    /// Zero-based index of the currently playing item in the queue.
    var currentQueueIndex: Int? { get }
}

// MARK: - AKNowPlayingManagerProtocol

/// Protocol defining high-level Now Playing and Remote Command management.
@MainActor
public protocol AKNowPlayingManagerProtocol: AnyObject, Sendable {
    // MARK: - Properties

    /// The underlying low-level session managing MPRemoteCommandCenter and MPNowPlayingInfoCenter.
    var session: any AKNowPlayingSessionProtocol { get }

    /// Optional provider for queue metadata (such as AKQueuePlayer).
    var queueInfoProvider: (any AKNowPlayingQueueInfoProvider)? { get set }

    /// Optional external artwork data provider (e.g. from `AKMediaMetadataCache`)
    /// queried before `AKNowPlayingManager` fetches `.url` artwork itself.
    var artworkDataProvider: (@Sendable (_ mediaURL: URL?, _ artworkURL: URL) async -> Data?)? {
        get set
    }

    /// Optional service identifier for now playing info
    /// (MPNowPlayingInfoPropertyServiceIdentifier).
    var serviceIdentifier: String? { get set }

    /// The active remote command configuration.
    var commandConfiguration: AKNowPlayingCommandConfiguration { get set }

    // MARK: - Lifecycle & Updates

    /// Starts event observation loops and configures remote command handlers.
    func start() async throws

    /// Stops event observation loops, cancels background tasks, and resets Now Playing metadata.
    func stop()

    /// Forces an explicit update of the current Now Playing metadata payload.
    func updateNowPlayingInfo()

    // MARK: - Command Configuration & Handlers

    /// Applies a remote command configuration preset or custom configuration.
    func applyConfiguration(_ config: AKNowPlayingCommandConfiguration) async

    /// Sets a custom action handler for a specific remote command.
    func setHandler(for command: AKRemoteCommand, handler: @escaping AKRemoteCommandHandler) async

    /// Removes a custom action handler for a specific remote command.
    func removeHandler(for command: AKRemoteCommand) async

    /// Enables specified commands on the remote command center.
    func enable(commands: [AKRemoteCommand]) async

    /// Disables specified commands on the remote command center.
    func disable(commands: [AKRemoteCommand]) async

    // MARK: - Metadata Inspection

    /// Retrieves the current static and dynamic metadata container.
    func currentNowPlayingMetadata() -> AKNowPlayableMetadata?

    /// Generates current dynamic state metadata (position, rate, duration, language options,
    /// queue).
    func getNowPlayableDynamicMetadata() -> (any AKNowPlayableDynamicMetadataProtocol)?
}

// MARK: - AKNowPlayingManager

/// High-level manager coordinating MPNowPlayingInfoCenter updates and MPRemoteCommandCenter actions
/// with player state.
@MainActor
public final class AKNowPlayingManager: AKNowPlayingManagerProtocol {
    // MARK: - Properties

    /// The underlying low-level session managing MPRemoteCommandCenter and MPNowPlayingInfoCenter.
    public let session: any AKNowPlayingSessionProtocol
    /// Optional provider for queue metadata (such as AKQueuePlayer).
    public weak var queueInfoProvider: (any AKNowPlayingQueueInfoProvider)?
    /// Optional service identifier for now playing info
    /// (MPNowPlayingInfoPropertyServiceIdentifier).
    public var serviceIdentifier: String?
    /// The active remote command configuration.
    public var commandConfiguration = AKNowPlayingCommandConfiguration()

    /// Weak reference to the parent player manager.
    private weak var playerManager: (any AKPlayerManagerProtocol)?

    /// Active task observing player manager events.
    private var playerObservationTask: Task<Void, Never>?
    /// Active task observing current playable media events.
    private var mediaObservationTask: Task<Void, Never>?
    /// Active task observing metadata provider static metadata updates.
    private var metadataObservationTask: Task<Void, Never>?
    /// Active task observing chapter service updates.
    private var chaptersObservationTask: Task<Void, Never>?
    /// Active task observing track selection updates.
    private var trackSelectionObservationTask: Task<Void, Never>?
    /// Active task observing inspected media track updates (e.g. audio-only detection).
    private var tracksObservationTask: Task<Void, Never>?
    /// Active task resolving `.url` or oversized `.data` artwork for Now Playing display.
    private var artworkFetchTask: Task<Void, Never>?

    /// Cached currently active language options for Now Playing info.
    private var cachedCurrentLanguageOptions: [MPNowPlayingInfoLanguageOption]?
    /// Cached available language option groups for Now Playing info.
    private var cachedAvailableLanguageOptionGroups: [MPNowPlayingInfoLanguageOptionGroup]?
    /// Cached media track groups extracted from the active playable item.
    private var cachedTrackGroups: [AKMediaTrackGroup]?

    /// Cached Now Playing `MPMediaItemArtwork` keyed by URL/data identity to avoid repeated
    /// decoding on `timeDidChange`.
    private var cachedNowPlayingArtwork: (key: String, mediaArtwork: MPMediaItemArtwork)?
    /// Key currently being fetched so frequent time updates do not cancel an in-flight download.
    private var inFlightArtworkKey: String?
    /// Last failed artwork key for the active item so failed lookups are not retried every tick.
    private var failedArtworkKey: String?

    /// Optional external artwork data provider queried before `AKNowPlayingManager` fetches `.url`
    /// artwork.
    public var artworkDataProvider: (@Sendable (_ mediaURL: URL?, _ artworkURL: URL) async
        -> Data?)?

    /// Shared URLSession tuned for artwork fetches.
    private static let artworkURLSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache.shared
        return URLSession(configuration: config)
    }()

    // MARK: - Init & Deinit

    /// Initializes a new Now Playing manager.
    /// - Parameters:
    ///   - playerManager: The parent player manager instance.
    ///   - session: Optional custom Now Playing session to use.
    public init(
        playerManager: any AKPlayerManagerProtocol,
        session: (any AKNowPlayingSessionProtocol)? = nil
    ) {
        defer {
            AKLogger.logInit(self)
        }
        self.playerManager = playerManager
        self
            .session = session ??
            AKNowPlayingSession(players: [playerManager.playerController.player])
    }

    deinit {
        playerObservationTask?.cancel()
        playerObservationTask = nil
        mediaObservationTask?.cancel()
        mediaObservationTask = nil
        metadataObservationTask?.cancel()
        metadataObservationTask = nil
        chaptersObservationTask?.cancel()
        chaptersObservationTask = nil
        trackSelectionObservationTask?.cancel()
        trackSelectionObservationTask = nil
        tracksObservationTask?.cancel()
        tracksObservationTask = nil
        artworkFetchTask?.cancel()
        artworkFetchTask = nil
        AKLogger.logDeinit(
            String(describing: Self.self),
            pointer: Unmanaged.passUnretained(self)
        )
    }

    // MARK: - Lifecycle & Updates

    /// Starts event observation loops and configures remote command handlers.
    public func start() async throws {
        stop()

        guard let playerManager, playerManager.configuration.isNowPlayingEnabled else { return }

        if !session.isActive {
            guard session.canBecomeActive() else {
                throw AKPlayerError.nowPlayingSessionFailure
            }
            let active = await session.becomeActiveIfPossible()
            guard active else {
                AKLogger.error("Failed to activate Now Playing session.", category: .remote)
                throw AKPlayerError.nowPlayingSessionFailure
            }
        }

        await setupDefaultRemoteCommands()
        observePlayerEvents()
    }

    /// Stops event observation loops, cancels background tasks, and resets Now Playing metadata.
    public func stop() {
        playerObservationTask?.cancel()
        playerObservationTask = nil
        mediaObservationTask?.cancel()
        mediaObservationTask = nil
        metadataObservationTask?.cancel()
        metadataObservationTask = nil
        chaptersObservationTask?.cancel()
        chaptersObservationTask = nil
        trackSelectionObservationTask?.cancel()
        trackSelectionObservationTask = nil
        tracksObservationTask?.cancel()
        tracksObservationTask = nil
        clearCachedArtwork()

        clearCachedLanguageOptions()
        session.clearNowPlayingPlaybackInfo()
        session.unregisterAll()
    }

    /// Forces an explicit update of the current Now Playing metadata payload.
    public func updateNowPlayingInfo() {
        guard let playerManager,
              playerManager.configuration.isNowPlayingEnabled,
              let metadata = currentNowPlayingMetadata()
        else {
            session.clearNowPlayingPlaybackInfo()
            return
        }

        if let currentMedia = playerManager.currentMedia {
            let rawArtwork = currentMedia.staticMetadata?.artwork ?? currentMedia.metadataProvider
                .staticMetadata.artwork
            scheduleArtworkResolutionIfNeeded(for: rawArtwork)
        }

        session.setNowPlayingInfo(metadata)
    }

    // MARK: - Command Configuration & Handlers

    /// Applies a remote command configuration preset or custom configuration.
    /// - Parameter config: The new command configuration to apply.
    public func applyConfiguration(_ config: AKNowPlayingCommandConfiguration) async {
        commandConfiguration = config
        await session.applyConfiguration(config)
    }

    /// Sets a custom action handler for a specific remote command.
    /// - Parameters:
    ///   - command: The remote command to handle.
    ///   - handler: Closure invoked when the system remote command triggers.
    public func setHandler(
        for command: AKRemoteCommand,
        handler: @escaping AKRemoteCommandHandler
    ) async {
        await session.setHandler(for: command, handler: handler)
    }

    /// Removes a custom action handler for a specific remote command.
    /// - Parameter command: The remote command to unregister.
    public func removeHandler(for command: AKRemoteCommand) async {
        await session.removeHandler(for: command)
    }

    /// Enables specified commands on the remote command center.
    /// - Parameter commands: The list of commands to enable.
    public func enable(commands: [AKRemoteCommand]) async {
        await session.enable(commands: commands)
    }

    /// Disables specified commands on the remote command center.
    /// - Parameter commands: The list of commands to disable.
    public func disable(commands: [AKRemoteCommand]) async {
        await session.disable(commands: commands)
    }

    // MARK: - Metadata Inspection

    /// Retrieves the current static and dynamic metadata container.
    /// - Returns: An `AKNowPlayableMetadata` instance or `nil`.
    public func currentNowPlayingMetadata() -> AKNowPlayableMetadata? {
        guard let currentMedia = playerManager?.currentMedia else { return nil }

        let chapterService = currentMedia.chapterService
        let totalChapters = chapterService.chapterCount > 0 ? chapterService.chapterCount : nil
        let resolvedCreditsStartTime: Double? = currentMedia.staticMetadata?
            .creditsStartTime ?? chapterService.creditsStartTime

        let extracted = currentMedia.metadataProvider.staticMetadata
        let custom = currentMedia.staticMetadata

        // Artwork resolution: custom -> extracted, preferring cached downsampled MPMediaItemArtwork
        let rawArtwork: Artwork? = custom?.artwork ?? extracted.artwork
        let resolvedArtwork: Artwork? = if let rawArtwork,
                                           let artworkKey = Self.artworkCacheKey(for: rawArtwork),
                                           cachedNowPlayingArtwork?.key == artworkKey,
                                           let cachedMediaArtwork = cachedNowPlayingArtwork?
                                           .mediaArtwork
        {
            .artwork(cachedMediaArtwork)
        } else {
            rawArtwork
        }

        let defaultMediaType: MPNowPlayingInfoMediaType = {
            guard let currentMedia = playerManager?.currentMedia else { return .none }
            return currentMedia.isAudioOnly ? .audio : .video
        }()

        var staticMetadata = AKNowPlayableStaticMetadata(
            assetURL: custom?.assetURL ?? currentMedia.url,
            mediaType: custom?.mediaType ?? defaultMediaType,
            isLiveStream: custom?.isLiveStream ?? currentMedia.isLive(),
            title: custom?.title ?? extracted.title ?? "Unknown Title",
            artist: custom?.artist ?? extracted.artist,
            artwork: resolvedArtwork,
            albumArtist: custom?.albumArtist ?? extracted.albumArtist,
            albumTitle: custom?.albumTitle ?? extracted.albumTitle,
            collectionIdentifier: custom?.collectionIdentifier,
            externalContentIdentifier: custom?.externalContentIdentifier,
            externalUserProfileIdentifier: custom?.externalUserProfileIdentifier,
            chapterCount: custom?.chapterCount ?? totalChapters,
            creditsStartTime: resolvedCreditsStartTime,
            serviceIdentifier: custom?.serviceIdentifier ?? serviceIdentifier,
            genre: custom?.genre ?? extracted.genre,
            composer: custom?.composer ?? extracted.composer,
            trackNumber: custom?.trackNumber ?? extracted.trackNumber,
            trackCount: custom?.trackCount ?? extracted.trackCount,
            discNumber: custom?.discNumber ?? extracted.discNumber,
            discCount: custom?.discCount ?? extracted.discCount,
            isExplicit: custom?.isExplicit,
            releaseDate: custom?.releaseDate ?? extracted.releaseDate,
            descriptionText: custom?.descriptionText ?? extracted.descriptionText
        )
        #if os(iOS) || targetEnvironment(macCatalyst)
            staticMetadata.adTimeRanges = custom?.adTimeRanges
        #endif

        return AKNowPlayableMetadata(
            staticMetadata: staticMetadata,
            dynamicMetadata: getNowPlayableDynamicMetadata()
        )
    }

    /// Generates current dynamic state metadata (position, rate, duration, language options,
    /// queue).
    /// - Returns: A dynamic metadata container or `nil`.
    public func getNowPlayableDynamicMetadata() -> (any AKNowPlayableDynamicMetadataProtocol)? {
        guard let playerManager,
              let currentMedia = playerManager.currentMedia
        else { return nil }

        let position: Double? = currentMedia.isLive() ? nil : {
            guard let item = playerManager.currentItem,
                  item.currentTime().isValid,
                  !item.currentTime().isIndefinite,
                  !item.currentTime().seconds.isNaN,
                  item.currentTime().seconds.isFinite
            else { return nil }
            return Double(item.currentTime().seconds)
        }()

        let duration: Float? = currentMedia.isLive() ? nil : {
            guard let item = playerManager.currentItem,
                  item.duration.isValid,
                  !item.duration.isIndefinite,
                  !item.duration.seconds.isNaN,
                  item.duration.seconds.isFinite
            else { return nil }
            return Float(item.duration.seconds)
        }()

        let playbackProgress: Float? = {
            guard let pos = position, let dur = duration, dur > 0 else { return nil }
            return min(max(Float(pos / Double(dur)), 0.0), 1.0)
        }()

        let chapterService = currentMedia.chapterService
        let currentTime = playerManager.currentItem?.currentTime() ?? .zero
        let currentChapterNum = currentTime.isValid ? chapterService
            .currentChapterNumber(at: currentTime) : nil

        let queueProvider = queueInfoProvider ??
            (playerManager as? (any AKNowPlayingQueueInfoProvider))
        let queueCount = queueProvider?.queueCount
        let queueIndex = queueProvider?.currentQueueIndex

        return AKNowPlayableDynamicMetadata(
            rate: Double(playerManager.rate.rate),
            defaultRate: Double(playerManager.defaultRate.rate),
            position: position,
            duration: duration,
            currentLanguageOptions: cachedCurrentLanguageOptions,
            availableLanguageOptionGroups: cachedAvailableLanguageOptionGroups,
            chapterNumber: currentChapterNum,
            currentPlaybackDate: playerManager.currentItem?.currentDate(),
            playbackProgress: playbackProgress,
            playbackQueueCount: queueCount,
            playbackQueueIndex: queueIndex
        )
    }

    // MARK: - Private Event Observation

    /// Starts the background task monitoring high-level player lifecycle events.
    private func observePlayerEvents() {
        playerObservationTask?.cancel()

        playerObservationTask = Task { @MainActor [weak self, weak playerManager] in
            guard let events = playerManager?.events else { return }

            for await event in events {
                guard !Task.isCancelled, let self else { break }

                switch event {
                case let .mediaDidChange(newMedia):
                    clearCachedArtwork()
                    clearCachedLanguageOptions()
                    observeMediaEvents(for: newMedia)
                    updateNowPlayingInfo()

                case .stateDidChange, .playbackRateDidChange, .timeDidChange:
                    updateNowPlayingInfo()

                default:
                    break
                }
            }
        }
    }

    /// Sets up background observation for media events, metadata updates, and chapter changes.
    /// - Parameter media: The active `AKPlayable` instance to monitor.
    private func observeMediaEvents(for media: any AKPlayable) {
        mediaObservationTask?.cancel()
        metadataObservationTask?.cancel()
        chaptersObservationTask?.cancel()
        trackSelectionObservationTask?.cancel()
        tracksObservationTask?.cancel()

        mediaObservationTask = Task { @MainActor [weak self, weak media] in
            guard let stream = media?.events else { return }

            for await event in stream {
                guard !Task.isCancelled, let self, let media else { break }

                switch event {
                case let .stateDidChange(state) where state == .readyToPlay:
                    cacheLanguageOptions(from: media)
                    updateNowPlayingInfo()

                default:
                    break
                }
            }
        }

        trackSelectionObservationTask = Task { @MainActor [weak self, weak media] in
            guard let stream = media?.trackSelection.events else { return }
            for await event in stream {
                guard !Task.isCancelled, let self, let media else { break }
                switch event {
                case .selectedTrackDidChange, .availableTracksDidChange:
                    cacheLanguageOptions(from: media)
                    updateNowPlayingInfo()
                }
            }
        }

        metadataObservationTask = Task { @MainActor [weak self, weak media] in
            guard let stream = media?.metadataProvider.events else { return }
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                if case .staticMetadataDidChange = event {
                    updateNowPlayingInfo()
                }
            }
        }

        chaptersObservationTask = Task { @MainActor [weak self, weak media] in
            guard let stream = media?.chapterService.events else { return }
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                if case .chaptersDidChange = event {
                    updateNowPlayingInfo()
                }
            }
        }

        tracksObservationTask = Task { @MainActor [weak self, weak media] in
            guard let stream = media?.tracksService.events else { return }
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                if case .hasVideoTracksDidChange = event {
                    updateNowPlayingInfo()
                }
            }
        }
    }

    // MARK: - Private Language Options Caching

    /// Loads and caches language option groups and current selections for the given media item.
    /// - Parameter media: The playable media item to inspect.
    private func cacheLanguageOptions(from media: any AKPlayable) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let trackTypes: [AKTrackType] = [
                    .audio,
                    .audioDescription,
                    .subtitle,
                    .closedCaption,
                ]
                let groups = try await media.trackSelection
                    .availableLanguageOptionGroups(for: trackTypes)
                let current = try await media.trackSelection.currentLanguageOptions(for: trackTypes)
                let domainTrackGroups = try await media.trackSelection.trackGroups(for: trackTypes)
                cachedAvailableLanguageOptionGroups = groups
                cachedCurrentLanguageOptions = current
                cachedTrackGroups = domainTrackGroups
                updateNowPlayingInfo()
            } catch {
                // keep previous cache
            }
        }
    }

    /// Clears cached language options when media item transitions.
    private func clearCachedLanguageOptions() {
        cachedCurrentLanguageOptions = nil
        cachedAvailableLanguageOptionGroups = nil
        cachedTrackGroups = nil
    }

    // MARK: - Private Async Artwork Resolution

    private func clearCachedArtwork() {
        artworkFetchTask?.cancel()
        artworkFetchTask = nil
        inFlightArtworkKey = nil
        cachedNowPlayingArtwork = nil
        failedArtworkKey = nil
    }

    private static func artworkCacheKey(for artwork: Artwork) -> String? {
        switch artwork {
        case let .url(url):
            return "u:\(url.isFileURL ? url.standardizedFileURL.absoluteString : url.absoluteString)"
        case let .data(data):
            var hash: UInt64 = 14_695_981_039_346_656_037
            let count = data.count
            hash = (hash ^ UInt64(truncatingIfNeeded: count)) &* 1_099_511_628_211
            if count > 0 {
                let sampleCount = min(32, count)
                for i in 0 ..< sampleCount {
                    let index = sampleCount == count ? i : (i * (count - 1)) / (sampleCount - 1)
                    hash = (hash ^ UInt64(data[index])) &* 1_099_511_628_211
                }
            }
            return "d:\(count):\(String(hash, radix: 16))"
        case .image, .artwork:
            return nil
        }
    }

    private func scheduleArtworkResolutionIfNeeded(for artwork: Artwork?) {
        guard let artwork, let key = Self.artworkCacheKey(for: artwork) else { return }
        if cachedNowPlayingArtwork?
            .key == key || failedArtworkKey == key || inFlightArtworkKey == key
        {
            return
        }

        switch artwork {
        case .url, .data:
            break
        case .image, .artwork:
            return
        }

        artworkFetchTask?.cancel()
        inFlightArtworkKey = key
        let mediaURL = playerManager?.currentMedia?.url
        let externalProvider = artworkDataProvider

        artworkFetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                let rawData: Data? = switch artwork {
                case let .data(data):
                    data
                case let .url(url):
                    if let externalProvider,
                       let provided = await externalProvider(mediaURL, url),
                       !provided.isEmpty
                    {
                        provided
                    } else {
                        await Self.fetchArtworkData(from: url)
                    }
                case .image, .artwork:
                    nil
                }
                guard let rawData, !Task.isCancelled else { return nil }
                return Self.downsampleCGImage(from: rawData, maxPixelSize: 600)
            }.value

            guard !Task.isCancelled, self.inFlightArtworkKey == key else { return }
            self.inFlightArtworkKey = nil

            if let cgImage {
                let mpArtwork = Self.makeNowPlayingArtwork(from: cgImage)
                self.cachedNowPlayingArtwork = (key, mpArtwork)
                self.updateNowPlayingInfo()
            } else {
                self.failedArtworkKey = key
            }
        }
    }

    private nonisolated static func makeNowPlayingArtwork(from cgImage: CGImage)
        -> MPMediaItemArtwork
    {
        #if os(macOS)
            let platformImage = NSImage(
                cgImage: cgImage,
                size: NSSize(width: cgImage.width, height: cgImage.height)
            )
        #else
            let platformImage = UIImage(cgImage: cgImage)
        #endif
        let boundsSize = (platformImage.size.width > 0 && platformImage.size.height > 0)
            ? platformImage.size
            : CGSize(width: 300, height: 300)
        return MPMediaItemArtwork(boundsSize: boundsSize) { _ in platformImage }
    }

    private nonisolated static func fetchArtworkData(from url: URL) async -> Data? {
        if url.isFileURL {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try? Data(contentsOf: url)
        }
        do {
            let (data, response) = try await artworkURLSession.data(from: url)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private nonisolated static func downsampleCGImage(
        from data: Data,
        maxPixelSize: Int
    ) -> CGImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            sourceOptions as CFDictionary
        )
        else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    // MARK: - Private Remote Commands Setup

    /// Configures default remote command handlers on the underlying Now Playing session.
    private func setupDefaultRemoteCommands() async {
        if commandConfiguration.isEmpty {
            commandConfiguration = AKNowPlayingCommandConfiguration()
                .add(.play)
                .add(.pause)
                .add(.stop)
                .add(.togglePlayPause)
                .add(.changePlaybackPosition)
                .add(.skipForward(preferredIntervals: [15]))
                .add(.skipBackward(preferredIntervals: [15]))
        }

        await session.applyConfiguration(commandConfiguration)

        await session.setHandler(for: .play) { @MainActor [weak playerManager] _ in
            guard let playerManager else { return .commandFailed }
            playerManager.play()
            return playerManager.state.isPlaying || playerManager
                .autoPlay ? .success : .commandFailed
        }

        await session.setHandler(for: .pause) { @MainActor [weak playerManager] _ in
            guard let playerManager else { return .commandFailed }
            playerManager.pause()
            return playerManager.state.isPaused ? .success : .commandFailed
        }

        await session.setHandler(for: .stop) { @MainActor [weak playerManager] _ in
            guard let playerManager else { return .commandFailed }
            playerManager.stop()
            return playerManager.state.isStopped ? .success : .commandFailed
        }

        await session.setHandler(for: .togglePlayPause) { @MainActor [weak playerManager] _ in
            guard let playerManager else { return .commandFailed }
            playerManager.togglePlayPause()
            return .success
        }

        await session
            .setHandler(for: .changePlaybackPosition) { @MainActor [weak playerManager] event in
                guard let playerManager,
                      let positionEvent = event as? MPChangePlaybackPositionCommandEvent
                else { return .commandFailed }

                let targetTime = CMTime(
                    seconds: positionEvent.positionTime,
                    preferredTimescale: CMTimeScale(NSEC_PER_SEC)
                )
                Task { @MainActor in
                    await playerManager.seek(to: .time(targetTime))
                }
                return .success
            }

        await session.setHandler(
            for: .changePlaybackRate(
                supportedPlaybackRates: AKPlaybackRate
                    .allCases.map(\.rate)
            )
        ) { @MainActor [weak playerManager] event in
            guard let playerManager,
                  let currentMedia = playerManager.currentMedia,
                  let rateEvent = event as? MPChangePlaybackRateCommandEvent,
                  currentMedia.canPlay(at: AKPlaybackRate(rate: rateEvent.playbackRate))
            else {
                return .commandFailed
            }

            playerManager.play(at: AKPlaybackRate(rate: rateEvent.playbackRate))
            return .success
        }

        await session.setHandler(for: .seekForward) { @MainActor [weak playerManager] event in
            guard let playerManager,
                  let currentMedia = playerManager.currentMedia,
                  let seekEvent = event as? MPSeekCommandEvent,
                  currentMedia.canPlay(at: AKPlaybackRate.fastest)
            else {
                return .commandFailed
            }

            switch seekEvent.type {
            case .beginSeeking:
                playerManager.fastForward(at: .fastest)
            case .endSeeking:
                playerManager.play(at: .normal)
            @unknown default:
                return .commandFailed
            }
            return .success
        }

        await session.setHandler(for: .seekBackward) { @MainActor [weak playerManager] event in
            guard let playerManager,
                  let currentMedia = playerManager.currentMedia,
                  let seekEvent = event as? MPSeekCommandEvent,
                  currentMedia.canPlay(at: AKPlaybackRate.slowest)
            else {
                return .commandFailed
            }

            switch seekEvent.type {
            case .beginSeeking:
                playerManager.rewind(at: .slowest)
            case .endSeeking:
                playerManager.play(at: .normal)
            @unknown default:
                return .commandFailed
            }
            return .success
        }

        await session
            .setHandler(for: .skipForward(
                preferredIntervals: [15]
            )) { @MainActor [weak playerManager] event in
                guard let playerManager,
                      let skipEvent = event as? MPSkipIntervalCommandEvent
                else { return .commandFailed }

                let targetSeconds = playerManager.currentTime.seconds + skipEvent.interval
                Task { @MainActor in
                    await playerManager.seek(to: .seconds(targetSeconds))
                }
                return .success
            }

        await session
            .setHandler(for: .skipBackward(
                preferredIntervals: [15]
            )) { @MainActor [weak playerManager] event in
                guard let playerManager,
                      let skipEvent = event as? MPSkipIntervalCommandEvent
                else { return .commandFailed }

                let targetSeconds = max(0, playerManager.currentTime.seconds - skipEvent.interval)
                Task { @MainActor in
                    await playerManager.seek(to: .seconds(targetSeconds))
                }
                return .success
            }

        await session.setHandler(for: .nextTrack) { @MainActor [weak playerManager] _ in
            guard let queuePlayer = playerManager as? any AKQueuePlayerProtocol
            else { return .commandFailed }
            queuePlayer.next()
            return .success
        }

        await session.setHandler(for: .previousTrack) { @MainActor [weak playerManager] _ in
            guard let queuePlayer = playerManager as? any AKQueuePlayerProtocol
            else { return .commandFailed }
            queuePlayer.previous()
            return .success
        }

        await session.setHandler(for: .changeRepeatMode) { @MainActor [weak playerManager] event in
            guard let queuePlayer = playerManager as? any AKQueuePlayerProtocol,
                  let repeatEvent = event as? MPChangeRepeatModeCommandEvent
            else { return .commandFailed }

            switch repeatEvent.repeatType {
            case .off:
                queuePlayer.repeatMode = .off
            case .one:
                queuePlayer.repeatMode = .one
            case .all:
                queuePlayer.repeatMode = .all
            @unknown default:
                return .commandFailed
            }
            return .success
        }

        await session.setHandler(for: .changeShuffleMode) { @MainActor [weak playerManager] event in
            guard let queuePlayer = playerManager as? any AKQueuePlayerProtocol,
                  let shuffleEvent = event as? MPChangeShuffleModeCommandEvent
            else { return .commandFailed }

            switch shuffleEvent.shuffleType {
            case .off:
                queuePlayer.isShuffleEnabled = false
            case .items, .collections:
                queuePlayer.isShuffleEnabled = true
            @unknown default:
                return .commandFailed
            }
            return .success
        }

        await session.setHandler(for: .enableLanguageOption) { @MainActor [weak self] event in
            guard let self,
                  let playerManager,
                  let media = playerManager.currentMedia,
                  let languageEvent = event as? MPChangeLanguageOptionCommandEvent
            else { return .commandFailed }

            return enable(languageOption: languageEvent.languageOption, on: media)
        }

        await session.setHandler(for: .disableLanguageOption) { @MainActor [weak self] event in
            guard let self,
                  let playerManager,
                  let media = playerManager.currentMedia,
                  let languageEvent = event as? MPChangeLanguageOptionCommandEvent
            else { return .commandFailed }

            return disable(languageOption: languageEvent.languageOption, on: media)
        }
    }

    /// Handles remote commands to enable a specific language option.
    /// - Parameters:
    ///   - languageOption: The language option requested by the remote command event.
    ///   - media: The active media item on which to select the option.
    /// - Returns: An `MPRemoteCommandHandlerStatus` indicating outcome.
    private func enable(
        languageOption: MPNowPlayingInfoLanguageOption,
        on media: any AKPlayable
    ) -> MPRemoteCommandHandlerStatus {
        let types: [AKTrackType] = languageOption.languageOptionType == .legible
            ? [.subtitle, .closedCaption]
            : [.audio, .audioDescription]

        guard let cachedTrackGroups else {
            return .noSuchContent
        }

        for type in types {
            guard let group = cachedTrackGroups.first(where: { $0.type == type }) else { continue }

            if let match = group.options.first(where: { trackOption in
                guard let avOption = trackOption.option else { return false }

                return avOption.extendedLanguageTag == languageOption.languageTag ||
                    avOption.displayName == languageOption.displayName
            }) {
                Task {
                    do {
                        try await media.trackSelection.select(match, for: type)
                    } catch {
                        AKLogger.error(
                            "Failed to select language track: \(error)",
                            category: .media
                        )
                    }
                }
                return .success
            }
        }

        return .noSuchContent
    }

    /// Handles remote commands to disable a specific language option.
    /// - Parameters:
    ///   - languageOption: The language option requested to disable.
    ///   - media: The active media item on which to disable the option.
    /// - Returns: An `MPRemoteCommandHandlerStatus` indicating outcome.
    private func disable(
        languageOption: MPNowPlayingInfoLanguageOption,
        on media: any AKPlayable
    ) -> MPRemoteCommandHandlerStatus {
        let types: [AKTrackType] = languageOption.languageOptionType == .legible
            ? [.subtitle, .closedCaption]
            : [.audio]

        guard let cachedTrackGroups else {
            return .noSuchContent
        }

        for type in types {
            guard let group = cachedTrackGroups.first(where: { $0.type == type }) else { continue }

            guard group.allowsEmptySelection,
                  type == .subtitle || type == .closedCaption else { continue }

            guard let selected = group.selectedOption,
                  let avOption = selected.option
            else {
                continue
            }

            let matches = avOption.extendedLanguageTag == languageOption.languageTag ||
                avOption.displayName == languageOption.displayName

            if matches {
                Task {
                    do {
                        try await media.trackSelection.select(nil, for: type)
                    } catch {
                        AKLogger.error(
                            "Failed to disable language track: \(error)",
                            category: .remote
                        )
                    }
                }
                return .success
            }
        }

        return .noSuchContent
    }
}
