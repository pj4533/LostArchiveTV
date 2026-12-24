//
//  PlayerHandoverTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

@MainActor
struct PlayerHandoverTests {
    @Test
    func usingTheSamePlayerAgain_keepsItsVideo() async throws {
        let player = AVPlayer(url: try await QueueTestClips.shared.clip(seconds: 4.4))
        let manager = VideoPlaybackManager()
        manager.useExistingPlayer(player)
        manager.useExistingPlayer(player)
        #expect(manager.player === player && player.currentItem != nil && player.rate == 1)
        manager.cleanupPlayer()
        #expect(player.currentItem == nil)
    }

    @Test
    func detach_leavesThePlayerIntact_andTheManagerEmpty() async throws {
        let first = AVPlayer(url: try await QueueTestClips.shared.clip(seconds: 4.4))
        let second = AVPlayer(url: try await QueueTestClips.shared.clip(seconds: 4.4))
        let manager = VideoPlaybackManager()
        manager.useExistingPlayer(first)
        manager.detach()
        #expect(manager.player == nil && manager.timeObserverToken == nil && manager.currentVideoURL == nil)
        manager.useExistingPlayer(second)
        #expect(manager.player === second && first.currentItem != nil)
        manager.cleanupPlayer()
        #expect(first.currentItem != nil)
    }
}
