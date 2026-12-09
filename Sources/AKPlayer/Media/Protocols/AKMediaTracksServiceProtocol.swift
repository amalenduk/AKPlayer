//
//   AKMediaTracksServiceProtocol.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import AVFoundation
import Foundation

// MARK: - AKMediaTracksServiceProtocol

/// Protocol defining inspection and observation of underlying container and player-item media
/// tracks (`video`, `audio`, `subtitle`, etc.).
public protocol AKMediaTracksServiceProtocol: AnyObject, Sendable {
    /// All inspected tracks for the active media item.
    var tracks: [AKMediaTrack] { get }

    /// Inspected visual/video tracks for the active media item.
    var videoTracks: [AKMediaTrack] { get }

    /// Inspected audio tracks for the active media item.
    var audioTracks: [AKMediaTrack] { get }

    /// Indicates whether track inspection has completed and detected video tracks (`true`/`false`),
    /// or `nil` while tracks have not yet loaded.
    var hasVideoTracks: Bool? { get }

    /// Indicates whether track inspection has completed and detected audio tracks (`true`/`false`),
    /// or `nil` while tracks have not yet loaded.
    var hasAudioTracks: Bool? { get }

    /// Asynchronous stream emitting track inspection updates.
    var events: AsyncStream<AKMediaTracksEvent> { get }
}

// MARK: - Internal Lifecycle Protocol

/// Internal lifecycle management contract for `AKMediaTracksService`.
protocol AKMediaTracksLifecycleManaging: AnyObject, Sendable {
    /// Inspects tracks directly from the loaded asset before or alongside item readiness.
    func loadTracksFromAsset() async

    /// Refreshes track inspection state from the active player item.
    func refreshFromPlayerItem(_ playerItem: AVPlayerItem)

    /// Resets cached tracks and cancels in-flight inspection tasks.
    func resetSession()
}
