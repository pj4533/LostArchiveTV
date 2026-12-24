//
//  VideoLayersView.swift
//  LostArchiveTV
//
//  Created by Claude on 4/25/25.
//

import SwiftUI
import AVKit
import OSLog

struct VideoLayersView<Provider: VideoProvider & ObservableObject>: View {
    let geometry: GeometryProxy
    @ObservedObject var provider: Provider
    @ObservedObject var transitionManager: VideoTransitionManager
    @Binding var dragOffset: CGFloat
    
    // Optional binding for dismissal in modal presentations
    var isPresented: Binding<Bool>?
    var showBackButton: Bool
    
    var body: some View {
        ZStack {
            // Black background
            Color.black.ignoresSafeArea()
            
            // Previous video positioned above current video
            if let prevPlayer = transitionManager.prevPlayer, transitionManager.prevVideoReady {
                VideoPlayer(player: prevPlayer)
                .frame(width: geometry.size.width, height: geometry.size.height)
                // Position above current view, moves down as current view moves down
                .offset(y: -geometry.size.height + dragOffset)
            }
            
            // Next video positioned below current video
            if let nextPlayer = transitionManager.nextPlayer, transitionManager.nextVideoReady {
                VideoPlayer(player: nextPlayer)
                .frame(width: geometry.size.width, height: geometry.size.height)
                // Position below current view, moves up as current view moves up
                .offset(y: geometry.size.height + dragOffset)
            }
            
            // Back button for modal presentation
            if showBackButton, let isPresented = isPresented {
                VStack {
                    HStack {
                        Button(action: {
                            // Stop playback before dismissing
                            if let favViewModel = provider as? FavoritesViewModel {
                                Task {
                                    await favViewModel.pausePlayback()
                                    // Set isPresented to false first, then set player to nil after a short delay
                                    isPresented.wrappedValue = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                        favViewModel.player = nil
                                    }
                                }
                            } else {
                                isPresented.wrappedValue = false
                            }
                        }) {
                            Image(systemName: "chevron.left")
                                .font(.title2)
                                .foregroundColor(.white)
                                .padding(12)
                                .background(Circle().fill(Color.black.opacity(0.5)))
                        }
                        .padding(.top, 50)
                        .padding(.leading, 16)
                        .zIndex(100)
                        
                        Spacer()
                    }
                    Spacer()
                }
            }
            
            // Current video
            if let player = provider.player {
                // Show the current video when available
                ZStack {
                    if let favoritesViewModel = provider as? FavoritesViewModel {
                        FavoritesVideoLayerContent(
                            player: player,
                            viewModel: favoritesViewModel,
                            isPresented: isPresented
                        )
                        .offset(y: dragOffset)
                    } else if let searchViewModel = provider as? SearchViewModel {
                        SearchVideoLayerContent(
                            player: player,
                            viewModel: searchViewModel,
                            isPresented: isPresented
                        )
                        .offset(y: dragOffset)
                    }
                }
            }
        }
    }
}
