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
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?
    @StateObject private var viewState = PlayerViewState()
    /// What the system took of the bottom of the screen when the UI was last shown.
    @State private var bottomInset: CGFloat?

    /// For a player shown on top of a list. Adds a back button.
    private let isPresented: Binding<Bool>?

    init(viewModel: QueueFeedViewModel, isPresented: Binding<Bool>? = nil) {
        self.viewModel = viewModel
        queue = viewModel.feedQueue
        self.isPresented = isPresented
    }

    var body: some View {
        GeometryReader { geometry in
            let insets = PlayerInsets(leading: geometry.safeAreaInsets.leading, trailing: geometry.safeAreaInsets.trailing,
                                      bottom: bottomInset ?? geometry.safeAreaInsets.bottom)
            ZStack {
                Color.black.ignoresSafeArea()

                pager(insets)

                if let isPresented {
                    backButton { isPresented.wrappedValue = false }
                        .hidesWithPlayerUI()
                }

                // Saved identifier notification overlay
                NotificationOverlayView(viewState: viewState)
                    .hidesWithPlayerUI()
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            // Without the tab bar there is more room at the bottom. The UI must not move into it while it fades.
            .onChange(of: geometry.safeAreaInsets.bottom, initial: true) { _, bottom in
                if ui?.isHidden != true { bottomInset = bottom }
            }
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
        .onDisappear {
            viewState.removeObservers()
            // What comes instead, such as the error screen, needs the tab bar
            ui?.show()
        }
    }

    private func pager(_ insets: PlayerInsets) -> some View {
        QueuePagerView(queue: queue, willMove: viewModel.resetPlaybackRate,
                       doubleSpeed: DoubleSpeedGesture(provider: viewModel, video: queue.current?.id)) { slot, isCurrent, controls, mayBuild in
            // Plain values, so that SwiftUI can tell which pages a landing changes
            ZStack {
                QueueVideoView(slot: slot, isCurrent: isCurrent, controls: controls, mayBuild: mayBuild,
                               isOffline: queue.health == .offline, insets: insets, hasBackButton: isPresented != nil,
                               queue: queue, canTryAnother: queue.canAdvance)
                VideoInfoOverlay(slot: slot, isCurrent: isCurrent, showsSettings: isPresented == nil,
                                 canAdvance: queue.canAdvance, canGoBack: queue.canGoBack, isOffline: queue.health == .offline,
                                 insets: insets, viewModel: viewModel, favoritesManager: viewModel.favoritesManager)
            }
        } fixed: { slot in
            if PlayerLayout.isWide(verticalSizeClass) {
                wideControls(slot, insets)
                    .hidesWithPlayerUI()
            }
        }
    }

    /// The player's controls. There is one row for all pages.
    private func wideControls(_ slot: QueueSlot?, _ insets: PlayerInsets) -> some View {
        GeometryReader { screen in
            let place = PlayerLayout.wide(in: screen.size, insets: insets, hasBackButton: isPresented != nil).controls
            let scrim = screen.size.height - place.minY + 40
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .frame(height: scrim)
                .offset(y: screen.size.height - scrim)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if let slot {
                WidePlayerControls(viewModel: viewModel, slot: slot)
                    .frame(width: place.width, height: place.height)
                    .offset(x: place.minX, y: place.minY)
            }
        }
        .ignoresSafeArea()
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
