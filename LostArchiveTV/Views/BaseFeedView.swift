import SwiftUI

struct BaseFeedView<Item: FeedItem, ViewModel: BaseFeedViewModel<Item>>: View {
    @ObservedObject var viewModel: ViewModel
    
    var emptyStateView: AnyView
    @State private var places = RowPlaces<Item.ID>()
    
    init(viewModel: ViewModel, emptyStateView: AnyView) {
        self.viewModel = viewModel
        self.emptyStateView = emptyStateView
    }
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            if viewModel.isLoading && viewModel.items.isEmpty {
                loadingView
            } else if let error = viewModel.errorMessage, viewModel.items.isEmpty {
                errorView(message: error)
            } else if viewModel.items.isEmpty {
                emptyStateView
            } else {
                feedListView
            }
        }
    }
    
    private var loadingView: some View {
        VStack {
            Spacer()
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.5)
            Text("Loading...")
                .foregroundColor(.white)
                .padding()
            Spacer()
        }
    }
    
    private func errorView(message: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 50))
                .foregroundColor(.yellow)
            Text(message)
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            Button("Try Again") {
                Task {
                    await viewModel.refreshItems()
                }
            }
            .padding()
            .background(Color.gray.opacity(0.2))
            .cornerRadius(8)
            Spacer()
        }
        .padding()
    }
    
    private var feedListView: some View {
        List {
            ForEach(viewModel.items) { item in
                FeedItemCell(item: item)
                    // The empty space beside the text opens the video as well
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.selectItem(item)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { viewModel.selectItem(item) }
                    .onAppear { viewModel.itemAppeared(item) }
                    .onDisappear { viewModel.itemDisappeared(item) }
                    .placed(item.id, in: places)
                    .listRowBackground(Color.black)
            }
            
            if let error = viewModel.errorMessage {
                // Keep what was loaded. This row replaces the spinner below, which would try again at once.
                retryRow(message: error)
            } else if viewModel.hasMoreItems {
                HStack {
                    Spacer()
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    Spacer()
                }
                .listRowBackground(Color.black)
                .onAppear {
                    Task {
                        await viewModel.loadMoreItems()
                    }
                }
            }
        }
        .listStyle(.plain)
        .keepsPlaces(of: viewModel.items.map(\.id), in: places, isOn: viewModel.keepsPlace)
        .refreshable {
            await viewModel.refreshItems()
        }
    }
    
    private func retryRow(message: String) -> some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Try Again") {
                Task {
                    if viewModel.hasMoreItems {
                        await viewModel.loadMoreItems()
                    } else {
                        await viewModel.refreshItems()
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundColor(.white)
            .padding()
            .background(Color.gray.opacity(0.2))
            .cornerRadius(8)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.black)
    }
}
