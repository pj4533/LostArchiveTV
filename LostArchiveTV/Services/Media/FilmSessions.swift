//
//  FilmSessions.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// All films that are played from the byte store. There is one session for each file and method, however many places show it, and
/// so one port in `MediaServer` and one set of made pieces.
///
/// It must hear from the app: `suspend()` when the user leaves, `resume()` on return, `memoryIsTight()` after a warning and
/// `setBudget(_:)` when the memory for videos changes. It listens to the network by itself.
@MainActor
final class FilmSessions {
    static let shared = FilmSessions()

    /// Of the memory for all videos. The store never takes more than its own limit, either.
    private static let storeShare: Int64 = 4
    /// An item that was cut off from the server for 30 seconds is dead, and one that had started does not say so.
    private static let longestAbsence = 25.0

    /// The size and the version count: after a fresh lookup, a file that was replaced is not the one of the running session.
    private struct Key: Hashable {
        let film: String
        let method: PlaybackMethod
        let size: Int64?
        let version: String?
    }

    private struct Entry {
        weak var session: FilmSession?
        /// As the last lookup named them.
        var mirrors: [URL]
    }

    private let store: RangeStore
    private let server: MediaServer
    private let conditions: @Sendable () -> AsyncStream<NetworkConditions>
    private let turns: ConverterTurn
    private let pieceBytes: Int?
    private var entries: [Key: Entry] = [:]
    private var care: Task<Void, Never>?
    private var network: Task<Void, Never>?

    private var isSuspended = false
    private var leftAt: Double?
    /// Leaving and coming back, one after the other.
    private var change: Task<Void, Never>?
    private let returning = Waiters()
    private var holds: Set<UUID> = []

    /// Bytes of films that the store has in memory. At most a second old.
    private(set) var storeBytes: Int64 = 0

    /// Where memory for converting pictures is announced: the ledger that counts these films.
    weak var ledger: MemoryLedger? { didSet { reserveForConverting() } }
    /// What converting may still take. The queues make room for it before it is taken.
    private var converterRoom: MemoryLedger.Reservation?
    /// Announced in steps, so that the queues do not plan anew for every picture more or less.
    private static let converterStep: Int64 = 8_000_000

    /// - Parameters:
    ///   - turns: lets one film at a time convert its pictures.
    ///   - pieceBytes: how much each film keeps of its pieces. Nil in the app: then the kinds of films decide.
    init(store: RangeStore = .shared, server: MediaServer = .shared,
         conditions: @escaping @Sendable () -> AsyncStream<NetworkConditions> = { ConnectivityMonitor.conditions() },
         turns: ConverterTurn = .shared, pieceBytes: Int? = nil) {
        self.store = store
        self.server = server
        self.conditions = conditions
        self.turns = turns
        self.pieceBytes = pieceBytes
    }

    deinit {
        care?.cancel()
        network?.cancel()
        if let converterRoom { Task { @MainActor in converterRoom.release() } }
    }

    // MARK: - Sessions

    /// The one session of this file with this method. The caller must `retain()` it to keep it.
    ///
    /// - Parameters:
    ///   - start: where playing is to begin. Only the first one for a file counts.
    ///   - statedSeconds: the length by the metadata, for films that do not know their own.
    /// - Returns: nil when this build has no such method.
    func session(for source: FilmSource, identifier: String, start: Double = 0, statedSeconds: Double? = nil) -> FilmSession? {
        let file = source.stored(identifier: identifier)
        let key = Key(film: file.key, method: source.method, size: file.size, version: file.version)
        if let session = entries[key]?.session, !session.isEnded {
            // After trouble the video is looked up again, and the item may be on another server by now
            if entries[key]?.mirrors != file.mirrors, !file.mirrors.isEmpty {
                entries[key]?.mirrors = file.mirrors
                Task { [store] in
                    guard !session.isEnded else { return }
                    await store.use(file.mirrors, for: file)
                }
            }
            return session
        }
        guard let film = film(file, source.method, start: start, statedSeconds: statedSeconds) else { return nil }
        let session = FilmSession(source: source, file: file, film: film, server: server) { [weak self] in self?.ended($0, key) }
        entries[key] = Entry(session: session, mirrors: file.mirrors)
        session.use(.stock)
        // Before the film is open and takes anything
        if source.method == .packagedConvert {
            session.expectConverter(Int64(Self.usualConverterBytes))
            reserveForConverting()
        }
        look()
        return session
    }

    private func film(_ file: StoreFile, _ method: PlaybackMethod, start: Double, statedSeconds: Double?) -> (any PlayableFilm)? {
        switch method {
        case .indexed: return IndexedSession(file, store: store, keptBytes: pieceBytes ?? IndexedSession.keptBytes)
        case .packagedCopy:
            #if canImport(Packager)
            return PackagedFilm(file, start: start, statedSeconds: statedSeconds, store: store, keptBytes: pieceBytes ?? PackagedFilm.keptBytes, turns: turns)
            #else
            return nil
            #endif
        case .packagedConvert:
            #if canImport(Packager)
            return PackagedFilm(file, start: start, statedSeconds: statedSeconds, store: store, keptBytes: pieceBytes ?? PackagedFilm.keptBytes, converts: true, turns: turns)
            #else
            return nil
            #endif
        case .direct, .transport: return nil
        }
    }

    private var sessions: [FilmSession] { entries.values.compactMap(\.session).filter { !$0.isEnded } }

