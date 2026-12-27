import Foundation
import OSLog

class OpenAIService {
    private let apiKey: String
    private let embeddingModel = "text-embedding-3-large"
    private let baseURL: URL?
    private let session: URLSession
    
    init(apiKey: String? = nil, baseURL: URL? = URL(string: "https://api.openai.com/v1/embeddings")) {
        self.baseURL = baseURL
        self.apiKey = apiKey ?? EnvironmentService.shared.openAIKey
        
        self.session = .forSearch()
        
        Logger.network.debug("OpenAIService initialized with API key length: \(self.apiKey.count) characters and ephemeral URLSession")
    }
    
    func generateEmbedding(for text: String) async throws -> [Float] {
        guard let baseURL else { throw NetworkError.invalidURL }
        var request = URLRequest(url: baseURL)
        request.httpMethod = "POST"
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Log the URL only. Request headers carry the API key, so they are never logged.
        Logger.network.debug("OpenAI embedding request URL: \(baseURL.absoluteString)")
        
        // Prepare body
        let requestBody: [String: Any] = [
            "input": text,
            "model": self.embeddingModel
        ]
        
        do {
            // Create and set request body
            request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
            
            // Log truncated request for debugging
            let truncatedText = text.count > 50 ? text.prefix(50) + "..." : text
            Logger.network.debug("Generating embedding for text: \"\(truncatedText)\" with model: \(self.embeddingModel)")
            
            let data = try await session.searchData(for: request, service: "OpenAI")
            
            // Parse the response
            struct EmbeddingResponse: Decodable {
                struct Data: Decodable {
                    let embedding: [Float]
                }
                let data: [Data]
            }
            
            // Log a preview of the raw response data for debugging
            if let responseString = String(data: data, encoding: .utf8) {
                let previewLength = min(responseString.count, 500)
                let responsePreview = responseString.prefix(previewLength)
                Logger.network.debug("OpenAI Response Preview: \(responsePreview)...")
            }
            
            let embeddingResponse = try JSONDecoder().decode(EmbeddingResponse.self, from: data)
            guard let embedding = embeddingResponse.data.first?.embedding, !embedding.isEmpty else {
                Logger.network.error("Empty embedding returned from OpenAI")
                throw NetworkError.parsingError(message: "Empty embedding returned")
            }
            
            Logger.network.debug("Successfully generated embedding with \(embedding.count) dimensions")
            return embedding
        } catch let decodingError as DecodingError {
            // Handle specific decoding errors
            Logger.network.error("OpenAI JSON decoding error: \(decodingError)")
            
            // Log the error context information
            switch decodingError {
            case .dataCorrupted(let context), .keyNotFound(_, let context), 
                 .typeMismatch(_, let context), .valueNotFound(_, let context):
                Logger.network.error("Decoding error context: \(context.debugDescription)")
                if let underlyingError = context.underlyingError {
                    Logger.network.error("Underlying error: \(underlyingError)")
                }
            @unknown default:
                Logger.network.error("Unknown decoding error type")
            }
            
            throw NetworkError.parsingError(message: "Failed to decode: \(decodingError.localizedDescription)")
        } catch {
            // Handle any other errors
            Logger.network.error("OpenAI unexpected error: \(error.localizedDescription)")
            throw error
        }
    }
}