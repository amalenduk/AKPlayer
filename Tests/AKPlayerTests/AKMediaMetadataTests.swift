//
//   AKMediaMetadataTests.swift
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

struct AKMediaMetadataTests {
    @Test func mediaStaticMetadataPropertiesAndMerging() throws {
        let releaseDate = Date(timeIntervalSince1970: 1_600_000_000)
        let meta1 = AKMediaStaticMetadata(
            title: "Song Title",
            artist: "Artist Name",
            albumTitle: "Album Name",
            albumArtist: "Album Artist",
            genre: "Rock",
            composer: "Composer Name",
            trackNumber: 3,
            trackCount: 12,
            discNumber: 1,
            discCount: 2,
            releaseDate: releaseDate,
            descriptionText: "Great song"
        )

        #expect(meta1.title == "Song Title")
        #expect(meta1.artist == "Artist Name")
        #expect(meta1.albumTitle == "Album Name")
        #expect(meta1.genre == "Rock")
        #expect(meta1.composer == "Composer Name")
        #expect(meta1.trackNumber == 3)
        #expect(meta1.trackCount == 12)
        #expect(meta1.discNumber == 1)
        #expect(meta1.discCount == 2)
        #expect(meta1.releaseDate == releaseDate)
        #expect(meta1.descriptionText == "Great song")

        // Convert to NowPlayable static metadata
        let url = try #require(URL(string: "https://example.com/audio.mp3"))
        let nowPlayable = meta1.toNowPlayableStaticMetadata(
            defaultURL: url,
            defaultMediaType: .audio,
            isLive: false
        )

        #expect(nowPlayable.title == "Song Title")
        #expect(nowPlayable.artist == "Artist Name")
        #expect(nowPlayable.albumTitle == "Album Name")
        #expect(nowPlayable.genre == "Rock")
        #expect(nowPlayable.composer == "Composer Name")
        #expect(nowPlayable.trackNumber == 3)
        #expect(nowPlayable.trackCount == 12)
        #expect(nowPlayable.discNumber == 1)
        #expect(nowPlayable.discCount == 2)
        #expect(nowPlayable.releaseDate == releaseDate)
        #expect(nowPlayable.descriptionText == "Great song")
        #expect(nowPlayable.assetURL == url)
        #expect(nowPlayable.mediaType == .audio)
        #expect(!nowPlayable.isLiveStream)

        // Check dictionary generation
        let dict = nowPlayable.getNowPlayableStaticMetadata()
        #expect(dict[MPMediaItemPropertyTitle] as? String == "Song Title")
        #expect(dict[MPMediaItemPropertyArtist] as? String == "Artist Name")
        #expect(dict[MPMediaItemPropertyGenre] as? String == "Rock")
        #expect(dict[MPMediaItemPropertyComposer] as? String == "Composer Name")
        #expect(dict[MPMediaItemPropertyAlbumTrackNumber] as? Int == 3)
        #expect(dict[MPMediaItemPropertyAlbumTrackCount] as? Int == 12)
        #expect(dict[MPMediaItemPropertyDiscNumber] as? Int == 1)
        #expect(dict[MPMediaItemPropertyDiscCount] as? Int == 2)
        #expect(dict[MPMediaItemPropertyComments] as? String == "Great song")
    }

    @Test func mediaMetadataProviderLifecycleAndUpdates() throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audio.mp3")),
            type: .clip
        )
        let provider = media.metadataProvider

        #expect(provider.staticMetadata.title == nil)
        #expect(provider.timedMetadata.isEmpty)

        // Manual update
        var update = AKMediaStaticMetadata()
        update.title = "Updated Title"
        update.artist = "Updated Artist"
        update.genre = "Rock"

        provider.updateStaticMetadata(update)

        #expect(provider.staticMetadata.title == "Updated Title")
        #expect(provider.staticMetadata.artist == "Updated Artist")
        #expect(provider.staticMetadata.genre == "Rock")

        // Reset session
        (provider as? AKMediaMetadataLifecycleManaging)?.resetSession()
        #expect(provider.staticMetadata.title == nil)
        #expect(provider.timedMetadata.isEmpty)
    }

    @Test func mediaMetadataProviderEvents() async throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audio.mp3")),
            type: .clip
        )
        let provider = media.metadataProvider
        let stream = provider.events

        var update = AKMediaStaticMetadata()
        update.title = "Live Title"
        provider.updateStaticMetadata(update)

        for await event in stream {
            if case let .staticMetadataDidChange(meta) = event {
                #expect(meta.title == "Live Title")
                break
            }
        }
    }

    @Test @MainActor func playerObservableReceivesTimedMetadataUpdates() async throws {
        let player = AKPlayer()
        let observable = AKPlayerObservable(player: player)
        let url = try #require(URL(string: "https://example.com/video.mp4"))
        let media = AKMedia(url: url, type: .clip)

        let item = AVMutableMetadataItem()
        item.identifier = .id3MetadataUserText
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = #"{"title":"Aarav Sharma","subtitle":"Lead Cast"}"# as NSString
        item.extendedLanguageTag = "und"
        let frozenItem = item.copy() as? AVMetadataItem ?? item

        player.load(media: media, autoPlay: false)

        for _ in 0 ..< 20 {
            if observable.currentMedia != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(observable.currentMedia != nil)

        let lifecycle = media.metadataProvider as? AKMediaMetadataLifecycleManaging
        #expect(lifecycle != nil)
        lifecycle?.handleTimedMetadata([frozenItem])

        for _ in 0 ..< 40 {
            if observable.timedMetadata?.count == 1 {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(observable.timedMetadata?.count == 1)
        let loadedString = try await observable.timedMetadata?.first?.load(.stringValue)
        #expect(loadedString == #"{"title":"Aarav Sharma","subtitle":"Lead Cast"}"#)

        lifecycle?.handleTimedMetadata([])
        for _ in 0 ..< 40 {
            if observable.timedMetadata?.isEmpty == true {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(observable.timedMetadata?.isEmpty == true)

        player.stop()
    }
}
