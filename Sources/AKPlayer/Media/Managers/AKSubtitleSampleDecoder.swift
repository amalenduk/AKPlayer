//
//   AKSubtitleSampleDecoder.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@preconcurrency import AVFoundation
import CoreMedia
import Foundation

// MARK: - AKSubtitleSampleDecoder

/// Decodes raw subtitle sample payloads from QuickTime / ISO-BMFF tracks (`tx3g`, `text`, `wvtt`)
/// shared across local `AVAssetReader` extraction, remote progressive MP4 range extraction, and
/// CMAF HLS WebVTT segments.
enum AKSubtitleSampleDecoder {
    struct SegmentCue: Sendable {
        let offset: TimeInterval
        let duration: TimeInterval?
        let text: String
    }

    // MARK: - FourCC Constants

    private static let fourCCTx3g: FourCharCode = 0x7478_3367 // "tx3g"
    private static let fourCCText: FourCharCode = 0x7465_7874 // "text"
    private static let fourCCWvtt: FourCharCode = 0x7776_7474 // "wvtt"
    private static let fourCCC608: FourCharCode = 0x6336_3038 // "c608"
    private static let fourCCC708: FourCharCode = 0x6337_3038 // "c708"

    static func fourCharCode(from string: String) -> FourCharCode {
        var code: FourCharCode = 0
        for byte in string.utf8.prefix(4) {
            code = (code << 8) | FourCharCode(byte)
        }
        return code
    }

    // MARK: - Sample Decoding

    static func decode(sampleBuffer: CMSampleBuffer) -> String? {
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
        let subtype: FourCharCode? = CMSampleBufferGetFormatDescription(sampleBuffer).map {
            CMFormatDescriptionGetMediaSubType($0)
        }
        return decode(payload: rawData, subtype: subtype)
    }

    static func decode(payload rawData: Data, subtypeString: String) -> String? {
        decode(payload: rawData, subtype: fourCharCode(from: subtypeString))
    }

    static func decode(payload rawData: Data, subtype: FourCharCode?) -> String? {
        guard !rawData.isEmpty else { return nil }

        switch subtype {
        case fourCCC608, fourCCC708:
            // Raw EIA-608/CEA-708 channel bytes are binary telemetry; legibleOutput decodes them
            // live.
            return nil

        case fourCCWvtt:
            return decodeWVTTPayload(rawData)

        case fourCCTx3g, fourCCText:
            return decodeTimedTextPayload(rawData, allowPlainTextFallback: false)

        default:
            // Try structured decoders first before falling back to validated UTF-8 text.
            if let vtt = decodeWVTTPayload(rawData) {
                return vtt
            }
            return decodeTimedTextPayload(rawData, allowPlainTextFallback: true)
        }
    }

    // MARK: - tx3g / QT Timed Text

    private static func decodeTimedTextPayload(
        _ rawData: Data,
        allowPlainTextFallback: Bool
    ) -> String? {
        if rawData.count >= 2 {
            let textLength = Int(UInt16(rawData[rawData.startIndex]) << 8
                | UInt16(rawData[rawData.startIndex + 1]))
            if textLength == 0, !allowPlainTextFallback {
                // Explicit tx3g/text clear sample (2-byte length == 0)
                return nil
            }
            if textLength > 0, 2 + textLength <= rawData.count {
                let start = rawData.startIndex + 2
                let slice = rawData.subdata(in: start ..< (start + textLength))
                if let decoded = decodeStringWithBOMFallback(slice) {
                    let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
            }
        }

        guard allowPlainTextFallback, let plain = String(data: rawData, encoding: .utf8) else {
            return nil
        }
        // Guard against misinterpreting binary sample bytes as UTF-8
        let controlCount = plain.unicodeScalars.count { scalar in
            CharacterSet.controlCharacters.contains(scalar)
                && scalar != "\n" && scalar != "\r" && scalar != "\t"
        }
        guard controlCount == 0 else { return nil }
        let cleaned = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func decodeStringWithBOMFallback(_ data: Data) -> String? {
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if b0 == 0xFE, b1 == 0xFF {
                return String(data: data.dropFirst(2), encoding: .utf16BigEndian)
            }
            if b0 == 0xFF, b1 == 0xFE {
                return String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
            }
        }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - ISO-BMFF wvtt (vttc / payl / vtte)

    static func decodeWVTTPayload(_ rawData: Data) -> String? {
        var collectedTexts: [String] = []
        collectVTTCTexts(
            in: rawData,
            range: rawData.startIndex ..< rawData.endIndex,
            into: &collectedTexts
        )
        guard !collectedTexts.isEmpty else { return nil }
        return collectedTexts.joined(separator: "\n")
    }

    /// Scans CMAF/fMP4 WebVTT segment boxes (`vttc`/`payl` directly inside `mdat`).
    static func extractISOBMFFSegmentVTTCues(from data: Data) -> [SegmentCue] {
        var rawTexts: [String] = []
        scanForMDATVTTCBoxes(in: data, range: data.startIndex ..< data.endIndex, into: &rawTexts)
        guard !rawTexts.isEmpty else { return [] }
        return rawTexts.map { SegmentCue(offset: 0, duration: nil, text: $0) }
    }

    private static func scanForMDATVTTCBoxes(
        in data: Data,
        range: Range<Int>,
        into texts: inout [String]
    ) {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let header = readBoxHeader(in: data, at: cursor, limit: range.upperBound) else {
                break
            }
            if header.type == "mdat" {
                collectVTTCTexts(in: data, range: header.payloadRange, into: &texts)
            }
            cursor = header.boxEnd
        }
    }

    private static func collectVTTCTexts(
        in data: Data,
        range: Range<Int>,
        into texts: inout [String]
    ) {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let header = readBoxHeader(in: data, at: cursor, limit: range.upperBound) else {
                break
            }
            if header.type == "vttc" || header.type == "vttx" {
                if let cueText = extractPAYL(in: data, range: header.payloadRange),
                   !cueText.isEmpty
                {
                    texts.append(cueText)
                }
            }
            cursor = header.boxEnd
        }
    }

