//
//   AKProgressiveMP4SubtitleExtractor.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@preconcurrency import AVFoundation
import CoreMedia
import Foundation

// MARK: - AKProgressiveMP4SubtitleExtractor

/// Extracts embedded subtitle cues (`tx3g`, `text`, `wvtt`) up front from remote progressive
/// MP4/MOV/M4V assets over HTTP byte-range requests without downloading video or audio streams.
enum AKProgressiveMP4SubtitleExtractor {
    // MARK: - Models

    struct EditSegment: Sendable {
        let segmentDuration: UInt64
        let mediaTime: Int64
    }

    struct TrackTable: Sendable {
        let trackID: UInt32
        let handlerType: String
        let languageCode: String?
        let mediaTimescale: UInt32
        let sampleFormat: String
        let edits: [EditSegment]
        let stts: [(count: UInt32, delta: UInt32)]
        let stsc: [(firstChunk: UInt32, samplesPerChunk: UInt32)]
        let sampleSizes: [UInt32]
        let chunkOffsets: [UInt64]
    }

    struct ParsedMoov: Sendable {
        let movieTimescale: UInt32
        let tracks: [TrackTable]
    }

    struct SampleLocation: Sendable {
        let fileOffset: UInt64
        let byteLength: UInt32
        let startTime: TimeInterval
        let duration: TimeInterval?
    }

    // MARK: - Safety Caps

    private static let initialProbeBytes = 65536
    private static let maxTopLevelBoxHops = 16
    private static let maxMoovBytes = 32 * 1024 * 1024
    private static let maxFullFileFallbackBytes = 8 * 1024 * 1024
    private static let maxTotalSubtitlePayloadBytes = 16 * 1024 * 1024
    private static let maxSampleCount = 25000
    private static let coalesceGapBytes: UInt64 = 16384
    private static let maxCoalescedSpanBytes: UInt64 = 262_144
    private static let maxConcurrentRangeRequests = 4

    // MARK: - Public Entry Point

    static func extractCues(
        from assetURL: URL,
        preferredTrackID: CMPersistentTrackID?,
        preferredLanguage: String?,
        httpHeaders: [String: String] = [:],
        urlSession: URLSession = .shared
    ) async -> [AKSubtitleCue] {
        guard !Task.isCancelled else { return [] }

        do {
            guard let located = try await locateAndFetchMoov(
                url: assetURL,
                httpHeaders: httpHeaders,
                urlSession: urlSession
            ), !Task.isCancelled else {
                return []
            }

            guard let moov = parseMoov(data: located.moovData) else {
                return []
            }

            guard let track = selectSubtitleTrack(
                from: moov.tracks,
                preferredTrackID: preferredTrackID,
                preferredLanguage: preferredLanguage
            ) else {
                return []
            }

            let samples = buildSampleSchedule(
                track: track,
                movieTimescale: moov.movieTimescale
            )
            guard !samples.isEmpty else { return [] }

            let totalBytes = samples.reduce(UInt64(0)) { $0 + UInt64($1.byteLength) }
            guard totalBytes <= UInt64(maxTotalSubtitlePayloadBytes) else { return [] }

            if let fullData = located.fullFileData {
                return decodeSamplesFromFullBuffer(
                    fullData,
                    samples: samples,
                    subtype: track.sampleFormat
                )
            }

            return await fetchAndDecodeSamples(
                url: located.resolvedURL,
                samples: samples,
                subtype: track.sampleFormat,
                httpHeaders: httpHeaders,
                urlSession: urlSession
            )
        } catch {
            return []
        }
    }

    // MARK: - Top-Level Box Walker & Moov Fetch

    private struct LocatedMoov {
        let resolvedURL: URL
        let moovData: Data
        let fullFileData: Data?
    }

    private enum RangeFetchOutcome {
        case partial(data: Data, responseURL: URL)
        case fullFile(data: Data, responseURL: URL)
        case unsupported
    }

