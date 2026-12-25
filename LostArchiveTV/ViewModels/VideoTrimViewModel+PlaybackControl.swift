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
        
        // Begin at the left handle, unless the playhead was left somewhere inside the selection
        let time = player.currentTime()
        let isInside = time >= startTrimTime && time.seconds < endTrimTime.seconds - 0.5
        if lastDraggedRightHandle || !isInside {
            playFromStart()
        } else {
            startPlaying()
        }
    }
    
    /// Also at the end of the selection, which plays in a loop.
    func playFromStart() {
        lastDraggedRightHandle = false
        seekToTime(startTrimTime)
        startPlaying()
    }
    
    private func startPlaying() {
        isPlaying = true
        shouldShowPlayButton = false
        if player.rate == 0 { player.play() }
        startPlayheadUpdateTimer()
    }
    
    /// The video has controls of the system as well, which start and stop the player themselves.
    func followPlayer() {
        let isRunning = player.rate > 0
        guard isRunning != isPlaying else { return }
        if isRunning { startPlaying() } else { pause() }
    }
    
    func pause() {
        player.pause()
        stopPlayheadUpdateTimer()
        isPlaying = false
        shouldShowPlayButton = true
    }
    
    private func startPlayheadUpdateTimer() {
        stopPlayheadUpdateTimer()
        playheadUpdateTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePlayhead() }
        }
    }
    
    private func updatePlayhead() {
        guard isPlaying else { return }
        let time = player.currentTime()
        if time >= endTrimTime { playFromStart() } else { currentTime = time }
    }
    
    private func stopPlayheadUpdateTimer() {
        playheadUpdateTimer?.invalidate()
        playheadUpdateTimer = nil
    }
    
    func seekToTime(_ time: CMTime, fromHandleDrag: Bool = false) {
        let time = min(max(time, .zero), assetDuration)
        // At once, so that the playhead does not lag behind the finger
        currentTime = time
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
