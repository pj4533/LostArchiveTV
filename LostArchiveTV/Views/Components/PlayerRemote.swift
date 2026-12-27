//
//  PlayerRemote.swift
//  LostArchiveTV
//

import AVKit
import Combine
import Observation

/// What `WidePlayerControls` does with the player on screen, and what it shows of it.
@Observable @MainActor
final class PlayerRemote {
    private(set) var isPlaying = false
    private(set) var isMuted = false
    /// The speed chosen for the video. Double speed while a finger is held does not change it.
    private(set) var speed: Float = 1
    /// Where the player is on its way to, in seconds.
    private(set) var target: Double?

    @ObservationIgnored private let viewModel: QueueFeedViewModel
    @ObservationIgnored private weak var followed: AVPlayer?
    /// Nil while the pages move to another video. Nothing here is meant for that one yet.
    private var player: AVPlayer? { followed.flatMap { $0 === viewModel.player ? $0 : nil } }
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()
    @ObservationIgnored private var seeks = 0
    /// Starting a video turns its sound on, unless the user had turned it off.
    @ObservationIgnored private var staysMuted = false

    static let speeds = AVPlaybackSpeed.systemDefaultSpeeds

    init(_ viewModel: QueueFeedViewModel) { self.viewModel = viewModel }

    func follow(_ player: AVPlayer?) {
        subscriptions = []
        followed = player
        seeks += 1
        target = nil
        staysMuted = false
        guard let player else { return isPlaying = false }
        // The properties can change on any thread
        player.publisher(for: \.timeControlStatus).map { $0 != .paused }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] isPlaying in MainActor.assumeIsolated { self?.isPlaying = isPlaying } }
            .store(in: &subscriptions)
        player.publisher(for: \.isMuted).removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] isMuted in MainActor.assumeIsolated { self?.isMuted = isMuted } }
            .store(in: &subscriptions)
        player.publisher(for: \.defaultRate).removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] speed in MainActor.assumeIsolated { self?.speed = speed } }
            .store(in: &subscriptions)
    }

    /// Through the queue, so that it knows what the user wants.
    func playOrPause() async {
        guard let player else { return }
        if player.timeControlStatus != .paused {
            staysMuted = player.isMuted
            await viewModel.pausePlayback()
        } else {
            await viewModel.resumePlayback()
            if staysMuted { player.isMuted = true }
            if player.rate > 0, player.rate != player.defaultRate { player.rate = player.defaultRate }
        }
    }

    func toggleSound() {
        guard let player else { return }
        player.isMuted.toggle()
        staysMuted = player.isMuted
    }

    func setSpeed(_ speed: Float) {
        guard let player else { return }
        player.defaultRate = speed
        // This would start a player that is paused
        if player.rate > 0 { player.rate = speed }
    }

    func seek(to seconds: Double) {
        let duration = viewModel.playbackManager.videoDuration
        guard player != nil, duration > 0 else { return }
        let time = min(max(0, seconds), duration)
        seeks += 1
        let number = seeks
        target = time
        viewModel.playbackManager.seek(to: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.seeks == number else { return }
                    self.viewModel.playbackManager.currentTime = time
                    self.target = nil
                }
            }
        }
    }

    /// Quick taps add up.
    func skip(_ seconds: Double) {
        guard let now = target ?? player?.currentTime().seconds, now.isFinite else { return }
        seek(to: now + seconds)
    }
}
