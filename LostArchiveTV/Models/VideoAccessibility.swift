//
//  VideoAccessibility.swift
//  LostArchiveTV
//

import Foundation

/// What VoiceOver and Voice Control can say and do about the video on screen, where others see it or swipe.
struct VideoAccessibility {
    let state: String
    /// Nil where the feed has no such video.
    var next: (() -> Void)?
    var previous: (() -> Void)?

    static func state(of slot: QueueSlot.State, isPlaying: Bool, isOffline: Bool) -> String {
        switch slot {
        case .unavailable: "Not available"
        case .ready: isPlaying ? "Playing" : "Paused"
        case .idle, .resolving, .buffering, .waiting: isOffline ? "No internet connection" : "Loading"
        }
    }
}
