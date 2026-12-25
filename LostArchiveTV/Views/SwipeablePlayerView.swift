//
//  SwipeablePlayerView.swift
//  LostArchiveTV
//
//  Created by Claude on 4/24/25.
//

import SwiftUI

/// The full-screen player of any feed: one page per video, with its details and buttons.
struct SwipeablePlayerView: View {
    @ObservedObject var viewModel: QueueFeedViewModel
    @ObservedObject private var queue: PlaybackQueue
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @StateObject private var viewState = PlayerViewState()

    /// For a player shown on top of a list. Adds a back button.
    private let isPresented: Binding<Bool>?

    init(viewModel: QueueFeedViewModel, isPresented: Binding<Bool>? = nil) {
        self.viewModel = viewModel
        queue = viewModel.feedQueue
        self.isPresented = isPresented
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            QueuePagerView(queue: queue, willMove: viewModel.resetPlaybackRate) { slot, isCurrent, controls, mayBuild in
                // Plain values, so that SwiftUI can tell which pages a landing changes
                ZStack {
                    QueueVideoView(slot: slot, isCurrent: isCurrent, controls: controls, mayBuild: mayBuild,
                                   isOffline: queue.health == .offline, hasBackButton: isPresented != nil, queue: queue, canTryAnother: queue.canAdvance)
                    VideoInfoOverlay(slot: slot, isCurrent: isCurrent, showsSettings: isPresented == nil,
                                     canAdvance: queue.canAdvance, canGoBack: queue.canGoBack, isOffline: queue.health == .offline,
                                     viewModel: viewModel, favoritesManager: viewModel.favoritesManager)
                }
            }
            .modifier(DoubleSpeedGesture(provider: viewModel, video: queue.current?.id))

            if let isPresented { backButton { isPresented.wrappedValue = false } }

            // Saved identifier notification overlay
            NotificationOverlayView(viewState: viewState)
        }
        .sheet(isPresented: $viewModel.isShowingPresetSelection, onDismiss: {
            // Opening the sheet paused the video
            Task { await viewModel.resumePlayback() }
        }) {
            if let data = viewModel.presetSelectionData {
                PresetSelectionView(
                    viewModel: HomeFeedSettingsViewModel(databaseService: DatabaseService.shared),
                    isPresented: $viewModel.isShowingPresetSelection,
                    identifier: data.identifier,
                    title: data.title,
                    collection: data.collection,
                    fileCount: data.fileCount,
                    onSave: { title, presetName in
                        // Show saved confirmation
                        viewState.showSavedConfirmation(title: title, presetName: presetName)

                        // Also close the sheet
                        viewModel.isShowingPresetSelection = false
                        viewModel.presetSelectionData = nil
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .onAppear { viewState.setupNotificationObserver() }
        .onDisappear { viewState.removeObservers() }
    }

    /// Stays in place while the pages move.
    private func backButton(action: @escaping () -> Void) -> some View {
        VStack {
            HStack {
                Button(action: action) {
                    Image(systemName: "chevron.left")
                        .font(.title2)
                        .foregroundColor(.white)
                        .padding(12)
                        .background(Circle().fill(Color.black.opacity(0.5)))
                }
                .accessibilityLabel("Back")
                .padding(.top, PlayerLayout.isWide(verticalSizeClass) ? 8 : 50)
                .padding(.leading, PlayerLayout.isWide(verticalSizeClass) ? 4 : 16)

                Spacer()
            }
            Spacer()
        }
    }
}

#Preview {
    SwipeablePlayerView(viewModel: VideoPlayerViewModel(favoritesManager: FavoritesManager()))
}
