//
//   AKPlayable.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

/*
 https://developer.apple.com/documentation/avfoundation/avurlasset
 */

import AVFoundation
import Foundation
import MediaPlayer

// MARK: - AKPlayable Protocol

/// A protocol representing a playable media item with metadata and playback configuration.
public protocol AKPlayable: AnyObject, Equatable, CustomStringConvertible, Identifiable, Sendable
    where ID == URL
{
    /// The media asset's destination URL (file path or remote stream).
    var url: URL { get }

    /// The type classification of the media item (e.g., audio, video, stream).
    var type: AKMediaType { get }

    /// Optional custom pre-configured asset (e.g., for FairPlay DRM or custom ResourceLoader).
    var customAsset: AVURLAsset? { get }

    /// Optional custom pre-configured player item (e.g., for custom Video Composition).
    var customPlayerItem: AVPlayerItem? { get }

    /// The loaded URL asset generated from the media item.
    var asset: AVURLAsset? { get }

    /// The instantiated player item constructed from the asset.
    var playerItem: AVPlayerItem? { get }

    /// Optional dictionary options used when initializing the underlying `AVURLAsset`.
    var assetInitializationOptions: [String: Any]? { get }

    /// Optional asset properties to automatically load asynchronously prior to playback.
    var automaticallyLoadedAssetKeys: [AVPartialAsyncProperty<AVAsset>]? { get }

    /// Optional static Now Playing metadata associated with the media.
    var staticMetadata: (any AKNowPlayableStaticMetadataProtocol)? { get }

    /// Optional canonical identifier used for cross-device watch history and bookmark sync.
    var syncID: String? { get }

    /// The cache policy for this media item.
    var cachePolicy: AKMediaCachePolicy { get }

    /// Optional cache manager instance.
    var cacheManager: (any AKMediaCacheProtocol)? { get }

    /// The live edge threshold in seconds. Defaults to `4.0` seconds for live streams, and `nil`
    /// for non-live media.
    var liveEdgeThreshold: TimeInterval? { get }

    /// Optional FairPlay Streaming (FPS) DRM configuration settings.
    var fairPlayConfiguration: AKFairPlayConfiguration? { get }

    /// Optional FairPlay DRM key session handler.
    var fairPlayHandler: (any AKFairPlayHandlerProtocol)? { get }

    /// Optional custom time-pitch algorithm for this media item, overriding the player
    /// configuration.
    var audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm? { get }

    /// Indicates whether the media item represents audio-only content.
    var isAudioOnly: Bool { get }

    /// Indicates whether the media item is a live stream.
    func isLive() -> Bool

    /// Updates the static Now Playing metadata for the media item.
    func updateMetadata(_ staticMetadata: any AKNowPlayableStaticMetadataProtocol)
}

// MARK: - Default Property Implementations

public extension AKPlayable {
    /// A stable identifier for the playable media item, based on its backing URL.
    var id: URL {
        url
    }

    /// Default FairPlay configuration (returns `nil`).
    var fairPlayConfiguration: AKFairPlayConfiguration? {
        nil
    }

    /// Default FairPlay handler (returns `nil`).
    var fairPlayHandler: (any AKFairPlayHandlerProtocol)? {
        nil
    }

    /// Default custom AVURLAsset instance (returns `nil`).
    var customAsset: AVURLAsset? {
        nil
    }

    /// Default custom AVPlayerItem instance (returns `nil`).
    var customPlayerItem: AVPlayerItem? {
        nil
    }

    /// Default custom initialization options for AVURLAsset (returns `nil`).
    var assetInitializationOptions: [String: Any]? {
        nil
    }

    /// Default keys automatically preloaded on the asset (returns `nil`).
    var automaticallyLoadedAssetKeys: [AVPartialAsyncProperty<AVAsset>]? {
        nil
    }

    /// Default static Now Playing metadata (returns `nil`).
    var staticMetadata: (any AKNowPlayableStaticMetadataProtocol)? {
        nil
    }

    /// Default cross-device sync identifier (returns `nil`).
    var syncID: String? {
        nil
    }

    /// Default media caching policy (`.useCacheIfAvailable`).
    var cachePolicy: AKMediaCachePolicy {
        .useCacheIfAvailable
    }

    /// Default custom media cache manager (returns `nil`).
    var cacheManager: (any AKMediaCacheProtocol)? {
        nil
    }

    /// Default tolerance threshold in seconds from live edge for live streams.
    var liveEdgeThreshold: TimeInterval? {
        isLive() ? 4.0 : nil
    }

    /// Default time-pitch algorithm override (returns `nil`, using player configuration).
    var audioTimePitchAlgorithm: AKAudioTimePitchAlgorithm? {
        nil
    }
}

// MARK: - Equatable Implementation

public extension AKPlayable {
    /// Compares two instances of `AKPlayable` for identity or equality of URL and media type.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs === rhs || (lhs.url == rhs.url && lhs.type == rhs.type)
    }

    /// Checks if this playable media is equal to another existential `AKPlayable` instance.
    func isEqual(to other: any AKPlayable) -> Bool {
        self === other || (url == other.url && type == other.type)
    }
}

// MARK: - CustomStringConvertible Defaults

public extension AKPlayable {
    /// A textual description of the media item including URL and type.
    var description: String {
        "url: \(url.description) | type: \(type.description)"
    }
}

// MARK: - Live Stream Helpers

public extension AKPlayable {
    /// Determines whether the media item is a live stream based on its media type or duration.
    func isLive() -> Bool {
        if case let AKMediaType.stream(isLive) = type, isLive {
            return true
        }
        return playerItem?.duration.isIndefinite == true
    }
}

// MARK: - Network and Storage Helpers

public extension AKPlayable {
    /// Indicates whether the media item is stored locally on device.
    func isLocal() -> Bool {
        url.isFileURL
    }

    /// Indicates whether the media item is streamed over a network protocol.
    func isOverNetwork() -> Bool {
        guard !url.isFileURL else { return false }
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "rtsp", "rtmp"].contains(scheme)
    }
}

// MARK: - Playback Rate Capabilities

public extension AKPlayable {
    /// Indicates whether the media item supports fast-forward playback rates (> 1.0).
    var canPlayFastForward: Bool {
        playerItem?.canPlayFastForward ?? true
    }

    /// Indicates whether the media item supports slow-forward playback rates (0.0 < rate < 1.0).
    var canPlaySlowForward: Bool {
        playerItem?.canPlaySlowForward ?? true
    }

    /// Indicates whether the media item supports fast reverse playback rates (< -1.0).
    var canPlayFastReverse: Bool {
        playerItem?.canPlayFastReverse ?? false
    }

    /// Indicates whether the media item supports slow reverse playback rates (-1.0 < rate < 0.0).
    var canPlaySlowReverse: Bool {
        playerItem?.canPlaySlowReverse ?? false
    }

    /// Indicates whether the media item supports reverse playback (-1.0).
    var canPlayReverse: Bool {
        playerItem?.canPlayReverse ?? false
    }
}
