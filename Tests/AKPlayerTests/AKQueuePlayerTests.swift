//
//   AKQueuePlayerTests.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

@testable import AKPlayer
import Foundation
import Testing

@MainActor
struct AKQueuePlayerTests {
    private func makeMedia(_ name: String) -> AKMedia {
        AKMedia(url: URL(string: "https://example.com/\(name).mp3")!)
    }

    @Test func shuffleLoadDoesNotLeakPreviousTrackAndPlaysRequestedStartIndex() {
        let queue = AKQueuePlayer()
        let staleTrack = makeMedia("stale-previous")
        queue.load(items: [staleTrack], startIndex: 0, autoPlay: false)
        #expect(queue.currentMedia === staleTrack)

        queue.isShuffleEnabled = true

        let trackA = makeMedia("a")
        let trackB = makeMedia("b")
        let trackC = makeMedia("c")
        queue.load(items: [trackA, trackB, trackC], startIndex: 1, autoPlay: false)

        #expect(queue.items.count == 3)
        #expect(queue.currentMedia === trackB)
        #expect(queue.currentIndex == 0)
        #expect(!queue.items.contains(where: { $0 === staleTrack }))
        #expect(queue.canPlayNext == true)

        queue.next()
        #expect(queue.currentMedia !== staleTrack)
        #expect(queue.currentIndex == 1)
    }

    @Test func duplicateURLsAdvanceAndRemoveSingleSlotOnly() throws {
        let queue = AKQueuePlayer()
        let firstCopy = makeMedia("shared")
        let middle = makeMedia("middle")
        let secondCopy = makeMedia("shared")

        queue.load(items: [firstCopy, middle, secondCopy], startIndex: 0, autoPlay: false)
        #expect(queue.currentIndex == 0)

        queue.next()
        #expect(queue.currentIndex == 1)
        #expect(queue.currentMedia === middle)

        queue.next()
        #expect(queue.currentIndex == 2)
        #expect(queue.currentMedia === secondCopy)

        queue.previous()
        #expect(queue.currentIndex == 1)
        #expect(queue.currentMedia === middle)

        queue.isShuffleEnabled = true
        let indexOfFirstCopy = try #require(queue.items.firstIndex(where: { $0 === firstCopy }))
        queue.remove(at: indexOfFirstCopy)

        #expect(queue.items.count == 2)
        #expect(queue.queueCount == 2)
        #expect(queue.items.contains(where: { $0 === secondCopy }))
        #expect(queue.currentMedia === middle)
    }

    @Test func repeatAllWrapsNextAndPrevious() {
        let queue = AKQueuePlayer()
        let a = makeMedia("one")
        let b = makeMedia("two")
        queue.repeatMode = .all
        queue.load(items: [a, b], startIndex: 1, autoPlay: false)

        #expect(queue.currentIndex == 1)
        #expect(queue.canPlayNext == true)

        queue.next()
        #expect(queue.currentIndex == 0)
        #expect(queue.currentMedia === a)

        #expect(queue.canPlayPrevious == true)
        queue.previous()
        #expect(queue.currentIndex == 1)
        #expect(queue.currentMedia === b)
    }
}
