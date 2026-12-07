# ``AKPlayer``

A modern, highly modular, Swift 6 concurrency-ready audio/video playback framework for iOS, iPadOS, tvOS, and macOS.

@Metadata {
    @TechnologyRoot
}

## Overview

**AKPlayer** provides an extensible, production-ready playback foundation built on top of Apple's AVFoundation framework with native multi-platform support across **iOS 18+**, **iPadOS 18+**, **tvOS 18+**, and **macOS 15+**. It features state machine architecture, stream caching, boundary time observers, audio session interruptions, Picture-in-Picture, Now Playing metadata sync, FairPlay Streaming (DRM), Apple SharePlay (`GroupActivities`), live edge synchronization, interstitial marker tracking, and high-fidelity pitch preservation for variable-speed audio.

### Key Highlights

- **Native Multi-Platform**: First-class support for iOS, iPadOS, tvOS (Apple TV), and macOS (Mac) via unified abstractions (``AKPlatformView``, ``AKPlatformImage``, ``AKPlatformColor``).
- **Modern Concurrency**: Full Swift 6 strict concurrency compliance (`Sendable`, `@MainActor`, `AsyncStream`).
- **Apple SharePlay Integration**: Synchronize playback with friends across FaceTime using Apple's `GroupActivities` framework and `AVPlayerPlaybackCoordinator`.
- **FairPlay Streaming (DRM)**: Built-in `AKFairPlayHandler` to securely manage certificate loading and content key context (CKC) requests.
- **Audio Pitch & Time-Stretching**: Configurable `AVAudioTimePitchAlgorithm` algorithms (`.spectral`, `.timeDomain`, `.varispeed`) to preserve natural voice pitch during podcast/audiobook fast playback.
- **Live Stream Edge Synchronization**: Monitor live stream drift and jump directly to the live edge with `jumpToLive()`.
- **Timed Interstitials & Ads**: Parse HLS interstitials or synthesize local ad markers with custom action policies (`.skip`, `.freeze`, `.playAd`).
- **Rich Media & Chapters**: Integrated chapter navigation, static artwork/metadata, and dynamic Now Playing info synchronization.
- **Video Rendering**: Includes the platform-native ``AKPlayerView`` for displaying video.
- **Observable UI State**: Use ``AKPlayerObservable`` to observe playback, chapters, tracks, and player events in SwiftUI.

## Observable Player

`AKPlayerObservable` wraps an ``AKPlayer`` and observes its unified event stream, publishing playback
state, progress, chapter changes, and available or selected track options.

```swift
import AKPlayer
import SwiftUI

struct PlayerControls: View {
    @State private var model = AKPlayerObservable()

    var body: some View {
        VStack {
            Text(model.currentChapter?.title ?? "No chapter")
            Slider(
                value: Binding(
                    get: { model.currentTimeSeconds },
                    set: { seconds in
                        Task { await model.seek(to: seconds) }
                    }
                ),
                in: 0...max(model.durationSeconds, 1)
            )
            Button(model.isPlaying ? "Pause" : "Play") {
                model.togglePlayPause()
            }
        }
        .task {
            do {
                try await model.prepare()
            } catch {
                print("Player preparation failed: \(error)")
            }
        }
    }
}
```

Track options are available through `availableTracks` and `selectedTracks`; use
`selectTrack(_:for:)` or `selectPreferredTrack(for:)` to change selections. The wrapper also exposes
the current media's `trackSelectionService` and `chapterService`, and the underlying `player` for
other services and controls. For live media with a DVR window, `duration` reflects the latest
seekable range instead of the media item's indefinite duration. Set `timelineSource` to `.integrated`
to use the timeline that includes scheduled interstitials; it defaults to `.normal`. Track-selection
methods throw service errors to the caller.

For adaptive HLS resolution control, use the current media's `videoQuality` service or the
observable's `selectVideoQuality(_:)` method. The service asynchronously discovers rendition
resolutions through `availableOptions`; each option supplies its dimensions, bitrate metadata, and
corresponding maximum-resolution preference. Auto is also available. AVPlayer may choose a lower
rendition based on the stream and network, so selecting a discovered option applies a resolution cap
and doesn't guarantee an exact rendition. Quality selection is offered for HLS assets.

For playlist playback, use ``AKQueuePlayerObservable``. It inherits the playback and media state
from ``AKPlayerObservable`` and adds observable queue items, index, repeat and shuffle settings, and
queue navigation and editing actions. It also observes queue changes made directly through its
underlying ``AKQueuePlayer``. To process typed queue changes outside SwiftUI, subscribe to the
queue player's ``AKQueuePlayer/queueEvents`` stream, which reports item additions, removals, moves,
queue loads, current-item changes, and repeat or shuffle mode changes as ``AKPlayerQueueEvent``
values.

## Topics

### Getting Started

- <doc:GettingStarted>
- ``AKPlayer``
- ``AKPlayerController``
- ``AKPlayerManager``
- ``AKQueuePlayer``

### Core Protocols

- ``AKPlayerProtocol``
- ``AKPlayerActionsProtocol``
- ``AKPlayerControllerProtocol``
- ``AKQueuePlayerProtocol``

### Playback States & Events

- ``AKPlayerState``
- ``AKPlayerEvent``
- ``AKPlayerError``
- ``AKPlaybackRate``
- ``AKSeekTarget``
- ``AKSeekScope``
- ``AKSeek``

### Queue Playback

- ``AKQueuePlayer``
- ``AKQueuePlayerProtocol``
- ``AKQueuePlayerObservable``
- ``AKPlayerQueueEvent``
- ``AKRepeatMode``

### Configuration

- ``AKPlayerConfigurationProtocol``
- ``AKPlayerConfiguration``
- ``AKAudioSessionConfiguration``
- ``AKTimeEventFrequency``
- ``AKNetworkStatusMonitorProtocol``

### Media & Chapters

- ``AKPlayable``
- ``AKMedia``
- ``AKMediaItemProtocol``
- ``AKMediaLoadedNotification``
- ``AKChapter``
- ``AKMediaStaticMetadata``
- ``AKMediaMetadataProviderProtocol``

### Apple SharePlay (`GroupActivities`)

- <doc:SharePlayGuide>
- ``AKGroupActivity``
- ``AKGroupActivityType``
- ``AKSharePlayCoordinatorProtocol``
- ``AKSharePlayCoordinator``
- ``AKSharePlayConfiguration``
- ``AKSharePlayState``
- ``AKSharePlaySuspensionReason``
- ``AKSharePlayError``

### FairPlay Streaming (DRM)

- <doc:FairPlayStreaming>
- ``AKFairPlayHandler``
- ``AKFairPlayConfiguration``
- ``AKFairPlayCertificateProvider``
- ``AKFairPlayLicenseProvider``
- ``AKFairPlayError``

### Live Streaming

- <doc:LiveStreamingGuide>
- ``AKLiveStreamConfiguration``

### Voice Pitch & Time-Stretching

- <doc:AudioTimePitchGuide>
- ``AKAudioTimePitchAlgorithm``

### Interstitials & Ad Markers

- ``AKInterstitialMarker``
- ``AKPlayerInterstitialServiceProtocol``
