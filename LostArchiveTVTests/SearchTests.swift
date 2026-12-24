import Testing
import Foundation
@testable import LATV

struct SearchTests {
    
    // MARK: - Paging
    
    private func ids(page: Int, pageSize: Int, total: Int) -> [String] {
        let results = (0..<total).map {
            SearchResult(identifier: ArchiveIdentifier(identifier: "\($0)", collection: "c"), score: 1, metadata: [:])
        }
        return SearchManager.page(page, of: results, pageSize: pageSize).map(\.identifier.identifier)
    }
    
    @Test
    func page_returnsTheRequestedSlice() {
        #expect(ids(page: 0, pageSize: 3, total: 8) == ["0", "1", "2"])
        #expect(ids(page: 1, pageSize: 3, total: 8) == ["3", "4", "5"])
        #expect(ids(page: 2, pageSize: 3, total: 8) == ["6", "7"])
    }
    
    @Test
    func page_beyondTheResultsIsEmpty() {
        #expect(ids(page: 1, pageSize: 3, total: 3).isEmpty)
        #expect(ids(page: 5, pageSize: 3, total: 3).isEmpty)
        #expect(ids(page: 0, pageSize: 3, total: 0).isEmpty)
    }
    
    /// The services throw if they are asked to embed an empty query without a key.
    @Test
    func emptyQuery_returnsNothing() async throws {
        let results = try await SearchManager().search(query: "")
        
        #expect(results.isEmpty)
    }
    
    // MARK: - Filter
    
    @Test(arguments: [
        (1950, 1960, ["$gte": 1950, "$lte": 1960]),
        (1950, nil, ["$gte": 1950]),
        (nil, 1960, ["$lte": 1960])
    ] as [(Int?, Int?, [String: Int])])
    func yearFilter_becomesPineconeFilter(start: Int?, end: Int?, expected: [String: Int]) throws {
        let filter = try #require(SearchFilter(startYear: start, endYear: end).toPineconeFilter())
        
        #expect(filter as NSDictionary == ["$and": [["year": expected]]] as NSDictionary)
    }
    
    @Test
    func emptyFilter_isNotSent() {
        #expect(SearchFilter().toPineconeFilter() == nil)
    }
    
    /// More than a fifth of the index has no year (#171).
    @Test
    func yearFilter_canIncludeVideosWithoutAYear() throws {
        let filter = SearchFilter(startYear: 1950, endYear: 1960, includesUndated: true)
        
        #expect(filter.toPineconeFilter() as NSDictionary? == [
            "$and": [["$or": [["year": ["$gte": 1950, "$lte": 1960]], ["year": ["$exists": false]]]]]
        ] as NSDictionary)
        #expect(SearchFilter(includesUndated: true).toPineconeFilter() == nil)
    }
    
    @Test(arguments: [
        (nil, nil, nil), (1950, nil, "From 1950"), (nil, 1960, "Up to 1960"),
        (1950, 1960, "1950 to 1960"), (1955, 1955, "1955")
    ] as [(Int?, Int?, String?)])
    func activeFilter_isDescribed(start: Int?, end: Int?, expected: String?) {
        let filter = SearchFilter(startYear: start, endYear: end)
        
        #expect(filter.yearsDescription == expected)
        #expect(filter.isActive == (expected != nil))
    }
    
    // MARK: - Excluded collections (#169)
    
    /// The names marked as excluded in the database, as they appear in a request
    private func excludedNames() throws -> String {
        let names = try DatabaseService.shared.loadCollections().filter(\.excluded).map(\.name).sorted()
        try #require(names.contains("adultvhs"))
        return names.map { "\"\($0)\"" }.joined(separator: ",")
    }
    
    @Test
    func everySearch_leavesOutExcludedCollections() async throws {
        // Arrange
        let backend = try await SearchBackend()
        let years = SearchFilter(startYear: 1950, endYear: 1959)
        
        // Act
        _ = try await backend.searchManager.search(queryContext: SearchQueryContext(query: "trains"))
        _ = try await backend.searchManager.search(queryContext: SearchQueryContext(query: "trains", filter: years))
        _ = try await backend.searchManager.search(queryContext: SearchQueryContext(similarToIdentifier: "a"), page: 1)
        
        // Assert
        let collections = #"{"collection":{"$nin":[\#(try excludedNames())]}}"#
        #expect(await backend.queries.map(\.filter) == [
            #"{"$and":[\#(collections)]}"#,
            #"{"$and":[\#(collections),{"year":{"$gte":1950,"$lte":1959}}]}"#,
            #"{"$and":[\#(collections)]}"#
        ])
    }
    
    // MARK: - Similar (#170)
    
    /// The source is usually first, but not when other videos have the same description.
    @Test(arguments: [0, 1, 19, 20, 21, 45])
    func similar_neverListsTheSourceAndHasNoGaps(rank: Int) async throws {
        // Arrange
        let others = (0..<45).map { "other-\($0)" }
        var ranked = others
        ranked.insert("source", at: rank)
        let backend = try await SearchBackend(results: ranked)
        let context = SearchQueryContext(similarToIdentifier: "source")
        
        // Act
        var pages: [[String]] = []
        for page in 0..<4 {
            pages.append(try await backend.searchManager.search(queryContext: context, page: page).map(\.identifier.identifier))
        }
        
        // Assert
        #expect(pages.flatMap { $0 } == others)
        #expect(pages.map(\.count) == [20, 20, 5, 0])
        #expect(await backend.paths == ["/query", "/query", "/query", "/query"]) // one request per page
    }
    
    @Test
    func similarToAVideoThatIsNotIndexed_isEmpty() async throws {
        let backend = try await SearchBackend(total: 0)
        
        let results = try await backend.searchManager.search(queryContext: SearchQueryContext(similarToIdentifier: "missing"))
        
        #expect(results.isEmpty)
        #expect(await backend.queries.map(\.subject) == ["missing"])
    }
    
    // MARK: - Decoding
    
    @Test
    func pineconeMatch_decodesMixedMetadata() throws {
        let json = #"""
        {"matches":[
          {"id":"a","score":0.5,"metadata":{"title":"T","year":1955,"subject":["x","y"],"odd":{"n":1}}},
          {"id":"b","score":0.25}
        ]}
        """#
        
        let matches = try JSONDecoder().decode(PineconeResponse.self, from: Data(json.utf8)).matches
        
        #expect(matches.map(\.id) == ["a", "b"])
        #expect(matches.map(\.score) == [0.5, 0.25])
        #expect(matches.first?.metadata?["title"] as? String == "T")
        #expect(matches.first?.metadata?["year"] as? Int == 1955)
        #expect(matches.first?.metadata?["subject"] as? [String] == ["x", "y"])
        #expect(matches.first?.metadata?["odd"] == nil)
        #expect(matches.last?.metadata == nil)
    }
    
    @Test
    func searchResult_readsItsMetadata() {
        let identifier = ArchiveIdentifier(identifier: "id", collection: "fallback")
        let full = SearchResult(identifier: identifier, score: 1, metadata: [
            "title": "T", "description": "D", "year": "1955", "collection": "one, two"
        ])
        let empty = SearchResult(identifier: identifier, score: 1, metadata: ["year": "unknown"])
        
        #expect(full.title == "T")
        #expect(full.description == "D")
        #expect(full.year == 1955)
        #expect(full.collections == ["one", "two"])
        #expect(empty.title == "id")
        #expect(empty.description == "")
        #expect(empty.year == nil)
        #expect(empty.collections == ["fallback"])
    }
}
