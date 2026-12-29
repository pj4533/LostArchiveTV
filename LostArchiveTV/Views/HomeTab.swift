//
//  HomeTab.swift
//  LostArchiveTV
//

import SwiftUI

/// The home feed. Until the first video is there, `ContentView` shows the loading animation on top of it.
struct HomeTab: View {
    @ObservedObject var viewModel: VideoPlayerViewModel
    /// Another tab or screen is in front.
    var isCovered = false
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?

    var body: some View {
        ZStack {
            // Black background
            Color.black.ignoresSafeArea()

            // From the start: a player prepares its first picture only while it is in a view
            SwipeableVideoView(viewModel: viewModel)
        }
        .hidesTabBarWithPlayerUI()
        .onChange(of: isCovered) { _, isCovered in ui?.set(.screen, isCovered) }
    }
}
