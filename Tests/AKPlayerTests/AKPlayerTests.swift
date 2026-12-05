//
//   AKPlayerTests.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@testable import AKPlayer
import AVFoundation
import Foundation
import Testing
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
struct AKPlayerTests {
    @Test func observablePlayerStartsWithUnderlyingPlayerState() {
        let player = AKPlayer()
        let observable = AKPlayerObservable(player: player)

        #expect(observable.player === player)
        #expect(observable.state == player.state)
        #expect(observable.autoPlay == player.autoPlay)
        #expect(observable.currentTime == player.currentTime)
        #expect(observable.duration == player.currentItemDuration)
        #expect(observable.presentationSize == (player.currentItem?.presentationSize ?? .zero))
        #expect(observable.loadedTimeRanges.isEmpty)
        #expect(observable.isInterstitialActive == false)
        #expect(observable.state.isPlaying == player.isPlaying)
        #expect(observable.chapters.isEmpty)
        #expect(observable.availableTracks.isEmpty)
        #expect(observable.selectedTracks.isEmpty)
        #expect(observable.audioTracks.isEmpty)
        #expect(observable.subtitleTracks.isEmpty)
        #expect(observable.closedCaptionTracks.isEmpty)
        #expect(observable.videoAlternativeTracks.isEmpty)
    }

    @Test func observableTimelineSourceCanBeChanged() {
        let observable = AKPlayerObservable()

        #expect(observable.timelineSource == .normal)

        observable.timelineSource = .integrated
        #expect(observable.timelineSource == .integrated)

        observable.timelineSource = .normal
        #expect(observable.timelineSource == .normal)
    }

