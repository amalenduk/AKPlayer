//
//   AKHLSSubtitleExtractor.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@preconcurrency import AVFoundation
import CoreMedia
import Foundation

// MARK: - AKHLSSubtitleExtractor

/// Extracts timestamped WebVTT / CMAF-WebVTT subtitle cues up front from HLS (`.m3u8`) playlists
/// so network VOD streams (and active DVR windows) populate `cueHistory` immediately rather than
/// waiting cue-by-cue during playback.
enum AKHLSSubtitleExtractor {
    // MARK: - Models

    struct SubtitleMediaEntry: Sendable, Equatable {
        let groupID: String
        let name: String
        let language: String?
        let uri: URL?
        let isDefault: Bool
        let isAutoselect: Bool
        let isForced: Bool
        let characteristics: String?
        let isClosedCaptionType: Bool
    }

    struct PlaylistSegment: Sendable, Equatable {
        let url: URL
        let duration: TimeInterval
        let startTime: TimeInterval
        let byteRangeLength: Int64?
        let byteRangeOffset: Int64?
        let hasDiscontinuityBefore: Bool
        let initMapURL: URL?
        let initMapByteRangeLength: Int64?
        let initMapByteRangeOffset: Int64?
    }

    struct ParsedPlaylist: Sendable {
        let subtitleEntries: [SubtitleMediaEntry]
        let preferredSubtitleGroupIDs: [String]
        let segments: [PlaylistSegment]
        let isEndList: Bool
        let isVOD: Bool
        let isEncrypted: Bool
    }

    struct SelectedTrackDescriptor: Sendable {
        let displayName: String?
        let languageTag: String?
        let isForced: Bool
        let isClosedCaptionOrSDH: Bool
    }

    // MARK: - Constants

    private static let maxVODSegments = 5000
    private static let maxLiveWindowSegments = 60
    private static let maxConcurrentSegmentFetches = 6

    // MARK: - Public Entry Point

    static func extractCues(
        from masterOrMediaURL: URL,
        selectedTrack: SelectedTrackDescriptor?,
        httpHeaders: [String: String] = [:],
        urlSession: URLSession = .shared
    ) async -> [AKSubtitleCue] {
        guard !Task.isCancelled else { return [] }

        do {
            let (rootData, rootResponseURL) = try await fetchData(
                from: masterOrMediaURL,
                httpHeaders: httpHeaders,
                byteRange: nil,
                urlSession: urlSession
            )
            guard !Task.isCancelled,
                  let rootText = decodePlaylistText(rootData)
            else {
                return []
            }

            let rootParsed = parsePlaylist(rootText, baseURL: rootResponseURL)
            let mediaPlaylistURL: URL
            let mediaParsed: ParsedPlaylist

            if !rootParsed.subtitleEntries.isEmpty {
                guard let chosen = selectMatchingSubtitleEntry(
                    from: rootParsed.subtitleEntries,
                    preferredGroupIDs: rootParsed.preferredSubtitleGroupIDs,
                    selectedTrack: selectedTrack
                ), let resolvedPlaylistURL = chosen.uri else {
                    return []
                }
                mediaPlaylistURL = resolvedPlaylistURL
                let (subData, subResponseURL) = try await fetchData(
                    from: mediaPlaylistURL,
                    httpHeaders: httpHeaders,
                    byteRange: nil,
                    urlSession: urlSession
                )
                guard !Task.isCancelled,
                      let subText = decodePlaylistText(subData)
                else {
                    return []
                }
                mediaParsed = parsePlaylist(subText, baseURL: subResponseURL)
            } else {
                mediaPlaylistURL = rootResponseURL
                mediaParsed = rootParsed
            }

            guard !mediaParsed.isEncrypted, !mediaParsed.segments.isEmpty else {
                return []
            }

            let targetSegments: [PlaylistSegment] = if mediaParsed.isVOD || mediaParsed.isEndList {
                Array(mediaParsed.segments.prefix(maxVODSegments))
            } else {
                Array(mediaParsed.segments.suffix(maxLiveWindowSegments))
            }

            let payloads = await fetchSegmentPayloads(
                segments: targetSegments,
                httpHeaders: httpHeaders,
                urlSession: urlSession
            )
            guard !Task.isCancelled else { return [] }

            return buildCues(
                from: targetSegments,
                payloads: payloads,
                isMultiSegmentPlaylist: mediaParsed.segments.count > 1
            )
        } catch {
            return []
        }
    }

