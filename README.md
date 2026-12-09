# AKPlayer

[![CI](https://github.com/amalenduk/AKPlayer/actions/workflows/ci.yml/badge.svg)](https://github.com/amalenduk/AKPlayer/actions/workflows/ci.yml)
[![Documentation](https://img.shields.io/badge/Documentation-DocC-blue.svg?style=flat)](https://amalenduk.github.io/AKPlayer/documentation/akplayer)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange.svg?style=flat)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platforms-iOS%20%7C%20iPadOS%20%7C%20macOS-blue.svg?style=flat)](https://developer.apple.com)
[![SwiftPM](https://img.shields.io/badge/SPM-compatible-brightgreen.svg?style=flat)](https://swift.org/package-manager/)
[![License](https://img.shields.io/badge/License-MIT-green.svg?style=flat)](LICENSE)
[![Concurrency](https://img.shields.io/badge/Concurrency-Strict%20Swift%206%20Safe-purple.svg?style=flat)](https://swift.org)

**AKPlayer** is a modern AVPlayer playback engine built from the ground up in **Swift 6** with native support for **iOS 18+** (including iPadOS) and **macOS 15+**. It combines a finite-state machine with structured async concurrency, HLS live stream and interstitial support, Lock Screen Now Playing integration, and UIKit and AppKit rendering views.

📖 **[Read the Full DocC API Documentation & Guides](https://amalenduk.github.io/AKPlayer/documentation/akplayer)**

---

## Table of Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Quick Start](#quick-start)
  - [SwiftUI (Multi-Platform)](#swiftui-quick-start)
  - [UIKit (iOS, iPadOS)](#uikit-quick-start)
  - [AppKit (macOS)](#appkit-quick-start)
- [Architecture & State Machine](#architecture--state-machine)
- [Key Feature Guides](#key-feature-guides)
  - [1. Playback Controls & Seeking](#1-playback-controls--seeking)
  - [2. Queue & Playlist Playback](#2-queue--playlist-playback)
  - [3. Live Streams & Catch-Up](#3-live-streams--catch-up)
  - [4. Interstitial Ads & Progress Bar](#4-interstitial-ads--progress-bar)
  - [5. Lock Screen & Now Playing](#5-lock-screen--now-playing)
  - [6. Subtitles & Audio Track Selection](#6-subtitles--audio-track-selection)
  - [7. Chapters & Media Metadata](#7-chapters--media-metadata)
  - [8. Audio Session & Interruption Handling](#8-audio-session--interruption-handling)
  - [9. Picture-in-Picture (PiP)](#9-picture-in-picture-pip)
  - [10. Segment & A-B Looping](#10-segment--a-b-looping)
- [Configuration](#configuration)
- [Observing Events](#observing-events)
- [Demo App](#demo-app)
- [License](#license)

---

## Features

- 📱🖥️ **Native Apple Platform Support**: iOS/iPadOS and macOS via unified abstractions (`AKPlatformView`, `AKPlatformImage`, `AKPlatformColor`).
- ⚡️ **Swift 6 Strict Concurrency**: Built with Swift 6 language mode, `@MainActor`, `Sendable`, and native `Synchronization.Mutex`.
- 🔄 **Deterministic State Machine**: Clear lifecycle transitions (`idle`, `loading`, `loaded`, `buffering`, `playing`, `paused`, `waitingForNetwork`, `failed`, `stopped`).
- 🌐 **Automatic Network Recovery**: Seamless reconnect and resume on network recovery via `NWPathMonitor`.
- 📺 **HLS Interstitial Ads**: Full support for `AVPlayerInterstitialEventController`, cue point markers, fill ranges, and seek restrictions.
- 🔴 **Live Stream & DVR Engine**: Automatic live detection, low latency tracking, and 1-tap "Jump to Live Edge".
- 📑 **Playlist & Queue Management**: Built-in `AKQueuePlayer` with loop modes (`.off`, `.one`, `.all`), shuffle, and next/previous transitions.
- 🎛️ **Now Playing & Remote Commands**: Control Center and Lock Screen metadata and remote-command integration; system surfaces such as Dynamic Island and Apple Watch depend on OS behavior and configuration.
- 💬 **Subtitles & Multi-Audio**: Discovery and selection of audio tracks, subtitles (CC / SDH), and accessibility descriptions matching system preferences.
- 🏷️ **Chapters & Metadata Provider**: Async extraction of ID3/HLS static and timed metadata along with chapter timelines.
- 🎨 **Video Rendering View**: Platform-native `AKPlayerView` for rendering video with AVFoundation.
- 🍿 **AirPlay & PiP**: Effortless Picture-in-Picture with automatic background restoration and full AirPlay support.
- 📻 **FairPlay Streaming (DRM)**: Integrated `AKFairPlayHandler` for SPC/CKC license key exchange with persistable offline key support.
- 👥 **Apple SharePlay**: Seamless synchronized playback across FaceTime using `GroupActivities` and `AVPlayerPlaybackCoordinator`.
- 🎙️ **Voice Pitch Preservation**: Configurable `AVAudioTimePitchAlgorithm` (.spectral, .timeDomain, .varispeed) for natural 2x/3x speed podcast playback.
- 🔁 **A-B / Segment Looping**: Continuous segment looping between custom time boundaries via `AKPlayerLoopProtocol` with boundary enforcement, zero-tolerance seek rewinds, and live stream safety.

---

## Requirements

| Platform | Minimum Deployment Target | Swift Version | Xcode Version |
| :--- | :--- | :--- | :--- |
| **iOS** | 18.0+ | 6.0+ | 16.0+ |
| **iPadOS** | 18.0+ (same iOS deployment target) | 6.0+ | 16.0+ |
| **macOS** | 15.0+ | 6.0+ | 16.0+ |

The Swift package declares deployment targets for iOS 18 and macOS 15; iPadOS uses the iOS deployment target. tvOS, watchOS, and visionOS are not declared package platforms.

---

## Installation

### Swift Package Manager (SPM)

Add AKPlayer directly to your project in Xcode:

1. Go to **File** > **Add Package Dependencies...**
2. Enter the repository URL: `https://github.com/amalenduk/AKPlayer.git`
3. Select **Up to Next Major Version** with `1.0.0` or your desired branch.

Or add it to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/amalenduk/AKPlayer.git", from: "1.0.0")
]
```

---

## Quick Start

### SwiftUI (Multi-Platform)

Play video in SwiftUI across iOS, iPadOS, and macOS using `AVKit`'s `VideoPlayer` (or wrap `AKPlayerView` with `UIViewRepresentable` / `NSViewRepresentable`):

```swift
import AVKit
import SwiftUI
import AKPlayer

struct ContentView: View {
    @State private var player = AKPlayer()
    
    var body: some View {
        VStack {
            // Video display view
            VideoPlayer(player: player.player)
                .aspectRatio(16/9, contentMode: .fit)
                .background(Color.black)
            
            // Playback controls
            HStack(spacing: 20) {
                Button("Play") { player.play() }
                Button("Pause") { player.pause() }
                Button("Step 15 frames") { player.step(by: 15) }
            }
            .padding()
        }
        .task {
            // Load and automatically play a media URL
            if let url = URL(string: "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4") {
                let media = AKMedia(url: url)
                player.load(media: media, autoPlay: true)
            }
        }
    }
}
```

---

### UIKit Quick Start (iOS, iPadOS)

Integrate with a UIViewController:

```swift
import UIKit
import AKPlayer

final class PlayerViewController: UIViewController {
    private let player = AKPlayer()
    private let playerView = AKPlayerView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        // Setup player view
        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.player = player.player
        view.addSubview(playerView)

        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            playerView.heightAnchor.constraint(equalTo: playerView.widthAnchor, multiplier: 9.0/16.0)
        ])

        // Load media
        guard let url = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/master.m3u8") else { return }
        let media = AKMedia(url: url)
        player.load(media: media, autoPlay: true)
    }
}
```

---

### AppKit Quick Start (macOS)

Integrate with an NSViewController on Mac:

```swift
import AppKit
import AKPlayer

final class PlayerMacViewController: NSViewController {
    private let player = AKPlayer()
    private let playerView = AKPlayerView()

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Setup player view
        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.player = player.player
        view.addSubview(playerView)

        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: view.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // Load media
        guard let url = URL(string: "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4") else { return }
        let media = AKMedia(url: url)
        player.load(media: media, autoPlay: true)
    }
}
```

---

## Architecture & State Machine

AKPlayer is powered by a deterministic, event-driven state machine. Every playback command is evaluated against the current state, preventing illegal operations and race conditions:

```
                      ┌───────────────┐
                      │     idle      │
                      └───────┬───────┘
                              │ load(media)
                              ▼
                      ┌───────────────┐
                      │    loading    │
                      └───────┬───────┘
                              │ readyToPlay
                              ▼
                      ┌───────────────┐
                      │    loaded     │
                      └───────┬───────┘
                              │
               ┌──────────────┴──────────────┐
               ▼                             ▼
       ┌───────────────┐             ┌───────────────┐
       │   buffering   │◄────────────┤    playing    │
       └───────┬───────┘             └───────┬───────┘
               │                             │
       ┌───────┴───────┐                     ▼
       ▼               ▼             ┌───────────────┐
┌──────────────┐┌──────────────┐     │    paused     │
│waitingNetwork││    failed    │     └───────────────┘
└──────────────┘└──────────────┘
```

You can inspect the state and autoplay status at any time via `player.state` and `player.autoPlay`, or subscribe to asynchronous updates:

```swift
Task {
    for await event in player.events {
        switch event {
        case .stateDidChange(let state):
            print("Player transitioned to: \(state)")
        case .autoPlayDidChange(let isAutoPlay):
            print("AutoPlay status changed: \(isAutoPlay)")
        default:
            break
        }
    }
}
```

---

## Key Feature Guides

### 1. Playback Controls & Seeking

AKPlayer provides precise, high-level control over playback rate and seeking targets:

```swift
// Play, pause, stop
player.play()
player.pause()
player.stop()

// Change playback speed
player.play(at: .superfast) // 2.0x; or custom: AKPlaybackRate(rate: 1.75)

// Seeking to time, percentage, or live broadcast
Task {
    _ = await player.seek(to: .seconds(45))       // 45 seconds from start
    _ = await player.seek(to: .percentage(50))    // 50% into the duration
    _ = await player.seek(to: .offset(-10))       // Rewind 10 seconds
}
player.step(by: 15)                 // Step forward 15 frames
```

---

### 2. Queue & Playlist Playback

Manage playlists effortlessly using `AKQueuePlayer`:

```swift
let queuePlayer = AKQueuePlayer()

let item1 = AKMedia(url: url1)
let item2 = AKMedia(url: url2)
let item3 = AKMedia(url: url3)

// Load playlist
queuePlayer.load(items: [item1, item2, item3], startIndex: 0, autoPlay: true)

// Playlist navigation
queuePlayer.next()
queuePlayer.previous()
queuePlayer.jumpTo(index: 2)

// Playlist modes
queuePlayer.repeatMode = .all // .off, .one, .all
queuePlayer.isShuffleEnabled = true

// Reorder & mutate queue
queuePlayer.append(item4)
queuePlayer.insert(item5, at: 0)
queuePlayer.move(from: 0, to: 2)
queuePlayer.remove(at: 1)

// Observe queue-specific mutations & settings
Task {
    for await event in queuePlayer.queueEvents {
        switch event {
        case let .itemsLoaded(items, startIndex, autoPlay):
            print("Loaded \(items.count) items starting at index \(startIndex)")
        case let .currentItemDidChange(item, index):
            print("Active item changed: \(String(describing: item?.url)) at index: \(String(describing: index))")
        case let .repeatModeDidChange(mode):
            print("Repeat mode changed to: \(mode)")
        case let .shuffleModeDidChange(isEnabled):
            print("Shuffle enabled: \(isEnabled)")
        case let .itemAdded(item, at: index):
            print("Item added at \(index)")
        case let .itemRemoved(item, at: index):
            print("Item removed at \(index)")
        case let .itemMoved(item, from: source, to: destination):
            print("Item moved from \(source) to \(destination)")
        }
    }
}
```

#### SwiftUI Observable Queue

For SwiftUI apps, use `AKQueuePlayerObservable`:

```swift
struct PlaylistView: View {
    @State private var queueModel = AKQueuePlayerObservable()

    var body: some View {
        VStack {
            Text("Playing item \(queueModel.currentIndex.map { $0 + 1 } ?? 0) of \(queueModel.items.count)")
            
            HStack(spacing: 20) {
                Button("Previous") { queueModel.previous() }
                    .disabled(!queueModel.canPlayPrevious)
                Button(queueModel.isPlaying ? "Pause" : "Play") {
                    queueModel.togglePlayPause()
                }
                Button("Next") { queueModel.next() }
                    .disabled(!queueModel.canPlayNext)
                Button(queueModel.isShuffleEnabled ? "Shuffle On" : "Shuffle Off") {
                    queueModel.isShuffleEnabled.toggle()
                }
            }
        }
        .task {
            queueModel.load(items: [item1, item2, item3], startIndex: 0, autoPlay: true)
        }
    }
}
```

---

### 3. Live Streams & Catch-Up

AKPlayer automatically detects live and HLS DVR streams:

```swift
let liveMedia = AKMedia(url: liveStreamURL)
player.load(media: liveMedia, autoPlay: true)

// Check live stream capabilities
if player.isLive {
    print("Broadcasting Live. Duration: \(player.currentItemDuration.seconds)")

    // Jump to the live edge (the seek completes asynchronously)
    Task {
        let didJump = await player.jumpToLive()
        print("Jumped to live edge: \(didJump)")
    }
}

// Observe player events for live status & time updates
Task {
    for await event in player.events {
        switch event {
        case .timeDidChange(let time):
            print("Current playback time: \(time.seconds), isAtLiveEdge: \(player.isAtLiveEdge)")
        default:
            break
        }
    }
}
```

---

### 4. Interstitial Ads

Schedule pre-rolls, mid-rolls, and post-rolls with `AVPlayerInterstitialEventController` integration. The demo app includes an interactive progress bar showing interstitial markers and enforcing seek restrictions.

```swift
import AVFoundation

// Schedule a mid-roll ad break at 30 seconds
player.interstitialService.schedule(
    at: CMTime(seconds: 30, preferredTimescale: 600),
    templateItems: [AVPlayerItem(url: adVideoURL)],
    identifier: "midroll-1",
    restrictions: [.constrainsSeekingForwardInPrimaryContent] // non-skippable
)
```

---

### 5. Lock Screen & Now Playing

AKPlayer automatically manages metadata, artwork, and playback controls in Control Center, Lock Screen, Dynamic Island, and Apple Watch:

```swift
var config = AKPlayerConfiguration()
config.isNowPlayingEnabled = true
let player = AKPlayer(configuration: config)

// Attach Now Playing metadata to your media.
let metadata = AKNowPlayableStaticMetadata(
    assetURL: videoURL,
    mediaType: .video,
    isLiveStream: false,
    title: "WWDC Keynote",
    artist: "Apple Inc.",
    albumTitle: "Special Events"
)
let media = AKMedia(url: videoURL, staticMetadata: metadata)
player.load(media: media, autoPlay: true)
```

---

### 6. Subtitles & Audio Track Selection

Query available tracks, observe external accessibility changes, and select preferred languages:

```swift
Task {
    guard let media = player.currentMedia else { return }

    do {
        let audioTracks = try await media.trackSelection.availableTracks(for: .audio)
        let subtitles = try await media.trackSelection.availableTracks(for: .subtitle)
        print("Audio tracks: \(audioTracks.map(\.title))")

        // Select a specific subtitle option or turn subtitles off.
        if let spanish = subtitles.first(where: { $0.title == "Spanish" }) {
            try await media.trackSelection.select(spanish, for: .subtitle)
        } else {
            try await media.trackSelection.select(.off, for: .subtitle)
        }

        // Use the user's system accessibility preferences.
        try await media.trackSelection.selectPreferredTrack(for: .closedCaption)
    } catch {
        print("Track selection failed: \(error)")
    }
}
```

---

### 7. Chapters & Media Metadata

Extract chapter markers and metadata on the fly:

```swift
// Read the chapter snapshot after the media item's metadata has loaded.
if let media = player.currentMedia {
    for chapter in media.chapterService.chapters {
        print("Chapter: \(chapter.title), Time: \(chapter.timeRange.start.seconds)")
    }
}

// Query active chapter at current playback time
if let currentChapter = player.currentMedia?.chapterService.currentChapter(at: player.currentTime) {
    print("Now watching: \(currentChapter.title)")
}
```

---

### 8. Audio Session & Interruption Handling (iOS/iPadOS)

`AKAudioSessionService` manages audio session configuration, while `AKAudioSessionRouteChangesObserver` exposes route-change events:

```swift
let audioService = AKAudioSessionService(audioSession: .sharedInstance())
let player = AKPlayer(audioSessionService: audioService)

// Observe audio route changes (e.g. headphones unplugged -> pause)
let routeObserver = AKAudioSessionRouteChangesObserver(audioSession: .sharedInstance())
routeObserver.startObserving()

Task {
    for await event in routeObserver.events {
        if event.reason == .oldDeviceUnavailable {
            print("Headphones disconnected; auto-paused.")
        }
    }
}
```

---

### 9. Picture-in-Picture (PiP)

Effortlessly support Picture-in-Picture:

```swift
let pipController = AKPictureInPictureController(playerLayer: playerView.playerLayer)
pipController.delegate = self

// Create the controller only when PiP is supported, then start when possible.
if let pipController = AKPictureInPictureController(playerLayer: playerView.playerLayer),
   pipController.isPictureInPicturePossible {
    pipController.delegate = self
    pipController.start()
}
```

---

### 10. Segment & A-B Looping

AKPlayer supports seamless continuous playback looping between custom time boundaries via the dedicated `AKPlayerLoopProtocol`. Looping is automatically protected against live streams, strictly validates that the requested range is within the media duration, and rewinds seamlessly with zero tolerance when reaching the end boundary:

```swift
// Enable A-B looping using CMTime or seconds
let loopStart = CMTime(seconds: 10.0, preferredTimescale: 600)
let loopEnd = CMTime(seconds: 25.0, preferredTimescale: 600)
let success = player.setLoopRange(startTime: loopStart, endTime: loopEnd)

// Or using seconds convenience
player.setLoopRange(startSeconds: 10.0, endSeconds: 25.0)

// Inspect loop state
if player.isLoopActive, let loop = player.loopRange {
    print("Looping from \(loop.startSeconds)s to \(loop.endSeconds)s (duration: \(loop.durationSeconds)s)")
}

// Clear and disable looping
player.clearLoop()
```

#### SwiftUI Observation with `AKPlayerObservable`

`AKPlayerObservable` conforms to `AKPlayerLoopProtocol` and publishes reactive updates whenever a loop is set, cleared, or reset:

```swift
struct LoopControlView: View {
    @State private var playerModel = AKPlayerObservable()

    var body: some View {
        VStack {
            if let loop = playerModel.loopRange {
                Text("Loop: \(String(format: "%.1f", loop.startSeconds))s - \(String(format: "%.1f", loop.endSeconds))s")
                Button("Clear Loop") {
                    playerModel.clearLoop()
                }
            } else {
                Button("Set Loop (10s - 30s)") {
                    playerModel.setLoopRange(startSeconds: 10.0, endSeconds: 30.0)
                }
            }
        }
    }
}
```

---

## Configuration

Customize player behaviors with `AKPlayerConfiguration`:

```swift
var config = AKPlayerConfiguration()

// Network & Buffer Settings
config.bufferObservingTimeout = 15.0       // Buffer timeout in seconds before stall escalation
config.bufferObservingTimeInterval = 0.5    // Polling rate for buffer checks
config.maxBufferRetryCount = 3             // Auto-retry attempts before marking failed

// Features
config.isNowPlayingEnabled = true           // Enable Lock Screen / Control Center integration
config.idleTimerDisabledForStates = [.buffering, .playing] // Prevent screen sleep in these states
config.automaticallyPreservesTimeOffsetFromLive = true

let player = AKPlayer(configuration: config)
```

---

## Observing Events

AKPlayer supports both **Swift Modern Concurrency (`AsyncStream`)** and **SwiftUI Observation (`AKPlayerObservable`)**.

### Using AsyncStream (`player.events`)

Subscribe to the unified `player.events` stream:

```swift
Task {
    for await event in player.events {
        switch event {
        case .stateDidChange(let state):
            print("State: \(state)")

        case .autoPlayDidChange(let isAutoPlay):
            print("AutoPlay status changed: \(isAutoPlay)")
            
        case .timeDidChange(let time):
            print("Current time: \(time.seconds)")
            
        case .playbackRateDidChange(let newRate, let previousRate):
            print("Playback rate changed from \(previousRate) to \(newRate)")
            
        case .mediaDidChange(let newMedia):
            print("Active media updated: \(newMedia)")
            
        case .didReachEnd(let time):
            print("Media played to end at: \(time.seconds)")
            
        case .boundaryReached(let time):
            print("Boundary time crossed at: \(time.seconds)")
            
        case .volumeDidChange(let volume):
            print("Volume changed: \(volume)")
            
        case .muteStatusDidChange(let isMuted):
            print("Mute status changed: \(isMuted)")

        case .loopRangeDidChange(let loopRange):
            print("Loop range changed: \(String(describing: loopRange))")

        case .sharePlayStateDidChange(let sharePlayState):
            print("SharePlay state: \(sharePlayState)")
            
        case .commandUnavailable(let reason):
            print("Command unavailable: \(reason)")
            
        case .didFail(let error):
            print("Playback error: \(error)")

        case .interstitial(let interstitialEvent):
            print("Interstitial event: \(interstitialEvent)")

        case .media(let mediaEvent):
            print("Media event: \(mediaEvent)")
        }
    }
}
```

### Using AKPlayerObservable in SwiftUI

For SwiftUI applications, observe player state seamlessly with `AKPlayerObservable`:

```swift
struct PlayerControlsView: View {
    @State private var model = AKPlayerObservable()

    var body: some View {
        VStack {
            Text("State: \(model.state.rawValue)")
            Text("Time: \(model.currentTimeSeconds)s / \(model.durationSeconds)s")

            Button(model.isPlaying ? "Pause" : "Play") {
                model.togglePlayPause()
            }
        }
    }
}
```

---

## Demo App

An interactive sample project demonstrating Simple Playback, Playlists / Queue, HLS Interstitials, and Live DVR streaming is included under [`Examples/AKPlayerDemo`](Examples/AKPlayerDemo).

To run the demo:
1. Open `Examples/AKPlayerDemo/AKPlayerDemo.xcodeproj` in **Xcode 16+**.
2. Select an **iOS 18+ Simulator** (e.g., iPhone 16).
3. Press **Run** (⌘R).

---

## Tests

The package uses Swift Testing. Its tests cover player and queue behavior, live-stream seeking, interstitial markers, track selection, metadata and chapters, subtitles, looping, FairPlay, SharePlay, audio processing, and video quality selection.

Run the test suite with Xcode on an iOS Simulator:

```sh
xcodebuild test \
  -scheme AKPlayer \
  -destination "platform=iOS Simulator,OS=18.6,name=iPhone 16"
```

Choose an installed simulator runtime that matches your Xcode version if iOS 18.6 is unavailable.

The CI workflow currently runs the package build and tests on an iOS Simulator; it does not provide a separate macOS test run.

---

## License

AKPlayer is released under the **MIT License**. See [LICENSE](LICENSE) for details.