    private static func locateAndFetchMoov(
        url: URL,
        httpHeaders: [String: String],
        urlSession: URLSession
    ) async throws -> LocatedMoov? {
        var fileOffset: UInt64 = 0
        var activeURL = url

        for _ in 0 ..< maxTopLevelBoxHops {
            guard !Task.isCancelled else { return nil }

            let outcome = try await fetchByteRange(
                url: activeURL,
                offset: fileOffset,
                length: initialProbeBytes,
                httpHeaders: httpHeaders,
                urlSession: urlSession
            )

            switch outcome {
            case .unsupported:
                return nil

            case let .fullFile(fullData, responseURL):
                if let moovRange = findTopLevelBox(named: "moov", in: fullData) {
                    return LocatedMoov(
                        resolvedURL: responseURL,
                        moovData: fullData.subdata(in: moovRange),
                        fullFileData: fullData
                    )
                }
                return nil

            case let .partial(probeData, responseURL):
                activeURL = responseURL
                guard !probeData.isEmpty else { return nil }

                var localOffset = 0
                var nextFileOffset = fileOffset

                while localOffset + 8 <= probeData.count {
                    guard let header = readTopLevelBoxHeader(in: probeData, at: localOffset) else {
                        return nil
                    }
                    guard header.boxSize > 0 else { return nil }

                    if header.type == "moov" {
                        guard header.boxSize <= UInt64(maxMoovBytes) else { return nil }
                        let moovIntSize = Int(header.boxSize)
                        let moovFileStart = fileOffset + UInt64(localOffset)

                        if localOffset + moovIntSize <= probeData.count {
                            let moovData = probeData.subdata(
                                in: localOffset ..< (localOffset + moovIntSize)
                            )
                            return LocatedMoov(
                                resolvedURL: activeURL,
                                moovData: moovData,
                                fullFileData: nil
                            )
                        }

                        // Fetch remaining tail bytes of `moov` cleanly
                        let tailOffset = moovFileStart + UInt64(probeData.count - localOffset)
                        let remainingCount = moovIntSize - (probeData.count - localOffset)
                        let tailOutcome = try await fetchByteRange(
                            url: activeURL,
                            offset: tailOffset,
                            length: remainingCount,
                            httpHeaders: httpHeaders,
                            urlSession: urlSession
                        )
                        if case let .partial(tailData, _) = tailOutcome,
                           tailData.count >= remainingCount
                        {
                            var combined = probeData.subdata(in: localOffset ..< probeData.count)
                            combined.append(tailData.prefix(remainingCount))
                            return LocatedMoov(
                                resolvedURL: activeURL,
                                moovData: combined,
                                fullFileData: nil
                            )
                        }
                        return nil
                    }

                    // Advance past current box within probe or request next offset
                    if header.boxSize <= UInt64(probeData.count - localOffset) {
                        localOffset += Int(header.boxSize)
                        nextFileOffset = fileOffset + UInt64(localOffset)
                    } else {
                        nextFileOffset = fileOffset + UInt64(localOffset) + header.boxSize
                        break
                    }
                }

                guard nextFileOffset > fileOffset else { return nil }
                fileOffset = nextFileOffset
            }
        }

        return nil
    }