    // MARK: - Playlist Parsing

    static func parsePlaylist(_ text: String, baseURL: URL) -> ParsedPlaylist {
        let lines = text.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var subtitleEntries: [SubtitleMediaEntry] = []
        var preferredGroupIDs: [String] = []
        var segments: [PlaylistSegment] = []

        var pendingDuration: TimeInterval = 0
        var hasPendingInf = false
        var cumulativeStart: TimeInterval = 0
        var pendingDiscontinuity = false
        var isEndList = false
        var isVOD = false
        var isEncrypted = false

        var pendingByteRange: (length: Int64, offset: Int64?)?
        var lastImplicitOffsetByURL: [URL: Int64] = [:]

        var currentMapURL: URL?
        var currentMapByteRange: (length: Int64, offset: Int64?)?

        for line in lines {
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
                let mediaType = attrs["TYPE"]?.uppercased()
                guard mediaType == "SUBTITLES" || mediaType == "CLOSED-CAPTIONS" else {
                    continue
                }
                let uriString = attrs["URI"]
                let resolvedURI: URL? = if let uriString, !uriString.isEmpty {
                    URL(string: uriString, relativeTo: baseURL)?.absoluteURL
                } else {
                    nil
                }
                if mediaType == "SUBTITLES", resolvedURI == nil {
                    continue
                }
                let entry = SubtitleMediaEntry(
                    groupID: attrs["GROUP-ID"] ?? "",
                    name: attrs["NAME"] ?? "",
                    language: attrs["LANGUAGE"],
                    uri: resolvedURI,
                    isDefault: attrs["DEFAULT"]?.uppercased() == "YES",
                    isAutoselect: attrs["AUTOSELECT"]?.uppercased() == "YES",
                    isForced: attrs["FORCED"]?.uppercased() == "YES",
                    characteristics: attrs["CHARACTERISTICS"],
                    isClosedCaptionType: mediaType == "CLOSED-CAPTIONS"
                )
                subtitleEntries.append(entry)
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                if let subGroup = attrs["SUBTITLES"], !subGroup.isEmpty,
                   !preferredGroupIDs.contains(subGroup)
                {
                    preferredGroupIDs.append(subGroup)
                }
            } else if line.hasPrefix("#EXT-X-PLAYLIST-TYPE:") {
                let value = line.dropFirst("#EXT-X-PLAYLIST-TYPE:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                if value == "VOD" {
                    isVOD = true
                }
            } else if line == "#EXT-X-ENDLIST" {
                isEndList = true
            } else if line == "#EXT-X-DISCONTINUITY" {
                pendingDiscontinuity = true
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                if let method = attrs["METHOD"]?.uppercased(), method != "NONE" {
                    isEncrypted = true
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let uriString = attrs["URI"],
                   let resolved = URL(string: uriString, relativeTo: baseURL)?.absoluteURL
                {
                    currentMapURL = resolved
                    if let rangeStr = attrs["BYTERANGE"] {
                        currentMapByteRange = parseByteRange(rangeStr)
                    } else {
                        currentMapByteRange = nil
                    }
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let rawRange = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
                pendingByteRange = parseByteRange(rawRange)
            } else if line.hasPrefix("#EXTINF:") {
                let payload = line.dropFirst("#EXTINF:".count)
                let durationPart = payload.split(separator: ",", maxSplits: 1).first ?? payload
                if let parsedDuration = Double(durationPart.trimmingCharacters(in: .whitespaces)),
                   parsedDuration.isFinite, parsedDuration > 0
                {
                    pendingDuration = parsedDuration
                } else {
                    pendingDuration = 0
                }
                hasPendingInf = true
            } else if !line.hasPrefix("#"), hasPendingInf {
                if let segmentURL = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    var resolvedOffset: Int64?
                    if let br = pendingByteRange {
                        let startOffset = br.offset ?? (lastImplicitOffsetByURL[segmentURL] ?? 0)
                        resolvedOffset = startOffset
                        lastImplicitOffsetByURL[segmentURL] = startOffset + br.length
                    }
                    let segment = PlaylistSegment(
                        url: segmentURL,
                        duration: pendingDuration,
                        startTime: cumulativeStart,
                        byteRangeLength: pendingByteRange?.length,
                        byteRangeOffset: resolvedOffset,
                        hasDiscontinuityBefore: pendingDiscontinuity,
                        initMapURL: currentMapURL,
                        initMapByteRangeLength: currentMapByteRange?.length,
                        initMapByteRangeOffset: currentMapByteRange?.offset
                    )
                    segments.append(segment)
                }
                cumulativeStart += pendingDuration
                pendingDuration = 0
                hasPendingInf = false
                pendingByteRange = nil
                pendingDiscontinuity = false
            }
        }

        return ParsedPlaylist(
            subtitleEntries: subtitleEntries,
            preferredSubtitleGroupIDs: preferredGroupIDs,
            segments: segments,
            isEndList: isEndList,
            isVOD: isVOD,
            isEncrypted: isEncrypted
        )
    }

