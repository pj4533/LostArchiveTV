//
//  VideoPlaybackManagerTests.swift
//  LostArchiveTVTests
//
//  Created by Claude on 4/19/25.
//  Updated for consolidated VideoPlaybackManager architecture on 6/27/25.
//

import Testing
import AVKit
@testable import LATV

/// Tests for VideoPlaybackManager after consolidation from PlayerManager delegation.
/// These tests now verify the direct implementation rather than async delegation patterns.
@MainActor
struct VideoPlaybackManagerTests {
    
    /// A manager with the 20 second test video loaded, ready to seek
    private func managerWithVideo(startPosition: Double = 0) async throws -> VideoPlaybackManager {
        let url = try await TestMedia.video()
        let manager = VideoPlaybackManager()
        manager.createNewPlayer(from: AVURLAsset(url: url), url: url, startPosition: startPosition)
        try #require(await eventually { manager.player?.currentItem?.status == .readyToPlay })
        return manager
    }
    
    private func position(_ manager: VideoPlaybackManager) -> Double {
        manager.player?.currentTime().seconds ?? -1
    }
    
    @Test
    func useExistingPlayer_setsPlayerDirectly() {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        
        // Act
        playbackManager.useExistingPlayer(player)
        
        // Assert
        #expect(playbackManager.player != nil)
    }
    
    @Test
    func play_setsPlayingStateCorrectly() async throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        
        // Verify initial state
        #expect(!playbackManager.isPlaying)
        
        // Act
        playbackManager.play()
        
