//
//   AKSubtitleOutputServiceTests.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@testable import AKPlayer
import AVFoundation
import Synchronization
import Testing

struct AKSubtitleOutputServiceTests {
    @Test func subtitleCuePropertiesAndCalculations() {
        let cue = AKSubtitleCue(
            text: "Hello, world!",
            attributedText: AttributedString("Hello, world!"),
            itemTime: CMTime(seconds: 12.5, preferredTimescale: 600)
        )

        #expect(cue.text == "Hello, world!")
        #expect(cue.attributedText != nil)
        #expect(cue.itemTime.seconds == 12.5)
        #expect(!cue.isEmpty)

        let emptyCue = AKSubtitleCue(
            text: "   \n  \t  ",
            itemTime: .zero
        )
        #expect(emptyCue.isEmpty)
    }

    @Test func subtitleOutputServiceStartAndStop() throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/video.mp4")),
            type: .clip
        )
        let service = media.subtitleOutput

        #expect(!service.isRunning)
        #expect(service.currentCue == nil)
        #expect(service.suppressesPlayerRendering == true)

        // Start service
        service.start()
        #expect(service.isRunning == true)

        // Calling start again is idempotent
        service.start()
        #expect(service.isRunning == true)

        // Stop service
        service.stop()
        #expect(service.isRunning == false)
        #expect(service.currentCue == nil)

        // Calling stop again is idempotent
        service.stop()
        #expect(service.isRunning == false)
    }

    @Test func subtitleOutputServiceEvents() async throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/video.mp4")),
            type: .clip
        )
        let service = media.subtitleOutput
        let stream = service.events

        service.start()
        service.stop()

        var events: [AKSubtitleEvent] = []
        for await event in stream {
            events.append(event)
            if events.count >= 3 {
                break
            }
        }

        #expect(events.contains(.isRunningDidChange(true)))
        #expect(events.contains(.isRunningDidChange(false)))
        #expect(events.contains(.cueDidChange(nil)))
    }

    @Test @MainActor func observablePlayerSubtitleControls() async throws {
        let player = AKPlayer()
        let observable = AKPlayerObservable(player: player)

        #expect(observable.currentSubtitleCue == nil)
        #expect(observable.currentSubtitleText == nil)
        #expect(observable.isSubtitleOutputRunning == false)

        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/video.mp4")),
            type: .clip
        )
        let events = player.events
        player.load(media: media)

        for await event in events {
            if case .mediaDidChange = event {
                try? await Task.sleep(nanoseconds: 50_000_000)
                break
            }
        }

        #expect(observable.currentMedia != nil)
        observable.startSubtitleOutput()
        #expect(media.subtitleOutput.isRunning == true)

        observable.stopSubtitleOutput()
        #expect(media.subtitleOutput.isRunning == false)
    }

    @Test func subtitleCueHistoryDeduplicationSortingAndReset() async throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/video.mp4")),
            type: .clip
        )
        let service = try #require(media.subtitleOutput as? AKSubtitleOutputService)
        let stream = service.events

        service.recordCue(AKSubtitleCue(
            text: "Second cue",
            itemTime: CMTime(seconds: 6.0, preferredTimescale: 600),
            duration: 2.5
        ))
        service.recordCue(AKSubtitleCue(
            text: "First cue",
            itemTime: CMTime(seconds: 1.5, preferredTimescale: 600),
            duration: 3.0
        ))
        // Duplicate within 0.25s should be ignored.
        service.recordCue(AKSubtitleCue(
            text: "First cue",
            itemTime: CMTime(seconds: 1.6, preferredTimescale: 600)
        ))

        #expect(service.cueHistory.count == 2)
        #expect(service.cueHistory[0].text == "First cue")
        #expect(service.cueHistory[0].duration == 3.0)
        #expect(service.cueHistory[1].text == "Second cue")

        service.clearCueHistory()
        #expect(service.cueHistory.isEmpty)

        var sawClearHistory = false
        for await event in stream {
            if case let .cueHistoryDidChange(history) = event, history.isEmpty {
                sawClearHistory = true
                break
            }
        }
        #expect(sawClearHistory)
    }

    @Test func subtitleCueHistoryUpgradesDurationWhenExtractedCueArrivesAfterLiveCue() throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/stream.m3u8")),
            type: .clip
        )
        let service = try #require(media.subtitleOutput as? AKSubtitleOutputService)

        // Live legibleOutput delivers cue without explicit duration first
        service.recordCue(AKSubtitleCue(
            text: "Hello live",
            itemTime: CMTime(seconds: 2.0, preferredTimescale: 600)
        ))
        #expect(service.cueHistory.count == 1)
        #expect(service.cueHistory[0].duration == nil)

        // Upfront extractor later merges the same cue with explicit duration
        service.recordCue(AKSubtitleCue(
            text: "Hello live",
            itemTime: CMTime(seconds: 2.0, preferredTimescale: 600),
            duration: 3.5
        ))
        #expect(service.cueHistory.count == 1)
        #expect(service.cueHistory[0].duration == 3.5)
    }

    @Test func hlsManifestParsingQuoteAwareAttributesAndTrackSelection() throws {
        let masterURL = try #require(URL(string: "https://cdn.example.com/hls/master.m3u8"))
        let masterManifest = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English, Plain",DEFAULT=YES,AUTOSELECT=YES,LANGUAGE="en",URI="subs/en/index.m3u8"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English, SDH",AUTOSELECT=YES,LANGUAGE="en",CHARACTERISTICS="public.accessibility.transcribes-spoken-dialog",URI="subs/en-sdh/index.m3u8"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Spanish",LANGUAGE="es",URI="subs/es/index.m3u8"
        #EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS,GROUP-ID="cc",NAME="CC1",LANGUAGE="en",INSTREAM-ID="CC1"
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,SUBTITLES="subs"
        video/high.m3u8
        """

        let parsed = AKHLSSubtitleExtractor.parsePlaylist(masterManifest, baseURL: masterURL)
        #expect(parsed.subtitleEntries.count == 4)
        #expect(parsed.preferredSubtitleGroupIDs == ["subs"])

        // Matches English Plain
        let plainDescriptor = AKHLSSubtitleExtractor.SelectedTrackDescriptor(
            displayName: "English, Plain",
            languageTag: "en",
            isForced: false,
            isClosedCaptionOrSDH: false
        )
        let plainMatch = AKHLSSubtitleExtractor.selectMatchingSubtitleEntry(
            from: parsed.subtitleEntries,
            preferredGroupIDs: parsed.preferredSubtitleGroupIDs,
            selectedTrack: plainDescriptor
        )
        #expect(plainMatch?.uri?.absoluteString == "https://cdn.example.com/hls/subs/en/index.m3u8")

        // Matches Spanish
        let esDescriptor = AKHLSSubtitleExtractor.SelectedTrackDescriptor(
            displayName: "Spanish",
            languageTag: "es-ES",
            isForced: false,
            isClosedCaptionOrSDH: false
        )
        let esMatch = AKHLSSubtitleExtractor.selectMatchingSubtitleEntry(
            from: parsed.subtitleEntries,
            preferredGroupIDs: parsed.preferredSubtitleGroupIDs,
            selectedTrack: esDescriptor
        )
        #expect(esMatch?.uri?.absoluteString == "https://cdn.example.com/hls/subs/es/index.m3u8")

        // Matches SDH WebVTT track over plain English
        let sdhDescriptor = AKHLSSubtitleExtractor.SelectedTrackDescriptor(
            displayName: "English, SDH",
            languageTag: "en",
            isForced: false,
            isClosedCaptionOrSDH: true
        )
        let sdhMatch = AKHLSSubtitleExtractor.selectMatchingSubtitleEntry(
            from: parsed.subtitleEntries,
            preferredGroupIDs: parsed.preferredSubtitleGroupIDs,
            selectedTrack: sdhDescriptor
        )
        #expect(sdhMatch?.uri?
            .absoluteString == "https://cdn.example.com/hls/subs/en-sdh/index.m3u8")

        // Selecting in-band CC1 (no URI) returns nil instead of wrongly fetching WebVTT
        let cc1Descriptor = AKHLSSubtitleExtractor.SelectedTrackDescriptor(
            displayName: "CC1",
            languageTag: "en",
            isForced: false,
            isClosedCaptionOrSDH: true
        )
        let cc1Match = AKHLSSubtitleExtractor.selectMatchingSubtitleEntry(
            from: parsed.subtitleEntries,
            preferredGroupIDs: parsed.preferredSubtitleGroupIDs,
            selectedTrack: cc1Descriptor
        )
        #expect(cc1Match == nil)
    }

    @Test func hlsWebVTTTimestampMapDiscontinuityAndEntityExtractionOverHTTP() async throws {
        let masterURL = try #require(URL(string: "https://hls.test.local/master.m3u8"))
        let enPlaylistURL = try #require(URL(string: "https://hls.test.local/subs/en.m3u8"))
        let esPlaylistURL = try #require(URL(string: "https://hls.test.local/subs/es.m3u8"))
        let seg0URL = try #require(URL(string: "https://hls.test.local/subs/en_0.vtt"))
        let seg1URL = try #require(URL(string: "https://hls.test.local/subs/en_1.vtt"))
        let esSeg0URL = try #require(URL(string: "https://hls.test.local/subs/es_0.vtt"))

        let masterBody = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",DEFAULT=YES,LANGUAGE="en",URI="subs/en.m3u8"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Spanish",LANGUAGE="es",URI="subs/es.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=1500000,SUBTITLES="subs"
        main.m3u8
        """
        let enMediaBody = """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:10.0,
        en_0.vtt
        #EXT-X-DISCONTINUITY
        #EXTINF:10.0,
        en_1.vtt
        #EXT-X-ENDLIST
        """
        let esMediaBody = """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:10.0,
        es_0.vtt
        #EXT-X-ENDLIST
        """
        let seg0VTT = """
        WEBVTT
        X-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000

        00:00:02.500 --> 00:00:05.000
        <i>Tom &amp; Jerry</i>
        """
        let seg1VTT = """
        WEBVTT
        X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000

        00:00:03.000 --> 00:00:06.250
        <c.white>Discontinuity&nbsp;cue</c>
        """
        let esSeg0VTT = """
        WEBVTT

        00:00:01.000 --> 00:00:04.000
        Hola mundo
        """

        let session = MockSubtitleURLProtocol.makeSession(
            expectedHeader: ("Authorization", "Bearer sub-token"),
            responses: [
                masterURL: Data(masterBody.utf8),
                enPlaylistURL: Data(enMediaBody.utf8),
                esPlaylistURL: Data(esMediaBody.utf8),
                seg0URL: Data(seg0VTT.utf8),
                seg1URL: Data(seg1VTT.utf8),
                esSeg0URL: Data(esSeg0VTT.utf8),
            ]
        )

        let enCues = await AKHLSSubtitleExtractor.extractCues(
            from: masterURL,
            selectedTrack: .init(
                displayName: "English",
                languageTag: "en",
                isForced: false,
                isClosedCaptionOrSDH: false
            ),
            httpHeaders: ["Authorization": "Bearer sub-token"],
            urlSession: session
        )
        #expect(enCues.count == 2)
        #expect(enCues[0].text == "Tom & Jerry")
        #expect(abs(enCues[0].itemTime.seconds - 2.5) < 0.01)
        #expect(abs((enCues[0].duration ?? 0) - 2.5) < 0.01)
        #expect(enCues[1].text == "Discontinuity cue")
        #expect(abs(enCues[1].itemTime.seconds - 13.0) < 0.01)
        #expect(abs((enCues[1].duration ?? 0) - 3.25) < 0.01)

        // Switching selected track extracts Spanish cues instead of English
        let esCues = await AKHLSSubtitleExtractor.extractCues(
            from: masterURL,
            selectedTrack: .init(
                displayName: "Spanish",
                languageTag: "es",
                isForced: false,
                isClosedCaptionOrSDH: false
            ),
            httpHeaders: ["Authorization": "Bearer sub-token"],
            urlSession: session
        )
        #expect(esCues.count == 1)
        #expect(esCues[0].text == "Hola mundo")
        #expect(abs(esCues[0].itemTime.seconds - 1.0) < 0.01)
    }

    @Test func subtitleSampleDecoderHandlesTx3gClearSampleUTF16WVTTAndSkipsCEA608() {
        // 1. tx3g length-0 clear sample must return nil
        let clearTx3g = Data([0x00, 0x00])
        #expect(AKSubtitleSampleDecoder.decode(payload: clearTx3g, subtypeString: "tx3g") == nil)

        // 2. tx3g UTF-8 text followed by a 'styl' modifier atom ignores binary modifier tail
        var utf8Tx3g = Data([0x00, 0x05]) + Data("Hello".utf8)
        utf8Tx3g.append(contentsOf: [0x00, 0x00, 0x00, 0x10, 0x73, 0x74, 0x79, 0x6C, 0x00, 0x00])
        #expect(AKSubtitleSampleDecoder.decode(payload: utf8Tx3g, subtypeString: "tx3g") == "Hello")

        // 3. tx3g UTF-16BE with BOM
        let utf16Body = Data([0xFE, 0xFF]) + ("Hi".data(using: .utf16BigEndian) ?? Data())
        let utf16Tx3g = Data([0x00, UInt8(utf16Body.count)]) + utf16Body
        #expect(AKSubtitleSampleDecoder.decode(payload: utf16Tx3g, subtypeString: "tx3g") == "Hi")

        // 4. wvtt ISOBMFF vttc -> payl box
        let paylText = Data("<i>One &amp; Two</i>".utf8)
        let paylBox = makeMP4Box(type: "payl", payload: paylText)
        let vttcBox = makeMP4Box(type: "vttc", payload: paylBox)
        #expect(AKSubtitleSampleDecoder
            .decode(payload: vttcBox, subtypeString: "wvtt") == "One & Two")

        // 5. Raw c608 bytes are never emitted as gibberish
        let rawC608 = Data([0x80, 0x80, 0x94, 0x20])
        #expect(AKSubtitleSampleDecoder.decode(payload: rawC608, subtypeString: "c608") == nil)
    }

    @Test func progressiveMP4MoovAtEndExtractsSelectedTrackOverHTTPRangeWithoutDownloadingMdatBody(
    ) async throws {
        // Build a valid MP4 file where `mdat` comes BEFORE `moov` (simulated video payload gap
        // before two tx3g subtitle samples) and two subtitle tracks exist (track 2 = eng, track 3 =
        // spa).
        let enSample1 = Data([0x00, 0x0C]) + Data("English Line".utf8)
        let esSample1 = Data([0x00, 0x0D]) + Data("Spanish Linea".utf8)

        let ftyp = makeMP4Box(type: "ftyp", payload: Data("isom\0\0\u{02}\0isom".utf8))
        // Simulate 128 KB video payload at start of mdat followed by subtitle samples at the end
        var mdatPayload = Data(repeating: 0xAA, count: 131_072)
        let enOffset = UInt32(ftyp.count + 8 + mdatPayload.count)
        mdatPayload.append(enSample1)
        let esOffset = UInt32(ftyp.count + 8 + mdatPayload.count)
        mdatPayload.append(esSample1)
        let mdat = makeMP4Box(type: "mdat", payload: mdatPayload)

        let engTrack = makeMP4SubtitleTrak(
            trackID: 2,
            packedLanguage: packISOLang("eng"),
            sampleFormat: "tx3g",
            timescale: 1000,
            emptyEditDelayMs: 500,
            sampleDurationTicks: 2500,
            sampleSize: UInt32(enSample1.count),
            chunkOffset: enOffset
        )
        let spaTrack = makeMP4SubtitleTrak(
            trackID: 3,
            packedLanguage: packISOLang("spa"),
            sampleFormat: "tx3g",
            timescale: 1000,
            emptyEditDelayMs: 0,
            sampleDurationTicks: 3000,
            sampleSize: UInt32(esSample1.count),
            chunkOffset: esOffset
        )
        let mvhd = makeMVHD(timescale: 1000)
        let moov = makeMP4Box(type: "moov", payload: mvhd + engTrack + spaTrack)

        let fullMP4 = ftyp + mdat + moov
        let mp4URL = try #require(URL(string: "https://cdn.test.local/movies/trailer.mp4"))

        let stats = MockRangeServerState()
        let session = MockSubtitleURLProtocol.makeRangeSession(
            url: mp4URL,
            fileData: fullMP4,
            stats: stats
        )

        // Extract trackID 3 (Spanish)
        let esCues = await AKProgressiveMP4SubtitleExtractor.extractCues(
            from: mp4URL,
            preferredTrackID: 3,
            preferredLanguage: "es",
            urlSession: session
        )
        #expect(esCues.count == 1)
        #expect(esCues[0].text == "Spanish Linea")
        #expect(abs(esCues[0].itemTime.seconds - 0.0) < 0.01)
        #expect(abs((esCues[0].duration ?? 0) - 3.0) < 0.01)

        // Verify we skipped the 131 KB video body inside mdat cleanly via Range requests!
        #expect(stats.totalBytesServed() < fullMP4.count)

        // Extract trackID 2 (English, with 500ms edit-list empty lead)
        let enCues = await AKProgressiveMP4SubtitleExtractor.extractCues(
            from: mp4URL,
            preferredTrackID: 2,
            preferredLanguage: "en",
            urlSession: session
        )
        #expect(enCues.count == 1)
        #expect(enCues[0].text == "English Line")
        #expect(abs(enCues[0].itemTime.seconds - 0.5) < 0.01)
        #expect(abs((enCues[0].duration ?? 0) - 2.5) < 0.01)
    }
}

