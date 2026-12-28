import SwiftUI

struct FavoritesFeedView: View {
    @ObservedObject var viewModel: FavoritesFeedViewModel
    
    init(viewModel: FavoritesFeedViewModel) {
        self.viewModel = viewModel
    }
    
    var body: some View {
        NavigationView {
            BaseFeedView(
                viewModel: viewModel,
                emptyStateView: AnyView(emptyStateView)
            )
            .navigationTitle("Favorites")
            .navigationBarTitleDisplayMode(.large)
            .listPlayer(isPresented: $viewModel.showPlayer, viewModel: viewModel.favoritesViewModel)
        }
        // On an iPad, it would otherwise be a narrow list beside an empty screen
        .navigationViewStyle(.stack)
        .onAppear {
            Task {
                await viewModel.loadInitialItems()
            }
        }
    }
    
    private var emptyStateView: some View {
        VStack(spacing: 24) {
            Image(systemName: "heart.slash")
                .font(.system(size: 64))
                .foregroundColor(.gray)
            
            Text("No Favorites Yet")
                .font(.title)
                .fontWeight(.bold)
                .foregroundColor(.white)
            
            Text("Add videos to your favorites from the Home tab by tapping the heart icon")
                .font(.body)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }
}