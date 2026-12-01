//
//   AKSubtitleOutputService.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@preconcurrency import AVFoundation
import Foundation
import Synchronization

// MARK: - Delegate Push Handler

private final class AKLegibleOutputPushDelegateHandler: NSObject,
    AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable
{
    private let onStrings: @Sendable ([NSAttributedString], CMTime) -> Void

    init(onStrings: @escaping @Sendable ([NSAttributedString], CMTime) -> Void) {
        self.onStrings = onStrings
        super.init()
    }

    func legibleOutput(
        _: AVPlayerItemLegibleOutput,
        didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers _: [Any],
        forItemTime itemTime: CMTime
    ) {
        onStrings(strings, itemTime)
    }
}

// MARK: - AKSubtitleOutputService

/// Thread-safe service for intercepting active subtitles and closed captions in real-time
/// using AVFoundation's `AVPlayerItemLegibleOutput`.
public final class AKSubtitleOutputService: NSObject, AKSubtitleOutputServiceProtocol,
    AKSubtitleOutputLifecycleManaging, @unchecked Sendable
{
    // MARK: - Internal State

    private struct State {
        var isRunning = false
        var currentCue: AKSubtitleCue?
        var cueHistory: [AKSubtitleCue] = []
        var suppressesPlayerRendering = true
        weak var attachedPlayerItem: AVPlayerItem?
        var extractionTask: Task<Void, Never>?
    }

    private let state = Mutex<State>(State())

    // MARK: - Dependencies

    private weak var mediaManager: (any AKMediaManagerProtocol)?
    private let legibleOutput = AVPlayerItemLegibleOutput()
    private var pushHandler: AKLegibleOutputPushDelegateHandler?
    private let callbackQueue = DispatchQueue(label: "com.akplayer.subtitleOutputQueue")

    // MARK: - Events

    private let eventsBroadcaster = AKEventBroadcaster<AKSubtitleEvent>()

    public var events: AsyncStream<AKSubtitleEvent> {
        eventsBroadcaster.makeStream()
    }

    // MARK: - Properties

    public var isRunning: Bool {
        state.withLock { $0.isRunning }
    }

    public var currentCue: AKSubtitleCue? {
        state.withLock { $0.currentCue }
    }

    public var cueHistory: [AKSubtitleCue] {
        state.withLock { $0.cueHistory }
    }

    public var suppressesPlayerRendering: Bool {
        get { state.withLock { $0.suppressesPlayerRendering } }
        set {
            state.withLock { $0.suppressesPlayerRendering = newValue }
            legibleOutput.suppressesPlayerRendering = newValue
        }
    }

    // MARK: - Initialization & Deinitialization

    public init(mediaManager: any AKMediaManagerProtocol) {
        defer {
            AKLogger.logInit(self)
        }
        self.mediaManager = mediaManager
        super.init()

        legibleOutput.suppressesPlayerRendering = true

        let handler = AKLegibleOutputPushDelegateHandler { [weak self] strings, itemTime in
            self?.handleLegibleStrings(strings, at: itemTime)
        }
        self.pushHandler = handler
        legibleOutput.setDelegate(handler, queue: callbackQueue)
    }

    deinit {
        let (attachedItem, taskToCancel) = state.withLock { state -> (
            AVPlayerItem?,
            Task<Void, Never>?
        ) in
            state.isRunning = false
            let item = state.attachedPlayerItem
            state.attachedPlayerItem = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (item, task)
        }
        taskToCancel?.cancel()
        if let attachedItem {
            Task { @MainActor [legibleOutput] in
                if attachedItem.outputs.contains(where: { $0 === legibleOutput }) {
                    attachedItem.remove(legibleOutput)
                }
            }
        }
        eventsBroadcaster.finish()
        AKLogger.logDeinit(
            String(describing: Self.self),
            pointer: Unmanaged.passUnretained(self)
        )
    }

    // MARK: - Control Methods

    public func start() {
        let shouldStart: Bool = state.withLock { state in
            if state.isRunning {
                return false
            }
            state.isRunning = true
            return true
        }
        guard shouldStart else { return }

        eventsBroadcaster.send(.isRunningDidChange(true))

        if let playerItem = mediaManager?.playerItem {
            attach(to: playerItem)
        }
    }

    public func stop() {
        let (itemToDetach, taskToCancel): (AVPlayerItem?, Task<Void, Never>?) = state
            .withLock { state in
                if !state.isRunning {
                    return (nil, nil)
                }
                state.isRunning = false
                state.currentCue = nil
                let item = state.attachedPlayerItem
                state.attachedPlayerItem = nil
                let task = state.extractionTask
                state.extractionTask = nil
                return (item, task)
            }
        taskToCancel?.cancel()

        if let itemToDetach {
            Task { @MainActor [legibleOutput] in
                if itemToDetach.outputs.contains(where: { $0 === legibleOutput }) {
                    itemToDetach.remove(legibleOutput)
                }
            }
        }

        eventsBroadcaster.send(.cueDidChange(nil))
        eventsBroadcaster.send(.isRunningDidChange(false))
    }

    public func clearCue() {
        state.withLock { $0.currentCue = nil }
        eventsBroadcaster.send(.cueDidChange(nil))
    }

    public func clearCueHistory() {
        let taskToCancel = state.withLock { state -> Task<Void, Never>? in
            state.cueHistory.removeAll()
            let task = state.extractionTask
            state.extractionTask = nil
            return task
        }
        taskToCancel?.cancel()
        eventsBroadcaster.send(.cueHistoryDidChange([]))
    }

    // MARK: - Lifecycle Management

    func attach(to playerItem: AVPlayerItem) {
        let previousTask: Task<Void, Never>? = state.withLock { state in
            guard state.isRunning else { return nil }
            state.attachedPlayerItem = playerItem
            let prev = state.extractionTask
            state.extractionTask = nil
            return prev
        }
        previousTask?.cancel()

        guard isRunning else { return }

        Task { @MainActor [legibleOutput] in
            if !playerItem.outputs.contains(where: { $0 === legibleOutput }) {
                playerItem.add(legibleOutput)
            }
        }

        let extraction = Task { @MainActor [weak self, weak playerItem] in
            guard let self, let playerItem,
                  let urlAsset = playerItem.asset as? AVURLAsset,
                  urlAsset.url.isFileURL else { return }
            let embedded = await Self.extractEmbeddedCues(from: urlAsset)
            guard !Task.isCancelled, !embedded.isEmpty else { return }
            let attachedMatches = self.state.withLock { $0.attachedPlayerItem === playerItem }
            guard attachedMatches else { return }
            self.mergeCuesIntoHistory(embedded)
        }
        state.withLock { $0.extractionTask = extraction }
    }

    func detach(from playerItem: AVPlayerItem?) {
        guard let playerItem else { return }
        let taskToCancel = state.withLock { state -> Task<Void, Never>? in
            if state.attachedPlayerItem === playerItem {
                state.attachedPlayerItem = nil
            }
            let task = state.extractionTask
            state.extractionTask = nil
            return task
        }
        taskToCancel?.cancel()
        Task { @MainActor [legibleOutput] in
            if playerItem.outputs.contains(where: { $0 === legibleOutput }) {
                playerItem.remove(legibleOutput)
            }
        }
    }

    func resetSession() {
        let taskToCancel = state.withLock { state -> Task<Void, Never>? in
            state.currentCue = nil
            state.cueHistory.removeAll()
            state.attachedPlayerItem = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return task
        }
        taskToCancel?.cancel()
        eventsBroadcaster.send(.cueDidChange(nil))
        eventsBroadcaster.send(.cueHistoryDidChange([]))
    }

    // MARK: - Transcript Recording & Embedded Extraction

    @discardableResult
    func recordCue(_ cue: AKSubtitleCue) -> Bool {
        mergeCuesIntoHistory([cue])
    }

    @discardableResult
    private func mergeCuesIntoHistory(_ incoming: [AKSubtitleCue]) -> Bool {
        let validIncoming = incoming.filter { !$0.isEmpty }
        guard !validIncoming.isEmpty else { return false }

        let updated: [AKSubtitleCue]? = state.withLock { state in
            var changed = false
            for cue in validIncoming {
                let start = cue.itemTime.seconds.isFinite ? max(0, cue.itemTime.seconds) : 0
                let cleanText = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let duplicate = state.cueHistory.contains { existing in
                    let existingStart = existing.itemTime.seconds.isFinite ? max(
                        0,
                        existing.itemTime.seconds
                    ) : 0
                    return abs(existingStart - start) < 0.25
                        && existing.text
                        .trimmingCharacters(in: .whitespacesAndNewlines) == cleanText
                }
                if !duplicate {
                    state.cueHistory.append(cue)
                    changed = true
                }
            }
            guard changed else { return nil }
            state.cueHistory.sort {
                let lhs = $0.itemTime.seconds.isFinite ? $0.itemTime.seconds : 0
                let rhs = $1.itemTime.seconds.isFinite ? $1.itemTime.seconds : 0
                return lhs < rhs
            }
            return state.cueHistory
        }

        if let updated {
            eventsBroadcaster.send(.cueHistoryDidChange(updated))
            return true
        }
        return false
    }

    private nonisolated static func extractEmbeddedCues(from asset: AVAsset) async
        -> [AKSubtitleCue]
    {
        let candidateTypes: [AVMediaType] = [.subtitle, .closedCaption, .text]
        var tracks: [AVAssetTrack] = []
        for mediaType in candidateTypes {
            if let loaded = try? await asset.loadTracks(withMediaType: mediaType) {
                tracks.append(contentsOf: loaded)
            }
        }
        guard let track = tracks.first else { return [] }
        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var cues: [AKSubtitleCue] = []
        while reader.status == .reading, let sampleBuffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                break
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let start = pts.seconds
            let durationSeconds = CMSampleBufferGetDuration(sampleBuffer).seconds
            guard start.isFinite, start >= 0 else { continue }

            if let text = decodeSubtitleText(from: sampleBuffer), !text.isEmpty {
                let resolvedDuration = (durationSeconds.isFinite && durationSeconds > 0) ?
                    durationSeconds : nil
                cues.append(AKSubtitleCue(text: text, itemTime: pts, duration: resolvedDuration))
            }
        }
        return cues
    }

    private static func decodeSubtitleText(from sampleBuffer: CMSampleBuffer) -> String? {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr, let dataPointer, totalLength > 0 else {
            return nil
        }

        let rawData = Data(bytes: dataPointer, count: totalLength)
        if totalLength >= 2 {
            let textLength = Int(UInt16(rawData[0]) << 8 | UInt16(rawData[1]))
            if textLength > 0, 2 + textLength <= totalLength {
                let slice = rawData.subdata(in: 2 ..< (2 + textLength))
                if let decoded = String(data: slice, encoding: .utf8) {
                    return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if let plain = String(data: rawData, encoding: .utf8) {
            let cleaned = plain
                .trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    // MARK: - Private Processing

    private func handleLegibleStrings(_ strings: [NSAttributedString], at itemTime: CMTime) {
        guard isRunning else { return }

        let nonEmptyStrings = strings.filter {
            !$0.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        if nonEmptyStrings.isEmpty {
            state.withLock { $0.currentCue = nil }
            eventsBroadcaster.send(.cueDidChange(nil))
        } else {
            let combinedText = nonEmptyStrings.map(\.string).joined(separator: "\n")
            let mutable = NSMutableAttributedString()
            for (idx, str) in nonEmptyStrings.enumerated() {
                if idx > 0 {
                    mutable.append(NSAttributedString(string: "\n"))
                }
                mutable.append(str)
            }
            let attributed = AttributedString(mutable)
            let cue = AKSubtitleCue(
                text: combinedText,
                attributedText: attributed,
                itemTime: itemTime
            )
            state.withLock { $0.currentCue = cue }
            eventsBroadcaster.send(.cueDidChange(cue))
            recordCue(cue)
        }
    }
}
