//
//   AKVideoQualityService.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@preconcurrency import AVFoundation
import Foundation
import Synchronization

// MARK: - AKVideoQualityPreference

/// A preferred maximum resolution for adaptive HLS playback.
///
/// AVPlayer treats a resolution as a ceiling. It may choose a lower rendition based on the
/// stream, device, and network conditions, so selecting a discovered option doesn't pin playback
/// to that exact rendition.
public enum AKVideoQualityPreference: Codable, Hashable, Identifiable, Sendable {
    /// Lets AVPlayer choose the rendition adaptively.
    case automatic
    /// Limits playback to the specified maximum pixel dimensions.
    case maximumResolution(width: Int, height: Int)

    /// Common maximum-resolution caps.
    public static let upTo480p = Self.maximumResolution(width: 854, height: 480)
    public static let upTo720p = Self.maximumResolution(width: 1280, height: 720)
    public static let upTo1080p = Self.maximumResolution(width: 1920, height: 1080)
    public static let upTo1440p = Self.maximumResolution(width: 2560, height: 1440)
    public static let upTo2160p = Self.maximumResolution(width: 3840, height: 2160)

    /// A stable identifier suitable for UI selection.
    public var id: String {
        switch self {
        case .automatic:
            "automatic"
        case let .maximumResolution(width, height):
            "maximum-\(width)x\(height)"
        }
    }

    /// A user-facing label for the preference.
    public var title: String {
        switch self {
        case .automatic:
            "Auto"
        case let .maximumResolution(width, height):
            "\(min(width, height))p"
        }
    }

    /// The resolution cap applied to the player item, or `nil` for automatic selection.
    public var maximumResolution: CGSize? {
        switch self {
        case .automatic:
            nil
        case let .maximumResolution(width, height):
            CGSize(width: width, height: height)
        }
    }
}

// MARK: - AKVideoQualityOption

/// A video resolution discovered in an HLS asset's variant list.
///
/// Multiple HLS variants at the same resolution are represented by one option. The option carries
/// the highest declared peak bitrate for that resolution, falling back to average bitrate.
/// AVPlayer remains responsible for selecting a playable variant.
public struct AKVideoQualityOption: Equatable, Hashable, Identifiable, Sendable {
    /// The rendition's presentation dimensions in pixels.
    public let resolution: CGSize

    /// The variant's average bitrate in bits per second, when declared.
    public let averageBitRate: Double?

    /// The variant's peak bitrate in bits per second, when declared.
    public let peakBitRate: Double?

    /// Creates an option for a positive, finite resolution.
    public init?(
        resolution: CGSize,
        averageBitRate: Double? = nil,
        peakBitRate: Double? = nil
    ) {
        guard resolution.width.isFinite,
              resolution.height.isFinite,
              resolution.width > 0,
              resolution.height > 0
        else {
            return nil
        }

        self.resolution = resolution
        self.averageBitRate = Self.validBitRate(averageBitRate)
        self.peakBitRate = Self.validBitRate(peakBitRate)
    }

    /// A stable identifier based on the rendition dimensions.
    public var id: String {
        "\(Int(resolution.width.rounded()))x\(Int(resolution.height.rounded()))"
    }

    /// A common quality label based on the shorter pixel dimension.
    public var title: String {
        "\(Int(min(resolution.width, resolution.height).rounded()))p"
    }

    /// Exact rendition dimensions formatted for display.
    public var resolutionDescription: String {
        "\(Int(resolution.width.rounded())) × \(Int(resolution.height.rounded()))"
    }

    /// The maximum-resolution preference corresponding to this option.
    public var preference: AKVideoQualityPreference {
        .maximumResolution(
            width: Int(resolution.width.rounded()),
            height: Int(resolution.height.rounded())
        )
    }

    private static func validBitRate(_ bitRate: Double?) -> Double? {
        guard let bitRate, bitRate.isFinite, bitRate > 0 else { return nil }
        return bitRate
    }
}

