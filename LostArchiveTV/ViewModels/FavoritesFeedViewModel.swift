import Combine
import Foundation
import SwiftUI
import OSLog

@MainActor
class FavoritesFeedViewModel: BaseFeedViewModel<FavoritesFeedItem> {
    private let favoritesManager: FavoritesManager
    @Published var showPlayer = false
    @Published var selectedIndex: Int?
    
    let favoritesViewModel: FavoritesViewModel
    private var changes: AnyCancellable?
    
    /// Another device can add favorites at any time
    override var keepsPlace: Bool { true }
    
    init(favoritesManager: FavoritesManager, favoritesViewModel: FavoritesViewModel) {
        self.favoritesManager = favoritesManager
        self.favoritesViewModel = favoritesViewModel
        super.init()
        
        changes = favoritesManager.$favorites
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.favoritesDidChange() }
    }
    
    /// Hearts can change in every player. Shows as many entries as before, so that the list does not jump.
    private func favoritesDidChange() {
        guard currentPage > 0 else { return }
        let favorites = favoritesManager.favorites
        // What was on the list stays on it, also when many have come above it
        let last = items.last { item in favorites.contains { $0.identifier == item.cachedVideo.identifier } }
        let end = last.flatMap { last in favorites.firstIndex { $0.identifier == last.cachedVideo.identifier } } ?? 0
        currentPage = max(currentPage, end / pageSize + 1)
        items = favorites.prefix(currentPage * pageSize).map { FavoritesFeedItem(cachedVideo: $0) }
        hasMoreItems = favoritesManager.hasMoreFavorites(currentCount: items.count)
    }
    
    override func loadMoreItems(reset: Bool = false) async {
        if isLoading { return }
        isLoading = true
        
        // Get paginated favorites
        let favorites = favoritesManager.getFavorites(
            page: reset ? 0 : currentPage,
            pageSize: pageSize
        )
        
        // Convert to feed items
        let newItems = favorites.map { FavoritesFeedItem(cachedVideo: $0) }
        
        // Update the items array
        if reset {
            items = newItems
            currentPage = 1 // Set to 1 since we've loaded the first page
        } else {
            items.append(contentsOf: newItems)
            currentPage += 1
        }
        
        // Update hasMoreItems flag
        hasMoreItems = favoritesManager.hasMoreFavorites(currentCount: items.count)
        isLoading = false
        
        Logger.metadata.debug("Loaded page \(self.currentPage-1) of favorites with \(newItems.count) items. Has more: \(self.hasMoreItems)")
    }
    
    override func itemAppeared(_ item: FavoritesFeedItem) {
        favoritesViewModel.rows.rowAppeared(Self.identifier(item))
    }
    
    override func itemDisappeared(_ item: FavoritesFeedItem) {
        favoritesViewModel.rows.rowDisappeared(Self.identifier(item))
    }
    
    private static func identifier(_ item: FavoritesFeedItem) -> ArchiveIdentifier {
        ArchiveIdentifier(identifier: item.cachedVideo.identifier, collection: item.cachedVideo.collection)
    }
    
    override func selectItem(_ item: FavoritesFeedItem) {
        // Find the index of the selected item in the favorites list
        if let index = favoritesManager.favorites.firstIndex(where: { $0.id == item.id }) {
            selectedIndex = index
            
            favoritesViewModel.play(at: index)
            showPlayer = true
        }
    }
}
