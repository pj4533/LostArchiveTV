//
//  SwipeableVideoView.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import SwiftUI
import AVKit
import OSLog

struct SwipeableVideoView: View {
    @ObservedObject var viewModel: VideoPlayerViewModel
    /// Opened from the error screen. Belongs to this view, because a new setting can end the error while it is open.
    @State private var showsSettings = false
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?
    
    var body: some View {
        ZStack {
            // Black background
            Color.black.ignoresSafeArea()
            
            if let error = viewModel.errorMessage {
                // Show error screen when there's an error
                ErrorView(error: error) {
                    viewModel.retry()
                }
                settingsButton
            } else {
                // Use the shared swipeable player component
                SwipeablePlayerView(viewModel: viewModel)
            }
        }
        .sheet(isPresented: $showsSettings, onDismiss: {
            Task { await viewModel.resumePlayback() }
        }) {
            SettingsView()
        }
        .onChange(of: showsSettings) { _, isShown in ui?.set(.settings, isShown) }
        .onChange(of: viewModel.isInitializing || viewModel.errorMessage != nil) { _, isWithoutVideo in
            // The first video came while the settings are still open. It waits for the user.
            if showsSettings, !isWithoutVideo { Task { await viewModel.pausePlayback() } }
        }
    }
    
    /// Another preset can be the way out of the error. In the same place as in the player.
    private var settingsButton: some View {
        SettingsButton(action: { showsSettings = true }, disabled: false)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

#Preview {
    // Use a mock ViewModel for preview
    SwipeableVideoView(viewModel: VideoPlayerViewModel(favoritesManager: FavoritesManager()))
}
