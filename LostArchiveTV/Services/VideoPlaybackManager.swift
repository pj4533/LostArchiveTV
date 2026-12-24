//
//  VideoPlaybackManager.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation
import AVFoundation
import OSLog

/// Consolidated video playback manager that directly handles AVPlayer functionality
/// This class provides a centralized interface for all video playback operations.
class VideoPlaybackManager: ObservableObject {
    // MARK: - Published Properties
    @Published var player: AVPlayer?
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var videoDuration: Double = 0

    // MARK: - Internal Properties
    internal var timeObserverToken: Any?
    internal var _currentVideoURL: URL?
    internal let audioSessionManager = AudioSessionManager()
    internal var normalPlaybackRate: Float = 1.0
    internal var statusObservation: NSKeyValueObservation?
    
    // MARK: - Delegate
    weak var delegate: VideoPlaybackManagerDelegate?

    // MARK: - Computed Properties
    var currentVideoURL: URL? {
        return _currentVideoURL
    }
    
    var currentTimeAsCMTime: CMTime? {
        guard let player = player else { return nil }
        return player.currentItem?.currentTime()
    }
    
    var durationAsCMTime: CMTime? {
        guard let player = player else { return nil }
        return player.currentItem?.duration
    }
    
    // MARK: - Initialization
    init() {
        Logger.videoPlayback.debug("🎮 VP_MANAGER: VideoPlaybackManager initialized")
        
        // Configure audio session
        setupAudioSession()
    }
    
    deinit {
        cleanupPlayer()
    }
    
    // MARK: - Audio Session Management
    
    /// Configures the audio session for optimal playback
    func setupAudioSession(forTrimming: Bool = false) {
        if forTrimming {
            audioSessionManager.configureForTrimming()
        } else {
            audioSessionManager.configureForPlayback()
        }
    }
    
    /// Deactivates the audio session when done with playback
    func deactivateAudioSession() {
        audioSessionManager.deactivate()
    }
    
    // MARK: - Cleanup
    
    /// Lets go of the player without touching it. Its item and everything it has loaded stay usable, so the feed
    /// can keep it for when the user swipes back.
    func detach() {
        removeObservers()
        player = nil
        isPlaying = false
        currentTime = 0
        videoDuration = 0
        _currentVideoURL = nil
    }

    /// Follows a player that a `PlaybackQueue` owns, positions, starts and repairs. The one before stays intact.
    /// - Parameter url: the permanent address of the video, which differs from the one it plays from.
    func follow(_ player: AVPlayer, url: URL?) {
        guard player !== self.player else { return }
        detach()
        normalPlaybackRate = 1
        self.player = player
        _currentVideoURL = url ?? (player.currentItem?.asset as? AVURLAsset)?.url
        setupTimeObserver()
        if let item = player.currentItem { setupPlaybackEndNotification(for: item) }
    }

    private func removeObservers() {
        // Remove time observer
        if let timeObserverToken = timeObserverToken, let player = player {
            Logger.videoPlayback.debug("🧹 VP_MANAGER: Removing time observer")
            player.removeTimeObserver(timeObserverToken)
            self.timeObserverToken = nil
        }
        
        // Remove status observation
        if let statusObservation = statusObservation {
            Logger.videoPlayback.debug("🧹 VP_MANAGER: Removing status observation")
            statusObservation.invalidate()
            self.statusObservation = nil
        }

        // Remove notification observers
        if let currentItem = player?.currentItem {
            Logger.videoPlayback.debug("🧹 VP_MANAGER: Removing notification observers for item with status: \(currentItem.status.rawValue)")
            NotificationCenter.default.removeObserver(
                self,
                name: .AVPlayerItemDidPlayToEndTime,
                object: currentItem
            )
            NotificationCenter.default.removeObserver(
                self,
                name: .AVPlayerItemFailedToPlayToEndTime,
                object: currentItem
            )
        }
    }

    /// Cleans up all player resources
    func cleanupPlayer() {
        // Get player identifier for logging before cleanup
        var playerPointerStr = "nil"
        var playerItemStatus = -1
        if let existingPlayer = player {
            playerPointerStr = String(describing: ObjectIdentifier(existingPlayer))
            playerItemStatus = existingPlayer.currentItem?.status.rawValue ?? -1
        }

        Logger.videoPlayback.debug("🧹 VP_MANAGER: Starting cleanup for player \(playerPointerStr), item status: \(playerItemStatus)")

        removeObservers()

        // Log URL before clearing
        if let url = _currentVideoURL {
            Logger.videoPlayback.debug("🧹 VP_MANAGER: Clearing URL: \(url.lastPathComponent)")
        }

        // Stop and clear player
        Logger.videoPlayback.debug("🧹 VP_MANAGER: Pausing and replacing player item with nil")
        player?.pause()
        player?.replaceCurrentItem(with: nil)

        Logger.videoPlayback.debug("🧹 VP_MANAGER: Setting player to nil and resetting state")
        player = nil
        isPlaying = false
        currentTime = 0
        videoDuration = 0
        _currentVideoURL = nil

        Logger.videoPlayback.debug("🧹 VP_MANAGER: Cleanup complete")
    }
}