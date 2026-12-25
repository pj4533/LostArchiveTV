import Combine
import Foundation

/// Plays the results of one search. The Search tab and every Similar screen have their own, so that no list can
/// replace another.
@MainActor
class SearchViewModel: ListFeedViewModel {
    /// What the queue plays from.
    @MainActor
    private final class ResultList {
        var results: [SearchResult] = []
        /// Loads further pages of the same search.
        weak var feed: SearchFeedViewModel?

        func result(for identifier: String) -> SearchResult? { results.first { $0.identifier.identifier == identifier } }
    }

    private let list: ResultList
    let archiveService: ArchiveService

    @Published var searchResults: [SearchResult] = [] {
        didSet {
            list.results = searchResults
            source.itemsDidChange()
        }
    }

    weak var linkedFeedViewModel: SearchFeedViewModel? {
        didSet { list.feed = linkedFeedViewModel }
    }

    // File count cache to avoid repeated API calls
    // Using dual approach: nonisolated storage for synchronous reads + Published for UI updates
    internal nonisolated(unsafe) var _fileCountCache: [String: Int] = [:]
    @Published var fileCountCacheVersion: Int = 0

    init(favoritesManager: FavoritesManager, feedName: String = "SearchViewModel",
         configuration: PlaybackQueue.Configuration = .init(), connectivity: AsyncStream<NetworkConditions>? = nil,
         resolve: PlaybackQueue.Resolver? = nil) {
        let list = ResultList()
        // The same service that counts the files of the results, so that their metadata is known when one is opened
        let archiveService = ArchiveService()
        let resolver = VideoResolver(archiveService: archiveService)
        let lookUp = resolve ?? { try await resolver.resolve($0) }
        self.list = list
        self.archiveService = archiveService
        super.init(feedName: feedName,
                   source: ListFeedSource(items: { list.results.map(\.identifier) },
                                          hasMore: { list.feed?.hasMoreItems ?? false },
                                          loadMore: { await list.feed?.loadMoreItems() }),
                   favoritesManager: favoritesManager, configuration: configuration, connectivity: connectivity,
                   resolve: { descriptor in
                       let resolved = try await lookUp(descriptor)
                       let result = await list.result(for: descriptor.identifier.identifier)
                       return resolved.described(title: result?.metadata["title"], description: result?.metadata["description"])
                   })
    }

    override func text(for slot: QueueSlot, video: CachedVideo?) -> (title: String?, description: String?) {
        if let video { return (video.title, video.description) }
        let result = list.result(for: slot.identifier)
        return (result?.title, result?.description)
    }
}