// MARK: - Test Helpers (Mock HTTP / MP4 Box Builders)

private func makeMP4Box(type: String, payload: Data) -> Data {
    var box = Data()
    let totalSize = UInt32(8 + payload.count)
    box.append(contentsOf: withUnsafeBytes(of: totalSize.bigEndian, Array.init))
    box.append(contentsOf: type.utf8.prefix(4))
    box.append(payload)
    return box
}

private func makeMVHD(timescale: UInt32) -> Data {
    var payload = Data(repeating: 0, count: 100)
    let tsBytes = withUnsafeBytes(of: timescale.bigEndian, Array.init)
    payload.replaceSubrange(12 ..< 16, with: tsBytes)
    return makeMP4Box(type: "mvhd", payload: payload)
}

private func packISOLang(_ code: String) -> UInt16 {
    let chars = Array(code.utf8)
    guard chars.count == 3 else { return 0 }
    let c1 = UInt16(chars[0] - 0x60) & 0x1F
    let c2 = UInt16(chars[1] - 0x60) & 0x1F
    let c3 = UInt16(chars[2] - 0x60) & 0x1F
    return (c1 << 10) | (c2 << 5) | c3
}

private func makeMP4SubtitleTrak(
    trackID: UInt32,
    packedLanguage: UInt16,
    sampleFormat: String,
    timescale: UInt32,
    emptyEditDelayMs: UInt32,
    sampleDurationTicks: UInt32,
    sampleSize: UInt32,
    chunkOffset: UInt32
) -> Data {
    var tkhdPayload = Data(repeating: 0, count: 84)
    tkhdPayload.replaceSubrange(
        12 ..< 16,
        with: withUnsafeBytes(of: trackID.bigEndian, Array.init)
    )
    let tkhd = makeMP4Box(type: "tkhd", payload: tkhdPayload)

    var edts = Data()
    if emptyEditDelayMs > 0 {
        var elstPayload = Data(repeating: 0, count: 4)
        elstPayload.append(contentsOf: withUnsafeBytes(of: UInt32(2).bigEndian, Array.init))
        // Empty edit entry (mediaTime = -1)
        elstPayload.append(contentsOf: withUnsafeBytes(of: emptyEditDelayMs.bigEndian, Array.init))
        elstPayload.append(contentsOf: withUnsafeBytes(of: Int32(-1).bigEndian, Array.init))
        elstPayload.append(contentsOf: [0x00, 0x01, 0x00, 0x00])
        // Normal media edit entry (mediaTime = 0)
        elstPayload.append(contentsOf: withUnsafeBytes(
            of: sampleDurationTicks.bigEndian,
            Array.init
        ))
        elstPayload.append(contentsOf: withUnsafeBytes(of: Int32(0).bigEndian, Array.init))
        elstPayload.append(contentsOf: [0x00, 0x01, 0x00, 0x00])
        edts = makeMP4Box(type: "edts", payload: makeMP4Box(type: "elst", payload: elstPayload))
    }

    var mdhdPayload = Data(repeating: 0, count: 24)
    mdhdPayload.replaceSubrange(
        12 ..< 16,
        with: withUnsafeBytes(of: timescale.bigEndian, Array.init)
    )
    mdhdPayload.replaceSubrange(
        20 ..< 22,
        with: withUnsafeBytes(of: packedLanguage.bigEndian, Array.init)
    )
    let mdhd = makeMP4Box(type: "mdhd", payload: mdhdPayload)

    var hdlrPayload = Data(repeating: 0, count: 24)
    hdlrPayload.replaceSubrange(8 ..< 12, with: Data("sbtl".utf8))
    let hdlr = makeMP4Box(type: "hdlr", payload: hdlrPayload)

    var stsdPayload = Data(repeating: 0, count: 16)
    stsdPayload.replaceSubrange(12 ..< 16, with: Data(sampleFormat.utf8.prefix(4)))
    let stsd = makeMP4Box(type: "stsd", payload: stsdPayload)

    var sttsPayload = Data(repeating: 0, count: 4)
    sttsPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    sttsPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    sttsPayload.append(contentsOf: withUnsafeBytes(of: sampleDurationTicks.bigEndian, Array.init))
    let stts = makeMP4Box(type: "stts", payload: sttsPayload)

    var stscPayload = Data(repeating: 0, count: 4)
    stscPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    stscPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    stscPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    stscPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    let stsc = makeMP4Box(type: "stsc", payload: stscPayload)

    var stszPayload = Data(repeating: 0, count: 4)
    stszPayload.append(contentsOf: withUnsafeBytes(of: sampleSize.bigEndian, Array.init))
    stszPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    let stsz = makeMP4Box(type: "stsz", payload: stszPayload)

    var stcoPayload = Data(repeating: 0, count: 4)
    stcoPayload.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian, Array.init))
    stcoPayload.append(contentsOf: withUnsafeBytes(of: chunkOffset.bigEndian, Array.init))
    let stco = makeMP4Box(type: "stco", payload: stcoPayload)

    let stbl = makeMP4Box(type: "stbl", payload: stsd + stts + stsc + stsz + stco)
    let minf = makeMP4Box(type: "minf", payload: stbl)
    let mdia = makeMP4Box(type: "mdia", payload: mdhd + hdlr + minf)
    return makeMP4Box(type: "trak", payload: tkhd + edts + mdia)
}