    private static func extractPAYL(in data: Data, range: Range<Int>) -> String? {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let header = readBoxHeader(in: data, at: cursor, limit: range.upperBound) else {
                break
            }
            if header.type == "payl" {
                let slice = data.subdata(in: header.payloadRange)
                if let raw = String(data: slice, encoding: .utf8) {
                    let cleaned = AKHLSSubtitleExtractor.cleanWebVTTText(raw)
                    return cleaned.isEmpty ? nil : cleaned
                }
            }
            cursor = header.boxEnd
        }
        return nil
    }

    // MARK: - Box Header Reader

    struct BoxHeader {
        let type: String
        let boxStart: Int
        let payloadStart: Int
        let boxEnd: Int

        var payloadRange: Range<Int> {
            payloadStart ..< boxEnd
        }
    }

    static func readBoxHeader(in data: Data, at offset: Int, limit: Int) -> BoxHeader? {
        guard offset >= 0, offset + 8 <= limit, limit <= data.endIndex else { return nil }
        guard let size32 = readUInt32(in: data, at: offset),
              let typeData = Optional(data.subdata(in: (offset + 4) ..< (offset + 8))),
              let type = String(data: typeData, encoding: .isoLatin1)
        else {
            return nil
        }

        let boxSize: UInt64
        let headerLength: Int
        if size32 == 1 {
            guard offset + 16 <= limit, let size64 = readUInt64(in: data, at: offset + 8) else {
                return nil
            }
            guard size64 >= 16 else { return nil }
            boxSize = size64
            headerLength = 16
        } else if size32 == 0 {
            boxSize = UInt64(limit - offset)
            headerLength = 8
        } else {
            guard size32 >= 8 else { return nil }
            boxSize = UInt64(size32)
            headerLength = 8
        }

        let maxSpan = UInt64(limit - offset)
        guard boxSize <= maxSpan else { return nil }
        let boxEnd = offset + Int(boxSize)
        return BoxHeader(
            type: type,
            boxStart: offset,
            payloadStart: offset + headerLength,
            boxEnd: boxEnd
        )
    }

    static func readUInt16(in data: Data, at offset: Int) -> UInt16? {
        guard offset >= data.startIndex, offset + 2 <= data.endIndex else { return nil }
        return (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    static func readUInt32(in data: Data, at offset: Int) -> UInt32? {
        guard offset >= data.startIndex, offset + 4 <= data.endIndex else { return nil }
        return (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    static func readInt32(in data: Data, at offset: Int) -> Int32? {
        readUInt32(in: data, at: offset).map { Int32(bitPattern: $0) }
    }

    static func readUInt64(in data: Data, at offset: Int) -> UInt64? {
        guard offset >= data.startIndex, offset + 8 <= data.endIndex else { return nil }
        var value: UInt64 = 0
        for idx in 0 ..< 8 {
            value = (value << 8) | UInt64(data[offset + idx])
        }
        return value
    }

    static func readInt64(in data: Data, at offset: Int) -> Int64? {
        readUInt64(in: data, at: offset).map { Int64(bitPattern: $0) }
    }
}
