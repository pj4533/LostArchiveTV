//
//  QueueBufferIndicator.swift
//  LostArchiveTV
//

import SwiftUI

/// The buffer display: the previous, current and next video, from the same values the queue works with.
struct QueueBufferIndicator: View {
    @ObservedObject var queue: PlaybackQueue

    var body: some View {
        VStack(spacing: 8) {
            if let previous = queue.previous { SlotBufferBar(slot: previous).id(previous.id).opacity(0.6) }
            if let current = queue.current { SlotBufferBar(slot: current).id(current.id) }
            if let next = queue.next { SlotBufferBar(slot: next).id(next.id).opacity(0.6) }
        }
    }
}

struct SlotBufferBar: View {
    @ObservedObject var slot: QueueSlot
    /// Positive while the buffer grows.
    @State private var trend = 0.0

    /// Green and yellow mean that a swipe plays at once, orange and red that it does not. A short clip is ready with
    /// few seconds, because there are no more.
    static func state(isReady: Bool, seconds: Double) -> BufferState {
        let state = BufferState.from(seconds: seconds)
        if isReady { return state.isReady ? state : .sufficient }
        return state.isReady ? .low : state
    }

    var body: some View {
        BufferingProgressBar(
            videoTitle: slot.video?.title ?? slot.identifier,
            bufferProgress: min(slot.bufferedAhead / BufferingMonitor.targetBufferSeconds, 1),
            bufferSeconds: slot.bufferedAhead,
            bufferState: Self.state(isReady: slot.isReady, seconds: slot.bufferedAhead),
            isActivelyBuffering: slot.isLoading,
            bufferFillRate: trend,
            showReadinessMarker: false
        )
        .onChange(of: slot.bufferedAhead) { old, new in trend = new - old }
    }
}