    static func parseAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var index = raw.startIndex

        while index < raw.endIndex {
            // Skip commas and whitespace
            while index < raw.endIndex, raw[index] == "," || raw[index].isWhitespace {
                index = raw.index(after: index)
            }
            guard index < raw.endIndex else { break }

            guard let eqIndex = raw[index...].firstIndex(of: "=") else { break }
            let key = raw[index ..< eqIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            index = raw.index(after: eqIndex)

            guard index < raw.endIndex else { break }
            let value: String
            if raw[index] == "\"" {
                index = raw.index(after: index)
                let startVal = index
                while index < raw.endIndex, raw[index] != "\"" {
                    index = raw.index(after: index)
                }
                value = String(raw[startVal ..< index])
                if index < raw.endIndex {
                    index = raw.index(after: index)
                }
            } else {
                let startVal = index
                while index < raw.endIndex, raw[index] != "," {
                    index = raw.index(after: index)
                }
                value = String(raw[startVal ..< index]).trimmingCharacters(in: .whitespaces)
            }

            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    static func selectMatchingSubtitleEntry(
        from entries: [SubtitleMediaEntry],
        preferredGroupIDs: [String],
        selectedTrack: SelectedTrackDescriptor?
    ) -> SubtitleMediaEntry? {
        let candidateEntries = selectedTrack == nil
            ? entries.filter { $0.uri != nil }
            : entries
        guard !candidateEntries.isEmpty else { return nil }

        let targetLang = normalizeLanguage(selectedTrack?.languageTag)
        let targetName = selectedTrack?.displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        func score(_ entry: SubtitleMediaEntry) -> Int {
            var points = 0
            let entryLang = normalizeLanguage(entry.language)
            let entryName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            if let targetLang, !targetLang.isEmpty, let entryLang, !entryLang.isEmpty {
                if entryLang == targetLang {
                    points += 100
                } else if primaryLanguageSubtag(entryLang) == primaryLanguageSubtag(targetLang) {
                    points += 60
                }
            }

            if let targetName, !targetName.isEmpty, !entryName.isEmpty {
                if entryName == targetName {
                    points += 80
                } else if entryName.contains(targetName) || targetName.contains(entryName) {
                    points += 40
                }
            }

            if let selectedTrack {
                if entry.isForced == selectedTrack.isForced {
                    points += 15
                }
                let entryIsCCOrSDH = entry.isClosedCaptionType
                    || (entry.characteristics ?? "").lowercased()
                    .contains("transcribes-spoken-dialog")
                if entryIsCCOrSDH == selectedTrack.isClosedCaptionOrSDH {
                    points += 15
                }
                if selectedTrack.isClosedCaptionOrSDH, entry.isClosedCaptionType {
                    points += 10
                }
            }

            if preferredGroupIDs.contains(entry.groupID) {
                points += 10
            }
            if entry.isDefault {
                points += 5
            }
            if entry.isAutoselect {
                points += 2
            }
            return points
        }

        guard let best = candidateEntries.max(by: { score($0) < score($1) }) else {
            return nil
        }
        return best.uri != nil ? best : nil
    }

    // MARK: - WebVTT Segment Parsing

    struct ParsedWebVTTSegment: Sendable {
        struct RawCue: Sendable {
            let start: TimeInterval
            let end: TimeInterval
            let text: String
        }

        let mpegtsSeconds: TimeInterval?
        let localSeconds: TimeInterval
        let cues: [RawCue]
    }

    static func parseWebVTTSegment(_ text: String) -> ParsedWebVTTSegment {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var mpegtsSeconds: TimeInterval?
        var localSeconds: TimeInterval = 0

        // Parse optional X-TIMESTAMP-MAP header prior to first cue
        let headerScanLines = normalized.components(separatedBy: "\n").prefix(12)
        for rawLine in headerScanLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("X-TIMESTAMP-MAP=") {
                let mapping = parseTimestampMap(String(trimmed.dropFirst("X-TIMESTAMP-MAP=".count)))
                if let mpegts = mapping.mpegtsSeconds {
                    mpegtsSeconds = mpegts
                    localSeconds = mapping.localSeconds
                }
                break
            }
        }

        var rawCues: [ParsedWebVTTSegment.RawCue] = []
        let blocks = normalized.components(separatedBy: "\n\n")

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let first = lines.first else { continue }
            if first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE")
                || first.hasPrefix("STYLE") || first.hasPrefix("REGION")
            {
                continue
            }

            guard let arrowIndex = lines.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }
            guard let (start, end) = parseCueTimeRange(lines[arrowIndex]) else {
                continue
            }

            let textLines = lines[(arrowIndex + 1)...]
            guard !textLines.isEmpty else { continue }
            let cleanText = cleanWebVTTText(textLines.joined(separator: "\n"))
            guard !cleanText.isEmpty else { continue }

            rawCues.append(.init(start: start, end: max(start, end), text: cleanText))
        }

