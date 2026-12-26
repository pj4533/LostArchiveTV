//
//  MediaServer.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Small web servers for the app's own AVPlayers, on 127.0.0.1 only. AVPlayer plays fragments only from a web address.
///
/// **Every film has a port of its own.** All players of the app together open only a few connections to one port. A film
/// whose bytes are slow to come keeps some of them occupied, and with a shared port no other film could start meanwhile.
///
/// Other apps can reach the ports too, so each address holds a secret that changes with every launch.
///
/// The app must call `suspend()` when the user leaves, because the system takes the ports from a suspended app without
/// telling it, and `resume()` on return.
actor MediaServer {
    static let shared = MediaServer()

    enum Failure: Error { case suspended, unknownFilm }

    private let secret = UUID().uuidString + UUID().uuidString
    private var ports: [UUID: MediaPort] = [:]
    private var isSuspended = false

    /// Keeps the film until `remove(_:)`. Its port opens with the first address.
    func add(_ film: any ServedMedia) -> UUID {
        let id = UUID(), start = "/\(secret)/"
        ports[id] = MediaPort { path in
            guard path.hasPrefix(start) else { return nil }
            return await film.answer(for: String(path.dropFirst(start.count)))
        }
        return id
    }

    func remove(_ id: UUID) async { await ports.removeValue(forKey: id)?.close() }

    /// Where AVPlayer finds a file of the film. Valid until `resume()` names the film.
    func address(of name: String, in film: UUID) async throws -> URL {
        guard let port = ports[film] else { throw Failure.unknownFilm }
        guard !isSuspended else { throw Failure.suspended }
        let number = try await port.open()
        // The user may have left meanwhile
        guard !isSuspended, ports[film] != nil else {
            await port.close()
            throw Failure.suspended
        }
        guard let url = URL(string: "http://127.0.0.1:\(number)/\(secret)/\(name)") else { throw MediaPort.Failure.noPort }
        return url
    }

    /// Closes all ports and connections.
    func suspend() async {
        isSuspended = true
        for port in ports.values { await port.close() }
    }

    /// Opens the ports again that were in use.
    /// - Returns: films that did not get their old port back. Their addresses are different now, so they need a new asset.
    @discardableResult
    func resume() async -> Set<UUID> {
        isSuspended = false
        var moved: Set<UUID> = []
        for (id, port) in ports {
            guard let before = await port.number else { continue }
            let now = try? await port.open()
            guard !isSuspended else {
                await port.close()
                break
            }
            if now != before { moved.insert(id) }
        }
        if !moved.isEmpty { Logger.network.notice("\(moved.count) films have a new port") }
        return moved
    }
}
