//
//   AKChapterTests.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@testable import AKPlayer
import AVFoundation
import Testing

struct AKChapterTests {
    @Test func chapterModelPropertiesAndCalculations() {
        let start = CMTime(seconds: 10, preferredTimescale: 600)
        let duration = CMTime(seconds: 30, preferredTimescale: 600)
        let range = CMTimeRange(start: start, duration: duration)

        let chapter = AKChapter(
            id: 1,
            index: 0,
            title: "Chapter 1: Arrival",
            timeRange: range
        )

        #expect(chapter.id == 1)
        #expect(chapter.index == 0)
        #expect(chapter.title == "Chapter 1: Arrival")
        #expect(chapter.startTime == 10.0)
        #expect(chapter.duration == 30.0)
        #expect(chapter.endTime == 40.0)

        // Time containment
        #expect(chapter.contains(time: CMTime(seconds: 15, preferredTimescale: 600)))
        #expect(chapter.contains(time: CMTime(seconds: 10, preferredTimescale: 600)))
        #expect(!chapter.contains(time: CMTime(seconds: 40, preferredTimescale: 600)))
        #expect(!chapter.contains(time: CMTime(seconds: 5, preferredTimescale: 600)))

        #expect(chapter.contains(seconds: 25.0))
        #expect(!chapter.contains(seconds: 45.0))

        // Progress & Time Remaining
        let midTime = CMTime(seconds: 25, preferredTimescale: 600)
        #expect(chapter.progress(at: midTime) == 0.5)
        #expect(chapter.timeRemaining(at: midTime) == 15.0)

        // Unified lazy Artwork payload (.data preserves bytes and decodes on demand)
        let dataBytes = Data([0x01, 0x02, 0x03])
        let dataChapter = AKChapter(
            id: 2,
            index: 1,
            title: "Chapter 2: Data Art",
            timeRange: range,
            artwork: .data(dataBytes)
        )
        #expect(dataChapter.artwork == .data(dataBytes))
        #expect(dataChapter.artwork?.data == dataBytes)
    }

    @Test func chapterServiceQueries() throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audiobook.m4b")),
            type: .clip
        )
        let service = media.chapterService

        #expect(service.chapters.isEmpty)
        #expect(service.chapterCount == 0)

        // Query non-existent chapters
        #expect(service.chapter(at: 0) == nil)
        #expect(service.chapter(byNumber: 1) == nil)
        #expect(service.currentChapter(at: CMTime(seconds: 5, preferredTimescale: 600)) == nil)
        #expect(service
            .currentChapterNumber(at: CMTime(seconds: 5, preferredTimescale: 600)) == nil)
        #expect(service.chapterTitle(at: CMTime(seconds: 5, preferredTimescale: 600)) == nil)

        (service as? AKChapterLifecycleManaging)?.resetSession()
        #expect(service.chapters.isEmpty)
    }

    @Test func chapterServiceEvents() async throws {
        let media = try AKMedia(
            url: #require(URL(string: "https://example.com/audiobook.m4b")),
            type: .clip
        )
        let service = media.chapterService
        let stream = service.events

        (service as? AKChapterLifecycleManaging)?.resetSession()

        var received: [AKChapterEvent] = []
        for await event in stream {
            received.append(event)
            if received.count == 1 {
                break
            }
        }

        #expect(received.contains(.chaptersDidChange([])))
    }
}