// MARK: - AKVideoQualityEvent

/// Events emitted when discovered rendition options, selection, or discovery errors change.
public enum AKVideoQualityEvent: Equatable, Sendable {
    /// The HLS rendition options changed.
    case availableOptionsDidChange([AKVideoQualityOption])
    /// The requested maximum-resolution preference changed.
    case selectedPreferenceDidChange(AKVideoQualityPreference)
    /// The most recent rendition discovery error changed.
    case discoveryErrorDidChange(String?)
}

// MARK: - AKVideoQualityError

/// Errors raised while selecting an HLS video-quality preference.
public enum AKVideoQualityError: Error, Equatable, LocalizedError, Sendable {
    /// The active item isn't an HLS asset.
    case unsupportedMedia
    /// A maximum resolution must have positive pixel dimensions.
    case invalidResolution

    public var errorDescription: String? {
        switch self {
        case .unsupportedMedia:
            "Video quality selection is only available for HLS media."
        case .invalidResolution:
            "The maximum video resolution must have positive dimensions."
        }
    }
}

// MARK: - AKVideoQualityServiceProtocol

/// Service for discovering HLS video renditions and applying adaptive resolution limits.
public protocol AKVideoQualityServiceProtocol: AnyObject, Sendable {
    /// Rendition resolutions declared by the current HLS asset.
    var availableOptions: [AKVideoQualityOption] { get }

    /// Automatic selection followed by the discovered rendition-resolution caps.
    var availablePreferences: [AKVideoQualityPreference] { get }

    /// The currently requested preference. This may differ from the rendition AVPlayer is using.
    var selectedPreference: AKVideoQualityPreference { get }

    /// The latest error encountered while discovering HLS renditions, if any.
    var discoveryError: String? { get }

    /// An asynchronous stream emitting option, selection, and discovery-error changes.
    var events: AsyncStream<AKVideoQualityEvent> { get }

    /// Applies a maximum-resolution preference to the current player item.
    ///
    /// - Throws: ``AKPlayerError/noItemToPlay`` if there is no active item, or
    ///   ``AKVideoQualityError`` if the media or resolution is unsupported.
    func select(_ preference: AKVideoQualityPreference) async throws
}

// MARK: - Internal Lifecycle Protocol

protocol AKVideoQualityLifecycleManaging: AnyObject, Sendable {
    /// Starts asynchronous rendition discovery and reapplies the current preference.
    func refreshForCurrentItem()
}

// MARK: - Implementation

