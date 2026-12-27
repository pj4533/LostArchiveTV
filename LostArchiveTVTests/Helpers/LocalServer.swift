import Foundation
import Network
import Testing

/// A small HTTP server on this machine, so the real networking code can be tested without the internet.
final class LocalServer: Sendable {
    struct Request: Sendable {
        let method: String
        /// Path with query, as sent
        let target: String
        let body: Data
    }
    
    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Sends only the headers and this much of the body, then keeps the connection open.
        var stopAfter: Int?
        
        static func json(_ object: Any, status: Int = 200) -> Response {
            Response(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
        }
    }
    
    typealias Handler = @Sendable (Request) async -> Response
    
    let url: URL
    private let listener: NWListener
    private let connections: Connections
    
    private actor Connections {
        private var open: [NWConnection] = []
        private(set) var closedByClient = 0
        func add(_ connection: NWConnection) { open.append(connection) }
        func clientClosed() { closedByClient += 1 }
        func cancelAll() { open.forEach { $0.cancel() } }
    }
    
    init(handler: @escaping Handler) async throws {
        let queue = DispatchQueue(label: "LocalServer")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let connections = Connections()
        listener.newConnectionHandler = { connection in
            connection.stateUpdateHandler = { state in
                if case .failed = state { Task { await connections.clientClosed() } }
            }
            connection.start(queue: queue)
            Task {
                await connections.add(connection)
                await Self.serve(connection, connections: connections, handler: handler)
            }
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed, .cancelled:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: 0)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        try #require(port != 0, "The local server did not start")
        self.connections = connections
        self.listener = listener
        self.url = try #require(URL(string: "http://127.0.0.1:\(port)"))
    }
    
    deinit {
        listener.cancel()
        let connections = connections
        Task { await connections.cancelAll() }
    }
    
    /// How many connections the app closed before it had the whole response
    var abandonedDownloads: Int {
        get async { await connections.closedByClient }
    }
    
    private static func serve(_ connection: NWConnection, connections: Connections, handler: Handler) async {
        var buffer = Data()
        while true {
            while let (request, length) = parse(buffer) {
                buffer = Data(buffer.dropFirst(length))
                let response = await handler(request)
                var head = "HTTP/1.1 \(response.status) Status\r\nContent-Length: \(response.body.count)\r\n"
                response.headers.forEach { head += "\($0.key): \($0.value)\r\n" }
                let body = response.stopAfter.map { response.body.prefix($0) } ?? response.body
                connection.send(content: Data((head + "\r\n").utf8) + body, completion: .idempotent)
                if response.stopAfter != nil {
                    // The client can only end this by hanging up
                    while await receive(connection) != nil {}
                    await connections.clientClosed()
                    return
                }
            }
            guard let data = await receive(connection) else { return }
            buffer.append(data)
        }
    }
    
    /// The next bytes, or nil when the connection is closed
    private static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
                let isClosed = error != nil || (isComplete && data == nil)
                continuation.resume(returning: isClosed ? nil : data ?? Data())
            }
        }
    }
    
    /// The first complete request in the buffer and its length
    private static func parse(_ buffer: Data) -> (Request, Int)? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let start = (lines.first ?? "").components(separatedBy: " ")
        guard start.count >= 2 else { return nil }
        let bodyLength = lines
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        let bodyStart = end.upperBound
        guard buffer.endIndex - bodyStart >= bodyLength else { return nil }
        let request = Request(method: start[0], target: start[1], body: Data(buffer[bodyStart..<(bodyStart + bodyLength)]))
        return (request, bodyStart + bodyLength - buffer.startIndex)
    }
}

/// Holds something back until the test opens it.
actor ResponseGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
