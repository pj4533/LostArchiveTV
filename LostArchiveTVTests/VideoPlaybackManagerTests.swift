//
//  VideoPlaybackManagerTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
/// The controls of the video on screen. The players belong to the queue, so nothing here may damage them.
@MainActor
@Suite(.serialized)
struct VideoPlaybackManagerTests {
    private func makePlayer() async throws -> AVPlayer {
        let player = AVPlayer(url: try await QueueTestClips.shared.clip(seconds: 30))
        player.isMuted = true
        await eventually("loaded") { player.currentItem?.status == .readyToPlay }
        return player
    }

    private func manager(following player: AVPlayer, url: URL? = nil) -> VideoPlaybackManager {
        let manager = VideoPlaybackManager()
        manager.follow(player, url: url)
        return manager
    }

    @Test
    func follow_reportsThePermanentAddress_andNeverStartsThePlayer() async throws {
        let player = try await makePlayer()
        let permanent = try #require(URL(string: "https://archive.org/download/a/a.mp4"))
        let manager = manager(following: player, url: permanent)
        #expect(manager.player === player && manager.currentVideoURL == permanent)
        #expect(player.rate == 0)
        #expect(self.manager(following: player).currentVideoURL == (player.currentItem?.asset as? AVURLAsset)?.url)
    }

    @Test
    func followingAnotherPlayer_leavesTheFirstIntact() async throws {
        let first = try await makePlayer(), second = try await makePlayer()
        let manager = manager(following: first)
        manager.follow(second, url: nil)
        #expect(manager.player === second && first.currentItem != nil)
    }

    @Test
    func detach_leavesThePlayerIntact_andTheManagerEmpty() async throws {
        let player = try await makePlayer()
        let manager = manager(following: player)
        manager.play()
        manager.detach()
        #expect(manager.player == nil && manager.timeObserverToken == nil && manager.currentVideoURL == nil)
        #expect(!manager.isPlaying && manager.currentTime == 0 && manager.videoDuration == 0)
        #expect(player.currentItem != nil)
    }

    @Test
    func releasedManager_silencesThePlayer_butKeepsItsVideo() async throws {
        let player = try await makePlayer()
        var manager: VideoPlaybackManager? = manager(following: player)
        manager?.play()
        #expect(player.rate == 1)
        manager = nil
        #expect(player.rate == 0 && player.currentItem != nil)
    }

    @Test
    func playAndPause_moveThePlayer_andTheClock() async throws {
        let manager = manager(following: try await makePlayer())
        manager.play()
        #expect(manager.isPlaying)
        await eventually("clock runs") { manager.currentTime > 0.5 && abs(manager.videoDuration - 30) < 0.5 }
        manager.pause()
        #expect(!manager.isPlaying && manager.player?.rate == 0)
    }

    @Test
    func endOfTheVideo_startsItOver() async throws {
        let player = try await makePlayer()
        let manager = manager(following: player)
        _ = await player.seek(to: CMTime(seconds: 29.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.play()
        await eventually("from the top") { player.currentTime().seconds < 10 && player.rate == 1 }
        manager.pause()
    }

    @Test
    func seekToBeginning_plays() async throws {
        let player = try await makePlayer()
        let manager = manager(following: player)
        _ = await player.seek(to: CMTime(seconds: 15, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.seekToBeginning()
        await eventually("plays from the top") { manager.isPlaying && player.currentTime().seconds < 10 }
        manager.pause()
    }

    @Test
    func seek_movesThePlayer_andReportsTheEnd() async throws {
        let player = try await makePlayer()
        let manager = manager(following: player)
        let finished = await withCheckedContinuation { continuation in
            manager.seek(to: CMTime(seconds: 5, preferredTimescale: 600)) { continuation.resume(returning: $0) }
        }
        #expect(finished && abs(player.currentTime().seconds - 5) <= 0.2)
    }

    @Test
    func doubleSpeed_endsAtNormalSpeed() async throws {
        let player = try await makePlayer()
        let manager = manager(following: player)
        manager.play()
        manager.setTemporaryPlaybackRate(rate: 2)
        #expect(player.rate == 2)
        manager.resetPlaybackRate()
        #expect(player.rate == 1)
        manager.pause()
    }

    @Test
    func timeForTrimming_isThePlayers() async throws {
        let player = try await makePlayer()
        let manager = manager(following: player)
        _ = await player.seek(to: CMTime(seconds: 5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(manager.currentTimeAsCMTime?.seconds == 5)
        #expect(abs((manager.durationAsCMTime?.seconds ?? 0) - 30) < 0.5)
    }
}
}
