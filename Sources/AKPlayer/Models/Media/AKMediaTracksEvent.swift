//
//   AKMediaTracksEvent.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import Foundation

// MARK: - AKMediaTracksEvent

/// Events emitted by `AKMediaTracksService` when inspected container or item tracks update.
public enum AKMediaTracksEvent: Sendable, Equatable {
    /// The full list of inspected tracks updated.
    case tracksDidChange([AKMediaTrack])

    /// Whether the inspected media contains video tracks updated (`nil` when unknown/not loaded
    /// yet).
    case hasVideoTracksDidChange(Bool?)
}