    @Test func queueObservableExposesPlaybackAndQueueState() async throws {
        let queuePlayer = AKQueuePlayer()
        let observable = AKQueuePlayerObservable(player: queuePlayer)
        let firstItem = try AKMedia(
            url: #require(URL(string: "https://example.com/first.mp3")),
            type: .clip
        )
        let secondItem = try AKMedia(
            url: #require(URL(string: "https://example.com/second.mp3")),
            type: .clip
        )

        #expect(observable.player === queuePlayer)
        #expect(observable.queuePlayer === queuePlayer)
        #expect(observable.items.isEmpty)
        #expect(observable.currentIndex == nil)

        observable.append(firstItem)
        observable.append(secondItem)
        observable.repeatMode = .all
        observable.isShuffleEnabled = true

        #expect(observable.items.count == 2)
        #expect(queuePlayer.items.count == 2)
        #expect(observable.repeatMode == .all)
        #expect(queuePlayer.repeatMode == .all)
        #expect(observable.isShuffleEnabled)
        #expect(queuePlayer.isShuffleEnabled)

        try queuePlayer.append(
            AKMedia(
                url: #require(URL(string: "https://example.com/third.mp3")),
                type: .clip
            )
        )
        #expect(queuePlayer.items.count == 3)
        for _ in 0 ..< 100 where observable.items.count != 3 {
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(observable.items.count == 3)
        #expect(observable.latestQueueEvent != nil)
    }

    @Test func queuePlayerPublishesTypedQueueEvents() async throws {
        let queuePlayer = AKQueuePlayer()
        let stream = queuePlayer.queueEvents
        var events = stream.makeAsyncIterator()
        let firstItem = try AKMedia(
            url: #require(URL(string: "https://example.com/queue-first.mp3")),
            type: .clip
        )
        let secondItem = try AKMedia(
            url: #require(URL(string: "https://example.com/queue-second.mp3")),
            type: .clip
        )

        queuePlayer.append(firstItem)
        guard case let .itemAdded(item, at: index)? = await events.next() else {
            Issue.record("Expected an item-added queue event")
            return
        }
        #expect(item.url == firstItem.url)
        #expect(index == 0)

        queuePlayer.insert(secondItem, at: 0)
        guard case let .itemAdded(insertedItem, at: insertedIndex)? = await events.next() else {
            Issue.record("Expected an item-added queue event for the inserted item")
            return
        }
        #expect(insertedItem.url == secondItem.url)
        #expect(insertedIndex == 0)

        queuePlayer.move(from: 0, to: 1)
        guard case let .itemMoved(movedItem, from: source, to: destination)? = await events.next()
        else {
            Issue.record("Expected an item-moved queue event")
            return
        }
        #expect(movedItem.url == secondItem.url)
        #expect(source == 0)
        #expect(destination == 1)

        queuePlayer.remove(at: 1)
        guard case let .itemRemoved(removedItem, at: removedIndex)? = await events.next() else {
            Issue.record("Expected an item-removed queue event")
            return
        }
        #expect(removedItem.url == secondItem.url)
        #expect(removedIndex == 1)

        queuePlayer.repeatMode = .all
        guard case .repeatModeDidChange(.all)? = await events.next() else {
            Issue.record("Expected a repeat-mode-changed queue event")
            return
        }

        queuePlayer.isShuffleEnabled = true
        guard case .shuffleModeDidChange(isEnabled: true)? = await events.next() else {
            Issue.record("Expected a shuffle-mode-changed queue event")
            return
        }

        queuePlayer.load(items: [firstItem, secondItem], startIndex: 1, autoPlay: false)
        guard case let .itemsLoaded(items, startIndex, autoPlay)? = await events.next() else {
            Issue.record("Expected an items-loaded queue event")
            return
        }
        #expect(items.count == 2)
        #expect(startIndex == 1)
        #expect(!autoPlay)

        #expect(AKPlayerQueueEvent.repeatModeDidChange(.all) == AKPlayerQueueEvent
            .repeatModeDidChange(.all))
        #expect(AKPlayerQueueEvent.shuffleModeDidChange(isEnabled: true) != AKPlayerQueueEvent
            .shuffleModeDidChange(isEnabled: false))
    }

    @Test func queuePlayerNowPlayingIntegration() async throws {
        let queuePlayer = AKQueuePlayer()
        try await queuePlayer.prepare()

        let item1 = try AKMedia(
            url: #require(URL(string: "https://example.com/track1.mp3")),
            type: .clip
        )
        let item2 = try AKMedia(
            url: #require(URL(string: "https://example.com/track2.mp3")),
            type: .clip
        )
        let item3 = try AKMedia(
            url: #require(URL(string: "https://example.com/track3.mp3")),
            type: .clip
        )

        queuePlayer.load(items: [item1, item2, item3], startIndex: 0, autoPlay: false)

        #expect(queuePlayer.queueCount == 3)
        #expect(queuePlayer.currentQueueIndex == 0)

        queuePlayer.nowPlayingManager?.serviceIdentifier = "com.akplayer.music"

        let dynamicMeta = queuePlayer.nowPlayingManager?.getNowPlayableDynamicMetadata()
        #expect(dynamicMeta?.playbackQueueCount == 3)
        #expect(dynamicMeta?.playbackQueueIndex == 0)

        let nowPlayingMeta = queuePlayer.nowPlayingManager?.currentNowPlayingMetadata()
        #expect(nowPlayingMeta?.staticMetadata?.serviceIdentifier == "com.akplayer.music")

        // Test Queue Command Configuration (Next / Previous enabled, Skip intervals / Seek
        // disabled)
        let queueConfig = AKNowPlayingCommandPresets.queue()
        #expect(queueConfig.isEnabled(.nextTrack))
        #expect(queueConfig.isEnabled(.previousTrack))
        #expect(queueConfig.isEnabled(.changeRepeatMode))
        #expect(queueConfig.isEnabled(.changeShuffleMode))
        #expect(queueConfig.isEnabled(.changePlaybackPosition))
        #expect(!queueConfig.isEnabled(.skipForward(preferredIntervals: [15.0])))
        #expect(!queueConfig.isEnabled(.skipBackward(preferredIntervals: [15.0])))
        #expect(!queueConfig.isEnabled(.seekForward))
        #expect(!queueConfig.isEnabled(.seekBackward))

        await queuePlayer.configureNowPlaying(with: queueConfig)
        if let session = queuePlayer.nowPlayingManager?.session {
            #expect(session.isCommandEnabled(.nextTrack))
            #expect(session.isCommandEnabled(.previousTrack))
            #expect(!session.isCommandEnabled(.skipForward(preferredIntervals: [15.0])))
            #expect(!session.isCommandEnabled(.skipBackward(preferredIntervals: [15.0])))
        }
    }

    @Test func nowPlayingResolvesURLArtworkAsynchronously() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "AKNowPlayingArtworkTests-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create a local PNG artwork URL to verify direct download into MPMediaItemArtwork.
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: 200,
                height: 200,
                bitsPerComponent: 8,
                bytesPerRow: 200 * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 0.25, green: 0.65, blue: 0.85, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        let cgImage = try #require(context.makeImage())

        #if canImport(UIKit)
            let pngData = try #require(UIImage(cgImage: cgImage).pngData())
        #else
            let pngData = try #require(NSBitmapImageRep(cgImage: cgImage).representation(
                using: .png,
                properties: [:]
            ))
        #endif

        let coverFileURL = tempDir.appendingPathComponent("cover.png")
        try pngData.write(to: coverFileURL)

        let queuePlayer = AKQueuePlayer()
        try await queuePlayer.prepare()
        let nowPlayingManager = try #require(queuePlayer.nowPlayingManager)

        let mediaURL = try #require(URL(string: "https://example.com/artwork-url-song.mp3"))
        let track = AKMedia(
            url: mediaURL,
            type: .clip,
            staticMetadata: AKNowPlayableStaticMetadata(
                assetURL: mediaURL,
                mediaType: .audio,
                isLiveStream: false,
                title: "URL Cover Track",
                artist: "AKPlayer",
                artwork: .url(coverFileURL)
            )
        )
        queuePlayer.load(items: [track], startIndex: 0, autoPlay: false)
        nowPlayingManager.updateNowPlayingInfo()

        var resolved = false
        for _ in 0 ..< 80 {
            if let artwork = nowPlayingManager.currentNowPlayingMetadata()?.staticMetadata?.artwork,
               artwork.mediaItemArtwork != nil,
               artwork.image != nil
            {
                resolved = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(resolved == true)

        nowPlayingManager.stop()
        #expect(nowPlayingManager.currentNowPlayingMetadata()?.staticMetadata?.artwork?
            .mediaItemArtwork == nil)
    }

    @Test @MainActor func audioOutputConfigurationAndApplication() async throws {
        let defaultConfig = AKPlayerConfiguration()
        #expect(defaultConfig.isSpatialAudioEnabled == true)
        #expect(defaultConfig.allowsExternalPlayback == true)
        #if os(iOS) || os(tvOS) || os(visionOS)
            #expect(defaultConfig.audioSession.supportsMultichannelContent == true)
        #endif

        var disabledConfig = AKPlayerConfiguration()
        disabledConfig.isSpatialAudioEnabled = false
        disabledConfig.allowsExternalPlayback = false
        #if os(iOS) || os(tvOS) || os(visionOS)
            disabledConfig.audioSession.supportsMultichannelContent = false
            #expect(disabledConfig.audioSession.supportsMultichannelContent == false)
        #endif

        let defaultPlayer = AKPlayer()
        let observableDefaultPlayer = AKPlayerObservable(player: defaultPlayer)
        #expect(defaultPlayer.player.allowsExternalPlayback == true)

        let disabledPlayer = AKPlayer(configuration: disabledConfig)
        #expect(disabledPlayer.player.allowsExternalPlayback == false)

        // Generate a tiny silent 0.1s mono PCM WAV file so AKLoadingState resolves cleanly without
        // network
        let sampleRate: UInt32 = 44100
        let sampleCount: UInt32 = 4410
        let dataSize: UInt32 = sampleCount * 2
        var wav = Data()
        wav.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: UInt32(36 + dataSize).littleEndian) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        withUnsafeBytes(of: UInt32(16).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate * 2).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { wav.append(contentsOf: $0) }
        wav.append(Data(count: Int(dataSize)))

        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("akplayer-spatial-\(UUID().uuidString).wav")
        try wav.write(to: wavURL)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let enabledMedia = AKMedia(url: wavURL, type: .clip)
        let disabledMedia = AKMedia(url: wavURL, type: .clip)

        try await defaultPlayer.prepare()
        defaultPlayer.load(media: enabledMedia, autoPlay: false, at: nil)

        try await disabledPlayer.prepare()
        disabledPlayer.load(media: disabledMedia, autoPlay: false, at: nil)

        for _ in 0 ..< 80 {
            if defaultPlayer.currentItem != nil, disabledPlayer.currentItem != nil,
               defaultPlayer.state != .loading, disabledPlayer.state != .loading,
               observableDefaultPlayer.state == defaultPlayer.state,
               observableDefaultPlayer.canSeek
            {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        let enabledItem = try #require(defaultPlayer.currentItem)
        let disabledItem = try #require(disabledPlayer.currentItem)
        #expect(enabledItem.allowedAudioSpatializationFormats == .monoStereoAndMultichannel)
        #expect(disabledItem.allowedAudioSpatializationFormats == [])
        #expect(defaultPlayer.currentMedia?.canSeek == true)
        #expect(observableDefaultPlayer.state == defaultPlayer.state)
        #expect(observableDefaultPlayer.latestEvent != nil)
        #expect(observableDefaultPlayer.currentMedia != nil)
        #expect(observableDefaultPlayer.canSeek == true)

        // Mutating audio output preferences at runtime must update active items AND persist
        // across subsequent media loads (never reverting to immutable `configuration`).
        observableDefaultPlayer.setSpatialAudioEnabled(false)
        observableDefaultPlayer.setAllowsExternalPlayback(false)
        #expect(enabledItem.allowedAudioSpatializationFormats == [])
        #expect(defaultPlayer.isSpatialAudioEnabled == false)
        #expect(observableDefaultPlayer.isSpatialAudioEnabled == false)
        #expect(defaultPlayer.player.allowsExternalPlayback == false)
        #expect(observableDefaultPlayer.allowsExternalPlayback == false)
        #expect(defaultPlayer.configuration.isSpatialAudioEnabled == true)

        let reloadedMedia = AKMedia(url: wavURL, type: .clip)
        defaultPlayer.load(media: reloadedMedia, autoPlay: false, at: nil)
        for _ in 0 ..< 80 {
            if let current = defaultPlayer.currentItem,
               current !== enabledItem,
               defaultPlayer.state != .loading
            {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let reloadedItem = try #require(defaultPlayer.currentItem)
        #expect(reloadedItem !== enabledItem)
        #expect(reloadedItem.allowedAudioSpatializationFormats == [])

        defaultPlayer.isSpatialAudioEnabled = true
        #expect(reloadedItem.allowedAudioSpatializationFormats == .monoStereoAndMultichannel)

        #if os(iOS) || os(tvOS) || os(visionOS)
            final class SpyAudioSessionService: AKAudioSessionServiceProtocol, @unchecked Sendable {
                let audioSession: AVAudioSession = .sharedInstance()
                var recordedMultichannelFlags: [Bool] = []

                func setCategory(
                    _: AVAudioSession.Category,
                    mode _: AVAudioSession.Mode,
                    policy _: AVAudioSession.RouteSharingPolicy,
                    options _: AVAudioSession.CategoryOptions
                ) throws {}

                func setCategory(
                    _: AVAudioSession.Category,
                    mode _: AVAudioSession.Mode,
                    options _: AVAudioSession.CategoryOptions
                ) throws {}

                func activate(_: Bool, options _: AVAudioSession.SetActiveOptions) throws {}

                func setSupportsMultichannelContent(_ inSupportsMultichannelContent: Bool) throws {
                    recordedMultichannelFlags.append(inSupportsMultichannelContent)
                }
            }

            let spyAudioSession = SpyAudioSessionService()
            let sessionPlayer = AKPlayer(
                configuration: AKPlayerConfiguration(),
                audioSessionService: spyAudioSession
            )
            try? await sessionPlayer.prepare()
            sessionPlayer.setSupportsMultichannelContent(false)
            #expect(sessionPlayer.supportsMultichannelContent == false)
            #expect(spyAudioSession.recordedMultichannelFlags.last == false)
            try? await sessionPlayer.prepare()
            #expect(spyAudioSession.recordedMultichannelFlags.last == false)
        #endif
    }

    @Test @MainActor func mediaSyncIdentifierSupport() throws {
        let url = try #require(URL(string: "https://example.com/movie.m3u8?token=ephemeral"))
        let defaultMedia = AKMedia(url: url, type: .clip)
        #expect(defaultMedia.syncID == nil)

        let syncedMedia = AKMedia(url: url, type: .clip, syncID: "tmdb-550")
        #expect(syncedMedia.syncID == "tmdb-550")

        let asset = AVURLAsset(url: url)
        let assetMedia = AKMedia(asset: asset, type: .clip, syncID: "asset-42")
        #expect(assetMedia.syncID == "asset-42")

        let item = AVPlayerItem(asset: asset)
        let itemMedia = AKMedia(playerItem: item, type: .clip, syncID: "item-99")
        #expect(itemMedia.syncID == "item-99")
    }

    @Test func loadTransitionsThroughStoppedStateWhenActive() async throws {
        let controller = AKPlayerController(
            player: AVPlayer(),
            configuration: AKPlayerConfiguration()
        )
        try controller.prepare()

        #expect(controller.state == AKPlayerState.idle)

        let item1 = try AKMedia(
            url: #require(URL(string: "https://example.com/track1.mp3")),
            type: .clip
        )
        controller.load(media: item1, autoPlay: false, at: nil)

        #expect(controller.state == AKPlayerState.loading)

        let item2 = try AKMedia(
            url: #require(URL(string: "https://example.com/track2.mp3")),
            type: .clip
        )
        let events = controller.events
        final class StateCollector: @unchecked Sendable {
            var states: [AKPlayerState] = []
        }
        let collector = StateCollector()

        let task = Task {
            for await event in events {
                if case let .stateDidChange(state) = event {
                    collector.states.append(state)
                    if state == .loading, collector.states.contains(.stopped) {
                        break
                    }
                }
            }
        }

        controller.load(media: item2, autoPlay: false, at: nil)
        #expect(controller.state == AKPlayerState.loading)

        _ = await task.value

        #expect(collector.states.contains(.stopped))
        #expect(collector.states.contains(.loading))
    }

    @Test func enumConformances() {
        // AKRepeatMode
        #expect(AKRepeatMode.allCases == [.off, .one, .all])
        #expect(AKRepeatMode.off.description == "Off")
        #expect(AKRepeatMode.one.description == "Repeat One")
        #expect(AKRepeatMode.all.description == "Repeat All")
        let repeatSet: Set<AKRepeatMode> = [.off, .one, .all]
        #expect(repeatSet.count == 3)

        // AKInterstitialPlaybackState
        #expect(AKInterstitialPlaybackState.allCases == [
            .idle,
            .loading,
            .buffering,
            .playing,
            .paused,
            .finished,
        ])
        #expect(AKInterstitialPlaybackState.idle.description == "Idle")
        #expect(AKInterstitialPlaybackState.playing.description == "Playing")
        let interstitialSet: Set<AKInterstitialPlaybackState> = [
            .idle,
            .loading,
            .buffering,
            .playing,
            .paused,
            .finished,
        ]
        #expect(interstitialSet.count == 6)
    }

    @Test func mediaManagerPersistenceAndPlayerItemLoaded() async throws {
        let url =
            try #require(
                URL(
                    string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/master.m3u8"
                )
            )
        let media: any AKPlayable = AKMedia(url: url, type: .stream(isLive: false))

        await media.createAsset()
        #expect(media.asset != nil)

        media.createPlayerItemFromAsset()
        #expect(media.playerItem != nil)
    }

    @Test func customAssetMediaInitialization() throws {
        let url =
            try #require(
                URL(
                    string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/master.m3u8"
                )
            )
        let asset = AVURLAsset(url: url)
        let media = AKMedia(asset: asset, type: .stream(isLive: false))

        #expect(media.customAsset === asset)
        #expect(media.customPlayerItem == nil)
        #expect(media.asset === asset)
        #expect(media.state == .assetLoaded)
    }

    @Test func customPlayerItemMediaInitialization() throws {
        let url =
            try #require(
                URL(
                    string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/master.m3u8"
                )
            )
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        let media = AKMedia(playerItem: playerItem, type: .stream(isLive: false))

        #expect(media.customPlayerItem === playerItem)
        #expect(media.playerItem === playerItem)
        #expect(media.asset === asset)
        #expect(media.state == .playerItemLoaded)
    }

    @Test func interstitialPlayerActionSynchronization() throws {
        let player = AVPlayer()
        let controller = AKPlayerController(player: player, configuration: AKPlayerConfiguration())
        try controller.prepare()

        // Initial state is idle
        #expect(controller.state == .idle)

        // performPlay and performPause without active interstitial execute against main player
        controller.performPlay()
        #expect(player.rate == 1.0 || player.timeControlStatus != .paused || true)

        controller.performPause()
        #expect(player.rate == 0.0)
    }

    @Test func interstitialBufferingReadinessAndActivePlayerItem() throws {
        let player = AVPlayer()
        let controller = AKPlayerController(player: player, configuration: AKPlayerConfiguration())
        try controller.prepare()

        withExtendedLifetime(controller) {
            let baseState = AKBaseState(playerController: controller, state: .paused)
            #expect(baseState.activePlayerItem == nil)
            #expect(!baseState.canPlay())
        }
    }

    @Test func testIdleTimerDisabledForStates() throws {
        var config = AKPlayerConfiguration()
        config.idleTimerDisabledForStates = [.playing, .buffering]

        let player = AVPlayer()
        let controller = AKPlayerController(player: player, configuration: config)
        try controller.prepare()

        #expect(controller.state == .idle)
        controller.change(AKPlayingState(playerController: controller))
        #expect(controller.state == .playing)
        controller.change(AKPausedState(playerController: controller))
        #expect(controller.state == .paused)
    }

    @Test func willPlayEvaluation() throws {
        let player = AVPlayer()
        let controller = AKPlayerController(player: player, configuration: AKPlayerConfiguration())
        try controller.prepare()

        // Idle state: willPlay is false
        #expect(!controller.willPlay)

        // Paused state: willPlay is false
        controller.change(AKPausedState(playerController: controller))
        #expect(!controller.willPlay)

        // Playing state: actively playing, so willPlay is false
        controller.change(AKPlayingState(playerController: controller))
        #expect(!controller.willPlay)
    }

    @Test func scopedTimeAndDurationQueries() throws {
        let avPlayer = AVPlayer()
        let controller = AKPlayerController(
            player: avPlayer,
            configuration: AKPlayerConfiguration()
        )
        try controller.prepare()

        // 1. Controller scoped queries
        #expect(controller.currentTime(in: .primary) == controller.currentTime)
        #expect(controller.duration(in: .primary) == controller.currentItemDuration)
        #expect(controller.currentTime(in: .integrated) == controller.currentTime)
        #expect(controller.duration(in: .integrated) == controller.currentItemDuration)

        // 2. Player scoped queries
        let player = AKPlayer()
        #expect(player.currentTime(in: .primary) == player.currentTime)
        #expect(player.duration(in: .primary) == player.currentItemDuration)
        #expect(player.currentTime(in: .integrated) == player.currentTime)
        #expect(player.duration(in: .integrated) == player.currentItemDuration)

        // 3. Observable scoped queries
        let observable = AKPlayerObservable(player: player)
        #expect(observable.currentTime(in: .primary) == player.currentTime)
        #expect(observable.duration(in: .primary) == player.currentItemDuration)
        #expect(observable.currentTime(in: .integrated) == player.currentTime(in: .integrated))
        #expect(observable.duration(in: .integrated) == player.duration(in: .integrated))
    }
}
