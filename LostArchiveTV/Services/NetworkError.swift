//
//  NetworkError.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation

// Network errors for better error handling
enum NetworkError: Error {
    case invalidResponse
    case serverError(statusCode: Int, message: String)
    case parsingError(message: String)
    case invalidURL
    case noData
    case connectionError(message: String)
    case timeout
    case noInternetConnection
}

extension NetworkError {
    init(_ error: URLError) {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            self = .noInternetConnection
        case .timedOut:
            self = .timeout
        default:
            self = .connectionError(message: error.localizedDescription)
        }
    }
}

extension NetworkError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The server returned an invalid response"
        case .serverError(let statusCode, let message):
            return "Server error (\(statusCode)): \(message)"
        case .parsingError(let message):
            return "Failed to parse server response: \(message)"
        case .invalidURL:
            return "The URL is invalid"
        case .noData:
            return "No data was returned from the server"
        case .connectionError(let message):
            return "Connection failed: \(message)"
        case .timeout:
            return "The request timed out. Please check your connection and try again."
        case .noInternetConnection:
            return "No internet connection. Please check your network settings and try again."
        }
    }
}