        return ParsedWebVTTSegment(
            mpegtsSeconds: mpegtsSeconds,
            localSeconds: localSeconds,
            cues: rawCues
        )
    }

    static func buildCues(
        from segments: [PlaylistSegment],
        payloads: [Int: Data],
        isMultiSegmentPlaylist: Bool
    ) -> [AKSubtitleCue] {
        // First pass: decode each segment payload into WebVTT or CMAF-ISOBMFF `wvtt` cues.
        var decodedSegments: [(segment: PlaylistSegment, vtt: ParsedWebVTTSegment)] = []
        decodedSegments.reserveCapacity(segments.count)
        var anySegmentHasTimestampMap = false

        for (idx, segment) in segments.enumerated() {
            guard let data = payloads[idx], !data.isEmpty else { continue }
            if let text = String(data: data, encoding: .utf8),
               text.contains("-->") || text.contains("WEBVTT")
            {
                let vtt = parseWebVTTSegment(text)
                if vtt.mpegtsSeconds != nil {
                    anySegmentHasTimestampMap = true
                }
                decodedSegments.append((segment, vtt))
            } else {
                // Handle CMAF fMP4 `.m4s`/`.mp4` WebVTT cue boxes (`vttc`/`payl`).
                let mp4Cues = AKSubtitleSampleDecoder.extractISOBMFFSegmentVTTCues(from: data)
                if !mp4Cues.isEmpty {
                    let mapped = mp4Cues.map {
                        ParsedWebVTTSegment.RawCue(
                            start: segment.startTime + $0.offset,
                            end: segment.startTime + $0.offset + ($0.duration ?? segment.duration),
                            text: $0.text
                        )
                    }
                    decodedSegments.append(
                        (
                            segment,
                            ParsedWebVTTSegment(
                                mpegtsSeconds: nil,
                                localSeconds: 0,
                                cues: mapped
                            )
                        )
                    )
                }
            }
        }

        // Second pass: align timeline timestamps accurately across segments / discontinuities.
        var results: [AKSubtitleCue] = []
        var epochOriginMPEGTS: TimeInterval?

        for (segment, vtt) in decodedSegments {
            if segment.hasDiscontinuityBefore {
                epochOriginMPEGTS = nil
            }

            if let segM = vtt.mpegtsSeconds {
                let segL = vtt.localSeconds
                if epochOriginMPEGTS == nil {
                    epochOriginMPEGTS = segM - segL - segment.startTime
                }
                let origin = epochOriginMPEGTS ?? (segM - segL - segment.startTime)
                let offset = (segM - segL) - origin

                for cue in vtt.cues {
                    let resolvedStart = max(0, cue.start + offset)
                    let resolvedDuration = cue.end > cue.start ? (cue.end - cue.start) : nil
                    results.append(
                        AKSubtitleCue(
                            text: cue.text,
                            itemTime: CMTime(seconds: resolvedStart, preferredTimescale: 600),
                            duration: resolvedDuration
                        )
                    )
                }
            } else {
                // Without X-TIMESTAMP-MAP: detect whether segment cue times are segment-relative
                // vs already aligned to the full presentation timeline.
                let needsSegmentOffset: Bool = if !anySegmentHasTimestampMap,
                                                  isMultiSegmentPlaylist,
                                                  segment.startTime > 0.5,
                                                  !vtt.cues.isEmpty
                {
                    vtt.cues.allSatisfy {
                        $0.start < segment.startTime - 0.5 && $0.end <= segment.duration + 2.5
                    }
                } else {
                    false
                }

                let offset = needsSegmentOffset ? segment.startTime : 0
                for cue in vtt.cues {
                    let resolvedStart = max(0, cue.start + offset)
                    let resolvedDuration = cue.end > cue.start ? (cue.end - cue.start) : nil
                    results.append(
                        AKSubtitleCue(
                            text: cue.text,
                            itemTime: CMTime(seconds: resolvedStart, preferredTimescale: 600),
                            duration: resolvedDuration
                        )
                    )
                }
            }
        }

        return results
    }

    // MARK: - Networking

    private struct FetchKey: Hashable, Sendable {
        let url: URL
        let offset: Int64?
        let length: Int64?
    }

    private static func fetchSegmentPayloads(
        segments: [PlaylistSegment],
        httpHeaders: [String: String],
        urlSession: URLSession
    ) async -> [Int: Data] {
        // Deduplicate identical (URL, offset, length) downloads so single-VTT playlists are fetched
        // once rather than N times.
        var indicesByKey: [FetchKey: [Int]] = [:]
        var uniqueKeys: [FetchKey] = []

        for (index, segment) in segments.enumerated() {
            let key = FetchKey(
                url: segment.url,
                offset: segment.byteRangeOffset,
                length: segment.byteRangeLength
            )
            if indicesByKey[key] == nil {
                uniqueKeys.append(key)
            }
            indicesByKey[key, default: []].append(index)
        }

        var fetchedByKey: [FetchKey: Data] = [:]
        await withTaskGroup(of: (FetchKey, Data?).self) { group in
            var nextIndex = 0
            let initialBatch = min(maxConcurrentSegmentFetches, uniqueKeys.count)
            for _ in 0 ..< initialBatch {
                let key = uniqueKeys[nextIndex]
                nextIndex += 1
                group.addTask {
                    let byteRange: (offset: Int64, length: Int64)? = if let len = key.length {
                        (key.offset ?? 0, len)
                    } else {
                        nil
                    }
                    let result = try? await fetchData(
                        from: key.url,
                        httpHeaders: httpHeaders,
                        byteRange: byteRange,
                        urlSession: urlSession
                    )
                    return (key, result?.data)
                }
            }

            while let (key, data) = await group.next() {
                if let data {
                    fetchedByKey[key] = data
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIndex < uniqueKeys.count {
                    let nextKey = uniqueKeys[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let byteRange: (offset: Int64, length: Int64)? =
                            if let len = nextKey.length {
                                (nextKey.offset ?? 0, len)
                            } else {
                                nil
                            }
                        let result = try? await fetchData(
                            from: nextKey.url,
                            httpHeaders: httpHeaders,
                            byteRange: byteRange,
                            urlSession: urlSession
                        )
                        return (nextKey, result?.data)
                    }
                }
            }
        }

        var payloads: [Int: Data] = [:]
        for (key, indices) in indicesByKey {
            guard let data = fetchedByKey[key] else { continue }
            for idx in indices {
                payloads[idx] = data
            }
        }
        return payloads
    }

    private static func fetchData(
        from url: URL,
        httpHeaders: [String: String],
        byteRange: (offset: Int64, length: Int64)?,
        urlSession: URLSession
    ) async throws -> (data: Data, responseURL: URL) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (field, value) in httpHeaders
            where field.caseInsensitiveCompare("Range") != .orderedSame
        {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let byteRange {
            let endByte = byteRange.offset + max(1, byteRange.length) - 1
            request.setValue("bytes=\(byteRange.offset)-\(endByte)", forHTTPHeaderField: "Range")
        }

        let (data, response) = try await urlSession.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return (data, response.url ?? url)
    }

    // MARK: - Helpers

    private static func parseByteRange(_ raw: String) -> (length: Int64, offset: Int64?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "@", maxSplits: 1)
        guard let lengthPart = parts.first,
              let length = Int64(lengthPart),
              length > 0
        else {
            return nil
        }
        let offset = parts.count == 2 ? Int64(parts[1]) : nil
        return (length, offset)
    }

    private static func parseTimestampMap(
        _ raw: String
    ) -> (mpegtsSeconds: TimeInterval?, localSeconds: TimeInterval) {
        var mpegtsSeconds: TimeInterval?
        var localSeconds: TimeInterval = 0

        for part in raw.split(separator: ",") {
            let kv = part.split(separator: ":", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespaces).uppercased()
            let val = kv[1].trimmingCharacters(in: .whitespaces)
            if key == "MPEGTS", let ticks = Double(val), ticks.isFinite {
                mpegtsSeconds = ticks / 90000.0
            } else if key == "LOCAL", let parsed = parseWebVTTTimestamp(val) {
                localSeconds = parsed
            }
        }
        return (mpegtsSeconds, localSeconds)
    }

    private static func parseCueTimeRange(_ line: String) -> (TimeInterval, TimeInterval)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return nil }
        let startRaw = parts[0].trimmingCharacters(in: .whitespaces)
        let endRaw = parts[1]
            .trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""

        guard let start = parseWebVTTTimestamp(startRaw),
              let end = parseWebVTTTimestamp(endRaw)
        else {
            return nil
        }
        return (start, end)
    }

    private static func parseWebVTTTimestamp(_ raw: String) -> TimeInterval? {
        let cleaned = raw.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = cleaned.split(separator: ":")
        if segments.count == 3 {
            guard let h = Double(segments[0]),
                  let m = Double(segments[1]),
                  let s = Double(segments[2]),
                  h.isFinite, m.isFinite, s.isFinite
            else { return nil }
            return (h * 3600.0) + (m * 60.0) + s
        } else if segments.count == 2 {
            guard let m = Double(segments[0]),
                  let s = Double(segments[1]),
                  m.isFinite, s.isFinite
            else { return nil }
            return (m * 60.0) + s
        }
        return nil
    }

    static func cleanWebVTTText(_ raw: String) -> String {
        let strippedTags = raw.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        return strippedTags
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lrm;", with: "")
            .replacingOccurrences(of: "&rlm;", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodePlaylistText(_ data: Data) -> String? {
        let text = String(data: data, encoding: .utf8)
        guard let text, text.contains("#EXTM3U") else { return nil }
        return text
    }

    private static func normalizeLanguage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func primaryLanguageSubtag(_ normalized: String) -> String {
        String(normalized.split(separator: "-").first ?? Substring(normalized))
    }
}