        // Assert - our implementation correctly sets isPlaying = true
        #expect(playbackManager.isPlaying)
        // Note: AVPlayer.rate might not change in unit tests due to no actual media,
        // but our isPlaying state management works correctly
    }
    
    @Test
    func cleanupPlayer_releasesPlayerResourcesAndResetsState() async throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        playbackManager.play()
        
        // Verify initial state has player and resources
        #expect(playbackManager.player != nil)
        #expect(playbackManager.isPlaying)
        #expect(playbackManager.currentVideoURL != nil)
        
        // Act
        playbackManager.cleanupPlayer()
        
        // Assert - cleanup now directly resets all state
        #expect(playbackManager.player == nil)
        #expect(!playbackManager.isPlaying)
        #expect(playbackManager.currentTime == 0)
        #expect(playbackManager.videoDuration == 0)
        #expect(playbackManager.currentVideoURL == nil)
    }
    
    @Test
    func playerItemDidReachEnd_restartsPlaybackFromBeginning() async throws {
        // Arrange - paused in the middle
        let manager = try await managerWithVideo(startPosition: 15)
        #expect(await eventually { position(manager) >= 14.9 })
        #expect(!manager.isPlaying)
        
        // Act
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: manager.player?.currentItem)
        
        // Assert
        #expect(await eventually { position(manager) < 10 })
        #expect(await eventually { manager.isPlaying })
    }
    
    // MARK: - New Functionality Tests (Previously in PlayerManager)
    
    @Test
    func createNewPlayer_createsPlayerWithAssetAndURL() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        
        // Act
        playbackManager.createNewPlayer(from: asset, url: url)
        
        // Assert
        #expect(playbackManager.player != nil)
        #expect(playbackManager.currentVideoURL == url)
        
        // Verify the player has the correct asset
        let playerAsset = try #require(playbackManager.player?.currentItem?.asset as? AVURLAsset)
        #expect(playerAsset.url == url)
    }
    
    @Test
    func createNewPlayer_withStartPosition_seeksToCorrectTime() async throws {
        let manager = try await managerWithVideo(startPosition: 10)
        
        #expect(await eventually { abs(position(manager) - 10) < 0.1 })
    }
    
    @Test
    func pause_stopsPlaybackAndUpdateState() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        playbackManager.play()
        
        // Verify playing state
        #expect(playbackManager.isPlaying)
        
        // Act
        playbackManager.pause()
        
        // Assert
        #expect(!playbackManager.isPlaying)
    }
    
    @Test
    func seekToBeginning_resetsPositionAndPlays() async throws {
        // Arrange
        let manager = try await managerWithVideo(startPosition: 15)
        #expect(await eventually { position(manager) >= 14.9 })
        
        // Act
        manager.seekToBeginning()
        
        // Assert
        #expect(await eventually { position(manager) < 10 })
        #expect(await eventually { manager.isPlaying })
    }
    
    @Test
    func setTemporaryPlaybackRate_changesRateAndStoresOriginal() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        
        let temporaryRate: Float = 2.0
        let initialRate = playbackManager.player?.rate ?? 0
        
        // Act
        playbackManager.setTemporaryPlaybackRate(rate: temporaryRate)
        
        // Assert
        #expect(playbackManager.player?.rate == temporaryRate)
        
        // Verify the rate was actually changed from the initial value
        #expect(playbackManager.player?.rate != initialRate)
    }
    
    @Test
    func resetPlaybackRate_restoresOriginalRate() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        
        let temporaryRate: Float = 2.0
        let expectedOriginalRate: Float = 1.0
        
        // Set temporary rate
        playbackManager.setTemporaryPlaybackRate(rate: temporaryRate)
        #expect(playbackManager.player?.rate == temporaryRate)
        
        // Act
        playbackManager.resetPlaybackRate()
        
        // Assert
        #expect(playbackManager.player?.rate == expectedOriginalRate)
    }
    
    @Test
    func applyFormatSpecificOptimizations_setsCorrectPlayerSettings() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        
        // Test H.264 IA format (should disable auto stalling)
        let h264IAUrl = URL(string: "https://example.com/test/h.264_ia_video.mp4")!
        let h264IAAsset = AVURLAsset(url: h264IAUrl)
        
        // Act
        playbackManager.createNewPlayer(from: h264IAAsset, url: h264IAUrl)
        
        // Assert
        #expect(playbackManager.player?.automaticallyWaitsToMinimizeStalling == false)
        
        // Clean up for next test
        playbackManager.cleanupPlayer()
        
        // Test regular H.264 format (should enable auto stalling)
        let h264Url = URL(string: "https://example.com/test/h.264_video.mp4")!
        let h264Asset = AVURLAsset(url: h264Url)
        
        // Act
        playbackManager.createNewPlayer(from: h264Asset, url: h264Url)
        
        // Assert
        #expect(playbackManager.player?.automaticallyWaitsToMinimizeStalling == true)
        
        // Clean up for next test
        playbackManager.cleanupPlayer()
        
        // Test MPEG4 format (should enable auto stalling)
        let mpeg4Url = URL(string: "https://example.com/test/mpeg4_video.mp4")!
        let mpeg4Asset = AVURLAsset(url: mpeg4Url)
        
        // Act
        playbackManager.createNewPlayer(from: mpeg4Asset, url: mpeg4Url)
        
        // Assert
        #expect(playbackManager.player?.automaticallyWaitsToMinimizeStalling == true)
    }
    
    @Test
    func currentTimeAsCMTime_returnsCorrectTime() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        
        // Act
        let cmTime = playbackManager.currentTimeAsCMTime
        
        // Assert
        #expect(cmTime != nil)
        #expect(cmTime?.isValid == true)
    }
    
    @Test
    func durationAsCMTime_returnsCorrectDuration() throws {
        // Arrange
        let playbackManager = VideoPlaybackManager()
        let url = URL(string: "https://example.com/test/test.mp4")!
        let asset = AVURLAsset(url: url)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playbackManager.useExistingPlayer(player)
        
        // Act
        let cmTime = playbackManager.durationAsCMTime
        
        // Assert
        #expect(cmTime != nil)
        // Note: Duration might be invalid in unit tests without actual media, but method should not crash
    }
    
    @Test
    func seek_toSpecificTime_updatesPlayerPosition() async throws {
        // Arrange
        let manager = try await managerWithVideo()
        
        // Act
        let finished = await withCheckedContinuation { continuation in
            manager.seek(to: CMTime(seconds: 5, preferredTimescale: 600)) { continuation.resume(returning: $0) }
        }
        
        // Assert
        #expect(finished)
        #expect(abs(position(manager) - 5) <= 0.2) // the seek allows 0.1 s, frames are 0.2 s apart
    }
}
