//
//  RangeTransfer.swift
//  LostArchiveTV
//

import Foundation

/// One HTTP request whose bytes are handed on as they arrive, in order.
///
/// Redirects are not followed but reported. So the store can wait for a free connection to the new host, and decide anew
/// whether that host may see the login cookie.
final class RangeTransfer: NSObject, URLSessionDataDelegate {
    enum Event: Sendable {
        case answer(HTTPURLResponse)
        case data(Data)
    }

    /// Ends with the error of the request, or without one when the whole body has come.
    let events: AsyncThrowingStream<Event, Error>
    private let continuation: AsyncThrowingStream<Event, Error>.Continuation
    private let task: URLSessionDataTask

    init(_ request: URLRequest, in session: URLSession) {
        (events, continuation) = AsyncThrowingStream.makeStream()
        task = session.dataTask(with: request)
        super.init()
        task.delegate = self
        task.resume()
    }

    func cancel() { task.cancel() }

    // MARK: - URLSession

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        continuation.yield(.answer(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation.finish(throwing: error)
    }
}

extension RangeTransfer {
    /// A session for the store alone. The app cancels every task of `URLSession.shared` when the user leaves, which must
    /// not end a transfer without the store knowing.
    static func makeSession(connectionsPerHost: Int) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = connectionsPerHost
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        // The login cookie is the only one, and `ArchiveAddress` decides who gets it
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    /// - Parameter silence: seconds without a byte after which the request ends as timed out.
    static func request(_ url: URL, bytes: Range<Int64>, cookie: String?, silence: Double) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: silence)
        request.allHTTPHeaderFields = ArchiveAddress.headers(for: url, cookie: cookie)
        request.setValue("bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)", forHTTPHeaderField: "Range")
        // Compressed content would have other lengths and places than the file
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }
}

/// What the first lines of an answer say about the bytes that follow.
struct RangeAnswer: Equatable {
    /// The place in the file of the first byte that follows. Nil when no content of the file does.
    var start: Int64?
    /// The size of the whole file.
    var total: Int64?

    init(_ response: HTTPURLResponse) {
        switch response.statusCode {
        case 206, 416:
            // "bytes 0-99/1234", "bytes 0-99/*" or "bytes */1234"
            let parts = (response.value(forHTTPHeaderField: "Content-Range") ?? "").dropFirst("bytes ".count).split(separator: "/")
            total = parts.count == 2 ? Int64(parts[1]) : nil
            if response.statusCode == 206 { start = parts.first?.split(separator: "-").first.flatMap { Int64($0) } }
        case 200:
            // The whole file, unless it is a page about some trouble
            guard response.mimeType?.hasPrefix("text/") != true else { return }
            start = 0
            total = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
        default: break
        }
    }

    /// Seconds, from a number or a date.
    static func retryAfter(_ response: HTTPURLResponse, now: Date = Date()) -> Double? {
        guard let text = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) else { return nil }
        if let seconds = Double(text), seconds.isFinite { return max(0, seconds) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }
}
