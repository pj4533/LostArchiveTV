//
//  HomeTab.swift
//  LostArchiveTV
//

import SwiftUI

/// The home feed, under the loading screen until the first video is there.
struct HomeTab: View {
    @ObservedObject var viewModel: VideoPlayerViewModel
    /// Another tab or screen is in front.
    var isCovered = false
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?

    var body: some View {
        ZStack {
            // Black background
            Color.black.ignoresSafeArea()

            // Under the loading screen from the start: a player prepares its first picture only while it is in a view
            SwipeableVideoView(viewModel: viewModel)
                .allowsHitTesting(!isStarting)
                .accessibilityHidden(isStarting)

            if isStarting {
                Color.black.ignoresSafeArea()
                LoadingView()
            }
        }
        .hidesTabBarWithPlayerUI()
        .onChange(of: isCovered) { _, isCovered in ui?.set(.screen, isCovered) }
    }

    /// No video has been on screen yet.
    private var isStarting: Bool { viewModel.isInitializing && viewModel.errorMessage == nil }
}
