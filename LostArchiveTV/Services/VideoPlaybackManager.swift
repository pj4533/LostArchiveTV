//
//  VideoPlaybackManager.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import AVFoundation
import Foundation
import OSLog

/// The controls and clock of the video on screen. The players themselves belong to a `PlaybackQueue`, which loads,
/// positions, starts and repairs them.
class VideoPlaybackManager: ObservableObject {
    // MARK: - Published Properties
    @Published private(set) var player: AVPlayer?
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var videoDuration: Double = 0

    /// The permanent address of the video, which differs from the one it plays from.
    private(set) var currentVideoURL: URL?

    // MARK: - Internal Properties
    var timeObserverToken: Any?
    var normalPlaybackRate: Float = 1.0

    /// Once for the whole app. Doing it again interrupts whatever is playing.
    private static let audioSession: Void = AudioSessionManager().configureForPlayback()

    // MARK: - Computed Properties
    var currentTimeAsCMTime: CMTime? { player?.currentItem?.currentTime() }

    var durationAsCMTime: CMTime? { player?.currentItem?.duration }

    // MARK: - Initialization
    init() { _ = Self.audioSession }

    deinit {
        removeObservers()
        player?.pause()
    }

    // MARK: - Player

    /// Follows a player of the queue. The one before stays intact.
    /// - Parameter url: the permanent address of the video.
    func follow(_ player: AVPlayer, url: URL?) {
        guard player !== self.player else { return }
        detach()
        normalPlaybackRate = 1
        self.player = player
        currentVideoURL = url ?? (player.currentItem?.asset as? AVURLAsset)?.url
        setupTimeObserver()
        if let item = player.currentItem { setupPlaybackEndNotification(for: item) }
    }

    /// Lets go of the player without touching it. Its item and everything it has loaded stay usable, so the feed
    /// can keep it for when the user swipes back.
    func detach() {
        removeObservers()
        player = nil
        isPlaying = false
        currentTime = 0
        videoDuration = 0
        currentVideoURL = nil
    }

    private func removeObservers() {
        if let timeObserverToken { player?.removeTimeObserver(timeObserverToken) }
        timeObserverToken = nil
        NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
    }
}
