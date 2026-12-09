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

        #expect(media.isAudioOnly == false)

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

    @Test func videoCompositionOverridesTitleKeywordHeuristics() async throws {
        let videoComposition = AVMutableComposition()
        _ = videoComposition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let videoItem = await MainActor.run { AVPlayerItem(asset: videoComposition) }
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audiobook_trailer.mp4")),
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