private final class MockRangeServerState: @unchecked Sendable {
    private let lock = Mutex(0)
    func record(bytes: Int) {
        lock.withLock { $0 += bytes }
    }

    func totalBytesServed() -> Int {
        lock.withLock { $0 }
    }
}

private final class MockSubtitleURLProtocol: URLProtocol, @unchecked Sendable {
    struct Entry: Sendable {
        let data: Data
        let supportsRanges: Bool
        let expectedHeader: (String, String)?
        let stats: MockRangeServerState?
    }

    private static let store = Mutex<[URL: Entry]>([:])

    static func makeSession(
        expectedHeader: (String, String)? = nil,
        responses: [URL: Data]
    ) -> URLSession {
        store.withLock { dict in
            for (url, data) in responses {
                dict[url] = Entry(
                    data: data,
                    supportsRanges: false,
                    expectedHeader: expectedHeader,
                    stats: nil
                )
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSubtitleURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func makeRangeSession(
        url: URL,
        fileData: Data,
        stats: MockRangeServerState
    ) -> URLSession {
        store.withLock { dict in
            dict[url] = Entry(
                data: fileData,
                supportsRanges: true,
                expectedHeader: nil,
                stats: stats
            )
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSubtitleURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return store.withLock { $0[url] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let entry = Self.store.withLock({ $0[url] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }

        if let (field, expected) = entry.expectedHeader,
           request.value(forHTTPHeaderField: field) != expected
        {
            let response = HTTPURLResponse(
                url: url,
                statusCode: 401,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if entry.supportsRanges,
           let rangeHeader = request.value(forHTTPHeaderField: "Range"),
           rangeHeader.hasPrefix("bytes=")
        {
            let parts = rangeHeader.dropFirst("bytes=".count).split(separator: "-", maxSplits: 1)
            if parts.count == 2,
               let start = Int(parts[0]),
               let requestedEnd = Int(parts[1]),
               start >= 0, start < entry.data.count
            {
                let end = min(requestedEnd, entry.data.count - 1)
                let slice = entry.data.subdata(in: start ..< (end + 1))
                entry.stats?.record(bytes: slice.count)
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 206,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Range": "bytes \(start)-\(end)/\(entry.data.count)",
                        "Content-Length": "\(slice.count)",
                    ]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: slice)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
        }

        entry.stats?.record(bytes: entry.data.count)
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(entry.data.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: entry.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