    /// Sessions that are in use.
    var count: Int { sessions.count }
    /// Those with a port of their own in `MediaServer`.
    var ports: Int { sessions.filter { $0.serverID != nil }.count }
    /// Bytes of made pieces of all sessions.
    var heldBytes: Int64 { sessions.reduce(0) { $0 + $1.heldBytes } }

    private func ended(_ session: FilmSession, _ key: Key) {
        if entries[key]?.session === session { entries[key] = nil }
        reserveForConverting()
        let film = session.film, file = session.file
        Task {
            await film.finish()
            // The store keeps a film as long as somebody reads it, and the last readers need a moment to stop
            for pause in [0, 100, 500, 2000] {
                try? await Task.sleep(for: .milliseconds(pause))
                // The same file can be in use again, also with another method
                guard !sessions.contains(where: { $0.file.key == file.key }) else { return }
                await store.close(file)
                if await store.counts(of: file).held == 0 { return }
            }
        }
    }

    // MARK: - Care

    /// Starts with the first session: most launches never need any of this.
    private func look() {
        if network == nil {
            network = Task { [conditions, store] in
                for await conditions in conditions() { await store.networkChanged(conditions) }
            }
        }
        guard care == nil else { return }
        care = Task { [weak self] in
            while await self?.measure() == true { try? await Task.sleep(for: .seconds(1)) }
        }
    }

    /// - Returns: false when there is nothing to look after any more.
    private func measure() async -> Bool {
        entries = entries.filter { $0.value.session != nil }
        for session in sessions {
            await session.measure()
            session.note(received: await store.received(of: session.file))
        }
        storeBytes = Int64(await store.memoryBytes)
        reserveForConverting()
        guard entries.isEmpty, storeBytes == 0, !Task.isCancelled else { return !Task.isCancelled }
        care = nil
        return false
    }

    // MARK: - Memory

    /// Before a film is open, nobody knows the size of its pictures.
    private static var usualConverterBytes: Int {
        #if canImport(Packager)
        PackagedFilm.usualConverterBytes
        #else
        0
        #endif
    }

    /// What converting may take, less what it has taken: that part is in the memory of the app already, where the ledger sees it.
    /// One film converts at a time, so the largest one counts, whichever has the turn.
    var converterNeeds: Int64 { converterRoom?.bytes ?? 0 }

    private func reserveForConverting() {
        let live = sessions
        let left = max(0, (live.map(\.converter.room).max() ?? 0) - live.reduce(0) { $0 + $1.converter.held })
        let bytes = (left + Self.converterStep - 1) / Self.converterStep * Self.converterStep
        guard bytes > 0, let ledger else {
            converterRoom?.release()
            converterRoom = nil
            return
        }
        if let converterRoom { converterRoom.bytes = bytes } else { converterRoom = ledger.reserve(bytes, for: "converter") }
    }

    /// - Parameter bytes: what all videos together may hold.
    func setBudget(_ bytes: Int64) {
        let limit = Int(min(Int64(store.configuration.memoryBytes), max(0, bytes) / Self.storeShare))
        Task { [store] in await store.setMemoryLimit(limit) }
    }

    /// Everything goes that can be had again from disk. Films with a player keep their pieces.
    func memoryIsTight() {
        let idle = sessions.filter { !$0.hasPlayer }
        Task {
            await store.dropMemory()
            for session in idle { await session.dropMemory() }
            storeBytes = Int64(await store.memoryBytes)
        }
    }

    // MARK: - The life of the app

    /// The user has left the app. Ports are closed and loading stops.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        leftAt = leftAt ?? ProcessInfo.processInfo.systemUptime
        change = Task { [change, server, store] in
            await change?.value
            await server.suspend()
            if isSuspended, holds.isEmpty { await store.suspend() }
        }
    }

    /// The user is back. Afterwards `FilmSession.needsNewAsset(_:)` tells which items must be replaced.
    func resume() async {
        guard isSuspended else { return }
        isSuspended = false
        let task = Task { [change, server, store] in
            await change?.value
            // The user may have left again
            guard !isSuspended else { return }
            let absence = leftAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
            leftAt = nil
            await store.resume()
            let moved = await server.resume()
            for session in sessions where absence >= Self.longestAbsence || session.serverID.map(moved.contains) ?? false { session.outdateAssets() }
            if !isSuspended { returning.wakeAll() }
        }
        change = task
        await task.value
    }

    /// Returns when the films can be played: at once, unless the app is in the background or has only just come back.
    func whenResumed() async {
        while isSuspended, !Task.isCancelled { await returning.wait() }
        await change?.value
    }

    /// Films can be read as long as somebody keeps this, also in the background. For an export that goes on after the user has left.
    @MainActor
    final class Hold {
        private let id = UUID()
        private weak var sessions: FilmSessions?

        fileprivate init(_ sessions: FilmSessions) {
            self.sessions = sessions
            sessions.holds.insert(id)
        }

        deinit {
            Task { @MainActor [id, weak sessions] in sessions?.letGo(id) }
        }

        func release() { sessions?.letGo(id) }
    }

    func holdOpen() -> Hold {
        let hold = Hold(self)
        settle()
        return hold
    }

    private func letGo(_ id: UUID) {
        guard holds.remove(id) != nil else { return }
        settle()
    }

    /// In the background, the store runs only for a hold.
    private func settle() {
        guard isSuspended else { return }
        change = Task { [change, store] in
            await change?.value
            guard isSuspended else { return }
            if holds.isEmpty { await store.suspend() } else { await store.resume() }
        }
    }
}
