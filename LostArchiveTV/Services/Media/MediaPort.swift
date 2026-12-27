//
//  MediaPort.swift
//  LostArchiveTV
//

import Foundation
import Network
import OSLog

/// The port of one film on 127.0.0.1, and the connections to it.
actor MediaPort {
    typealias Find = MediaConnection.Find

    enum Failure: Error { case closed, noPort }

    /// The last one that was open. Kept while it is closed, because the player has addresses with it.
    private(set) var number: UInt16?
    private let find: Find
    private let queue = DispatchQueue(label: "MediaPort")
    private var listener: NWListener?
    private var opening: Task<UInt16, Error>?
    private var connections: [UUID: MediaConnection] = [:]
    /// Ends when the listeners that were stopped have given the port back.
    private var stopping: Task<Void, Never>?

    init(find: @escaping Find) { self.find = find }

    deinit {
        listener?.cancel()
        connections.values.forEach { $0.cancel() }
    }

    /// Opens the port, the one from before if possible, unless it is open.
    func open() async throws -> UInt16 {
        if let number, listener != nil { return number }
        let task = opening ?? Task { [number] in
            if let number {
                // A user who comes back at once would get another port, and all players would have to go
                await stopping?.value
                if let same = try? await listen(on: number) { return same }
            }
            try Task.checkCancellation()
            return try await listen(on: nil)
        }
        opening = task
        defer { if opening == task { opening = nil } }
        return try await task.value
    }

    func close() {
        opening?.cancel()
        opening = nil
        listener.map(stop)
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections = [:]
    }

    /// A listener keeps its port for a moment after it was told to stop.
    private func stop(_ listener: NWListener) {
        let (ended, end) = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { if case .cancelled = $0 { end.finish() } }
        listener.cancel()
        stopping = Task { [stopping] in
            await stopping?.value
            // One that says nothing must not keep the film closed
            let limit = Task {
                try await Task.sleep(for: .seconds(1))
                end.finish()
            }
            for await _ in ended {}
            limit.cancel()
        }
    }

    private func listen(on wanted: UInt16?) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        // Connections of a moment ago would keep the port occupied for some time
        parameters.allowLocalEndpointReuse = true
        let place = wanted.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: place)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            Task { await self.accept(connection) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: continuation.resume()
                case .failed(let error), .waiting(let error): continuation.resume(throwing: error)
                case .cancelled: continuation.resume(throwing: CancellationError())
                default: return
                }
                listener?.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
        guard !Task.isCancelled, let found = listener.port?.rawValue, found != 0 else {
            stop(listener)
            throw Task.isCancelled ? Failure.closed : Failure.noPort
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard case .failed(let error) = state, let self, let listener else { return }
            Task { await self.lost(listener, error) }
        }
        self.listener = listener
        number = found
        return found
    }

    /// Happens when the system takes the port away. `open()` starts it again.
    private func lost(_ listener: NWListener, _ error: NWError) {
        guard self.listener === listener else { return }
        Logger.network.error("A media port was lost: \(error.localizedDescription, privacy: .public)")
        close()
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil else { return connection.cancel() }
        let one = MediaConnection(connection)
        connections[one.id] = one
        Task { [queue, find, weak self] in
            await one.run(on: queue, find: find)
            await self?.ended(one.id)
        }
    }

    private func ended(_ id: UUID) { connections[id] = nil }
}
