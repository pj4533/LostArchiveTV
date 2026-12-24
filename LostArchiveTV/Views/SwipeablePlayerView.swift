//
//  SwipeablePlayerView.swift
//  LostArchiveTV
//
//  Created by Claude on 4/24/25.
//

import SwiftUI
import AVKit
import AVFoundation
import OSLog

struct SwipeablePlayerView<Provider: VideoProvider & ObservableObject>: View {
    @ObservedObject var provider: Provider
    // Use the provider's transition manager instead of creating a new one
    private var transitionManager: VideoTransitionManager {
        // Return the provider's transition manager if it exists
        return provider.transitionManager ?? VideoTransitionManager()
    }
    @StateObject private var viewState = PlayerViewState()

    // Make the transitionManager accessible to the provider for direct preloading
    var onPreloadReady: ((VideoTransitionManager) -> Void)? = nil
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var showBackButton = false

    // Track downloaded URL for trimming
    @State private var downloadedVideoURL: URL? = nil

    // Optional binding for dismissal in modal presentations
    var isPresented: Binding<Bool>?

    // Use the TrimWorkflowStep enum from PlayerViewState
    typealias TrimWorkflowStep = PlayerViewState.TrimWorkflowStep
    
    var body: some View {
        GeometryReader { geometry in
            videos(in: geometry)
            // Sheet for trim workflow (only when a trim step is active)
            .overlay {
                ZStack {
                    // Trim overlay
                    TrimOverlayView(
                        provider: provider,
                        viewState: viewState,
                        downloadedVideoURL: $downloadedVideoURL
                    )

                    // Saved identifier notification overlay
                    NotificationOverlayView(viewState: viewState)
                }
            }
            // Present preset selection sheet when the provider's isShowingPresetSelection is true
            .sheet(isPresented: checkIfBaseViewModel() ?? .constant(false)) {
                if let baseViewModel = provider as? BaseVideoViewModel,
                   let data = baseViewModel.presetSelectionData {
                    PresetSelectionView(
                        viewModel: HomeFeedSettingsViewModel(databaseService: DatabaseService.shared),
                        isPresented: checkIfBaseViewModel() ?? .constant(false),
                        identifier: data.identifier,
                        title: data.title,
                        collection: data.collection,
                        fileCount: data.fileCount,
                        onSave: { title, presetName in
                            // Show saved confirmation
                            viewState.showSavedConfirmation(title: title, presetName: presetName)
                            
                            // Also close the sheet
                            baseViewModel.isShowingPresetSelection = false
                            baseViewModel.presetSelectionData = nil
                        }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .onAppear {
                // Show back button if this is a modal presentation
                showBackButton = isPresented != nil
                
                // Assign transition manager to provider
                configureProvider(provider)
                
                // No need to call preloadVideos() here - the video loading system 
                // already handles preloading through ensureVideosAreCached() after 
                // the first video loads. This prevents duplicate video loading.
                
                // Setup trim observer
                viewState.setupTrimObserver {
                    startTrimFlow()
                }
                
                // Setup notification observer
                viewState.setupNotificationObserver()
            }
            .onDisappear {
                // Clean up resources when view disappears
                Logger.caching.debug("SwipeablePlayerView disappearing - removing observers")

                // Remove observers
                viewState.removeObservers()

                // Reset trim state
                viewState.trimStep = .none
                downloadedVideoURL = nil
            }
        }
    }
    
    @ViewBuilder
    private func videos(in geometry: GeometryProxy) -> some View {
        if let queue = provider.queue {
            QueuePagerView(queue: queue, willMove: endDoubleSpeed) { slot, isCurrent in
                if let home = provider as? VideoPlayerViewModel {
                    ZStack {
                        QueueVideoView(slot: slot, isCurrent: isCurrent, isOffline: queue.health == .offline)
                        VideoInfoOverlay(slot: slot, isCurrent: isCurrent, viewModel: home,
                                         playbackManager: home.playbackManager)
                    }
                }
            }
            .modifier(DoubleSpeedGesture(provider: provider, video: queue.current?.id))
        } else {
            // Feeds that do not have a queue yet
            VideoLayersView(
                geometry: geometry,
                provider: provider,
                transitionManager: transitionManager,
                dragOffset: $dragOffset,
                isPresented: isPresented,
                showBackButton: showBackButton
            )
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .addVideoGestures(
                transitionManager: transitionManager,
                provider: provider,
                geometry: geometry,
                dragOffset: $dragOffset,
                isDragging: $isDragging
            )
        }
    }

    private func endDoubleSpeed() {
        (provider as? any VideoControlProvider)?.resetPlaybackRate()
    }

    // Configure any additional provider setup if needed
    private func configureProvider(_ provider: Provider) {
        guard provider.queue == nil else { return }
        // Log the transition manager we're using
        Logger.caching.info("Using provider's transition manager: \(String(describing: ObjectIdentifier(transitionManager)))")

        // Use the callback if provided (for custom provider types)
        onPreloadReady?(transitionManager)
    }
    
    // Function to start the trim flow for any video provider
    private func startTrimFlow() {
        guard let _ = provider as? BaseVideoViewModel else { return }

        // Log the action
        Logger.caching.debug("Starting trim flow for \(type(of: provider))")

        // Start the trim workflow with the download step
        viewState.trimStep = .downloading
    }
    
    // Helper function to get BaseVideoViewModel binding for sheet presentation
    private func checkIfBaseViewModel() -> Binding<Bool>? {
        if let baseViewModel = provider as? BaseVideoViewModel {
            return Binding<Bool>(
                get: { baseViewModel.isShowingPresetSelection },
                set: { baseViewModel.isShowingPresetSelection = $0 }
            )
        }
        return nil
    }
}

#Preview {
    SwipeablePlayerView(provider: VideoPlayerViewModel(favoritesManager: FavoritesManager()))
}
