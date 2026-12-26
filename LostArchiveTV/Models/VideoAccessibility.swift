//
//  VideoAccessibility.swift
//  LostArchiveTV
//

import Foundation

/// What VoiceOver and Voice Control can say and do about the video on screen, where others see it or swipe.
struct VideoAccessibility {
    /// Read by the view that shows it, so that only that one follows the player.
    let state: () -> String
    /// Nil where the feed has no such video.
    var next: (() -> Void)?
    var previous: (() -> Void)?

    init(state: @autoclosure @escaping () -> String, next: (() -> Void)? = nil, previous: (() -> Void)? = nil) {
        self.state = state
        self.next = next
        self.previous = previous
    }

    static func state(of slot: QueueSlot.State, isPlaying: Bool, isOffline: Bool) -> String {
        switch slot {
        case .unavailable, .setAside: "Not available"
        case .ready: isPlaying ? "Playing" : "Paused"
        case .idle, .resolving, .buffering, .waiting: isOffline ? "No internet connection" : "Loading"
        }
    }
}
