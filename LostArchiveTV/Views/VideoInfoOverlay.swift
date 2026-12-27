import SwiftUI
import Photos
import OSLog

struct VideoInfoOverlay: View {
    /// The video this belongs to. It can be a neighbour of the one on screen.
    @ObservedObject var slot: QueueSlot
    let isCurrent: Bool
    /// The home feed has a settings button. Lists have a back button instead.
    var showsSettings = true
    let canAdvance: Bool
    let canGoBack: Bool
    let isOffline: Bool
    
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var downloadedVideoURL: URL? = nil
    @State private var showSettings = false
    
    // Logger for debugging
    private static let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "ui")
    
    // Reference to the view model - passed from parent
    let viewModel: QueueFeedViewModel
    @ObservedObject var favoritesManager: FavoritesManager
    
    // Track the current step in the trim workflow
    @State private var trimStep: TrimWorkflowStep = .none
    
    @State private var trimStart: QueueFeedViewModel.TrimStart?
    /// What is trimmed. Read once: the video must not change while the screen is open.
    @State private var clipSource: ClipSource?
    
    enum TrimWorkflowStep {
        case none        // No trim action in progress
        case downloading // Downloading video for trimming
        case trimming    // Showing trim interface
    }
    
    /// VoiceOver goes to the title of a new video. What it was on belongs to the video that has left.
    @AccessibilityFocusState private var isTitleFocused: Bool
    
    private var accessibility: VideoAccessibility {
        VideoAccessibility(
            state: VideoAccessibility.state(of: slot.state, isPlaying: isCurrent && viewModel.playbackManager.isPlaying,
                                            isOffline: isOffline),
            next: canAdvance ? { viewModel.showNextVideo() } : nil,
            previous: canGoBack ? { viewModel.showPreviousVideo() } : nil
        )
    }
    
    private func focusTitle() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        Task {
            // The page is still moving
            try? await Task.sleep(for: .milliseconds(400))
            if viewModel.feedQueue.current === slot { isTitleFocused = true }
        }
    }
    
    /// Read by the text that shows it, and not in `body`: the clock runs only for the video on screen.
    private var time: VideoTime? {
        let clock = viewModel.playbackManager
        let current = isCurrent && clock.player != nil && clock.currentTime > 0 ? clock.currentTime
            : slot.lastReading?.time ?? slot.resumeTime ?? slot.video?.startPosition
        return current.map { VideoTime(current: $0, duration: duration.isFinite ? duration : 0) }
    }
    
    private var duration: Double {
        if isCurrent, viewModel.playbackManager.videoDuration > 0 { return viewModel.playbackManager.videoDuration }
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
                time: { time },
                totalFiles: slot.video?.totalFiles,
                queue: viewModel.feedQueue,
                accessibility: accessibility,
                isTitleFocused: $isTitleFocused
            )
            // Read as a whole, before the buttons beside it
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(1)
            
            // Right-side buttons
            ButtonPanel(
                viewModel: viewModel,
                showsSettingsButton: showsSettings,
                showSettings: $showSettings,
                identifier: slot.identifier,
                isFavorite: viewModel.isFavorite(slot),
                canFavorite: viewModel.canToggleFavorite(slot),
                canTrim: slot.isReady,
                canRestart: slot.player != nil,
                startTrimFlow: startTrimFlow
            )
            .accessibilityElement(children: .contain)
            .padding(.trailing, showsSettings || PlayerLayout.isWide(verticalSizeClass) ? 0 : 8)
        }
        .onChange(of: isCurrent) { _, isCurrent in
            if isCurrent { focusTitle() }
        }
        .onChange(of: slot.isUnavailable) { _, isUnavailable in
            guard isCurrent, isUnavailable, UIAccessibility.isVoiceOverRunning else { return }
            AccessibilityNotification.Announcement("This video is not available").post()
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
                // The trim screen deletes it too, but may never have opened
                if let file = downloadedVideoURL { try? FileManager.default.removeItem(at: file) }
                self.downloadedVideoURL = nil
                self.clipSource = nil
                Task {
                    await viewModel.resumePlayback()
                }
            }
        }) {
            if trimStep == .downloading {
                // Download sheet
                TrimDownloadView(
                    provider: viewModel,
                    onDownloadComplete: { file in
                        if let file {
                            // Success - move to trim step
                            Self.logger.debug("Download successful, transitioning to trim step with URL: \(file.url.absoluteString)")
                            self.downloadedVideoURL = file.url
                            self.trimStart = self.trimStart?.inside(file)
                            self.trimStep = .trimming
                            // The film has done its part, and the trim screen needs the memory
                            self.clipSource = nil
                        } else {
                            // Failed download - dismiss everything
                            Self.logger.debug("Download failed or was cancelled, dismissing workflow")
                            self.trimStep = .none
                        }
                    },
                    source: clipSource
                )
            } else if trimStep == .trimming,
                      let downloadedURL = downloadedVideoURL,
                      let trimStart {
                ZStack {
                    VideoTrimView(
                        videoURL: downloadedURL,
                        currentTime: trimStart.time,
                        duration: trimStart.duration
                    )
                }
                // As large as an iPad allows
                .presentationSizing(.page)
            } else {
                // Fallback view (should never be seen)
                Text("Preparing...")
                    .foregroundColor(.white)
            }
        }
    }
    
    // MARK: - Actions
    
    private func startTrimFlow() {
        Self.logger.debug("Trim button tap - starting download process")
        Self.logger.debug("Current video URL: \(String(describing: viewModel.currentVideoURL))")
        
        guard let start = viewModel.beginTrimming() else { return }
        clipSource = viewModel.currentClipSource
        Self.logger.debug("Current video time: \(start.time.seconds), duration: \(start.duration.seconds)")
        trimStart = start
        trimStep = .downloading
    }
}
