//
//  RangeStore.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Loads ranges of films from the Internet Archive and keeps them, in memory and on disk.
///
/// Films are cut into blocks of 256 kB, shared by every reader. A reader gets its bytes as soon as they are here, also from
/// a block that is still loading. Trouble with servers or the network is dealt with here: the same range is asked for
/// again, then from another address, and what has arrived is never thrown away. A reader only notices that it takes longer.
/// See `RangeStoreError` for the few ways in which reading can fail, and `RangeStore+Loading` for the loading.
///
/// It must hear from the app: `suspend()` when the user leaves, `resume()` on return, `networkChanged(_:)`, and `dropMemory()`
/// after a memory warning.
actor RangeStore {
    static let shared = RangeStore()

    struct Configuration: Sendable {
        /// For the blocks of all films. Part of what the queue may hold.
        var memoryBytes = 48_000_000
        /// Longest request. Long ones mean few requests, short ones that a large range comes over several connections.
        var requestBlocks = 4
        /// How far a reader of a large range loads ahead of what it has, in requests.
        var requestsAhead = 4
        /// Seconds without a byte after which another address is asked. Doubles each time, because the server may just be slow.
        var silence = 4.0
        /// The same when there is no other address.
        var silenceAlone = 10.0
        var longestSilence = 60.0
        /// Seconds to wait after all addresses have failed once, twice and so on.
        var delays: [Double] = [0, 0.5, 1, 2, 4, 8, 15, 30, 60]
        /// How long an address that failed is asked after the others.
        var trouble = 30.0
        /// Asks refused addresses again after this, while another one is only in trouble.
        var refusal = 60.0
        /// A request that has run for this many seconds and has brought less than one part in `lateShare` of what requests usually
        /// bring is left for another address, when there is one. Some servers of the Archive send a twentieth of what the others do
        /// without ever falling silent, and a few films on one of them kept most connections busy for minutes.
        var lateAfter = 3.0
        var lateShare = 4.0
        /// What counts as usual until there were a few requests: bytes a second, and seconds for a small read. The first film after the
        /// launch is the one that somebody looks at, and nothing is known then. On a slow line this costs each of the first requests one
        /// change of server at most.
        var expectedSpeed = 400_000.0
        var expectedAnswer = 0.4
        /// How long a server that was left for this is asked after the others.
        var slowFor = 60.0
    }

    static let blockBytes: Int64 = 256 * 1024

    let configuration: Configuration
    let throttle: ArchiveThrottle
    let disk: DiskCache?
    let session: URLSession
    let cookie: @Sendable () -> String?
    var memory: BlockMemory
    var films: [String: Film] = [:]
    var isSuspended = false
    /// Who waits for the end of `isSuspended`.
    var sleepers: [CheckedContinuation<Void, Never>] = []
    /// Where a permanent address led to lately.
    var redirects: [URL: URL] = [:]
    /// Addresses from a later lookup than the one that a film was opened with, by its key.
    private(set) var latest: [String: [URL]] = [:]
    var troubled: [String: Double] = [:]
    /// Servers that sent far less than the others, and until when. Progress does not clear it, as it does for `troubled`: such a server
    /// makes progress all the time.
    var slow: [String: Double] = [:]
    /// What requests usually bring, to tell a slow server from a slow line.
    var usual = Usual()

    /// Running means over the requests that ended well. Nothing is said before there are a few.
    struct Usual {
        /// Bytes a second of a request for blocks, with the wait for its answer.
        private(set) var speed = 0.0
        /// Seconds that a small exact read takes.
        private(set) var answer = 0.0
        private var speeds = 0, answers = 0

        var knowsSpeed: Bool { speeds >= 3 }
        var knowsAnswer: Bool { answers >= 3 }

        mutating func note(speed sample: Double) {
            speed = speeds == 0 ? sample : speed * 0.8 + sample * 0.2
            speeds += 1
        }

        mutating func note(answer sample: Double) {
            answer = answers == 0 ? sample : answer * 0.8 + sample * 0.2
            answers += 1
        }
    }
    /// The requests of `exactBytes`. One that is not here any more was interrupted by the app.
    var exact: [UUID: RangeTransfer] = [:]
    private var conditions: NetworkConditions?
    private var uses = 0

    /// - Parameter disk: nil keeps everything in memory only.
    init(configuration: Configuration = Configuration(), throttle: ArchiveThrottle = .shared, disk: DiskCache? = .shared,
         cookie: @escaping @Sendable () -> String? = {
             EnvironmentService.shared.hasArchiveCookie ? EnvironmentService.shared.archiveCookie : nil
         }) {
        self.configuration = configuration
        self.throttle = throttle
        self.disk = disk
        self.cookie = cookie
        memory = BlockMemory(limit: configuration.memoryBytes)
        session = RangeTransfer.makeSession(connectionsPerHost: ArchiveThrottle.Limits().perHost)
    }

    deinit { session.invalidateAndCancel() }

    // MARK: - Reading

    /// The bytes of a range, exactly. A range that reaches behind the end of the film gives what there is of it.
    ///
    /// Waits as long as it takes. Cancel the task to stop waiting: loading that nobody else needs ends with it.
    func bytes(_ range: Range<Int64>, of file: StoreFile, priority: StorePriority = .stock) async throws -> Data {
        guard !file.mirrors.isEmpty else { throw RangeStoreError.noAddress }
        guard range.lowerBound >= 0 else { throw RangeStoreError.outside(size: file.size ?? 0) }
        guard !range.isEmpty else { return Data() }
        let film = try await film(for: file)
        defer { film.users -= 1 }
        try Task.checkCancellation()
        let reader = Reader(range: range, size: file.size, priority: priority, generation: film.generation)
        film.readers[reader.id] = reader
        defer { finish(reader, of: film) }
        return try await withTaskCancellationHandler {
            try await read(reader, film)
        } onCancel: { [key = film.key, id = reader.id] in
            Task { await self.cancelReader(id, of: key) }
        }
    }

    /// The size of the whole film, from the first answer of a server or from an earlier launch.
    func size(of file: StoreFile, priority: StorePriority = .stock) async throws -> Int64 {
        let film = try await film(for: file)
        defer { film.users -= 1 }
        if let size = film.size { return size }
        _ = try await bytes(0..<1, of: file, priority: priority)
        guard let size = film.size else { throw RangeStoreError.outside(size: 0) }
        return size
    }

    /// A new lookup named these addresses. Whoever reads the file already goes on with them, although it was given the old ones:
    /// items move from server to server. The old ones stay behind them, because nothing says that they are wrong.
    func use(_ mirrors: [URL], for file: StoreFile) {
        latest[file.key] = mirrors
        guard let film = films[file.key] else { return }
        film.file = current(film.file)
        // What waits before it asks the old addresses again tries the new ones at once
        for load in film.loads { load.pause?.cancel() }
    }

    /// The file with every address that is known.
    func current(_ file: StoreFile) -> StoreFile {
        guard let mirrors = latest[file.key] else { return file }
        return file.at(mirrors + file.mirrors)
    }

    /// Bytes that have come from servers since the film was opened.
    func received(of file: StoreFile) -> Int64 { films[file.key]?.network ?? 0 }

    func counts(of file: StoreFile) async -> StoreCounts {
        let stored = await disk?.bytes(of: file.key) ?? 0
        guard let film = films[file.key] else { return StoreCounts(stored: Int64(stored)) }
        return StoreCounts(network: film.network, held: held(film), stored: Int64(stored), missing: missing(film),
                           lastByteAt: film.lastByteAt, lastStatus: film.lastStatus)
    }

    /// Bytes in memory for all films, also of blocks that are not complete yet.
    var memoryBytes: Int { memory.bytes + unfinishedBytes }

    var unfinishedBytes: Int { films.values.reduce(0) { $0 + $1.loads.reduce(0) { $0 + $1.partial.count } } }

    // MARK: - The life of the app

    /// The user has left the app. Transfers end, and readers wait for `resume()`.
    func suspend() {
        isSuspended = true
        interruptLoads()
    }

    func resume() {
        isSuspended = false
        sleepers.forEach { $0.resume() }
        sleepers = []
        hurry()
    }

    func networkChanged(_ conditions: NetworkConditions) async {
        let before = self.conditions
        self.conditions = conditions
        await throttle.use(ArchiveThrottle.Limits(conditions))
        guard let before, before != conditions, conditions.isSatisfied else { return }
        // Connections of the old network are dead, and the new one deserves a try at once
        await throttle.forgetTrouble()
        troubled = [:]
        slow = [:]
        usual = Usual()
        redirects = [:]
        interruptLoads()
    }

    /// How much the blocks of all films may take from now on, instead of `Configuration.memoryBytes`.
    func setMemoryLimit(_ bytes: Int) { memory.setLimit(bytes, beside: unfinishedBytes) }

    /// After a memory warning. What is on disk stays there.
    func dropMemory() { memory.removeAll() }

    /// Nobody needs the film for now. Its blocks on disk stay. Does nothing while somebody reads.
    func close(_ file: StoreFile) {
        guard let film = films[file.key] else { return latest[file.key] = nil }
        guard film.isIdle else { return }
        latest[file.key] = nil
        memory.removeAll(of: film.key)
        films[film.key] = nil
    }

    // MARK: - Films

    /// Everything known about one film. Only used on the actor.
    final class Film {
        let key: String
        var file: StoreFile
        var size: Int64?
        /// Sizes that the servers have denied.
        var denied: Set<Int64> = []
        /// Changes when the content turns out to be another one.
        var generation = 0
        var onDisk: Set<Int> = []
        var readers: [UUID: Reader] = [:]
        var loads: [Load] = []
        var network: Int64 = 0
        var lastByteAt: Double?
        var lastStatus: [URL: Int] = [:]
        var lastUse = 0
        /// Calls that hold this object. They count from before their first wait, when they are not among the readers yet:
        /// a film that was forgotten in between would leave them with an object that nobody can cancel or finish.
        var users = 0
        /// Asks the disk what is there.
        var opening: Task<Void, Never>?

        init(_ file: StoreFile) {
            key = file.key
            self.file = file
            size = file.size
        }

        var isIdle: Bool { users == 0 && readers.isEmpty && loads.isEmpty && opening == nil }

        func length(of block: Int) -> Int64 {
            let start = Int64(block) * RangeStore.blockBytes
            return max(0, min(RangeStore.blockBytes, (size ?? .max) - start))
        }

        func load(of block: Int) -> Load? { loads.first { $0.blocks.contains(block) } }
    }

    final class Reader {
        let id = UUID()
        let range: Range<Int64>
        let size: Int64?
        let priority: StorePriority
        var generation: Int
        var position: Int64
        /// The blocks it needs now or soon.
        var wanted = 0..<0
        var continuation: CheckedContinuation<Void, Error>?

        init(range: Range<Int64>, size: Int64?, priority: StorePriority, generation: Int) {
            self.range = range
            self.size = size
            self.priority = priority
            self.generation = generation
            position = range.lowerBound
        }

        var block: Int { Int(position / RangeStore.blockBytes) }

        func wake(_ error: Error? = nil) {
            let continuation = continuation
            self.continuation = nil
            if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
        }
    }

    /// The caller is one of its `users` afterwards, and has to take itself off again.
    private func film(for file: StoreFile) async throws -> Film {
        let file = current(file)
        uses += 1
        if let film = films[file.key] {
            film.lastUse = uses
            film.users += 1
            await film.opening?.value
            let isOtherVersion = film.file.version.map { $0 != file.version ?? $0 } ?? false
            // Newer addresses may have come during the wait
            film.file = current(file)
            if isOtherVersion {
                await replace(film, size: file.size)
            } else if let size = file.size, let known = film.size, size != known {
                // Either the film was replaced since, or this reader has old metadata
                if film.denied.contains(size) {
                    film.users -= 1
                    throw RangeStoreError.changed(size: known)
                }
                await replace(film, size: size)
            } else if film.size == nil {
                film.size = file.size
            }
            return film
        }
        let film = Film(file)
        film.lastUse = uses
        film.users = 1
        films[file.key] = film
        forgetOldFilms()
        film.opening = Task {
            guard let found = await disk?.open(film.key, size: file.size, version: file.version) else { return }
            film.size = film.size ?? found.size
            film.onDisk = Set(found.names.compactMap { Int($0) })
        }
        await film.opening?.value
        film.opening = nil
        return film
    }

    /// Everything read so far belongs to another content.
    func replace(_ film: Film, size: Int64?) async {
        Logger.network.warning("A film has \(size ?? -1) bytes instead of \(film.size ?? -1), starting it anew")
        film.generation += 1
        film.size = size
        film.onDisk = []
        memory.removeAll(of: film.key)
        film.loads.forEach { stop($0, of: film) }
        film.readers.values.forEach { $0.wake() }
        await disk?.remove(film.key)
    }

    /// Only small records are left of these, but a long evening has thousands of films.
    private func forgetOldFilms() {
        guard films.count > 300 else { return }
        let idle = films.values.filter(\.isIdle)
        for film in idle.sorted(by: { $0.lastUse < $1.lastUse }).prefix(100) {
            memory.removeAll(of: film.key)
            films[film.key] = nil
        }
    }

    private func held(_ film: Film) -> Int64 {
        Int64(memory.bytes(of: film.key) + film.loads.reduce(0) { $0 + $1.partial.count })
    }

    private func missing(_ film: Film) -> Int64 {
        let blocks = film.readers.values.reduce(into: Set<Int>()) { $0.formUnion($1.wanted) }
        return blocks.filter { !memory.contains($0, of: film.key) && !film.onDisk.contains($0) }.reduce(0) { sum, block in
            let load = film.loads.first { $0.block == block }
            return sum + film.length(of: block) - Int64(load?.partial.count ?? 0)
        }
    }

    // MARK: - Readers

    private func read(_ reader: Reader, _ film: Film) async throws -> Data {
        var result = Data()
        while true {
            try Task.checkCancellation()
            try check(reader, film, isEmpty: result.isEmpty)
            let end = min(reader.range.upperBound, film.size ?? .max)
            guard reader.position < end else {
                guard !result.isEmpty else { throw RangeStoreError.outside(size: film.size ?? 0) }
                return result
            }
            let block = reader.block
            want(reader, film, until: end)

            let start = Int64(block) * Self.blockBytes
            let part = Int(reader.position - start)..<Int(min(end - start, Self.blockBytes))
            if let data = held(block, part, film) {
                result.append(data)
                reader.position += Int64(data.count)
            } else if film.onDisk.contains(block) {
                await fetchFromDisk(block, film)
            } else {
                try await withCheckedThrowingContinuation { reader.continuation = $0 }
            }
        }
    }

    private func check(_ reader: Reader, _ film: Film, isEmpty: Bool) throws {
        if let size = reader.size, let known = film.size, size != known { throw RangeStoreError.changed(size: known) }
        guard reader.generation != film.generation else { return }
        guard isEmpty else { throw RangeStoreError.changed(size: film.size ?? 0) }
        reader.generation = film.generation
    }

    /// A part of a block, when all of it is here. At least one byte, so that a reader need not wait for the rest.
    private func held(_ block: Int, _ part: Range<Int>, _ film: Film) -> Data? {
        let data = memory.block(block, of: film.key) ?? film.loads.first { $0.block == block }?.partial
        guard let data, data.count >= part.upperBound else { return nil }
        return data.subdata(in: (data.startIndex + part.lowerBound)..<(data.startIndex + part.upperBound))
    }

    private func fetchFromDisk(_ block: Int, _ film: Film) async {
        let generation = film.generation
        let data = await disk?.read("\(block)", of: film.key)
        guard film.generation == generation else { return }
        if let data, data.count == film.length(of: block) {
            memory.insert(data, block, of: film.key, beside: unfinishedBytes)
        } else {
            film.onDisk.remove(block)
        }
    }

    /// Notes what the reader needs next, and starts what is not on its way yet.
    private func want(_ reader: Reader, _ film: Film, until end: Int64) {
        let first = Int(reader.range.lowerBound / Self.blockBytes), block = reader.block
        let last = Int((end - 1) / Self.blockBytes)
        let size = configuration.requestBlocks
        // In whole requests. Without a known size nobody can tell whether there is anything further on
        let ahead = film.size == nil ? 1 : configuration.requestsAhead
        reader.wanted = block..<min(last + 1, first + ((block - first) / size + ahead) * size)

        var run: Range<Int>?
        for block in reader.wanted {
            if let load = film.load(of: block) { raise(load, to: reader.priority) }
            let isHere = memory.contains(block, of: film.key) || film.onDisk.contains(block) || film.load(of: block) != nil
            if !isHere { run = (run?.lowerBound ?? block)..<(block + 1) }
            guard let blocks = run, isHere || blocks.count == size || block == reader.wanted.upperBound - 1 else { continue }
            begin(blocks, of: film, priority: reader.priority)
            run = nil
        }
    }

    private func finish(_ reader: Reader, of film: Film) {
        film.readers[reader.id] = nil
        let isCancelled = Task.isCancelled
        for load in film.loads where !isWanted(load, of: film) {
            // The block that is on its way is finished, because the next reader most likely needs it
            if isCancelled || load.partial.isEmpty { stop(load, of: film) } else { load.end = load.block + 1 }
        }
    }

    private func isWanted(_ load: Load, of film: Film) -> Bool {
        film.readers.values.contains { $0.wanted.overlaps(load.blocks) }
    }

    private func cancelReader(_ id: UUID, of key: String) {
        films[key]?.readers[id]?.wake(CancellationError())
    }
}
