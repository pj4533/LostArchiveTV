//
//  BaseVideoViewModel.swift
//  LostArchiveTV
//
//  Created by Claude on 4/25/25.
//

import Foundation
import AVKit
import AVFoundation
import OSLog
import SwiftUI
import Combine

/// Base class for video view models that implements common functionality
@MainActor
class BaseVideoViewModel: ObservableObject, VideoDownloadable, VideoControlProvider {
    // MARK: - Common Services
    let playbackManager = VideoPlaybackManager()
    let downloadViewModel = VideoDownloadViewModel()
    
    // MARK: - Published Properties
    @Published var errorMessage: String?
    @Published var currentIdentifier: String?
    @Published var currentCollection: String?
    @Published var currentTitle: String?
    @Published var currentDescription: String?
    @Published var currentFilename: String?
    @Published var videoDuration: Double = 0
    @Published var totalFiles: Int = 0
    
    // MARK: - Combine
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Initialization
    init() {
        setupDurationObserver()
    }

    // MARK: - Setup Functions
    
    func setupDurationObserver() {
        playbackManager.$videoDuration
            // Twice a second, but views must hear only about real changes
            .removeDuplicates()
            .sink { [weak self] duration in self?.videoDuration = duration }
            .store(in: &cancellables)
    }
    
    // MARK: - Player Controls
    
    var player: AVPlayer? { playbackManager.player }
    
    func pausePlayback() async {
        Logger.videoPlayback.debug("Pausing playback")
        playbackManager.pause()
    }
    
    func resumePlayback() async {
        Logger.videoPlayback.debug("Resuming playback")
        playbackManager.play()
    }
    
    func restartVideo() {
        Logger.videoPlayback.info("Restarting video from the beginning")
        playbackManager.seekToBeginning()
    }
    
    var isPlaying: Bool {
        playbackManager.isPlaying
    }
    
    // MARK: - Video Trimming Support
    
    var currentVideoURL: URL? {
        playbackManager.currentVideoURL
    }
    
    var currentVideoTime: CMTime? {
        playbackManager.currentTimeAsCMTime
    }
    
    var currentVideoDuration: CMTime? {
        playbackManager.durationAsCMTime
    }
    
    // MARK: - VideoControlProvider Protocol Conformance

    var isFavorite: Bool {
        false // Default implementation, to be overridden by subclasses
    }

    // This property was removed as it's no longer needed with the preset system
    // Identifiers can now be added to multiple presets

    func toggleFavorite() {
        // Default implementation does nothing, to be overridden by subclasses
    }

    // Add published property to control sheet presentation
    @Published var isShowingPresetSelection = false

    // Struct to hold preset selection data for the sheet
    struct PresetSelectionData {
        let identifier: String
        let collection: String
        let title: String
        let fileCount: Int
    }
    
    // Data to pass to the preset selection sheet
    @Published var presetSelectionData: PresetSelectionData?
    
    func saveIdentifier() async {
        // This is now just a wrapper for showing the preset selection sheet
        await showPresetSelection()
    }
    
    func showPresetSelection() async {
        guard let identifier = currentIdentifier,
              let collection = currentCollection,
              let title = currentTitle else {
            return
        }
        
        // Pause the video first
        await pausePlayback()
        
        // Set the data to pass to the sheet
        await MainActor.run {
            self.presetSelectionData = PresetSelectionData(
                identifier: identifier,
                collection: collection,
                title: title,
                fileCount: self.totalFiles
            )
            
            // Show the sheet
            self.isShowingPresetSelection = true
        }
    }
    
    func setTemporaryPlaybackRate(rate: Float) {
        Logger.videoPlayback.debug("Setting temporary playback rate to \(rate)")
        playbackManager.setTemporaryPlaybackRate(rate: rate)
    }
    
    func resetPlaybackRate() {
        Logger.videoPlayback.debug("Resetting playback rate")
        playbackManager.resetPlaybackRate()
    }
    
    // MARK: - Error Handling
    
    /// Clears any existing error message
    func clearError() {
        errorMessage = nil
    }
}