    private static func findTopLevelBox(named targetType: String, in data: Data) -> Range<Int>? {
        var cursor = data.startIndex
        while cursor + 8 <= data.endIndex {
            guard let header = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: data.endIndex
            ) else {
                break
            }
            if header.type == targetType {
                return header.boxStart ..< header.boxEnd
            }
            cursor = header.boxEnd
        }
        return nil
    }

    private struct TopLevelBoxProbe {
        let type: String
        let boxSize: UInt64
    }

    private static func readTopLevelBoxHeader(in data: Data, at offset: Int) -> TopLevelBoxProbe? {
        guard offset + 8 <= data.count,
              let size32 = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset),
              let type = String(
                  data: data.subdata(in: (offset + 4) ..< (offset + 8)),
                  encoding: .isoLatin1
              )
        else {
            return nil
        }

        if size32 == 1 {
            guard offset + 16 <= data.count,
                  let size64 = AKSubtitleSampleDecoder.readUInt64(in: data, at: offset + 8),
                  size64 >= 16
            else {
                return nil
            }
            return TopLevelBoxProbe(type: type, boxSize: size64)
        }
        guard size32 >= 8 else { return nil }
        return TopLevelBoxProbe(type: type, boxSize: UInt64(size32))
    }

    // MARK: - In-Memory moov Parser

    static func parseMoov(data: Data) -> ParsedMoov? {
        guard let moovHeader = AKSubtitleSampleDecoder.readBoxHeader(
            in: data,
            at: data.startIndex,
            limit: data.endIndex
        ), moovHeader.type == "moov" else {
            return nil
        }

        var movieTimescale: UInt32 = 1000
        var tracks: [TrackTable] = []

        var cursor = moovHeader.payloadStart
        while cursor + 8 <= moovHeader.boxEnd {
            guard let child = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: moovHeader.boxEnd
            ) else {
                break
            }

            if child.type == "mvhd" {
                movieTimescale = parseMVHDTimescale(in: data, range: child.payloadRange) ?? 1000
            } else if child.type == "trak" {
                if let track = parseTrak(in: data, range: child.payloadRange) {
                    tracks.append(track)
                }
            }

            cursor = child.boxEnd
        }

        return ParsedMoov(movieTimescale: movieTimescale, tracks: tracks)
    }

    private static func parseMVHDTimescale(in data: Data, range: Range<Int>) -> UInt32? {
        guard range.count >= 16 else { return nil }
        let version = data[range.lowerBound]
        let timescaleOffset = version == 1 ? range.lowerBound + 20 : range.lowerBound + 12
        guard timescaleOffset + 4 <= range.upperBound else { return nil }
        return AKSubtitleSampleDecoder.readUInt32(in: data, at: timescaleOffset)
    }

    private static func parseTrak(in data: Data, range: Range<Int>) -> TrackTable? {
        var trackID: UInt32 = 0
        var handlerType = ""
        var languageCode: String?
        var mediaTimescale: UInt32 = 0
        var edits: [EditSegment] = []
        var sampleFormat = ""
        var stts: [(UInt32, UInt32)] = []
        var stsc: [(UInt32, UInt32)] = []
        var sampleSizes: [UInt32] = []
        var chunkOffsets: [UInt64] = []

        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let child = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: range.upperBound
            ) else {
                break
            }

            switch child.type {
            case "tkhd":
                if let parsedID = parseTKHDTrackID(in: data, range: child.payloadRange) {
                    trackID = parsedID
                }

            case "edts":
                edits = parseEDTS(in: data, range: child.payloadRange)

            case "mdia":
                parseMDIA(
                    in: data,
                    range: child.payloadRange,
                    handlerType: &handlerType,
                    languageCode: &languageCode,
                    mediaTimescale: &mediaTimescale,
                    sampleFormat: &sampleFormat,
                    stts: &stts,
                    stsc: &stsc,
                    sampleSizes: &sampleSizes,
                    chunkOffsets: &chunkOffsets
                )

            default:
                break
            }

            cursor = child.boxEnd
        }

        guard handlerType == "sbtl" || handlerType == "text" || handlerType == "subt",
              !sampleSizes.isEmpty,
              !chunkOffsets.isEmpty,
              mediaTimescale > 0
        else {
            return nil
        }

        return TrackTable(
            trackID: trackID,
            handlerType: handlerType,
            languageCode: languageCode,
            mediaTimescale: mediaTimescale,
            sampleFormat: sampleFormat,
            edits: edits,
            stts: stts,
            stsc: stsc,
            sampleSizes: sampleSizes,
            chunkOffsets: chunkOffsets
        )
    }

    private static func parseTKHDTrackID(in data: Data, range: Range<Int>) -> UInt32? {
        guard range.count >= 16 else { return nil }
        let version = data[range.lowerBound]
        let offset = version == 1 ? range.lowerBound + 20 : range.lowerBound + 12
        guard offset + 4 <= range.upperBound else { return nil }
        return AKSubtitleSampleDecoder.readUInt32(in: data, at: offset)
    }

    private static func parseEDTS(in data: Data, range: Range<Int>) -> [EditSegment] {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let child = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: range.upperBound
            ) else {
                break
            }
            if child.type == "elst" {
                return parseELST(in: data, range: child.payloadRange)
            }
            cursor = child.boxEnd
        }
        return []
    }

    private static func parseELST(in data: Data, range: Range<Int>) -> [EditSegment] {
        guard range.count >= 8 else { return [] }
        let version = data[range.lowerBound]
        guard let entryCount = AKSubtitleSampleDecoder.readUInt32(
            in: data,
            at: range.lowerBound + 4
        )
        else {
            return []
        }

        var result: [EditSegment] = []
        var offset = range.lowerBound + 8
        let cappedCount = min(Int(entryCount), 64)

        for _ in 0 ..< cappedCount {
            if version == 1 {
                guard offset + 20 <= range.upperBound,
                      let dur = AKSubtitleSampleDecoder.readUInt64(in: data, at: offset),
                      let mediaTime = AKSubtitleSampleDecoder.readInt64(in: data, at: offset + 8)
                else { break }
                result.append(EditSegment(segmentDuration: dur, mediaTime: mediaTime))
                offset += 20
            } else {
                guard offset + 12 <= range.upperBound,
                      let dur32 = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset),
                      let mediaTime32 = AKSubtitleSampleDecoder.readInt32(in: data, at: offset + 4)
                else { break }
                result.append(
                    EditSegment(segmentDuration: UInt64(dur32), mediaTime: Int64(mediaTime32))
                )
                offset += 12
            }
        }
        return result
    }

    private static func parseMDIA(
        in data: Data,
        range: Range<Int>,
        handlerType: inout String,
        languageCode: inout String?,
        mediaTimescale: inout UInt32,
        sampleFormat: inout String,
        stts: inout [(UInt32, UInt32)],
        stsc: inout [(UInt32, UInt32)],
        sampleSizes: inout [UInt32],
        chunkOffsets: inout [UInt64]
    ) {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let child = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: range.upperBound
            ) else {
                break
            }

            switch child.type {
            case "mdhd":
                let (ts, lang) = parseMDHD(in: data, range: child.payloadRange)
                if let ts {
                    mediaTimescale = ts
                }
                if let lang {
                    languageCode = lang
                }

            case "hdlr":
                if child.payloadRange.count >= 12 {
                    let subOffset = child.payloadRange.lowerBound + 8
                    let subData = data.subdata(in: subOffset ..< (subOffset + 4))
                    handlerType = String(data: subData, encoding: .isoLatin1) ?? ""
                }

            case "minf":
                parseMINF(
                    in: data,
                    range: child.payloadRange,
                    sampleFormat: &sampleFormat,
                    stts: &stts,
                    stsc: &stsc,
                    sampleSizes: &sampleSizes,
                    chunkOffsets: &chunkOffsets
                )

            default:
                break
            }

            cursor = child.boxEnd
        }
    }

    private static func parseMDHD(in data: Data, range: Range<Int>) -> (UInt32?, String?) {
        guard range.count >= 24 else { return (nil, nil) }
        let version = data[range.lowerBound]
        let tsOffset = version == 1 ? range.lowerBound + 20 : range.lowerBound + 12
        let langOffset = version == 1 ? range.lowerBound + 32 : range.lowerBound + 20
        guard tsOffset + 4 <= range.upperBound else { return (nil, nil) }

        let timescale = AKSubtitleSampleDecoder.readUInt32(in: data, at: tsOffset)
        var language: String?
        if langOffset + 2 <= range.upperBound,
           let packed = AKSubtitleSampleDecoder.readUInt16(in: data, at: langOffset),
           packed != 0,
           let s1 = UnicodeScalar(Int((packed >> 10) & 0x1F) + 0x60),
           let s2 = UnicodeScalar(Int((packed >> 5) & 0x1F) + 0x60),
           let s3 = UnicodeScalar(Int(packed & 0x1F) + 0x60)
        {
            let code = String([Character(s1), Character(s2), Character(s3)])
            if code != "und" {
                language = code
            }
        }
        return (timescale, language)
    }

    private static func parseMINF(
        in data: Data,
        range: Range<Int>,
        sampleFormat: inout String,
        stts: inout [(UInt32, UInt32)],
        stsc: inout [(UInt32, UInt32)],
        sampleSizes: inout [UInt32],
        chunkOffsets: inout [UInt64]
    ) {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let child = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: range.upperBound
            ) else {
                break
            }
            if child.type == "stbl" {
                parseSTBL(
                    in: data,
                    range: child.payloadRange,
                    sampleFormat: &sampleFormat,
                    stts: &stts,
                    stsc: &stsc,
                    sampleSizes: &sampleSizes,
                    chunkOffsets: &chunkOffsets
                )
            }
            cursor = child.boxEnd
        }
    }

    private static func parseSTBL(
        in data: Data,
        range: Range<Int>,
        sampleFormat: inout String,
        stts: inout [(UInt32, UInt32)],
        stsc: inout [(UInt32, UInt32)],
        sampleSizes: inout [UInt32],
        chunkOffsets: inout [UInt64]
    ) {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let child = AKSubtitleSampleDecoder.readBoxHeader(
                in: data,
                at: cursor,
                limit: range.upperBound
            ) else {
                break
            }

            switch child.type {
            case "stsd":
                if child.payloadRange.count >= 16 {
                    let entryTypeOffset = child.payloadRange.lowerBound + 12
                    if entryTypeOffset + 4 <= child.payloadRange.upperBound {
                        sampleFormat = String(
                            data: data.subdata(in: entryTypeOffset ..< (entryTypeOffset + 4)),
                            encoding: .isoLatin1
                        ) ?? ""
                    }
                }
            case "stts":
                stts = parseSTTS(in: data, range: child.payloadRange)
            case "stsc":
                stsc = parseSTSC(in: data, range: child.payloadRange)
            case "stsz":
                sampleSizes = parseSTSZ(in: data, range: child.payloadRange)
            case "stco":
                chunkOffsets = parseSTCO(in: data, range: child.payloadRange)
            case "co64":
                chunkOffsets = parseCO64(in: data, range: child.payloadRange)
            default:
                break
            }

            cursor = child.boxEnd
        }
    }

    private static func parseSTTS(in data: Data, range: Range<Int>) -> [(UInt32, UInt32)] {
        guard range.count >= 8,
              let count = AKSubtitleSampleDecoder.readUInt32(in: data, at: range.lowerBound + 4)
        else { return [] }
        let capped = min(Int(count), maxSampleCount)
        var result: [(UInt32, UInt32)] = []
        result.reserveCapacity(capped)
        var offset = range.lowerBound + 8
        for _ in 0 ..< capped {
            guard offset + 8 <= range.upperBound,
                  let sampleCount = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset),
                  let delta = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset + 4)
            else { break }
            result.append((sampleCount, delta))
            offset += 8
        }
        return result
    }

    private static func parseSTSC(in data: Data, range: Range<Int>) -> [(UInt32, UInt32)] {
        guard range.count >= 8,
              let count = AKSubtitleSampleDecoder.readUInt32(in: data, at: range.lowerBound + 4)
        else { return [] }
        let capped = min(Int(count), maxSampleCount)
        var result: [(UInt32, UInt32)] = []
        result.reserveCapacity(capped)
        var offset = range.lowerBound + 8
        for _ in 0 ..< capped {
            guard offset + 12 <= range.upperBound,
                  let firstChunk = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset),
                  let samplesPerChunk = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset + 4)
            else { break }
            result.append((firstChunk, samplesPerChunk))
            offset += 12
        }
        return result
    }

    private static func parseSTSZ(in data: Data, range: Range<Int>) -> [UInt32] {
        guard range.count >= 12,
              let uniformSize = AKSubtitleSampleDecoder.readUInt32(
                  in: data,
                  at: range.lowerBound + 4
              ),
              let sampleCount = AKSubtitleSampleDecoder.readUInt32(
                  in: data,
                  at: range.lowerBound + 8
              )
        else { return [] }
        let capped = min(Int(sampleCount), maxSampleCount)
        if uniformSize > 0 {
            return Array(repeating: uniformSize, count: capped)
        }
        var sizes: [UInt32] = []
        sizes.reserveCapacity(capped)
        var offset = range.lowerBound + 12
        for _ in 0 ..< capped {
            guard offset + 4 <= range.upperBound,
                  let size = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset)
            else { break }
            sizes.append(size)
            offset += 4
        }
        return sizes
    }

    private static func parseSTCO(in data: Data, range: Range<Int>) -> [UInt64] {
        guard range.count >= 8,
              let count = AKSubtitleSampleDecoder.readUInt32(in: data, at: range.lowerBound + 4)
        else { return [] }
        let capped = min(Int(count), maxSampleCount)
        var offsets: [UInt64] = []
        offsets.reserveCapacity(capped)
        var offset = range.lowerBound + 8
        for _ in 0 ..< capped {
            guard offset + 4 <= range.upperBound,
                  let val = AKSubtitleSampleDecoder.readUInt32(in: data, at: offset)
            else { break }
            offsets.append(UInt64(val))
            offset += 4
        }
        return offsets
    }

    private static func parseCO64(in data: Data, range: Range<Int>) -> [UInt64] {
        guard range.count >= 8,
              let count = AKSubtitleSampleDecoder.readUInt32(in: data, at: range.lowerBound + 4)
        else { return [] }
        let capped = min(Int(count), maxSampleCount)
        var offsets: [UInt64] = []
        offsets.reserveCapacity(capped)
        var offset = range.lowerBound + 8
        for _ in 0 ..< capped {
            guard offset + 8 <= range.upperBound,
                  let val = AKSubtitleSampleDecoder.readUInt64(in: data, at: offset)
            else { break }
            offsets.append(val)
            offset += 8
        }
        return offsets
    }

    // MARK: - Track Matching & Schedule Building

    static func selectSubtitleTrack(
        from tracks: [TrackTable],
        preferredTrackID: CMPersistentTrackID?,
        preferredLanguage: String?
    ) -> TrackTable? {
        let supportedTracks = tracks.filter {
            let fmt = $0.sampleFormat.lowercased()
            return fmt != "c608" && fmt != "c708"
        }
        guard !supportedTracks.isEmpty else { return nil }

        if let preferredTrackID, preferredTrackID > 0,
           let exactID = supportedTracks.first(where: { $0.trackID == UInt32(preferredTrackID) })
        {
            return exactID
        }

        if let preferredLanguage, !preferredLanguage.isEmpty {
            let normalizedTarget = canonicalLanguagePrimary(preferredLanguage)
            if let langMatch = supportedTracks.first(where: {
                guard let trackLang = $0.languageCode else { return false }
                return canonicalLanguagePrimary(trackLang) == normalizedTarget
            }) {
                return langMatch
            }
        }

        return supportedTracks.first
    }

    static func buildSampleSchedule(
        track: TrackTable,
        movieTimescale: UInt32
    ) -> [SampleLocation] {
        let sampleCount = track.sampleSizes.count
        guard sampleCount > 0, !track.chunkOffsets.isEmpty, !track.stsc.isEmpty else {
            return []
        }

        // Expand stts timestamps (ticks in track.mediaTimescale)
        var sampleTimes: [(ptsTicks: UInt64, durationTicks: UInt32)] = []
        sampleTimes.reserveCapacity(sampleCount)
        var currentTicks: UInt64 = 0
        for entry in track.stts {
            for _ in 0 ..< entry.count {
                if sampleTimes.count >= sampleCount {
                    break
                }
                sampleTimes.append((currentTicks, entry.delta))
                currentTicks += UInt64(entry.delta)
            }
            if sampleTimes.count >= sampleCount {
                break
            }
        }
        while sampleTimes.count < sampleCount {
            sampleTimes.append((currentTicks, 0))
        }

        // Compute Edit List timeline offset
        var editOffsetSeconds: TimeInterval = 0
        if !track.edits.isEmpty, movieTimescale > 0 {
            var emptyLeadSeconds: TimeInterval = 0
            for edit in track.edits {
                if edit.mediaTime == -1 {
                    emptyLeadSeconds += Double(edit.segmentDuration) / Double(movieTimescale)
                } else {
                    let mediaShift = Double(edit.mediaTime) / Double(track.mediaTimescale)
                    editOffsetSeconds = emptyLeadSeconds - mediaShift
                    break
                }
            }
        }

        // Map sample indices onto chunk file offsets
        var locations: [SampleLocation] = []
        locations.reserveCapacity(sampleCount)
        var sampleIdx = 0

        for chunkIdx in 0 ..< track.chunkOffsets.count {
            guard sampleIdx < sampleCount else { break }
            let oneBasedChunk = UInt32(chunkIdx + 1)

            // Find active stsc entry where firstChunk <= oneBasedChunk
            var samplesInChunk: UInt32 = track.stsc[0].samplesPerChunk
            for stscEntry in track.stsc {
                if stscEntry.firstChunk <= oneBasedChunk {
                    samplesInChunk = stscEntry.samplesPerChunk
                } else {
                    break
                }
            }

            var byteOffset = track.chunkOffsets[chunkIdx]
            for _ in 0 ..< samplesInChunk {
                guard sampleIdx < sampleCount else { break }
                let size = track.sampleSizes[sampleIdx]
                let timing = sampleTimes[sampleIdx]
                let startSec = (Double(timing.ptsTicks) / Double(track.mediaTimescale))
                    + editOffsetSeconds
                let durationSec: TimeInterval? = timing.durationTicks > 0
                    ? Double(timing.durationTicks) / Double(track.mediaTimescale)
                    : nil

                if size > 0, startSec >= 0 {
                    locations.append(
                        SampleLocation(
                            fileOffset: byteOffset,
                            byteLength: size,
                            startTime: startSec,
                            duration: durationSec
                        )
                    )
                }
                byteOffset += UInt64(size)
                sampleIdx += 1
            }
        }

        return locations
    }

    // MARK: - Sample Fetching & Decoding

    private struct ByteRangeBatch: Sendable {
        let startOffset: UInt64
        let totalLength: Int
        let samples: [SampleLocation]
    }

    private static func coalesceBatches(from samples: [SampleLocation]) -> [ByteRangeBatch] {
        guard let first = samples.first else { return [] }
        var batches: [ByteRangeBatch] = []

        var currentStart = first.fileOffset
        var currentEnd = first.fileOffset + UInt64(first.byteLength)
        var currentSamples: [SampleLocation] = [first]

        for sample in samples.dropFirst() {
            let sampleEnd = sample.fileOffset + UInt64(sample.byteLength)
            let gap = sample.fileOffset >= currentEnd ? (sample.fileOffset - currentEnd) : 0
            let projectedSpan = max(currentEnd, sampleEnd) - currentStart

            if sample.fileOffset >= currentEnd,
               gap <= coalesceGapBytes,
               projectedSpan <= maxCoalescedSpanBytes
            {
                currentEnd = max(currentEnd, sampleEnd)
                currentSamples.append(sample)
            } else {
                batches.append(
                    ByteRangeBatch(
                        startOffset: currentStart,
                        totalLength: Int(currentEnd - currentStart),
                        samples: currentSamples
                    )
                )
                currentStart = sample.fileOffset
                currentEnd = sampleEnd
                currentSamples = [sample]
            }
        }

        batches.append(
            ByteRangeBatch(
                startOffset: currentStart,
                totalLength: Int(currentEnd - currentStart),
                samples: currentSamples
            )
        )
        return batches
    }

    private static func fetchAndDecodeSamples(
        url: URL,
        samples: [SampleLocation],
        subtype: String,
        httpHeaders: [String: String],
        urlSession: URLSession
    ) async -> [AKSubtitleCue] {
        let batches = coalesceBatches(from: samples)
        guard !batches.isEmpty else { return [] }

        var cuesByBatch: [Int: [AKSubtitleCue]] = [:]

        await withTaskGroup(of: (Int, [AKSubtitleCue]).self) { group in
            var nextIdx = 0
            let initial = min(maxConcurrentRangeRequests, batches.count)

            for _ in 0 ..< initial {
                let batchIdx = nextIdx
                let batch = batches[batchIdx]
                nextIdx += 1
                group.addTask {
                    let cues = await fetchAndDecodeBatch(
                        url: url,
                        batch: batch,
                        subtype: subtype,
                        httpHeaders: httpHeaders,
                        urlSession: urlSession
                    )
                    return (batchIdx, cues)
                }
            }

            while let (batchIdx, cues) = await group.next() {
                cuesByBatch[batchIdx] = cues
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIdx < batches.count {
                    let batchToRun = nextIdx
                    let batch = batches[batchToRun]
                    nextIdx += 1
                    group.addTask {
                        let cues = await fetchAndDecodeBatch(
                            url: url,
                            batch: batch,
                            subtype: subtype,
                            httpHeaders: httpHeaders,
                            urlSession: urlSession
                        )
                        return (batchToRun, cues)
                    }
                }
            }
        }

        var allCues: [AKSubtitleCue] = []
        for idx in 0 ..< batches.count {
            if let chunkCues = cuesByBatch[idx] {
                allCues.append(contentsOf: chunkCues)
            }
        }
        return allCues
    }

    private static func fetchAndDecodeBatch(
        url: URL,
        batch: ByteRangeBatch,
        subtype: String,
        httpHeaders: [String: String],
        urlSession: URLSession
    ) async -> [AKSubtitleCue] {
        guard !Task.isCancelled else { return [] }
        do {
            let outcome = try await fetchByteRange(
                url: url,
                offset: batch.startOffset,
                length: batch.totalLength,
                httpHeaders: httpHeaders,
                urlSession: urlSession
            )
            let buffer: Data
            let bufferBaseFileOffset: UInt64
            switch outcome {
            case let .partial(data, _):
                buffer = data
                bufferBaseFileOffset = batch.startOffset
            case let .fullFile(data, _):
                buffer = data
                bufferBaseFileOffset = 0
            case .unsupported:
                return []
            }

            var cues: [AKSubtitleCue] = []
            for sample in batch.samples {
                guard sample.fileOffset >= bufferBaseFileOffset else { continue }
                let localStart = Int(sample.fileOffset - bufferBaseFileOffset)
                let localEnd = localStart + Int(sample.byteLength)
                guard localEnd <= buffer.count else { continue }
                let slice = buffer.subdata(in: localStart ..< localEnd)
                if let text = AKSubtitleSampleDecoder.decode(
                    payload: slice,
                    subtypeString: subtype
                ),
                    !text.isEmpty
                {
                    cues.append(
                        AKSubtitleCue(
                            text: text,
                            itemTime: CMTime(seconds: sample.startTime, preferredTimescale: 600),
                            duration: sample.duration
                        )
                    )
                }
            }
            return cues
        } catch {
            return []
        }
    }

    private static func decodeSamplesFromFullBuffer(
        _ fullData: Data,
        samples: [SampleLocation],
        subtype: String
    ) -> [AKSubtitleCue] {
        var cues: [AKSubtitleCue] = []
        for sample in samples {
            let start = Int(sample.fileOffset)
            let end = start + Int(sample.byteLength)
            guard start >= 0, end <= fullData.count else { continue }
            let slice = fullData.subdata(in: start ..< end)
            if let text = AKSubtitleSampleDecoder.decode(payload: slice, subtypeString: subtype),
               !text.isEmpty
            {
                cues.append(
                    AKSubtitleCue(
                        text: text,
                        itemTime: CMTime(seconds: sample.startTime, preferredTimescale: 600),
                        duration: sample.duration
                    )
                )
            }
        }
        return cues
    }

    // MARK: - Safe HTTP Range Request

    private static func fetchByteRange(
        url: URL,
        offset: UInt64,
        length: Int,
        httpHeaders: [String: String],
        urlSession: URLSession
    ) async throws -> RangeFetchOutcome {
        guard length > 0 else { return .unsupported }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (field, value) in httpHeaders
            where field.caseInsensitiveCompare("Range") != .orderedSame
        {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let endByte = offset + UInt64(length) - 1
        request.setValue("bytes=\(offset)-\(endByte)", forHTTPHeaderField: "Range")

        let (byteStream, response) = try await urlSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            return .unsupported
        }

        let responseURL = http.url ?? url

        if http.statusCode == 206 {
            var data = Data()
            data.reserveCapacity(min(length, maxMoovBytes))
            for try await byte in byteStream {
                if Task.isCancelled {
                    return .unsupported
                }
                data.append(byte)
                if data.count >= length {
                    break
                }
            }
            return .partial(data: data, responseURL: responseURL)
        }

        if http.statusCode == 200 {
            // Only accept a 200 (full file) if its declared Content-Length fits within our
            // small-file
            // cap; otherwise abort immediately without streaming large media.
            let expected = http.expectedContentLength
            guard expected > 0, expected <= Int64(maxFullFileFallbackBytes) else {
                return .unsupported
            }
            var data = Data()
            data.reserveCapacity(Int(expected))
            for try await byte in byteStream {
                if Task.isCancelled {
                    return .unsupported
                }
                data.append(byte)
                if data.count > maxFullFileFallbackBytes {
                    return .unsupported
                }
            }
            return .fullFile(data: data, responseURL: responseURL)
        }

        return .unsupported
    }

    private static func canonicalLanguagePrimary(_ raw: String) -> String {
        let locale = Locale(identifier: raw)
        let code = locale.language.languageCode?.identifier ?? raw
        return code.lowercased()
    }
}
