//
//  MediaConnection.swift
//  LostArchiveTV
//

import Foundation
import Network
import OSLog

/// One connection of AVPlayer to `MediaServer`. Answers its requests one after the other until either side ends it.
final class MediaConnection: Sendable {
    typealias Find = @Sendable (_ path: String) async -> MediaAnswer?

    let id = UUID()
    private let connection: NWConnection

    init(_ connection: NWConnection) { self.connection = connection }

    func cancel() { connection.cancel() }

    /// Returns when the connection has ended.
    func run(on queue: DispatchQueue, find: @escaping Find) async {
        connection.start(queue: queue)
        let (requests, continuation) = AsyncStream.makeStream(of: MediaRequest.self)
        let answering = Task {
            for await request in requests {
                guard await answer(request, find), !request.closes else { break }
            }
            connection.cancel()
        }
        // Reading goes on during an answer. Only so is it noticed that the player has given up, and what the answer
        // still waits for can be cancelled
        var received = Data()
        while let data = await receive(), received.count + data.count <= MediaRequest.longest {
            received.append(data)
            while let request = MediaRequest.take(from: &received) { continuation.yield(request) }
        }
        continuation.finish()
        answering.cancel()
        await answering.value
    }

    /// Nil when the other side has gone.
    private func receive() async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: MediaRequest.longest) { data, _, _, error in
                continuation.resume(returning: error == nil ? data : nil)
            }
        }
    }

    private func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    // MARK: - Answers

    /// Returns false when the connection cannot be used any more.
    private func answer(_ request: MediaRequest, _ find: Find) async -> Bool {
        do {
            guard request.method == "GET" || request.method == "HEAD" else {
                try await send(head("405 Method Not Allowed", ["Content-Length: 0"]))
                return true
            }
            guard let answer = await find(request.path) else {
                try await send(head("404 Not Found", ["Content-Length: 0"]))
                return true
            }
            if let length = answer.length {
                return try await send(answer, of: length, for: request)
            }
            try await sendInChunks(answer, onlyHead: request.method == "HEAD")
            return true
        } catch {
            if !Task.isCancelled {
                Logger.network.notice("A piece broke off: \(error.localizedDescription, privacy: .public)")
            }
            return false
        }
    }

    private func head(_ status: String, _ lines: [String]) -> Data {
        Data((["HTTP/1.1 \(status)"] + lines + ["", ""]).joined(separator: "\r\n").utf8)
    }

    /// The head goes out before the first byte is there.
    private func send(_ answer: MediaAnswer, of length: Int, for request: MediaRequest) async throws -> Bool {
        guard let part = request.part(of: length) else {
            try await send(head("416 Range Not Satisfiable", ["Content-Range: bytes */\(length)", "Content-Length: 0"]))
            return true
        }
        var lines = ["Content-Type: \(answer.type)", "Content-Length: \(part.count)", "Accept-Ranges: bytes", "Cache-Control: no-store"]
        if request.range != nil { lines.append("Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(length)") }
        try await send(head(request.range == nil ? "200 OK" : "206 Partial Content", lines))
        guard request.method == "GET" else { return true }

        var position = 0
        while position < part.upperBound {
            guard let data = try await answer.next() else {
                Logger.network.error("A piece has \(position) bytes instead of \(length)")
                return false
            }
            try Task.checkCancellation()
            let wanted = part.clamped(to: position..<(position + data.count))
            if !wanted.isEmpty {
                try await send(data.dropFirst(wanted.lowerBound - position).prefix(wanted.count))
            }
            position += data.count
        }
        return true
    }

    private func sendInChunks(_ answer: MediaAnswer, onlyHead: Bool) async throws {
        try await send(head("200 OK", ["Content-Type: \(answer.type)", "Transfer-Encoding: chunked", "Cache-Control: no-store"]))
        guard !onlyHead else { return }
        while let data = try await answer.next() {
            try Task.checkCancellation()
            // An empty chunk would be the end
            guard !data.isEmpty else { continue }
            try await send(Data("\(String(data.count, radix: 16))\r\n".utf8) + data + Data("\r\n".utf8))
        }
        try await send(Data("0\r\n\r\n".utf8))
    }
}
