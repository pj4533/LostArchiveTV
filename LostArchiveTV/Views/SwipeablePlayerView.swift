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
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @StateObject private var viewState = PlayerViewState()
    /// What the system took of the window when the UI was last shown.
    @State private var shownInsets: EdgeInsets?

    /// For a player shown on top of a list. Adds a back button.
    private let isPresented: Binding<Bool>?

    init(viewModel: QueueFeedViewModel, isPresented: Binding<Bool>? = nil) {
        self.viewModel = viewModel
        queue = viewModel.feedQueue
        self.isPresented = isPresented
    }

    /// In a window that is not narrow. The layout of the player does not depend on it, see `PlayerShape`.
    private var isOnIPad: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }

    var body: some View {
        GeometryReader { geometry in
            // All from one reader, so that size, insets and shape always belong together
            let safe = geometry.safeAreaInsets, shown = shownInsets ?? safe
            let window = CGSize(width: geometry.size.width + safe.leading + safe.trailing,
                                height: geometry.size.height + safe.top + safe.bottom)
            let shape = PlayerLayout.shape(of: window)
            let insets = PlayerInsets(top: max(shown.top, PlayerLayout.windowButtons(geometry.containerCornerInsets.topLeading)),
                                      leading: safe.leading, trailing: safe.trailing, bottom: shown.bottom,
                                      systemControls: PlayerLayout.systemControlsInset(in: geometry.size, bottom: shown.bottom))
            ZStack {
                Color.black.ignoresSafeArea()

                pager(insets, shape)
                    // Below the back button
                    .listLoadingCover(queue, isOn: isPresented != nil)

                if let isPresented {
                    backButton(top: shape.isWide ? insets.top - safe.top + 8 : 50, leading: shape.isWide ? 4 : 16) {
                        isPresented.wrappedValue = false
                    }
                    .hidesWithPlayerUI()
                }

                // Saved identifier notification overlay
                NotificationOverlayView(viewState: viewState)
                    .hidesWithPlayerUI()
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .environment(\.playerShape, shape)
            // Without the tab bar there is more room. The UI must not move into it while it fades. A list's player has no tab bar:
            // what changes there is the window, and nothing would tell of it again when the UI comes back.
            .onChange(of: safe, initial: true) { _, safe in
                if ui?.isHidden != true || isPresented != nil { shownInsets = safe }
            }
            .onChange(of: shape.isWide) { _, isWide in ui?.isWide = isWide }
            .onAppear { ui?.isWide = shape.isWide }
            // The error screen comes instead of the player, and on an upright phone it has a clock
            .onDisappear { ui?.isWide = false }
            .onChange(of: Turn(isWide: shape.isWide, isOnItsSide: window.width > window.height)) { _, new in
                if new.isWide { ui?.beginTurn() }
            }
        }
        // That of a sheet is not for the player behind it
        .ignoresSafeArea(.keyboard)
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
                // On an iPad the sheet lies on the picture, and it is see-through
                .background { if isOnIPad { Color.clear.presentationBackground(Color(.systemGroupedBackground)) } }
            }
        }
        .onAppear { viewState.setupNotificationObserver() }
        .onDisappear {
            viewState.removeObservers()
            // What comes instead, such as the error screen, needs the tab bar
            ui?.show()
        }
    }

    /// What changes when the device turns, and the places of the UI with it.
    private struct Turn: Equatable {
        let isWide: Bool
        let isOnItsSide: Bool
    }

    private func pager(_ insets: PlayerInsets, _ shape: PlayerShape) -> some View {
        QueuePagerView(queue: queue, willMove: viewModel.resetPlaybackRate,
                       doubleSpeed: DoubleSpeedGesture(provider: viewModel, video: queue.current?.id, top: insets.top)) { slot, isCurrent, controls, mayBuild in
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
            if shape.isWide {
                wideControls(slot, insets, isRoomy: shape.isRoomy)
                    .hidesWithPlayerUI()
            }
        }
    }

    /// The player's controls. There is one row for all pages.
    private func wideControls(_ slot: QueueSlot?, _ insets: PlayerInsets, isRoomy: Bool) -> some View {
        GeometryReader { screen in
            let place = PlayerLayout.wide(in: screen.size, insets: insets, hasBackButton: isPresented != nil).controls
            // It also lies on the lowest buttons. With more room it is below them, see `WideScrims`.
            if !isRoomy {
                let scrim = screen.size.height - place.minY + 40
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .frame(height: scrim)
                    .offset(y: screen.size.height - scrim)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if let slot {
                WidePlayerControls(viewModel: viewModel, slot: slot, isLarge: isRoomy)
                    .frame(width: place.width, height: place.height)
                    .offset(x: place.minX, y: place.minY)
            }
        }
        .ignoresSafeArea()
    }

    /// Stays in place while the pages move.
    private func backButton(top: CGFloat, leading: CGFloat, action: @escaping () -> Void) -> some View {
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
                .padding(.top, top)
                .padding(.leading, leading)

                Spacer()
            }
            Spacer()
        }
    }
}

#Preview {
    SwipeablePlayerView(viewModel: VideoPlayerViewModel(favoritesManager: FavoritesManager()))
}
