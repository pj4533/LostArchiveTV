import Testing
import Foundation
@testable import LATV

@MainActor
struct SearchFeedViewModelTests {
    private let storage: TestDefaults
    
    init() throws {
        storage = try TestDefaults()
    }
    
    private func makeViewModel(_ backend: SearchBackend) -> SearchFeedViewModel {
        SearchFeedViewModel(
            searchManager: backend.searchManager,
            // These tests are about the list, so no video ever loads
            searchViewModel: SearchViewModel(
                favoritesManager: FavoritesManager(defaults: storage.defaults),
                connectivity: AsyncStream { $0.yield(NetworkConditions()) },
                resolve: { _ in throw PlaybackFailure.itemUnavailable }
            )
        )
    }
    
    /// Types and submits a query, then waits for its results.
    private func search(_ query: String, in viewModel: SearchFeedViewModel) async {
        viewModel.searchQuery = query
        await viewModel.search()
        #expect(await eventually {
            !viewModel.isLoading && (viewModel.items.first?.id == "\(query)-0" || viewModel.errorMessage != nil)
        })
    }
    
    private func ids(_ query: String, _ range: Range<Int>) -> [String] {
        range.map { "\(query)-\($0)" }
    }
    
    // MARK: - Which search the results belong to (#156)
    
    @Test(arguments: ["cats", ""])
    func loadingMore_continuesTheSubmittedSearch(typedSince: String) async throws {
        // Arrange
        let backend = try await SearchBackend(total: 30)
        let viewModel = makeViewModel(backend)
        await search("trains", in: viewModel)
        #expect(viewModel.items.map(\.id) == ids("trains", 0..<20))
        
        // Act
        viewModel.searchQuery = typedSince
        await viewModel.loadMoreItems()
        
        // Assert
        #expect(viewModel.items.map(\.id) == ids("trains", 0..<30))
        #expect(viewModel.searchViewModel.searchResults.map(\.identifier.identifier) == ids("trains", 0..<30))
        #expect(!viewModel.hasMoreItems)
    }
    
    @Test
    func slowPageOfAnOlderSearch_isNotAddedToTheNewOne() async throws {
        // Arrange - the second page of "trains" is on its way
        let gate = ResponseGate()
        let backend = try await SearchBackend { query in
            if query.subject == "trains" && !query.isFirstPage { await gate.wait() }
            return nil
        }
        let viewModel = makeViewModel(backend)
        await search("trains", in: viewModel)
        let slowPage = Task { await viewModel.loadMoreItems() }
        #expect(await eventually { viewModel.isLoading })
        
        // Act
        viewModel.searchQuery = "cats"
        await viewModel.search()
        #expect(await eventually { viewModel.items.first?.id == "cats-0" })
        await gate.open()
        await slowPage.value
        
        // Assert - and the next page of "cats" is the second one, not the third
        #expect(viewModel.items.map(\.id) == ids("cats", 0..<20))
        await viewModel.loadMoreItems()
        #expect(viewModel.items.map(\.id) == ids("cats", 0..<40))
        #expect(viewModel.searchViewModel.searchResults.count == 40)
    }
    
    @Test
    func replacedSearch_doesNotStopTheSpinnerOfTheNewOne() async throws {
        // Arrange
        let gate = ResponseGate()
        let backend = try await SearchBackend { _ in
            await gate.wait()
            return nil
        }
        let viewModel = makeViewModel(backend)
        viewModel.searchQuery = "trains"
        let first = Task { await viewModel.search() }
        #expect(await eventually { viewModel.isLoading })
        
        // Act
        viewModel.searchQuery = "cats"
        let second = Task { await viewModel.search() }
        try await Task.sleep(for: .milliseconds(300)) // time for the first one to notice
        
        // Assert
        #expect(viewModel.isLoading)
        #expect(viewModel.items.isEmpty)
        await gate.open()
        #expect(await eventually { viewModel.items.map(\.id) == ids("cats", 0..<20) })
        #expect(!viewModel.isLoading)
        await first.value
        await second.value
    }
    
    @Test(arguments: ["", "  "])
    func submittingAnEmptySearch_cancelsTheRunningOne(empty: String) async throws {
        // Arrange
        let gate = ResponseGate()
        let backend = try await SearchBackend { _ in
            await gate.wait()
            return nil
        }
        let viewModel = makeViewModel(backend)
        viewModel.searchQuery = "trains"
        let running = Task { await viewModel.search() }
        #expect(await eventually { viewModel.isLoading })
        
        // Act
        viewModel.searchQuery = empty
        await viewModel.search()
        
        // Assert
        #expect(!viewModel.isLoading)
        await gate.open()
        await running.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(viewModel.items.isEmpty)
        #expect(viewModel.errorMessage == nil)
    }
    
    /// The place in the old results says nothing about the new ones.
    @Test
    func newResults_playFromTheTappedOne() async throws {
        let backend = try await SearchBackend(total: 5)
        let viewModel = makeViewModel(backend)
        await search("trains", in: viewModel)
        viewModel.selectItem(try #require(viewModel.items.last))
        #expect(viewModel.searchViewModel.currentIdentifier == "trains-4")
        viewModel.searchViewModel.close()
        
        await search("cats", in: viewModel)
        viewModel.selectItem(try #require(viewModel.items.first))
        
        #expect(viewModel.searchViewModel.currentIdentifier == "cats-0")
        #expect(viewModel.searchViewModel.feedQueue.next?.identifier == "cats-1")
        #expect(viewModel.searchViewModel.feedQueue.previous == nil)
        viewModel.searchViewModel.close()
    }
    
    // MARK: - Errors (#156)
    
    @Test
    func failedPage_keepsTheResultsAndCanBeRetried() async throws {
        // Arrange - only the first request for the second page fails
        let failures = RequestCounter()
        let backend = try await SearchBackend { query in
            guard !query.isFirstPage, await failures.next() == 1 else { return nil }
            return .json(["error": "internal detail"], status: 503)
        }
        let viewModel = makeViewModel(backend)
        await search("trains", in: viewModel)
        
        // Act & Assert
        await viewModel.loadMoreItems()
        #expect(viewModel.items.map(\.id) == ids("trains", 0..<20))
        #expect(viewModel.errorMessage != nil)
        #expect(viewModel.hasMoreItems)
        
        await viewModel.loadMoreItems()
        #expect(viewModel.items.map(\.id) == ids("trains", 0..<40))
        #expect(viewModel.errorMessage == nil)
    }
    
    @Test(arguments: [400, 500])
    func serverErrors_areShownWithoutTheirRawContents(status: Int) async throws {
        let backend = try await SearchBackend { _ in .json(["error": "internal detail"], status: status) }
        let viewModel = makeViewModel(backend)
        
        await search("trains", in: viewModel)
        
        let message = try #require(viewModel.errorMessage)
        #expect(!message.contains("internal detail"))
        #expect(!message.contains("{"))
    }
    
    /// Requests used to wait up to two minutes for a connection.
    @Test
    func withoutAConnection_searchFailsQuickly() async throws {
        // Arrange - nothing listens on this port
        let closed = try #require(URL(string: "http://127.0.0.1:9"))
        let manager = SearchManager(
            openAIService: OpenAIService(apiKey: "test", baseURL: closed),
            pineconeService: PineconeService(apiKey: "test", host: closed.absoluteString)
        )
        
        for context in [SearchQueryContext(query: "trains"), SearchQueryContext(similarToIdentifier: "a")] {
            // Act
            let request = Task { try await manager.search(queryContext: context) }
            let timeout = Task {
                try await Task.sleep(for: .seconds(8))
                request.cancel()
            }
            let result = await request.result
            timeout.cancel()
            
            // Assert
            guard case .failure(let error) = result, case .connectionError? = error as? NetworkError else {
                Issue.record("Expected a connection error, got \(result)")
                continue
            }
        }
    }
    
    // MARK: - Year filter (#171)
    
    @Test
    func changingTheFilter_repeatsTheSubmittedSearch() async throws {
        // Arrange
        let backend = try await SearchBackend()
        let viewModel = makeViewModel(backend)
        await search("trains", in: viewModel)
        viewModel.searchQuery = "not submitted"
        
        /// A search starts in the background when the filter changes
        func finished(queries count: Int) async -> Bool {
            for _ in 0..<150 {
                if await backend.queries.count == count, !viewModel.isLoading { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        
        // Act - apply, open and close without a change, clear
        viewModel.searchFilter = SearchFilter(startYear: 1950, endYear: 1959)
        #expect(await finished(queries: 2))
        viewModel.searchFilter = SearchFilter(startYear: 1950, endYear: 1959)
        #expect(!viewModel.isLoading)
        await viewModel.loadMoreItems()
        viewModel.searchFilter = SearchFilter()
        #expect(await finished(queries: 4))
        
        // Assert
        let queries = await backend.queries
        #expect(queries.map(\.subject) == ["trains", "trains", "trains", "trains"])
        #expect(queries.map { $0.filter?.contains("1950") == true } == [false, true, true, false])
        #expect(viewModel.items.map(\.id) == ids("trains", 0..<20))
    }
    
    @Test
    func changingTheFilterBeforeAnySearch_doesNotSearch() async throws {
        let backend = try await SearchBackend()
        let viewModel = makeViewModel(backend)
        viewModel.searchQuery = "trains"
        
        viewModel.searchFilter = SearchFilter(startYear: 1950, endYear: 1959)
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(await backend.paths.isEmpty)
        #expect(!viewModel.isLoading)
    }
}

actor RequestCounter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}
