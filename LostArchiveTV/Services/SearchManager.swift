import Foundation
import OSLog

class SearchManager {
    private let openAIService: OpenAIService
    private let pineconeService: PineconeService
    private let databaseService: DatabaseService
    
    init(
        openAIService: OpenAIService = OpenAIService(),
        pineconeService: PineconeService = PineconeService(),
        databaseService: DatabaseService = .shared
    ) {
        self.openAIService = openAIService
        self.pineconeService = pineconeService
        self.databaseService = databaseService
    }
    
    /// Every query leaves out the collections marked as excluded in the database, like the default feed does.
    ///
    /// A video is excluded when the collection stored for it in the index is excluded. The index stores one
    /// collection per video, so a video that is also in an allowed collection may be found or not, depending on
    /// which one was stored. The index itself does the filtering, so that every page is full.
    private func pineconeFilter(_ filter: SearchFilter?) throws -> [String: Any]? {
        let excluded = try databaseService.loadCollections().filter(\.excluded).map(\.name).sorted()
        return (filter ?? SearchFilter()).toPineconeFilter(excludedCollections: excluded)
    }
    
    func search(queryContext: SearchQueryContext, page: Int = 0, pageSize: Int = 20) async throws -> [SearchResult] {
        // Simple branching based on context type
        if let identifier = queryContext.similarToIdentifier {
            // Similar search - use the identifier
            return try await searchSimilar(identifier: identifier, page: page, pageSize: pageSize)
        } else if let query = queryContext.query {
            // Text search - use the query string
            return try await searchByText(query: query, filter: queryContext.filter, page: page, pageSize: pageSize)
        } else {
            // Invalid context
            Logger.caching.error("Invalid search context - neither query nor similarToIdentifier is present")
            return []
        }
    }
    
    // Original text-based search implementation
    private func searchByText(query: String, filter: SearchFilter? = nil, page: Int = 0, pageSize: Int = 20) async throws -> [SearchResult] {
        guard !query.isEmpty else {
            Logger.caching.info("Empty search query, returning empty results")
            return []
        }
        
        Logger.caching.info("Starting text search for query: \(query), page: \(page), pageSize: \(pageSize)")
        
        // Generate embedding for the query
        let embedding = try await openAIService.generateEmbedding(for: query)
        
        // Convert filter to Pinecone format
        let pineconeFilter = try pineconeFilter(filter)
        
        // Calculate how many results to fetch based on page and pageSize
        let totalToFetch = (page + 1) * pageSize
        
        // Query Pinecone for the total number of results we need
        let searchResults = try await matches(.vector(embedding), filter: pineconeFilter, count: totalToFetch)
        
        let pageResults = Self.page(page, of: searchResults, pageSize: pageSize)
        
        Logger.caching.info("Text search complete, returning page \(page) with \(pageResults.count) results")
        
        return pageResults
    }
    
    /// The best matches without the blocked items.
    ///
    /// A page that is not full counts as the last one. So when an item was left out, as many more are asked for as there can be. That
    /// is rare, and it leaves the ranks of the others as they are, so the pages still follow each other.
    private func matches(_ reference: PineconeService.Reference, filter: [String: Any]?, count: Int) async throws -> [SearchResult] {
        let isAllowed: (SearchResult) -> Bool = { !BlockedItems.contains($0.identifier.identifier) }
        let found = try await pineconeService.query(reference, filter: filter, topK: count), allowed = found.filter(isAllowed)
        guard allowed.count < found.count, found.count >= count else { return allowed }
        let more = try await pineconeService.query(reference, filter: filter, topK: count + BlockedItems.all.count)
        return Array(more.filter(isAllowed).prefix(count))
    }
    
    /// The results on one page, or none if the page is beyond the available results
    static func page(_ page: Int, of results: [SearchResult], pageSize: Int) -> [SearchResult] {
        return Array(results.dropFirst(page * pageSize).prefix(pageSize))
    }
    
    // Similar search implementation using identifier
    private func searchSimilar(identifier: String, page: Int = 0, pageSize: Int = 20) async throws -> [SearchResult] {
        Logger.caching.info("Starting similar search for identifier: \(identifier), page: \(page), pageSize: \(pageSize)")
        
        // The video itself is among the closest matches, but not always first. Ask for one more and drop it
        // before slicing, so that pages have no gaps or repeats.
        let matches = try await matches(.identifier(identifier), filter: try pineconeFilter(nil), count: (page + 1) * pageSize + 1)
        let others = matches.filter { $0.identifier.identifier != identifier }
        let results = Self.page(page, of: others, pageSize: pageSize)
        
        Logger.caching.info("Similar search complete, returning \(results.count) results for page \(page)")
        
        return results
    }
    
    // For backward compatibility
    func search(query: String, filter: SearchFilter? = nil, page: Int = 0, pageSize: Int = 20) async throws -> [SearchResult] {
        let context = SearchQueryContext(query: query, filter: filter)
        return try await search(queryContext: context, page: page, pageSize: pageSize)
    }
}