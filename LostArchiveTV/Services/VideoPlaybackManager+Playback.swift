//
//  VideoPlaybackManager+Playback.swift
//  LostArchiveTV
//
//  Created by VideoPlaybackManager split on 6/27/25.
//

import Foundation
import AVFoundation
import OSLog

// MARK: - Playback Control
extension VideoPlaybackManager {
    
    /// Starts or resumes playback
    func play() {
        if let player = player {
            let playerPointer = String(describing: ObjectIdentifier(player))
            let itemStatus = player.currentItem?.status.rawValue ?? -1
            Logger.videoPlayback.debug("▶️ VP_MANAGER: Play requested for player \(playerPointer), item status: \(itemStatus)")
        } else {
            Logger.videoPlayback.warning("▶️ VP_MANAGER: Play requested but player is nil")
        }
        
        Logger.videoPlayback.debug("▶️ VP_MANAGER: Playing video")
        player?.play()
        isPlaying = true
    }

    /// Pauses playback
    func pause() {
        if let player = player {
            let playerPointer = String(describing: ObjectIdentifier(player))
            let itemStatus = player.currentItem?.status.rawValue ?? -1
            Logger.videoPlayback.debug("⏸️ VP_MANAGER: Pause requested for player \(playerPointer), item status: \(itemStatus)")
        } else {
            Logger.videoPlayback.warning("⏸️ VP_MANAGER: Pause requested but player is nil")
        }
        
        Logger.videoPlayback.debug("⏸️ VP_MANAGER: Pausing video")
        player?.pause()
        isPlaying = false
    }
    
    /// Seeks to a specific time in the video
    func seek(to time: CMTime, completion: ((Bool) -> Void)? = nil) {
        Logger.videoPlayback.debug("🎯 VP_MANAGER: Seeking to time: \(time.seconds)")
        player?.seek(to: time, toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600), 
                   toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)) { finished in
            completion?(finished)
        }
    }
    
    /// Sets a temporary playback rate. The one that the user chose is the player's default rate, and stays that.
    func setTemporaryPlaybackRate(rate: Float) {
        Logger.videoPlayback.debug("⚡ VP_MANAGER: Setting temporary playback rate to \(rate)")
        player?.rate = rate
    }
    
    /// Goes back to the playback rate that the user chose
    func resetPlaybackRate() {
        guard let player else { return }
        Logger.videoPlayback.debug("⚡ VP_MANAGER: Resetting playback rate to \(player.defaultRate)")
        if player.rate != player.defaultRate { player.rate = player.defaultRate }
    }
}
