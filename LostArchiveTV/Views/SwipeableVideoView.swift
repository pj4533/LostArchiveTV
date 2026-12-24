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
    
    var body: some View {
        ZStack {
            // Black background
            Color.black.ignoresSafeArea()
            
            if let error = viewModel.errorMessage {
                // Show error screen when there's an error
                ErrorView(error: error) {
                    viewModel.retry()
                }
            } else {
                // Use the shared swipeable player component
                SwipeablePlayerView(viewModel: viewModel)
            }
        }
    }
}

#Preview {
    // Use a mock ViewModel for preview
    SwipeableVideoView(viewModel: VideoPlayerViewModel(favoritesManager: FavoritesManager()))
}
