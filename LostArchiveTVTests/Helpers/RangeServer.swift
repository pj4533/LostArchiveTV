import Foundation
import Network
import Testing

/// A web server on this machine that serves ranges of one content, and answers each request the way the test says.
///
/// Every request gets a connection of its own, so the open requests are the open connections.
final class RangeServer: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let range: Range<Int>
        let headers: [String: String]
        /// How many came before it.
        let number: Int
        /// `ProcessInfo.systemUptime`
        let at: Double
    }

    enum Reply: Sendable {
        case content
        /// This many bytes, then the connection is closed.
        case cut(Int)
        /// This many bytes, then nothing more, with the connection open.
        case stop(Int)
        case status(Int, [String: String] = [:], String = "")
        case silence
        /// The whole content from its beginning, as if no range had been asked for.
        case whole
    }

    typealias Script = @Sendable (Request) -> Reply

    private let listener: NWListener
    private let queue = DispatchQueue(label: "RangeServer")
    private let script: Script
    private let delay: Double
    private let pace: Int?
    private var file: Data
    private var log: [Request] = []
    private var open: Set<ObjectIdentifier> = []
    private var connections: [NWConnection] = []
    private var most = 0
    private var sent = 0
    private var hungUp = 0

    /// - Parameters:
    ///   - delay: seconds before each answer.
    ///   - pace: bytes per second of each connection.
    init(_ content: Data, delay: Double = 0, pace: Int? = nil, script: @escaping Script = { _ in .content }) async throws {
        file = content
        self.delay = delay
        self.pace = pace
        self.script = script
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.resume()
                case .failed(let error): continuation.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
    }

    deinit {
        listener.cancel()
        connections.forEach { $0.cancel() }
    }

    func url(_ path: String = "download/item/film.mp4") throws -> URL {
        let port = try #require(listener.port)
        return try #require(URL(string: "http://127.0.0.1:\(port.rawValue)/\(path)"))
    }

    var content: Data {
        get { queue.sync { file } }
        set { queue.sync { file = newValue } }
    }
    var requests: [Request] { queue.sync { log } }
    /// Most connections that were open at the same time.
    var mostOpen: Int { queue.sync { most } }
    var openCount: Int { queue.sync { open.count } }
    /// Bytes of content that went out.
    var sentBytes: Int { queue.sync { sent } }
    /// Connections that the client closed before it had everything.
    var abandoned: Int { queue.sync { hungUp } }

    static func content(_ count: Int, seed: UInt64 = 1) -> Data {
        var state = seed
        return Data((0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        })
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let all = received + data
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return self.receive(connection, all) }
            self.opened(connection)
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
            self.queue.asyncAfter(deadline: .now() + self.delay) { self.answer(head, connection) }
        }
    }

    private func opened(_ connection: NWConnection) {
        open.insert(ObjectIdentifier(connection))
        most = max(most, open.count)
        // Hears when the client hangs up
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in
            guard let self else { return }
            if self.open.contains(ObjectIdentifier(connection)) { self.hungUp += 1 }
            self.close(connection)
        }
    }

    private func close(_ connection: NWConnection) {
        open.remove(ObjectIdentifier(connection))
        connection.cancel()
    }

    private func answer(_ head: String, _ connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let headers = lines.dropFirst().reduce(into: [String: String]()) { result, line in
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { result[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        let bounds = (headers["range"] ?? "").dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
        let range = bounds.count == 2 ? bounds[0]..<(bounds[1] + 1) : 0..<file.count
        let request = Request(path: path, range: range, headers: headers, number: log.count, at: ProcessInfo.processInfo.systemUptime)
        log.append(request)

        switch script(request) {
        case .content: send(range, connection)
        case .cut(let count): send(range, connection, limit: count)
        case .stop(let count): send(range, connection, limit: count, closes: false)
        case .whole: send(0..<file.count, connection, status: "200 OK")
        case .silence: break
        case .status(let status, let headers, let body):
            let lines = headers.map { "\($0.key): \($0.value)\r\n" }.joined()
            let text = "HTTP/1.1 \(status) Status\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\(lines)\r\n\(body)"
            finish(Data(text.utf8), connection)
        }
    }

    private func send(_ range: Range<Int>, _ connection: NWConnection, status: String = "206 Partial Content",
                      limit: Int? = nil, closes: Bool = true) {
        guard range.lowerBound < file.count else {
            let text = "HTTP/1.1 416 Range\r\nContent-Range: bytes */\(file.count)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            return finish(Data(text.utf8), connection)
        }
        let part = range.clamped(to: 0..<file.count)
        var head = "HTTP/1.1 \(status)\r\nContent-Type: video/mp4\r\nContent-Length: \(part.count)\r\nConnection: close\r\n"
        if status.hasPrefix("206") { head += "Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(file.count)\r\n" }
        connection.send(content: Data((head + "\r\n").utf8), completion: .contentProcessed { _ in })
        let body = file.subdata(in: part.lowerBound..<(part.lowerBound + min(limit ?? .max, part.count)))
        trickle(body, connection, closes: closes)
    }

    private func trickle(_ rest: Data, _ connection: NWConnection, closes: Bool) {
        let part = rest.prefix(pace.map { max(1, $0 / 20) } ?? 65_536), after = rest.dropFirst(part.count)
        connection.send(content: part, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return }
            self.sent += part.count
            if after.isEmpty {
                if closes { self.finish(nil, connection) }
            } else if self.pace != nil {
                self.queue.asyncAfter(deadline: .now() + 0.05) { self.trickle(after, connection, closes: closes) }
            } else {
                self.trickle(after, connection, closes: closes)
            }
        })
    }

    /// Counts as closed from here on: the client may see the end before this server hears that it did.
    private func finish(_ data: Data?, _ connection: NWConnection) {
        open.remove(ObjectIdentifier(connection))
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}
