//
//  ContentView.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import SwiftUI
import AVKit

struct ContentView: View {
    @StateObject private var favoritesManager = FavoritesManager()
    @StateObject private var videoPlayerViewModel: VideoPlayerViewModel
    
    // New feed view models
    @StateObject private var favoritesFeedViewModel: FavoritesFeedViewModel
    @StateObject private var searchFeedViewModel: SearchFeedViewModel
    
    // Track the currently selected tab
    @State private var selectedTab = 0
    @Environment(\.scenePhase) private var scenePhase
    
    init() {
        // Create the view model with the same favorites manager that will be used throughout the app
        let favManager = FavoritesManager()
        self._favoritesManager = StateObject(wrappedValue: favManager)
        
        self._videoPlayerViewModel = StateObject(wrappedValue: VideoPlayerViewModel(
            favoritesManager: favManager
        ))
        
        // Create feed view models, each with its own player
        self._favoritesFeedViewModel = StateObject(wrappedValue: FavoritesFeedViewModel(
            favoritesManager: favManager,
            favoritesViewModel: FavoritesViewModel(favoritesManager: favManager)
        ))
        
        self._searchFeedViewModel = StateObject(wrappedValue: SearchFeedViewModel(
            searchManager: SearchManager(),
            searchViewModel: SearchViewModel(favoritesManager: favManager)
        ))
    }
    
    /// The Similar screens on top of the tabs.
    @State private var similarScreens: [SimilarRoute] = []
    
    private var isAnotherPlayerOpen: Bool {
        searchFeedViewModel.showingPlayer || favoritesFeedViewModel.showPlayer || !similarScreens.isEmpty
    }

    var body: some View {
        AppContainer {
            NavigationStack(path: $similarScreens) {
                TabView(selection: $selectedTab) {
                    // Home Tab
                    homeTab
                        .tabItem {
                            Label("Home", systemImage: "house.fill")
                        }
                        .tag(0)

                    // Search Tab
                    SearchFeedView(viewModel: searchFeedViewModel)
                        .tabItem {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .tag(1)

                    // Favorites Tab
                    FavoritesFeedView(viewModel: favoritesFeedViewModel)
                        .tabItem {
                            Label("Favorites", systemImage: "heart.fill")
                        }
                        .tag(2)
                }
                .accentColor(.white)
                .preferredColorScheme(.dark)
                // Behind another tab or screen, the home feed neither plays nor uses the connection
                .onChange(of: selectedTab != 0 || !similarScreens.isEmpty) { _, isHidden in
                    videoPlayerViewModel.setHidden(isHidden)
                }
                .onChange(of: isAnotherPlayerOpen) { _, isOpen in
                    if isOpen { videoPlayerViewModel.makeRoom() } else { videoPlayerViewModel.takeRoomBack() }
                }
                .onChange(of: scenePhase) { _, phase in
                    videoPlayerViewModel.scenePhaseDidChange(phase)
                }
                .navigationDestination(for: SimilarRoute.self) { route in
                    SimilarView(referenceIdentifier: route.identifier, favoritesManager: favoritesManager)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSimilarVideos)) { notification in
            if let identifier = notification.userInfo?["identifier"] as? String {
                // The new screen would open behind a player
                searchFeedViewModel.showingPlayer = false
                favoritesFeedViewModel.showPlayer = false
                similarScreens.append(SimilarRoute(identifier: identifier))
            }
        }
    }
    
    private var homeTab: some View {
        ZStack {
            // Black background
            Color.black.ignoresSafeArea()
            
            // Under the loading screen from the start: a player prepares its first picture only while it is in a view
            SwipeableVideoView(viewModel: videoPlayerViewModel)
                .allowsHitTesting(!isStarting)
                .accessibilityHidden(isStarting)

            if isStarting {
                Color.black.ignoresSafeArea()
                LoadingView()
            }
        }
    }

    /// No video has been on screen yet.
    private var isStarting: Bool { videoPlayerViewModel.isInitializing && videoPlayerViewModel.errorMessage == nil }
}

#Preview {
    ContentView()
}
