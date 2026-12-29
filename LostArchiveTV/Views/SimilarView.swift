import SwiftUI

/// Where the user is among the Similar screens. Each one can lead to another, also for the same video.
struct SimilarRoute: Hashable {
    let id = UUID()
    let identifier: String
}

struct SimilarView: View {
    @StateObject private var viewModel: SearchFeedViewModel

    init(referenceIdentifier: String, favoritesManager: FavoritesManager) {
        // Its own list and player: sharing them with the Search tab replaced the results there
        _viewModel = StateObject(wrappedValue: Self.makeViewModel(referenceIdentifier, favoritesManager))
    }

    static func makeViewModel(_ referenceIdentifier: String, _ favoritesManager: FavoritesManager) -> SearchFeedViewModel {
        let viewModel = SearchFeedViewModel(
            searchManager: SearchManager(),
            searchViewModel: SearchViewModel(favoritesManager: favoritesManager, feedName: "SimilarViewModel"))
        viewModel.setAsSimilarSearch(forIdentifier: referenceIdentifier)
        return viewModel
    }

    var body: some View {
        VStack {
            // Use the SearchFeedView-style layout but without the search bar
            BaseFeedView(
                viewModel: viewModel,
                emptyStateView: AnyView(emptyStateView),
                hasAnimation: true
            )
            .navigationTitle("Similar Videos")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                // Also called on the way back from another screen
                guard viewModel.items.isEmpty else { return }
                Task { await viewModel.search() }
            }
            .listPlayer(isPresented: $viewModel.showingPlayer, viewModel: viewModel.searchViewModel)
        }
        // The Similar button in this player leads to another screen, which would open behind it
        .onReceive(NotificationCenter.default.publisher(for: .showSimilarVideos)) { _ in viewModel.showingPlayer = false }
    }

    private var emptyStateView: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 64))
                .foregroundColor(.gray)
            
            Text("No similar videos found")
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            
            Spacer()
        }
        .padding()
    }
}
