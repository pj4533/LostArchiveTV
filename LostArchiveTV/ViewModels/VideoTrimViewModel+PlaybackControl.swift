//
//  VideoTrimViewModel+PlaybackControl.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation
import AVFoundation

// MARK: - Playback Control
extension VideoTrimViewModel {
    func togglePlayback() {
        if isPlaying { pause() } else { play() }
    }
    
    private func play() {
        guard player.currentItem != nil else { return }
        configureAudio()
        change { timeline in
            seek(to: timeline.beginPlaying())
            return timeline.followPlayhead()
        }
        startPlaying()
    }
    
    /// At the end of the selection, which plays in a loop.
    func playFromStart() {
        seek(to: timeline.start)
        change { $0.played(to: $0.start) }
        startPlaying()
    }
    
    func startPlaying() {
        isPlaying = true
        // Always: right after a pause, iOS 26 still tells the old rate, and then the pause would win
        player.play()
    }
    
    /// Headphones and the system start and stop the player themselves.
    func followPlayer() {
        let isRunning = player.rate > 0
        guard isRunning != isPlaying else { return }
        if isRunning { startPlaying() } else { pause() }
    }
    
    func pause() {
        player.pause()
        isPlaying = false
    }
    
    /// Called by the player about thirty times a second.
    func followPlayhead(_ time: CMTime) {
        // Until the player has arrived, it still tells the old time
        guard isPlaying, arrivals == seeks, time.isNumeric else { return }
        if time.seconds >= timeline.end { playFromStart() } else { change { $0.played(to: time.seconds) } }
    }
    
    /// To the place where playing begins
    func seek(to time: Double) {
        seeker.stop()
        seeks += 1
        let seek = seeks
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.arrivals = max(seek, self?.arrivals ?? 0) }
        }
    }
}
