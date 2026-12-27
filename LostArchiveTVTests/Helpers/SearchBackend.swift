import Foundation
import Testing
@testable import LATV

/// Answers the app's embedding and index requests over HTTP, in the format of the real services.
///
/// Results are named after what was searched for: "trains-0", "trains-1" and so on.
final class SearchBackend {
    struct Query: Sendable {
        /// What was searched for: the text, or the id of the video to find similar ones for
        let subject: String
        let topK: Int
        let filter: String?
        var isFirstPage: Bool { topK <= 21 }
    }
    
    typealias Hook = @Sendable (Query) async -> LocalServer.Response?
    
    let server: LocalServer
    let searchManager: SearchManager
    private let log: Log
    
    private actor Log {
        private(set) var queries: [Query] = []
        private(set) var paths: [String] = []
        private var texts: [String] = []
        
        func add(_ query: Query) { queries.append(query) }
        func add(path: String) { paths.append(path) }
        /// The index only sees vectors, so remember which text each one stands for
        func vector(for text: String) -> [Double] {
            texts.append(text)
            return [Double(texts.count - 1)]
        }
        func text(for vector: [Double]) -> String { texts[Int(vector.first ?? 0)] }
    }
    
    /// - Parameters:
    ///   - total: how many results every search has
    ///   - results: the ids to return instead
    ///   - hook: can delay the answer, or replace it
    init(total: Int = 100, results: [String]? = nil, hook: @escaping Hook = { _ in nil }) async throws {
        let log = Log()
        server = try await LocalServer { request in
            let path = request.target.components(separatedBy: "?").first ?? ""
            await log.add(path: path)
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            
            if path == "/embeddings" {
                return .json(["data": [["embedding": await log.vector(for: body["input"] as? String ?? "")]]])
            }
            
            let subject: String
            if let id = body["id"] as? String {
                subject = id
            } else {
                subject = await log.text(for: body["vector"] as? [Double] ?? [])
            }
            let filter = body["filter"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
            let query = Query(subject: subject, topK: body["topK"] as? Int ?? 0,
                              filter: filter.flatMap { String(data: $0, encoding: .utf8) })
            await log.add(query)
            if let response = await hook(query) { return response }
            
            let ids = results ?? (0..<total).map { "\(subject)-\($0)" }
            let matches: [[String: Any]] = ids.prefix(query.topK).map {
                ["id": $0, "score": 0.5, "metadata": ["title": $0, "collection": "prelinger"]]
            }
            return .json(["matches": matches])
        }
        self.log = log
        searchManager = SearchManager(
            openAIService: OpenAIService(apiKey: "test", baseURL: server.url.appendingPathComponent("embeddings")),
            pineconeService: PineconeService(apiKey: "test", host: server.url.absoluteString)
        )
    }
    
    var queries: [Query] { get async { await log.queries } }
    var paths: [String] { get async { await log.paths } }
}
