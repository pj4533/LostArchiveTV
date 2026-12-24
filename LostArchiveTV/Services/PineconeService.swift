import Foundation
import OSLog

class PineconeService {
    private let apiKey: String
    private let host: String
    private let session: URLSession
    
    init(
        apiKey: String? = nil,
        host: String? = nil
    ) {
        self.apiKey = apiKey ?? EnvironmentService.shared.pineconeKey
        self.host = host ?? EnvironmentService.shared.pineconeHost
        
        self.session = .forSearch()
        
        Logger.network.debug("PineconeService initialized with ephemeral URLSession")
    }
    
    private var baseURL: URL {
        // Constructs URL using the host
        URL(string: "\(host)/query")!
    }
    
    /// What to compare the indexed videos with
    enum Reference {
        case vector([Float])
        /// The stored vector of this video. If it is not in the index, there are no results.
        case identifier(String)
    }
    
    /// The closest videos in the index, best match first. With `.identifier`, these include that video itself.
    func query(_ reference: Reference, filter: [String: Any]? = nil, topK: Int = 20) async throws -> [SearchResult] {
        var request = URLRequest(url: baseURL)
        request.httpMethod = "POST"
        
        // Log the URL we're calling
        Logger.network.debug("Pinecone Query URL: \(self.baseURL.absoluteString)")
        
        // Set the Pinecone API key as the Authorization header
        request.addValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        var requestBody: [String: Any] = [
            "topK": topK,
            "includeMetadata": true
        ]
        requestBody["filter"] = filter
        Logger.network.debug("Pinecone Request Body: \(requestBody)")
        
        // Not logged: a vector is too large
        switch reference {
        case .vector(let vector): requestBody["vector"] = vector
        case .identifier(let identifier): requestBody["id"] = identifier
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
        
        let data = try await session.searchData(for: request, service: "Pinecone")
        
        do {
            // Log a preview of the raw response data for debugging
            if let responseString = String(data: data, encoding: .utf8) {
                let previewLength = min(responseString.count, 500)
                let responsePreview = responseString.prefix(previewLength)
                Logger.network.debug("Pinecone Response Preview: \(responsePreview)...")
            }
            
            let pineconeResponse = try JSONDecoder().decode(PineconeResponse.self, from: data)
            
            Logger.network.debug("Received \(pineconeResponse.matches.count) matches from Pinecone")
            
            // Log a few sample matches for verification
            if !pineconeResponse.matches.isEmpty {
                let sampleCount = min(pineconeResponse.matches.count, 3)
                let sampleMatches = pineconeResponse.matches.prefix(sampleCount)
                for (index, match) in sampleMatches.enumerated() {
                    Logger.network.debug("Match \(index): id=\(match.id), score=\(match.score), metadata keys=\(match.metadata?.keys.joined(separator: ", ") ?? "none")")
                }
            }
            
            // Convert to SearchResult objects
            return pineconeResponse.matches.compactMap { match in
                // Handle collection which can be either string or array
                var collection = ""
                if let collectionArray = match.metadata?["collection"] as? [String], !collectionArray.isEmpty {
                    collection = collectionArray[0]
                } else if let collectionString = match.metadata?["collection"] as? String {
                    collection = collectionString.components(separatedBy: ",").first ?? ""
                }
                
                // Create ArchiveIdentifier from match
                let identifier = ArchiveIdentifier(
                    identifier: match.id,
                    collection: collection
                )
                
                // Convert metadata from [String: Any] to [String: String] for SearchResult
                var stringMetadata: [String: String] = [:]
                if let metadata = match.metadata {
                    for (key, value) in metadata {
                        if let stringValue = value as? String {
                            stringMetadata[key] = stringValue
                        } else if let arrayValue = value as? [String] {
                            stringMetadata[key] = arrayValue.joined(separator: ",")
                        } else if let intValue = value as? Int {
                            stringMetadata[key] = String(intValue)
                        } else {
                            stringMetadata[key] = String(describing: value)
                        }
                    }
                }
                
                return SearchResult(
                    identifier: identifier,
                    score: match.score,
                    metadata: stringMetadata
                )
            }
        } catch {
            Logger.network.error("Failed to decode Pinecone response: \(error.localizedDescription)")
            
            // Log the raw data to help debug parsing errors
            if let responseString = String(data: data, encoding: .utf8) {
                Logger.network.error("Raw Pinecone response data: \(responseString)")
            } else {
                Logger.network.error("Raw Pinecone response data could not be converted to string")
            }
            
            throw NetworkError.parsingError(message: error.localizedDescription)
        }
    }
}
