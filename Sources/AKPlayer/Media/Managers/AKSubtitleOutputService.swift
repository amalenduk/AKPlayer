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
        var pendingSyncTask: Task<Void, Never>?
        var extractionTask: Task<Void, Never>?
        var extractionGeneration: UInt64 = 0
        var activeSelectionKey: String?
        var didExplicitlyDeselectLegible = false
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
        let (attachedItem, pendingSync, taskToCancel) = state.withLock { state -> (
            AVPlayerItem?,
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            state.isRunning = false
            state.extractionGeneration &+= 1
            let item = state.attachedPlayerItem
            state.attachedPlayerItem = nil
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (item, sync, task)
        }
        pendingSync?.cancel()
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
        let (itemToDetach, pendingSync, taskToCancel): (
            AVPlayerItem?,
            Task<Void, Never>?,
            Task<Void, Never>?
        ) = state.withLock { state in
            if !state.isRunning {
                return (nil, nil, nil)
            }
            state.isRunning = false
            state.currentCue = nil
            state.activeSelectionKey = nil
            state.extractionGeneration &+= 1
            let item = state.attachedPlayerItem
            state.attachedPlayerItem = nil
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (item, sync, task)
        }
        pendingSync?.cancel()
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
        let (pendingSync, taskToCancel) = state.withLock { state -> (
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            state.cueHistory.removeAll()
            state.activeSelectionKey = nil
            state.extractionGeneration &+= 1
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (sync, task)
        }
        pendingSync?.cancel()
        taskToCancel?.cancel()
        eventsBroadcaster.send(.cueHistoryDidChange([]))
    }

    // MARK: - Lifecycle Management

    func attach(to playerItem: AVPlayerItem) {
        let (previousSync, previousTask) = state.withLock { state -> (
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            guard state.isRunning else { return (nil, nil) }
            state.attachedPlayerItem = playerItem
            state.activeSelectionKey = nil
            state.didExplicitlyDeselectLegible = false
            state.extractionGeneration &+= 1
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let prev = state.extractionTask
            state.extractionTask = nil
            return (sync, prev)
        }
        previousSync?.cancel()
        previousTask?.cancel()

        guard isRunning else { return }

        Task { @MainActor [legibleOutput] in
            if !playerItem.outputs.contains(where: { $0 === legibleOutput }) {
                playerItem.add(legibleOutput)
            }
        }

        syncExtractionForSelectedTrack(forceRestart: false)
    }

    func detach(from playerItem: AVPlayerItem?) {
        guard let playerItem else { return }
        let (pendingSync, taskToCancel) = state.withLock { state -> (
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            if state.attachedPlayerItem === playerItem {
                state.attachedPlayerItem = nil
                state.activeSelectionKey = nil
                state.extractionGeneration &+= 1
            }
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (sync, task)
        }
        pendingSync?.cancel()
        taskToCancel?.cancel()
        Task { @MainActor [legibleOutput] in
            if playerItem.outputs.contains(where: { $0 === legibleOutput }) {
                playerItem.remove(legibleOutput)
            }
        }
    }

    func resetSession() {
        let (pendingSync, taskToCancel) = state.withLock { state -> (
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            state.currentCue = nil
            state.cueHistory.removeAll()
            state.attachedPlayerItem = nil
            state.activeSelectionKey = nil
            state.didExplicitlyDeselectLegible = false
            state.extractionGeneration &+= 1
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (sync, task)
        }
        pendingSync?.cancel()
        taskToCancel?.cancel()
        eventsBroadcaster.send(.cueDidChange(nil))
        eventsBroadcaster.send(.cueHistoryDidChange([]))
    }

    func didExplicitlyDeselectLegibleTrack() {
        let (pendingSync, taskToCancel) = state.withLock { state -> (
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            state.didExplicitlyDeselectLegible = true
            state.activeSelectionKey = nil
            state.extractionGeneration &+= 1
            let sync = state.pendingSyncTask
            state.pendingSyncTask = nil
            let task = state.extractionTask
            state.extractionTask = nil
            return (sync, task)
        }
        pendingSync?.cancel()
        taskToCancel?.cancel()
    }

    func syncExtractionForSelectedTrack(forceRestart: Bool) {
        let httpHeaders = extractHTTPHeaders(from: mediaManager?.media?.assetInitializationOptions)

        let syncTask = Task { @MainActor [weak self, httpHeaders] in
            guard let self else { return }
            let attachedItem = self.state.withLock { state -> AVPlayerItem? in
                guard state.isRunning else { return nil }
                return state.attachedPlayerItem
            }
            guard let playerItem = attachedItem,
                  let urlAsset = playerItem.asset as? AVURLAsset
            else {
                return
            }

            let legibleGroup = try? await urlAsset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled else { return }

            let stillAttached = self.state.withLock { state in
                state.isRunning && state.attachedPlayerItem === playerItem
            }
            guard stillAttached else { return }

            let selectedOption = legibleGroup.flatMap {
                playerItem.currentMediaSelection.selectedMediaOption(in: $0)
            }

            // When a legible media selection group exists and nothing is selected (Subtitles Off),
            // clear any previous track's cues and avoid downloading subtitle playlists/segments.
            if legibleGroup != nil, selectedOption == nil {
                let (staleTask, clearedCue, clearedHistory) = self.state.withLock {
                    state -> (Task<Void, Never>?, Bool, Bool) in
                    guard state.activeSelectionKey != nil || forceRestart else {
                        return (nil, false, false)
                    }
                    let hadPrevTrack = state.activeSelectionKey != nil
                    state.activeSelectionKey = nil
                    state.extractionGeneration &+= 1
                    let task = state.extractionTask
                    state.extractionTask = nil
                    var didClearCue = false
                    var didClearHistory = false
                    if hadPrevTrack {
                        if state.currentCue != nil {
                            state.currentCue = nil
                            didClearCue = true
                        }
                        if !state.cueHistory.isEmpty {
                            state.cueHistory.removeAll()
                            didClearHistory = true
                        }
                    }
                    return (task, didClearCue, didClearHistory)
                }
                staleTask?.cancel()
                if clearedCue {
                    self.eventsBroadcaster.send(.cueDidChange(nil))
                }
                if clearedHistory {
                    self.eventsBroadcaster.send(.cueHistoryDidChange([]))
                }
                return
            }

            if legibleGroup == nil,
               !forceRestart,
               self.state.withLock({ $0.didExplicitlyDeselectLegible })
            {
                return
            }

            let selectionKey = Self.selectionKey(for: playerItem, option: selectedOption)
            let trackDescriptor = selectedOption.map { Self.makeDescriptor(from: $0) }

            let workToLaunch: (
                generation: UInt64,
                prevTask: Task<Void, Never>?,
                clearedCue: Bool,
                clearedHistory: Bool
            )? =
                self.state.withLock {
                    state -> (UInt64, Task<Void, Never>?, Bool, Bool)? in
                    guard state.isRunning, state.attachedPlayerItem === playerItem else {
                        return nil
                    }
                    if !forceRestart,
                       state.activeSelectionKey == selectionKey,
                       state.extractionTask != nil || !state.cueHistory.isEmpty
                    {
                        return nil
                    }

                    let switchedTrack = state.activeSelectionKey != nil
                        && state.activeSelectionKey != selectionKey
                    state.activeSelectionKey = selectionKey
                    if selectedOption != nil {
                        state.didExplicitlyDeselectLegible = false
                    }
                    var didClearCue = false
                    var didClearHistory = false
                    if switchedTrack {
                        if state.currentCue != nil {
                            state.currentCue = nil
                            didClearCue = true
                        }
                        if !state.cueHistory.isEmpty {
                            state.cueHistory.removeAll()
                            didClearHistory = true
                        }
                    }
                    state.extractionGeneration &+= 1
                    let prev = state.extractionTask
                    state.extractionTask = nil
                    return (state.extractionGeneration, prev, didClearCue, didClearHistory)
                }

            guard let (generation, prevTask, clearedCue, clearedHistory) = workToLaunch else {
                return
            }
            prevTask?.cancel()
            if clearedCue {
                self.eventsBroadcaster.send(.cueDidChange(nil))
            }
            if clearedHistory {
                self.eventsBroadcaster.send(.cueHistoryDidChange([]))
            }

            let extraction = Task.detached(priority: .utility) { [weak self, weak playerItem] in
                guard let self, let playerItem else { return }
                let cues = await Self.extractCues(
                    from: urlAsset,
                    descriptor: trackDescriptor,
                    httpHeaders: httpHeaders
                )
                guard !Task.isCancelled else { return }

                let shouldApply = self.state.withLock { state -> Bool in
                    let matches = state.isRunning
                        && state.attachedPlayerItem === playerItem
                        && state.extractionGeneration == generation
                    if matches {
                        state.extractionTask = nil
                    }
                    return matches
                }
                guard shouldApply, !cues.isEmpty else { return }
                self.mergeCuesIntoHistory(cues)
            }

            let cancelledEarly = self.state.withLock { state -> Bool in
                guard state.isRunning,
                      state.attachedPlayerItem === playerItem,
                      state.extractionGeneration == generation
                else {
                    return true
                }
                state.extractionTask = extraction
                return false
            }
            if cancelledEarly {
                extraction.cancel()
            }
        }

        let prevSync = state.withLock { state -> Task<Void, Never>? in
            let prev = state.pendingSyncTask
            state.pendingSyncTask = syncTask
            return prev
        }
        prevSync?.cancel()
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
                if let existingIdx = state.cueHistory.firstIndex(where: { existing in
                    let existingStart = existing.itemTime.seconds.isFinite ? max(
                        0,
                        existing.itemTime.seconds
                    ) : 0
                    return abs(existingStart - start) < 0.25
                        && existing.text
                        .trimmingCharacters(in: .whitespacesAndNewlines) == cleanText
                }) {
                    let existing = state.cueHistory[existingIdx]
                    if (existing.duration == nil && cue.duration != nil)
                        || (existing.attributedText == nil && cue.attributedText != nil)
                    {
                        state.cueHistory[existingIdx] = AKSubtitleCue(
                            text: existing.attributedText != nil ? existing.text : cue.text,
                            attributedText: existing.attributedText ?? cue.attributedText,
                            itemTime: existing.itemTime,
                            duration: cue.duration ?? existing.duration
                        )
                        changed = true
                    }
                } else {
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

    private nonisolated static func extractCues(
        from urlAsset: AVURLAsset,
        descriptor: AKHLSSubtitleExtractor.SelectedTrackDescriptor?,
        httpHeaders: [String: String]
    ) async -> [AKSubtitleCue] {
        guard !Task.isCancelled else { return [] }

        let ext = urlAsset.url.pathExtension.lowercased()
        let variants = await (try? urlAsset.load(.variants)) ?? []
        let isHLS = ext == "m3u8" || ext == "m3u" || !variants.isEmpty

        if isHLS {
            return await AKHLSSubtitleExtractor.extractCues(
                from: urlAsset.url,
                selectedTrack: descriptor,
                httpHeaders: httpHeaders
            )
        }

        if urlAsset.url.isFileURL {
            return await extractLocalEmbeddedCues(from: urlAsset, descriptor: descriptor)
        }

        let hasProtectedContent = await (try? urlAsset.load(.hasProtectedContent)) ?? false
        guard !hasProtectedContent else { return [] }

        let matchingTrack = await selectMatchingAssetTrack(in: urlAsset, descriptor: descriptor)
        return await AKProgressiveMP4SubtitleExtractor.extractCues(
            from: urlAsset.url,
            preferredTrackID: matchingTrack?.trackID,
            preferredLanguage: descriptor?.languageTag,
            httpHeaders: httpHeaders
        )
    }

    private nonisolated static func extractLocalEmbeddedCues(
        from asset: AVAsset,
        descriptor: AKHLSSubtitleExtractor.SelectedTrackDescriptor?
    ) async -> [AKSubtitleCue] {
        guard let track = await selectMatchingAssetTrack(in: asset, descriptor: descriptor) else {
            return []
        }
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

            if let text = AKSubtitleSampleDecoder.decode(sampleBuffer: sampleBuffer),
               !text.isEmpty
            {
                let resolvedDuration = (durationSeconds.isFinite && durationSeconds > 0) ?
                    durationSeconds : nil
                cues.append(AKSubtitleCue(text: text, itemTime: pts, duration: resolvedDuration))
            }
        }
        return cues
    }

    private nonisolated static func selectMatchingAssetTrack(
        in asset: AVAsset,
        descriptor: AKHLSSubtitleExtractor.SelectedTrackDescriptor?
    ) async -> AVAssetTrack? {
        let candidateTypes: [AVMediaType] = [.subtitle, .closedCaption, .text]
        var tracks: [AVAssetTrack] = []
        for mediaType in candidateTypes {
            if let loaded = try? await asset.loadTracks(withMediaType: mediaType) {
                tracks.append(contentsOf: loaded)
            }
        }
        guard !tracks.isEmpty else { return nil }
        guard let descriptor else { return tracks.first }

        let targetLang = descriptor.languageTag?
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        let targetPrimary = targetLang.flatMap { lang in
            Locale(identifier: lang).language.languageCode?.identifier.lowercased()
        }
        let targetName = descriptor.displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        var bestTrack: AVAssetTrack?
        var bestScore = Int.min

        for track in tracks {
            var score = 0
            let isCCTrack = track.mediaType == .closedCaption
            if isCCTrack == descriptor.isClosedCaptionOrSDH {
                score += 30
            }

            if let extTag = try? await track.load(.extendedLanguageTag),
               !extTag.isEmpty
            {
                let normalized = extTag.replacingOccurrences(of: "_", with: "-").lowercased()
                if let targetLang, normalized == targetLang {
                    score += 100
                } else if let targetPrimary,
                          Locale(identifier: normalized).language.languageCode?.identifier
                          .lowercased() == targetPrimary
                {
                    score += 60
                }
            } else if let langCode = try? await track.load(.languageCode),
                      !langCode.isEmpty
            {
                let primary = Locale(identifier: langCode).language.languageCode?.identifier
                    .lowercased() ?? langCode.lowercased()
                if let targetPrimary, primary == targetPrimary {
                    score += 60
                }
            }

            if let targetName, !targetName.isEmpty,
               let common = try? await track.load(.commonMetadata)
            {
                let titleItems = AVMetadataItem.metadataItems(
                    from: common,
                    filteredByIdentifier: .commonIdentifierTitle
                )
                for item in titleItems {
                    if let trackTitle = try? await item.load(.stringValue)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    {
                        if trackTitle == targetName {
                            score += 80
                        } else if trackTitle.contains(targetName) || targetName
                            .contains(trackTitle)
                        {
                            score += 40
                        }
                    }
                }
            }

            if let enabled = try? await track.load(.isEnabled), enabled {
                score += 10
            }

            if score > bestScore {
                bestScore = score
                bestTrack = track
            }
        }

        return bestTrack ?? tracks.first
    }

    private static func selectionKey(
        for playerItem: AVPlayerItem,
        option: AVMediaSelectionOption?
    ) -> String {
        let itemID = UInt(bitPattern: ObjectIdentifier(playerItem))
        guard let option else { return "\(itemID)|__default__" }
        let optID = UInt(bitPattern: ObjectIdentifier(option))
        let tag = option.extendedLanguageTag ?? ""
        return "\(itemID)|\(optID)|\(tag)|\(option.displayName)"
    }

    @MainActor
    private static func makeDescriptor(
        from option: AVMediaSelectionOption
    ) -> AKHLSSubtitleExtractor.SelectedTrackDescriptor {
        AKHLSSubtitleExtractor.SelectedTrackDescriptor(
            displayName: option.displayName,
            languageTag: option.extendedLanguageTag ?? option.locale?.identifier,
            isForced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
            isClosedCaptionOrSDH: option
                .hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
        )
    }

    private func extractHTTPHeaders(from options: [String: Any]?) -> [String: String] {
        var headers = options?["AVURLAssetHTTPHeaderFieldsKey"] as? [String: String] ?? [:]
        if let cookies = options?[AVURLAssetHTTPCookiesKey] as? [HTTPCookie], !cookies.isEmpty {
            let cookieHeaders = HTTPCookie.requestHeaderFields(with: cookies)
            for (field, value) in cookieHeaders where headers[field] == nil {
                headers[field] = value
            }
        }
        return headers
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
