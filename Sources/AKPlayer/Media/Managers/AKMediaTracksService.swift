//
//   AKMediaTracksService.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import Synchronization

// MARK: - Sendable AVFoundation Transfer Wrappers

private struct RawTrackSnapshot: @unchecked Sendable {
    let assetTrack: AVAssetTrack
    let isEnabled: Bool
}

private struct RawPlayerItemSnapshot: @unchecked Sendable {
    let presentationSize: CGSize
    let isReady: Bool
    let asset: AVAsset
    let tracks: [RawTrackSnapshot]
}

// MARK: - AKMediaTracksService

/// Thread-safe service that inspects underlying `AVAssetTrack` and `AVPlayerItemTrack` metadata
/// independently of user-selectable `AVMediaSelectionGroup` options.
public final class AKMediaTracksService: AKMediaTracksServiceProtocol,
    AKMediaTracksLifecycleManaging, @unchecked Sendable
{
    // MARK: - Internal State

    private struct State {
        var tracks: [AKMediaTrack] = []
        var hasVideoTracks: Bool?
        var hasAudioTracks: Bool?
        var loadTask: Task<Void, Never>?
        var sessionToken: UInt64 = 0
    }

    // MARK: - Properties

    private weak var mediaManager: (any AKMediaManagerProtocol)?
    private let state = Mutex(State())
    private let eventBroadcaster = AKEventBroadcaster<AKMediaTracksEvent>()

    /// All inspected tracks for the active media item.
    public var tracks: [AKMediaTrack] {
        state.withLock { $0.tracks }
    }

    /// Inspected visual/video tracks for the active media item.
    public var videoTracks: [AKMediaTrack] {
        state.withLock { $0.tracks.filter(\.isVideo) }
    }

    /// Inspected audio tracks for the active media item.
    public var audioTracks: [AKMediaTrack] {
        state.withLock { $0.tracks.filter(\.isAudio) }
    }

    /// Indicates whether track inspection has completed and detected video tracks (`true`/`false`),
    /// or `nil` while tracks have not yet loaded.
    public var hasVideoTracks: Bool? {
        state.withLock { $0.hasVideoTracks }
    }

    /// Indicates whether track inspection has completed and detected audio tracks (`true`/`false`),
    /// or `nil` while tracks have not yet loaded.
    public var hasAudioTracks: Bool? {
        state.withLock { $0.hasAudioTracks }
    }

    /// Asynchronous stream emitting track inspection updates.
    public var events: AsyncStream<AKMediaTracksEvent> {
        eventBroadcaster.makeStream()
    }

    // MARK: - Initialization & Cleanup

    /// Initializes a new track-inspection service for the given media manager.
    /// - Parameter mediaManager: The parent media manager owning the asset and player item.
    public init(mediaManager: any AKMediaManagerProtocol) {
        defer {
            AKLogger.logInit(self)
        }
        self.mediaManager = mediaManager
    }

    deinit {
        state.withLock {
            $0.loadTask?.cancel()
        }
        eventBroadcaster.finish()
        AKLogger.logDeinit(
            String(describing: Self.self),
            pointer: Unmanaged.passUnretained(self)
        )
    }

    // MARK: - Lifecycle Management

    /// Inspects tracks directly from the loaded asset before or alongside item readiness.
    public func loadTracksFromAsset() async {
        guard let asset = mediaManager?.asset else { return }
        let token = state.withLock { $0.sessionToken }

        guard let avTracks = try? await asset.load(.tracks),
              !Task.isCancelled
        else { return }

        let builtTracks = await buildTracks(
            avTracks.map { RawTrackSnapshot(assetTrack: $0, isEnabled: true) }
        )
        guard !Task.isCancelled, !builtTracks.isEmpty else { return }

        let hasVideo = builtTracks.contains(where: \.isVideo)
        let hasAudio = builtTracks.contains(where: \.isAudio)
        applyInspectionResult(
            tracks: builtTracks,
            hasVideo: hasVideo,
            hasAudio: hasAudio,
            sessionToken: token,
            onlyIfUnresolved: true
        )
    }

    /// Refreshes track inspection state from the active player item.
    public func refreshFromPlayerItem(_ playerItem: AVPlayerItem) {
        scheduleRefresh(for: playerItem)
    }

    /// Resets cached tracks and cancels in-flight inspection tasks.
    public func resetSession() {
        let shouldEmitHasVideoReset = state.withLock { s -> Bool in
            s.sessionToken &+= 1
            s.loadTask?.cancel()
            s.loadTask = nil

            let hadTracks = !s.tracks.isEmpty
            let hadVideoFlag = s.hasVideoTracks != nil
            s.tracks.removeAll()
            s.hasVideoTracks = nil
            s.hasAudioTracks = nil
            if hadTracks {
                eventBroadcaster.send(.tracksDidChange([]))
            }
            return hadVideoFlag
        }

        if shouldEmitHasVideoReset {
            eventBroadcaster.send(.hasVideoTracksDidChange(nil))
        }
    }

    // MARK: - Inspection Helpers

    private func scheduleRefresh(for item: AVPlayerItem) {
        let token = state.withLock { $0.sessionToken }
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.refresh(from: item, sessionToken: token)
        }

        state.withLock {
            $0.loadTask?.cancel()
            $0.loadTask = task
        }
    }

    private func refresh(from item: AVPlayerItem, sessionToken: UInt64) async {
        let snapshot = await MainActor.run {
            let itemTracks = item.tracks.compactMap { playerItemTrack -> RawTrackSnapshot? in
                guard let assetTrack = playerItemTrack.assetTrack else { return nil }
                return RawTrackSnapshot(
                    assetTrack: assetTrack,
                    isEnabled: playerItemTrack.isEnabled
                )
            }
            return RawPlayerItemSnapshot(
                presentationSize: item.presentationSize,
                isReady: item.status == .readyToPlay,
                asset: item.asset,
                tracks: itemTracks
            )
        }
        guard !Task.isCancelled else { return }

        var rawTracks = snapshot.tracks
        if rawTracks.isEmpty, snapshot.isReady {
            let loadedAssetTracks = await (try? snapshot.asset.load(.tracks)) ?? []
            guard !Task.isCancelled else { return }
            rawTracks = loadedAssetTracks.map { RawTrackSnapshot(assetTrack: $0, isEnabled: true) }
        }

        let builtTracks = await buildTracks(rawTracks)
        guard !Task.isCancelled else { return }

        let hasVideoFromSize = snapshot.presentationSize.width > 0 && snapshot.presentationSize
            .height > 0
        let resolvedHasVideo: Bool?
        let resolvedHasAudio: Bool?

        if !builtTracks.isEmpty {
            resolvedHasVideo = hasVideoFromSize || builtTracks.contains(where: \.isVideo)
            resolvedHasAudio = builtTracks.contains(where: \.isAudio)
        } else if hasVideoFromSize {
            resolvedHasVideo = true
            resolvedHasAudio = nil
        } else if snapshot.isReady {
            resolvedHasVideo = false
            resolvedHasAudio = false
        } else {
            return
        }

        applyInspectionResult(
            tracks: builtTracks,
            hasVideo: resolvedHasVideo,
            hasAudio: resolvedHasAudio,
            sessionToken: sessionToken,
            onlyIfUnresolved: false
        )
    }

    private func buildTracks(_ snapshots: [RawTrackSnapshot]) async -> [AKMediaTrack] {
        var result: [AKMediaTrack] = []
        result.reserveCapacity(snapshots.count)

        for snapshot in snapshots {
            if Task.isCancelled {
                return []
            }
            let assetTrack = snapshot.assetTrack
            let mediaType = AKAssetTrackMediaType(assetTrack.mediaType)
            let loaded = try? await assetTrack.load(
                .isPlayable,
                .naturalSize,
                .nominalFrameRate,
                .estimatedDataRate,
                .languageCode
            )

            result.append(
                AKMediaTrack(
                    id: assetTrack.trackID,
                    mediaType: mediaType,
                    isEnabled: snapshot.isEnabled,
                    isPlayable: loaded?.0 ?? true,
                    naturalSize: loaded?.1 ?? .zero,
                    nominalFrameRate: loaded?.2 ?? 0,
                    estimatedDataRate: loaded?.3 ?? 0,
                    languageCode: loaded?.4
                )
            )
        }

        return result
    }

    private func applyInspectionResult(
        tracks newTracks: [AKMediaTrack],
        hasVideo: Bool?,
        hasAudio: Bool?,
        sessionToken: UInt64,
        onlyIfUnresolved: Bool
    ) {
        let emissions = state.withLock { s -> (emitTracks: [AKMediaTrack]?, emitHasVideo: Bool?) in
            guard s.sessionToken == sessionToken else { return (nil, nil) }
            if onlyIfUnresolved, s.hasVideoTracks != nil, !s.tracks.isEmpty {
                return (nil, nil)
            }

            let tracksChanged = !newTracks.isEmpty && s.tracks != newTracks
            let hasVideoChanged = hasVideo != nil && s.hasVideoTracks != hasVideo

            if tracksChanged {
                s.tracks = newTracks
            }
            if hasVideoChanged {
                s.hasVideoTracks = hasVideo
            }
            if let hasAudio {
                s.hasAudioTracks = hasAudio
            }

            return (
                emitTracks: tracksChanged ? newTracks : nil,
                emitHasVideo: hasVideoChanged ? hasVideo : nil
            )
        }

        if let emitTracks = emissions.emitTracks {
            eventBroadcaster.send(.tracksDidChange(emitTracks))
        }
        if let emitHasVideo = emissions.emitHasVideo {
            eventBroadcaster.send(.hasVideoTracksDidChange(emitHasVideo))
        }
    }
}
