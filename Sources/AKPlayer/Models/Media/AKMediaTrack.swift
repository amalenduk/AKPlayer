//
//   AKMediaTrack.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import CoreGraphics
import Foundation

// MARK: - AKAssetTrackMediaType

/// Normalized media type classification for an underlying `AVAssetTrack` or `AVPlayerItemTrack`.
public enum AKAssetTrackMediaType: String, Sendable, Hashable, Codable {
    /// Visual video track.
    case video
    /// Audible audio track.
    case audio
    /// Legible subtitle track.
    case subtitle
    /// Closed-caption track.
    case closedCaption
    /// Timed metadata track.
    case metadata
    /// Muxed audio+video track.
    case muxed
    /// Timecode track.
    case timecode
    /// Other specialized track type.
    case other

    /// Maps an AVFoundation `AVMediaType` to an `AKAssetTrackMediaType`.
    public init(_ avMediaType: AVMediaType) {
        switch avMediaType {
        case .video:
            self = .video
        case .audio:
            self = .audio
        case .subtitle:
            self = .subtitle
        case .closedCaption:
            self = .closedCaption
        case .metadata:
            self = .metadata
        case .muxed:
            self = .muxed
        case .timecode:
            self = .timecode
        default:
            self = .other
        }
    }
}

// MARK: - AKMediaTrack

/// Snapshot of an inspected container or player-item track in an active media asset.
public struct AKMediaTrack: Identifiable, Equatable, Hashable, Sendable {
    /// Persistent AVFoundation track identifier.
    public let id: CMPersistentTrackID

    /// Normalized track media type (`video`, `audio`, `subtitle`, etc.).
    public let mediaType: AKAssetTrackMediaType

    /// Indicates whether the track is currently enabled on the player item.
    public let isEnabled: Bool

    /// Indicates whether the track is playable by AVFoundation.
    public let isPlayable: Bool

    /// Natural pixel dimensions for visual tracks (`.zero` for non-visual tracks).
    public let naturalSize: CGSize

    /// Nominal frame rate in frames per second for video tracks.
    public let nominalFrameRate: Float

    /// Estimated bitrate in bits per second, when reported by the container.
    public let estimatedDataRate: Float

    /// BCP-47 or ISO language code associated with the track, if present.
    public let languageCode: String?

    /// Creates a new track snapshot.
    public init(
        id: CMPersistentTrackID,
        mediaType: AKAssetTrackMediaType,
        isEnabled: Bool = true,
        isPlayable: Bool = true,
        naturalSize: CGSize = .zero,
        nominalFrameRate: Float = 0,
        estimatedDataRate: Float = 0,
        languageCode: String? = nil
    ) {
        self.id = id
        self.mediaType = mediaType
        self.isEnabled = isEnabled
        self.isPlayable = isPlayable
        self.naturalSize = naturalSize
        self.nominalFrameRate = nominalFrameRate
        self.estimatedDataRate = estimatedDataRate
        self.languageCode = languageCode
    }

    /// Convenience flag indicating whether this track carries visual video frames.
    public var isVideo: Bool {
        mediaType == .video || mediaType == .muxed
    }

    /// Convenience flag indicating whether this track carries audio samples.
    public var isAudio: Bool {
        mediaType == .audio || mediaType == .muxed
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(mediaType)
        hasher.combine(isEnabled)
        hasher.combine(isPlayable)
        hasher.combine(naturalSize.width)
        hasher.combine(naturalSize.height)
        hasher.combine(nominalFrameRate)
        hasher.combine(estimatedDataRate)
        hasher.combine(languageCode)
    }
}
