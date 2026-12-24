import SwiftUI
import Photos
import OSLog

struct VideoInfoOverlay: View {
    /// The video this belongs to. It can be a neighbour of the one on screen.
    @ObservedObject var slot: QueueSlot
    let isCurrent: Bool
    /// The home feed has a settings button. Lists have a back button instead.
    var showsSettings = true
    
    @State private var downloadedVideoURL: URL? = nil
    @State private var showSettings = false
    
    // Logger for debugging
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "ui")
    
    // Reference to the view model - passed from parent
    @ObservedObject var viewModel: QueueFeedViewModel
    /// Publishes the playback time.
    @ObservedObject var playbackManager: VideoPlaybackManager
    
    // Track the current step in the trim workflow
    @State private var trimStep: TrimWorkflowStep = .none
    
    enum TrimWorkflowStep {
        case none        // No trim action in progress
        case downloading // Downloading video for trimming
        case trimming    // Showing trim interface
    }
    
    private var time: Double? {
        if isCurrent, playbackManager.player != nil, playbackManager.currentTime > 0 { return playbackManager.currentTime }
        return slot.lastReading?.time ?? slot.resumeTime ?? slot.video?.startPosition
    }
    
    private var duration: Double {
        if isCurrent, playbackManager.videoDuration > 0 { return playbackManager.videoDuration }
        if let reading = slot.lastReading, let remaining = reading.remaining { return reading.time + remaining }
        return slot.video?.mp4File.duration ?? 0
    }
    
    var body: some View {
        let text = viewModel.text(for: slot, video: slot.video)
        ZStack {
            // Bottom info panel with gradient background
            BottomInfoPanel(
                title: text.title,
                collection: slot.descriptor.identifier.collection,
                description: text.description,
                identifier: slot.identifier,
                filename: slot.video?.mp4File.name,
                currentTime: time,
                duration: duration,
                totalFiles: slot.video?.totalFiles,
                queue: viewModel.feedQueue
            )
            
            // Right-side buttons
            ButtonPanel(
                viewModel: viewModel,
                showsSettingsButton: showsSettings,
                showSettings: $showSettings,
                identifier: slot.identifier,
                isFavorite: viewModel.isFavorite(slot),
                startTrimFlow: startTrimFlow
            )
            .padding(.trailing, showsSettings ? 0 : 8)
        }
        // Nothing else may use the player or the connection while a video is being trimmed. The two changes always
        // come in this order, however quickly the sheet is closed.
        .onChange(of: trimStep) { _, step in
            viewModel.feedQueue.setPaused(step != .none, reason: .trim)
        }
        // Single sheet with conditional content based on current step
        .sheet(isPresented: Binding<Bool>(
            get: { trimStep != .none },
            set: { if !$0 { trimStep = .none }}
        ), onDismiss: {
            // Only handle dismissal if we're not advancing to the next step
            if trimStep == .none {
                self.downloadedVideoURL = nil
                Task {
                    await viewModel.resumePlayback()
                }
            }
        }) {
            if trimStep == .downloading {
                // Download sheet
                TrimDownloadView(
                    provider: viewModel,
                    onDownloadComplete: { downloadedURL in
                        if let url = downloadedURL {
                            // Success - move to trim step
                            logger.debug("Download successful, transitioning to trim step with URL: \(url.absoluteString)")
                            self.downloadedVideoURL = url
                            self.trimStep = .trimming
                        } else {
                            // Failed download - dismiss everything
                            logger.debug("Download failed or was cancelled, dismissing workflow")
                            self.downloadedVideoURL = nil
                            self.trimStep = .none
                        }
                    },
                    videoURL: viewModel.currentVideoURL
                )
            } else if trimStep == .trimming,
                      let downloadedURL = downloadedVideoURL,
                      let currentTime = viewModel.currentVideoTime,
                      let duration = viewModel.currentVideoDuration {
                // Trim view - now using our new coordinator approach with pause/resume
                ZStack {
                    VideoTrimView(
                        videoURL: downloadedURL,
                        currentTime: currentTime,
                        duration: duration,
                        playbackManager: viewModel.playbackManager
                    )
                }
            } else {
                // Fallback view (should never be seen)
                Text("Preparing...")
                    .foregroundColor(.white)
            }
        }
    }
    
    // MARK: - Actions
    
    private func startTrimFlow() {
        logger.debug("Trim button tap - starting download process")
        logger.debug("Current video URL: \(String(describing: viewModel.currentVideoURL))")
        logger.debug("Current video time: \(String(describing: viewModel.currentVideoTime))")
        logger.debug("Current video duration: \(String(describing: viewModel.currentVideoDuration))")
        
        // Pause playback
        Task {
            await viewModel.pausePlayback()
            
            // Start the trim workflow with the download step
            trimStep = .downloading
        }
    }
    
}
