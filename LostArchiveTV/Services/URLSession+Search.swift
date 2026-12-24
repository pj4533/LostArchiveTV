//
//  URLSession+Search.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// What the two search services, OpenAI and Pinecone, have in common.
extension URLSession {
    /// A session for short requests that someone is waiting for. It keeps nothing on disk, and fails at once
    /// without a connection instead of waiting for one.
    static func forSearch() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }
    
    /// The body of a successful response.
    ///
    /// Errors are thrown as `NetworkError` with a text that can be shown to the user. What the server said is
    /// only logged. Request headers hold the API key, so they are never logged.
    func searchData(for request: URLRequest, service: String) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await self.data(for: request)
        } catch let error as URLError {
            Logger.network.error("\(service) request failed: \(error.localizedDescription) (\(error.errorCode))")
            if error.code == .cancelled { throw CancellationError() }
            throw NetworkError(error)
        }
        
        guard let httpResponse = response as? HTTPURLResponse else {
            Logger.network.error("Invalid response type from \(service)")
            throw NetworkError.invalidResponse
        }
        Logger.network.info("\(service) response status: \(httpResponse.statusCode)")
        
        guard httpResponse.statusCode == 200 else {
            let body = String(data: data.prefix(1000), encoding: .utf8) ?? "not text"
            Logger.network.error("\(service) error \(httpResponse.statusCode): \(body)")
            throw NetworkError.serverError(
                statusCode: httpResponse.statusCode,
                message: HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode)
            )
        }
        return data
    }
}
