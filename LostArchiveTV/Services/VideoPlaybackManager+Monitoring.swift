//
//  VideoPlaybackManager+Monitoring.swift
//  LostArchiveTV
//
//  Created by VideoPlaybackManager split on 6/27/25.
//

import Foundation
import AVFoundation
import OSLog

// MARK: - Monitoring and Observation
extension VideoPlaybackManager {
    
    /// Sets up periodic time observation for the player
    internal func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserverToken = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self else { return }
            self.currentTime = time.seconds

            // Update player state
            let isPlaying = (self.player?.rate ?? 0) > 0
            if self.isPlaying != isPlaying { self.isPlaying = isPlaying }

            // Always check and update duration to make sure it's current
            if let currentItem = self.player?.currentItem {
                let itemDuration = currentItem.duration
                if itemDuration.isValid && !itemDuration.isIndefinite && self.videoDuration != itemDuration.seconds {
                    self.videoDuration = itemDuration.seconds
                }
            }

            // No trim boundary handling needed in main player - VideoTrimView handles this internally
        }
    }
    
    /// Sets up notification for when playback reaches the end
    internal func setupPlaybackEndNotification(for playerItem: AVPlayerItem) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playerItemDidReachEnd),
            name: .AVPlayerItemDidPlayToEndTime,
            object: playerItem
        )
    }
    
    /// Handler for when playback reaches the end
    @objc private func playerItemDidReachEnd(notification: Notification) {
        Logger.videoPlayback.info("🔄 VP_MANAGER: Video playback reached end - restarting from beginning")
        // Seek to the beginning and continue playing
        player?.seek(to: CMTime.zero)
        player?.play()
        isPlaying = true
    }
}
