//
//   AKMediaTracksTests.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@testable import AKPlayer
import AVFoundation
import Foundation
import MediaPlayer
import Testing

struct AKMediaTracksTests {
    @Test func audioOnlyCompositionUpdatesTracksServiceAndIsAudioOnly() async throws {
        let audioComposition = AVMutableComposition()
        _ = audioComposition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let audioItem = await MainActor.run { AVPlayerItem(asset: audioComposition) }
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audio_in_mp4_container.mp4")),
            type: .clip,
            customPlayerItem: audioItem
        )

        for _ in 0 ..< 40 {
            if media.tracksService.hasVideoTracks != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(media.tracksService.hasVideoTracks == false)
        #expect(media.tracksService.hasAudioTracks == true)
        #expect(media.tracksService.videoTracks.isEmpty)
        #expect(media.tracksService.audioTracks.count == 1)
        #expect(media.isAudioOnly == true)
    }

    @Test func inspectedNonAudioTracksDoNotClassifyAsAudioFromExtension() async throws {
        let metadataComposition = AVMutableComposition()
        _ = metadataComposition.addMutableTrack(
            withMediaType: .metadata,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let item = await MainActor.run { AVPlayerItem(asset: metadataComposition) }
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/metadata_only.mp3")),
            type: .clip,
            customPlayerItem: item
        )

        for _ in 0 ..< 40 {
            if media.tracksService.hasVideoTracks != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(media.tracksService.hasVideoTracks == false)
        #expect(media.tracksService.hasAudioTracks == false)
        #expect(media.isAudioOnly == false)
    }

    @Test func videoTracksOverrideAudioExtensionAndTitleHeuristics() async throws {
        let videoComposition = AVMutableComposition()
        _ = videoComposition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let videoItem = await MainActor.run { AVPlayerItem(asset: videoComposition) }
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audiobook_trailer.mp3")),
            type: .clip,
            customPlayerItem: videoItem
        )

        for _ in 0 ..< 40 {
            if media.tracksService.hasVideoTracks != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(media.tracksService.hasVideoTracks == true)
        #expect(media.tracksService.videoTracks.count == 1)
        #expect(media.isAudioOnly == false)
    }

    @Test func explicitVideoMetadataOverridesAudioExtensionAndTitleHeuristics() throws {
        let url = try #require(URL(string: "https://example.com/audiobook.mp3"))
        let metadata = AKNowPlayableStaticMetadata(
            assetURL: url,
            mediaType: .video,
            isLiveStream: false,
            title: "Audio-only audiobook"
        )
        let media = AKMedia(url: url, staticMetadata: metadata)

        #expect(media.isAudioOnly == false)
    }

    @Test func urlHostAndQueryKeywordsDoNotClassifyVideoAsAudio() throws {
        let url = try #require(
            URL(string: "https://audiobook-cdn.example.com/video.mp4?source=audiobook")
        )
        let media = AKMedia(url: url)

        #expect(media.isAudioOnly == false)
    }

    @Test @MainActor func trackEventsIncludeAudioInspectionUpdates() async throws {
        let audioComposition = AVMutableComposition()
        _ = audioComposition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let item = await MainActor.run { AVPlayerItem(asset: audioComposition) }
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audio.mp3")),
            type: .clip,
            customPlayerItem: item
        )
        let stream = media.tracksService.events
        let player = AKPlayer()
        player.load(media: media, autoPlay: false)

        let eventTask = Task {
            for await event in stream {
                if case .tracksDidChange = event {
                    return true
                }
            }
            return false
        }

        var receivedTracksEvent = false
        for _ in 0 ..< 40 {
            if media.tracksService.hasAudioTracks != nil {
                receivedTracksEvent = await eventTask.value
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        eventTask.cancel()

        #expect(media.tracksService.hasAudioTracks == true)
        #expect(receivedTracksEvent)
        player.stop()
    }

    @Test @MainActor func observableReceivesInspectedTracksAndReset() async throws {
        let composition = AVMutableComposition()
        _ = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let item = AVPlayerItem(asset: composition)
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/stream.mp4")),
            type: .clip,
            customPlayerItem: item
        )

        let player = AKPlayer()
        let observable = AKPlayerObservable(player: player)
        player.load(media: media, autoPlay: false)

        for _ in 0 ..< 40 {
            if observable.hasVideoTracks != nil, !observable.mediaTracks.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(observable.hasVideoTracks == false)
        #expect(observable.mediaTracks.count == 1)
        #expect(observable.tracksService != nil)

        player.stop()
        for _ in 0 ..< 40 {
            if observable.hasVideoTracks == nil, observable.mediaTracks.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(observable.hasVideoTracks == nil)
        #expect(observable.mediaTracks.isEmpty)
    }
}
