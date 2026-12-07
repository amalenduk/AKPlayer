//
//   AKVideoQualityServiceTests.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@testable import AKPlayer
import AVFoundation
import Testing

struct AKVideoQualityServiceTests {
    @Test @MainActor func hlsQualityPreferenceAppliesAndResetsMaximumResolution() async throws {
        let url = URL(fileURLWithPath: "/tmp/akplayer-quality-master.m3u8")
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        let media = AKMedia(playerItem: item)
        let service = media.videoQuality

        #expect(service.availablePreferences == [.automatic])
        #expect(service.availableOptions.isEmpty)
        #expect(service.selectedPreference == .automatic)

        try await service.select(.upTo720p)
        #expect(service.selectedPreference == .upTo720p)
        #expect(item.preferredMaximumResolution == CGSize(width: 1280, height: 720))

        try await service.select(.automatic)
        #expect(service.selectedPreference == .automatic)
        #expect(item.preferredMaximumResolution == .zero)
    }

    @Test @MainActor func nonHLSMediaOnlyOffersAutomaticQuality() async throws {
        let url = URL(fileURLWithPath: "/tmp/akplayer-quality-movie.mp4")
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        let media = AKMedia(playerItem: item)
        let service = media.videoQuality

        #expect(service.availablePreferences == [.automatic])
        await #expect(throws: AKVideoQualityError.unsupportedMedia) {
            try await service.select(.upTo720p)
        }
    }

    @Test @MainActor func qualityOptionsRefreshWhenAnAssetCreatesItsPlayerItem() {
        let url = URL(fileURLWithPath: "/tmp/akplayer-quality-master.m3u8")
        let media = AKMedia(asset: AVURLAsset(url: url))
        let service = media.videoQuality

        #expect(service.availablePreferences.isEmpty)

        media.manager.createPlayerItemFromAsset()

        #expect(service.availablePreferences == [.automatic])
        #expect(service.availableOptions.isEmpty)
    }

    @Test @MainActor func qualitySelectionPublishesAnEvent() async throws {
        let url = URL(fileURLWithPath: "/tmp/akplayer-quality-master.m3u8")
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        let media = AKMedia(playerItem: item)
        let service = media.videoQuality
        let events = service.events

        try await service.select(.upTo1080p)

        var receivedSelection = false
        for await event in events {
            if event == .selectedPreferenceDidChange(.upTo1080p) {
                receivedSelection = true
                break
            }
        }
        #expect(receivedSelection)
    }

    @Test @MainActor func observableSelectsQualityForCurrentMedia() async throws {
        let url = URL(fileURLWithPath: "/tmp/akplayer-quality-master.m3u8")
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        let media = AKMedia(playerItem: item)
        let player = AKPlayer()
        let observable = AKPlayerObservable(player: player)
        let playerEvents = player.events

        player.load(media: media)
        for await event in playerEvents {
            if case .mediaDidChange = event {
                try? await Task.sleep(nanoseconds: 50_000_000)
                break
            }
        }

        try await observable.selectVideoQuality(.upTo720p)

        #expect(observable.availableVideoQualityPreferences == [.automatic])
        #expect(observable.availableVideoQualityOptions.isEmpty)
        #expect(observable.selectedVideoQualityPreference == .upTo720p)
        #expect(item.preferredMaximumResolution == CGSize(width: 1280, height: 720))
    }

    @Test func qualityOptionsSupportNonstandardResolutionsAndDeduplicateBitrateVariants() throws {
        let lowBitrate1080p = try #require(AKVideoQualityOption(
            resolution: CGSize(width: 1920, height: 1080),
            peakBitRate: 4_000_000
        ))
        let highBitrate1080p = try #require(AKVideoQualityOption(
            resolution: CGSize(width: 1920, height: 1080),
            peakBitRate: 6_000_000
        ))
        let custom900p = try #require(AKVideoQualityOption(
            resolution: CGSize(width: 1600, height: 900),
            averageBitRate: 2_500_000
        ))
        let p540 = try #require(AKVideoQualityOption(
            resolution: CGSize(width: 960, height: 540)
        ))

        let options = AKVideoQualityService.normalizedOptions(
            from: [lowBitrate1080p, highBitrate1080p, custom900p, p540]
        )

        #expect(options.map(\.title) == ["540p", "900p", "1080p"])
        #expect(options[1].resolutionDescription == "1600 × 900")
        #expect(options[1].preference == .maximumResolution(width: 1600, height: 900))
        #expect(options[2].peakBitRate == 6_000_000)
    }
}
