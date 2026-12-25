//
//  FavoritesViewModel.swift
//  LostArchiveTV
//
//  Created by Claude on 4/24/25.
//

import Combine
import Foundation

/// Plays the stored favorites, each with the file and start position it was saved with.
@MainActor
class FavoritesViewModel: ListFeedViewModel {
    init(favoritesManager: FavoritesManager, configuration: PlaybackQueue.Configuration = .init(),
         connectivity: AsyncStream<NetworkConditions>? = nil, resolve: PlaybackQueue.Resolver? = nil) {
        super.init(feedName: "FavoritesViewModel",
                   source: ListFeedSource(items: {
                       favoritesManager.favorites.map { ArchiveIdentifier(identifier: $0.identifier, collection: $0.collection) }
                   }),
                   favoritesManager: favoritesManager, configuration: configuration, connectivity: connectivity,
                   resolve: resolve ?? Self.resolver(favoritesManager))
        favoritesManager.$favorites
            .dropFirst()
            // The publisher speaks before the list has changed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // The same item can come back with another start position
                self?.rows.clear()
                self?.rows.refresh()
                self?.source.itemsDidChange()
            }
            .store(in: &feedSubscriptions)
    }

    private static func resolver(_ favoritesManager: FavoritesManager) -> PlaybackQueue.Resolver {
        let resolver = VideoResolver(archiveService: ArchiveService())
        return { descriptor in
            let id = descriptor.identifier.identifier
            let favorite = await MainActor.run { favoritesManager.favorites.first { $0.identifier == id } }
            // Taken off the list while it was loading
            guard let favorite else { return try await resolver.resolve(descriptor) }
            return try await resolver.resolve(favorite: favorite, isRetry: descriptor.isRetry)
        }
    }

    override func text(for slot: QueueSlot, video: CachedVideo?) -> (title: String?, description: String?) {
        let video = video ?? favoritesManager.favorites.first { $0.identifier == slot.identifier }
        return (video?.title, video?.description)
    }

    /// Taking the current video off the list moves on to the one after it, or to the one before at the end of the
    /// list. The last favorite stays on screen, where it can be added again.
    override func toggleFavorite() {
        let slot = feedQueue.current
        super.toggleFavorite()
        guard let slot, !isFavorite(slot) else { return source.itemsDidChange() }
        let wasLast = slot.descriptor.position.map { $0.index >= favoritesManager.favorites.count } ?? false
        source.itemsDidChange()
        if wasLast, feedQueue.canGoBack { feedQueue.goBack() } else { feedQueue.advance() }
    }
}
