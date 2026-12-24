import Foundation
import SwiftUI
import OSLog

@MainActor
class SearchFeedViewModel: BaseFeedViewModel<SearchFeedItem> {
    private let searchManager: SearchManager
    
    // References to the existing search components
    @ObservedObject var searchViewModel: SearchViewModel
    /// The text in the search field, which may not have been submitted yet
    @Published var searchQuery = ""
    /// Changing the filter repeats the submitted search with it
    @Published var searchFilter = SearchFilter() {
        didSet { filterDidChange(from: oldValue) }
    }
    @Published var showingPlayer = false
    
    /// The search that the results belong to. Paging continues this one, whatever has been typed since.
    private var submittedSearch: SearchQueryContext?
    /// Counts submitted searches. Whatever arrives for an older one is dropped.
    private var generation = 0
    
    // Task management
    private var searchTask: Task<Void, Never>?
    private var fileCountTask: Task<Void, Never>?
    
    /// The source video, if this is a similar search
    private var similarIdentifier: String?
    
    init(searchManager: SearchManager, searchViewModel: SearchViewModel) {
        self.searchManager = searchManager
        self.searchViewModel = searchViewModel
        super.init()
        
        // Set up bidirectional reference for pagination support
        searchViewModel.linkedFeedViewModel = self
    }
    
    // Method to indicate this is a similar search
    func setAsSimilarSearch(forIdentifier identifier: String) {
        similarIdentifier = identifier
        submittedSearch = SearchQueryContext(similarToIdentifier: identifier)
        searchQuery = "Similar videos" // Just for UI display
    }
    
    // MARK: - Searching
    
    /// Submits what is in the search field.
    func search() async {
        if let similarIdentifier {
            await submit(SearchQueryContext(similarToIdentifier: similarIdentifier))
            return
        }
        
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        await submit(query.isEmpty ? nil : SearchQueryContext(query: query, filter: activeFilter(searchFilter)))
    }
    
    /// Starts a search in place of the current one, or clears the results if there is nothing to search for.
    private func submit(_ context: SearchQueryContext?) async {
        searchTask?.cancel()
        generation += 1
        let generation = generation
        
        // Keep the results on screen only while the same search is refreshed
        if context != submittedSearch || context == nil {
            show([], page: 0)
            hasMoreItems = false
        }
        submittedSearch = context
        errorMessage = nil
        isLoading = context != nil
        
        guard let context else { return }
        let task = Task { await loadPage(0, of: context, generation: generation) }
        searchTask = task
        await task.value
    }
    
    private func filterDidChange(from oldFilter: SearchFilter) {
        guard activeFilter(searchFilter) != activeFilter(oldFilter), let query = submittedSearch?.query else { return }
        let context = SearchQueryContext(query: query, filter: activeFilter(searchFilter))
        Task { await submit(context) }
    }
    
    private func activeFilter(_ filter: SearchFilter) -> SearchFilter? {
        filter.isActive ? filter : nil
    }
    
    override func loadMoreItems(reset: Bool = false) async {
        // If we're doing a new search, use the search method instead
        if reset {
            await search()
            return
        }
        
        guard !isLoading, hasMoreItems, let submittedSearch else { return }
        
        isLoading = true
        errorMessage = nil
        await loadPage(currentPage, of: submittedSearch, generation: generation)
    }
    
    /// Repeats the submitted search. Its results stay on screen until the new ones arrive.
    override func refreshItems() async {
        if let submittedSearch {
            await submit(submittedSearch)
        } else {
            await search()
        }
    }
    
    /// Loads one page. The first one replaces the results, the others are added to them.
    private func loadPage(_ page: Int, of context: SearchQueryContext, generation: Int) async {
        Logger.caching.info("Loading page \(page): isSimilar=\(context.isSimilarSearch), query=\(context.query ?? "None")")
        
        do {
            let results = try await searchManager.search(queryContext: context, page: page, pageSize: pageSize)
            guard generation == self.generation else { return }
            
            show(results, page: page)
            hasMoreItems = results.count == pageSize // If we got a full page, there might be more
            prefetchFileCounts(for: page == 0 ? Array(results.prefix(10)) : results)
        } catch {
            guard generation == self.generation else { return }
            
            Logger.network.error("Loading page \(page) failed: \(error.localizedDescription)")
            errorMessage = page == 0
                ? "Search failed: \(error.localizedDescription)"
                : "Failed to load more results: \(error.localizedDescription)"
        }
        isLoading = false
    }
    
    /// Updates the list, and the results that the player swipes through
    private func show(_ results: [SearchResult], page: Int) {
        let newItems = results.map { SearchFeedItem(searchResult: $0, searchViewModel: searchViewModel) }
        if page == 0 {
            items = newItems
            searchViewModel.searchResults = results
            searchViewModel.currentIndex = 0
        } else {
            items.append(contentsOf: newItems)
            searchViewModel.searchResults.append(contentsOf: results)
        }
        currentPage = page + 1
    }
    
    /// Fetches file counts ahead of time, so that opening a result is faster
    private func prefetchFileCounts(for results: [SearchResult]) {
        guard !AppRuntime.isRunningTests else { return }
        
        fileCountTask?.cancel()
        fileCountTask = Task(priority: .background) { [searchViewModel] in
            for result in results where !Task.isCancelled {
                let _ = await searchViewModel.fetchFileCount(for: result.identifier.identifier)
                // Small delay to avoid overwhelming the server
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    
    // MARK: - Playing
    
    override func selectItem(_ item: SearchFeedItem) {
        // Find the index of the selected item in the search results
        if let index = searchViewModel.searchResults.firstIndex(where: { $0.identifier.identifier == item.id }) {
            // Ensure the transition manager is ready for preloading
            if searchViewModel.transitionManager == nil {
                searchViewModel.transitionManager = VideoTransitionManager()
            }
            
            // Play the video using the existing search view model
            searchViewModel.playVideoAt(index: index)
            
            // Show the player
            self.showingPlayer = true
        }
    }
}