/// Service managing HLS rendition discovery and AVPlayerItem's adaptive resolution preference.
public final class AKVideoQualityService: AKVideoQualityServiceProtocol,
    AKVideoQualityLifecycleManaging, @unchecked Sendable
{
    private struct State {
        var hasCurrentItem = false
        var supportsResolutionSelection = false
        var availableOptions: [AKVideoQualityOption] = []
        var selectedPreference: AKVideoQualityPreference = .automatic
        var discoveryError: String?
        var discoveryGeneration: UInt64 = 0
        var discoveryTask: Task<Void, Never>?
    }

    private weak var mediaManager: (any AKMediaManagerProtocol)?
    private let state = Mutex(State())
    private let eventBroadcaster = AKEventBroadcaster<AKVideoQualityEvent>()

    private var playerItem: AVPlayerItem? {
        mediaManager?.playerItem
    }

    public var availableOptions: [AKVideoQualityOption] {
        state.withLock { $0.availableOptions }
    }

    public var availablePreferences: [AKVideoQualityPreference] {
        state.withLock { state in
            guard state.hasCurrentItem else { return [] }
            return [.automatic] + state.availableOptions.map(\.preference)
        }
    }

    public var selectedPreference: AKVideoQualityPreference {
        state.withLock { $0.selectedPreference }
    }

    public var discoveryError: String? {
        state.withLock { $0.discoveryError }
    }

    public var events: AsyncStream<AKVideoQualityEvent> {
        eventBroadcaster.makeStream()
    }

    /// Initializes a service for the media manager that owns the active player item.
    public init(mediaManager: any AKMediaManagerProtocol) {
        self.mediaManager = mediaManager
    }

    deinit {
        let discoveryTask = state.withLock { $0.discoveryTask }
        discoveryTask?.cancel()
        eventBroadcaster.finish()
    }

    public func select(_ preference: AKVideoQualityPreference) async throws {
        guard let playerItem else {
            throw AKPlayerError.noItemToPlay
        }

        let supportsResolutionSelection = state.withLock { $0.supportsResolutionSelection }
        let maximumResolution: CGSize
        switch preference {
        case .automatic:
            maximumResolution = .zero
        case let .maximumResolution(width, height):
            guard supportsResolutionSelection else {
                throw AKVideoQualityError.unsupportedMedia
            }
            guard width > 0, height > 0 else {
                throw AKVideoQualityError.invalidResolution
            }
            maximumResolution = CGSize(width: width, height: height)
        }

        await MainActor.run {
            playerItem.preferredMaximumResolution = maximumResolution
        }

        let didChange = state.withLock { state -> Bool in
            guard state.selectedPreference != preference else { return false }
            state.selectedPreference = preference
            return true
        }

        if didChange {
            eventBroadcaster.send(.selectedPreferenceDidChange(preference))
        }
    }

    func refreshForCurrentItem() {
        let item = playerItem
        let url = mediaManager?.media?.url
        let pathExtension = url?.pathExtension.lowercased() ?? ""
        let isKnownHLS = pathExtension == "m3u8" || pathExtension == "m3u" || pathExtension == "movpkg"
        let shouldInspectVariants = isKnownHLS || pathExtension.isEmpty

        let generation = prepareForDiscovery(
            hasCurrentItem: item != nil,
            supportsResolutionSelection: isKnownHLS,
            availableOptions: [],
            discoveryError: nil
        )

        guard let item else {
            return
        }

        if !shouldInspectVariants {
            item.preferredMaximumResolution = .zero
            resetPreferenceIfNeeded()
            return
        }

        item.preferredMaximumResolution = selectedPreference.maximumResolution ?? .zero
        let itemIdentifier = ObjectIdentifier(item)
        let task = Task { [weak self, item] in
            do {
                let asset: AVURLAsset? = if let managerAsset = self?.mediaManager?.asset {
                    managerAsset
                } else {
                    await MainActor.run {
                        item.asset as? AVURLAsset
                    }
                }

                guard let asset else {
                    self?.finishDiscovery(
                        generation: generation,
                        itemIdentifier: itemIdentifier,
                        options: [],
                        supportsResolutionSelection: false,
                        error: AKVideoQualityError.unsupportedMedia.localizedDescription
                    )
                    return
                }

                let variants = try await asset.load(.variants)
                try Task.checkCancellation()
                let options = Self.normalizedOptions(from: variants.compactMap { variant in
                    guard let videoAttributes = variant.videoAttributes else { return nil }
                    return AKVideoQualityOption(
                        resolution: videoAttributes.presentationSize,
                        averageBitRate: variant.averageBitRate,
                        peakBitRate: variant.peakBitRate
                    )
                })
                let supportsSelection = isKnownHLS || !variants.isEmpty
                self?.finishDiscovery(
                    generation: generation,
                    itemIdentifier: itemIdentifier,
                    options: options,
                    supportsResolutionSelection: supportsSelection,
                    error: nil
                )
            } catch is CancellationError {
                return
            } catch {
                self?.finishDiscovery(
                    generation: generation,
                    itemIdentifier: itemIdentifier,
                    options: [],
                    supportsResolutionSelection: isKnownHLS,
                    error: error.localizedDescription
                )
            }
        }

        let previousTask = state.withLock { state -> Task<Void, Never>? in
            guard state.discoveryGeneration == generation else { return task }
            let previousTask = state.discoveryTask
            state.discoveryTask = task
            return previousTask
        }
        previousTask?.cancel()
    }

    private func prepareForDiscovery(
        hasCurrentItem: Bool,
        supportsResolutionSelection: Bool,
        availableOptions: [AKVideoQualityOption],
        discoveryError: String?
    ) -> UInt64 {
        let result = state.withLock { state -> (
            generation: UInt64,
            previousTask: Task<Void, Never>?,
            optionsChanged: Bool,
            errorChanged: Bool
        ) in
            state.discoveryGeneration &+= 1
            let optionsChanged =
                state.hasCurrentItem != hasCurrentItem
                    || state.supportsResolutionSelection != supportsResolutionSelection
                    || state.availableOptions != availableOptions
            let errorChanged = state.discoveryError != discoveryError
            let previousTask = state.discoveryTask
            state.discoveryTask = nil
            state.hasCurrentItem = hasCurrentItem
            state.supportsResolutionSelection = supportsResolutionSelection
            state.availableOptions = availableOptions
            state.discoveryError = discoveryError
            return (state.discoveryGeneration, previousTask, optionsChanged, errorChanged)
        }

        result.previousTask?.cancel()
        if result.optionsChanged {
            eventBroadcaster.send(.availableOptionsDidChange(availableOptions))
        }
        if result.errorChanged {
            eventBroadcaster.send(.discoveryErrorDidChange(discoveryError))
        }
        return result.generation
    }

    private func finishDiscovery(
        generation: UInt64,
        itemIdentifier: ObjectIdentifier,
        options: [AKVideoQualityOption],
        supportsResolutionSelection: Bool,
        error: String?
    ) {
        guard let playerItem, ObjectIdentifier(playerItem) == itemIdentifier else { return }

        let result = state.withLock { state -> (Bool, Bool) in
            guard state.discoveryGeneration == generation else { return (false, false) }
            let optionsChanged =
                state.availableOptions != options
                    || state.supportsResolutionSelection != supportsResolutionSelection
            let errorChanged = state.discoveryError != error
            state.supportsResolutionSelection = supportsResolutionSelection
            state.availableOptions = options
            state.discoveryError = error
            state.discoveryTask = nil
            return (optionsChanged, errorChanged)
        }

        if result.0 {
            eventBroadcaster.send(.availableOptionsDidChange(options))
        }
        if result.1 {
            eventBroadcaster.send(.discoveryErrorDidChange(error))
        }
    }

    private func resetPreferenceIfNeeded() {
        let didChange = state.withLock { state -> Bool in
            guard state.selectedPreference != .automatic else { return false }
            state.selectedPreference = .automatic
            return true
        }
        if didChange {
            eventBroadcaster.send(.selectedPreferenceDidChange(.automatic))
        }
    }

    static func normalizedOptions(
        from options: [AKVideoQualityOption]
    ) -> [AKVideoQualityOption] {
        var optionsByResolution: [String: AKVideoQualityOption] = [:]
        for option in options {
            guard let current = optionsByResolution[option.id] else {
                optionsByResolution[option.id] = option
                continue
            }
            let currentBitRate = current.peakBitRate ?? current.averageBitRate ?? 0
            let candidateBitRate = option.peakBitRate ?? option.averageBitRate ?? 0
            if candidateBitRate > currentBitRate {
                optionsByResolution[option.id] = option
            }
        }

        return optionsByResolution.values.sorted {
            if $0.resolution.width * $0.resolution.height
                != $1.resolution.width * $1.resolution.height
            {
                return $0.resolution.width * $0.resolution.height
                    < $1.resolution.width * $1.resolution.height
            }
            return $0.id < $1.id
        }
    }
}
