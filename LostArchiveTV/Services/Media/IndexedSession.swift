//
//  IndexedSession.swift
//  LostArchiveTV
//

import Foundation
import OSLog
import os

/// Plays an MP4 or QuickTime film in fragments that are made from its index. AVPlayer alone needs the whole index first, up to 26 MB,
/// and reads picture and sound through one connection, also when they lie far apart in the file.
///
/// See `StoredFilm` for how it is played. Without a player, `firstPicture(at:)` and `build(from:)` prepare it.
actor IndexedSession: StoredFilm {
    nonisolated let ledger = PieceLedger()

    private let store: RangeStore
    private let file: StoreFile
    private let limits: FragmentPlan.Limits
    private let carried: (pictures: Set<String>?, sounds: Set<String>?)
    private nonisolated let priority: OSAllocatedUnfairLock<StorePriority>

    private var opening: Task<IndexedFilm, Error>?
    private var source: StoredIndex?
    private var jobs: [Int: Job] = [:]
    /// Fragments that were made, because the player asks again for what was prepared without it.
    private var made: [Int: Data] = [:]
    private var built: Set<Int> = []
    /// The piece that the player asked for last. From there on the film is loaded ahead.
    private var lastAsked: Int?
    private var aheadSeconds = 8.0
    private var kept = KeptPlaces()
    private var isEnded = false

    /// Of the fragments themselves. Their bytes are in the store as well, and there also on disk.
    static let keptBytes = 12_000_000
    private let keptBytes: Int
    /// A player asks this long before it needs a fragment.
    private static let behindSeconds = 8.0
    /// Fragments of the film on screen that are made at the same time.
    private static let mostJobs = 3

    private final class Job {
        let task: Task<Data, Error>
        var waiting: Set<UUID> = []
        init(_ task: Task<Data, Error>) { self.task = task }
    }

    /// - Parameters:
    ///   - pictures, sounds: what may be carried. Only the tests that fill `CarriedFormats` change them; nil takes everything.
    init(_ file: StoreFile, store: RangeStore = .shared, priority: StorePriority = .stock, keptBytes: Int = IndexedSession.keptBytes, limits: FragmentPlan.Limits = FragmentPlan.Limits(),
         pictures: Set<String>? = CarriedFormats.pictures, sounds: Set<String>? = CarriedFormats.sounds) {
        self.file = file
        self.store = store
        self.limits = limits
        self.keptBytes = keptBytes
        self.priority = OSAllocatedUnfairLock(initialState: priority)
        carried = (pictures, sounds)
    }

    deinit {
        opening?.cancel()
        jobs.values.forEach { $0.task.cancel() }
    }

    /// Who waits for the film. Counts for everything that it asks for from now on.
    nonisolated func use(_ priority: StorePriority) { self.priority.withLock { $0 = priority } }

    /// How much is loaded beyond what the player has asked for. More at double speed.
    func keep(ahead seconds: Double) {
        aheadSeconds = seconds
        loadAhead()
    }

    func keep(places: [Double]) { kept.places = places }
    func fittingPlaces() -> Int? { kept.fitting }

    /// Bytes of the fragments in memory.
    func madeBytes() -> Int { made.values.reduce(0) { $0 + $1.count } }

    /// The fragments are made again when somebody asks, mostly from bytes on disk.
    func dropMemory() { made = [:] }

    /// Stops all loading. A session that has ended is not used again.
    func end() {
        isEnded = true
        if let source { Task { await source.stop() } }
        opening?.cancel()
        jobs.values.forEach { $0.task.cancel() }
        jobs = [:]
        made = [:]
    }

    // MARK: - Opening

    func open() async throws { _ = try await film() }

    /// What is known about the film. Waits until it is open.
    func film() async throws -> IndexedFilm {
        guard !isEnded else { throw CancellationError() }
        if let opening { return try await opening.value }
        let task = Task { [weak self, store, file, limits, carried, ledger, priority] in
            let began = ProcessInfo.processInfo.systemUptime
            let size = try await store.size(of: file, priority: priority.withLock { $0 })
            let content = StoredFile(store: store, file: file) { priority.withLock { $0 } }, source = StoredIndex(content, size: size)
            await self?.reads(source)
            let (index, data) = try await Self.index(source, content, size: size)
            let film = try await IndexedFilm(index: index, content: data, limits: limits, pictures: carried.pictures, sounds: carried.sounds)
            ledger.open(seconds: film.plan.seconds)
            let took = ProcessInfo.processInfo.systemUptime - began
            Logger.network.info("Opened a film in \(film.plan.pieces.count) fragments, index \(index.place.count) bytes, after \(took, format: .fixed(precision: 2)) s")
            return film
        }
        opening = task
        do {
            return try await task.value
        } catch {
            // What the file is does not change. What the servers said can
            if !(error is MP4Error), opening == task { opening = nil }
            throw error
        }
    }

    /// The index of the film, and who reads its pictures and sound. Both can be of a damaged film that was restored.
    private static func index(_ source: StoredIndex, _ content: StoredFile, size: Int64) async throws -> (MP4Index, any ByteRangeReader) {
        do {
            let index = try await MP4Index.open(source, fileBytes: size)
            await source.indexIs(at: index.place)
            return (index, content)
        } catch let error as MP4Error {
            // Without an index there are pictures only, for `PackagedFilm`
            let film = DamagedFilm(source: source, content: content, size: size)
            let restored: RestoredFile?
            do { restored = try await film.restored() } catch is UnindexedFilm.NoDecoder { restored = nil }
            guard let restored, restored.damage != .noIndex else { throw error }
            return (try await MP4Index.open(restored, fileBytes: restored.size), restored)
        }
    }

    private func reads(_ source: StoredIndex) {
        self.source = source
        if isEnded { Task { await source.stop() } }
    }

    // MARK: - Preparing without a player

    func build(from seconds: Double) async throws {
        let film = try await film(), stretch = ledger.stretch(from: seconds)
        kept.building.append(seconds)
        defer { kept.building.remove(at: kept.building.firstIndex(of: seconds) ?? 0) }
        // What was dropped from memory is not there for the player that comes
        if let first = ledger.piece(at: seconds) { forget(first..<min(first + stretch.pieces, film.plan.pieces.count)) }
        while !ledger.stretch(from: seconds).isEnough {
            guard let first = ledger.piece(at: seconds) else { return }
            let piece = first + ledger.stretch(from: seconds).pieces
            ledger.ask(piece, again: true)
            _ = try await fragment(piece)
        }
    }

    /// The first picture for a start at this moment, long before two fragments are there. Its `seconds` are where the player should
    /// begin, so that it shows the same one.
    func firstPicture(at seconds: Double) async throws -> FirstPicture {
        let film = try await film()
        return try await film.firstPicture(of: film.plan.piece(at: seconds))
    }

    // MARK: - For the player

    func answer(for name: String) async -> MediaAnswer? {
        guard let film = try? await film() else { return nil }
        if name == FragmentPlaylist.name { return .playlist(FragmentPlaylist.text(seconds: film.plan.seconds)) }
        if name == FragmentPlaylist.headerName { return MediaAnswer(film.header, type: MediaAnswer.fragmentType) }
        guard let piece = FragmentPlaylist.piece(named: name), film.plan.pieces.indices.contains(piece) else { return nil }
        lastAsked = piece
        // The player has not got it either, or it would not ask. What follows is probably gone as well
        if made[piece] == nil { forget(piece..<(film.plan.pieces.indices.first { $0 > piece && !isNear($0, film) } ?? film.plan.pieces.count)) }
        ledger.ask(piece)
        // After a jump, loading for the old place would only be in the way
        for (number, job) in jobs where job.waiting.isEmpty && !isNear(number, film) { stop(number) }
        // The length is known only when the rows of the index are there
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        return MediaAnswer(type: MediaAnswer.fragmentType, length: nil) {
            let begins = isFirst.withLock { first in defer { first = false }; return first }
            return begins ? try await self.fragment(piece) : nil
        }
    }

    // MARK: - Fragments

    private func isNear(_ piece: Int, _ film: IndexedFilm) -> Bool {
        guard let lastAsked else { return true }
        return piece >= lastAsked && film.plan.pieces[piece].start <= film.plan.pieces[lastAsked].start + aheadSeconds
    }

    /// Fragments that are not in memory do not count as made.
    private func forget(_ pieces: Range<Int>) {
        for piece in pieces where made[piece] == nil {
            built.remove(piece)
            ledger.dropped(piece)
        }
    }

    /// Makes a fragment, or waits for the one who makes it already. Everybody waits together, and when all have given up, it ends.
    private func fragment(_ piece: Int) async throws -> Data {
        if let data = made[piece] {
            loadAhead()
            return data
        }
        let film = try await film()
        let job = try job(piece, film), id = UUID()
        job.waiting.insert(id)
        loadAhead()
        return try await withTaskCancellationHandler {
            try await job.task.value
        } onCancel: {
            Task { await self.leave(piece, id) }
        }
    }

    private func leave(_ piece: Int, _ id: UUID) {
        guard let job = jobs[piece], job.waiting.remove(id) != nil, job.waiting.isEmpty else { return }
        stop(piece)
        // What was begun ahead of it was for the same player
        for (number, job) in jobs where job.waiting.isEmpty { stop(number) }
    }

    private func stop(_ piece: Int) { jobs.removeValue(forKey: piece)?.task.cancel() }

    private func job(_ piece: Int, _ film: IndexedFilm) throws -> Job {
        guard !isEnded else { throw CancellationError() }
        if let job = jobs[piece] { return job }
        let job = Job(Task { [weak self] in
            do {
                let data = try await film.fragment(piece)
                await self?.finished(piece, data, film)
                return data
            } catch {
                await self?.failed(piece, error)
                throw error
            }
        })
        jobs[piece] = job
        return job
    }

    private func finished(_ piece: Int, _ data: Data, _ film: IndexedFilm) {
        guard !Task.isCancelled else { return }
        jobs[piece] = nil
        made[piece] = data
        built.insert(piece)
        ledger.built(piece)
        forgetFarPieces(film)
        loadAhead()
    }

    private func failed(_ piece: Int, _ error: Error) {
        guard !Task.isCancelled else { return }
        jobs[piece] = nil
        ledger.failed(piece, error)
        Logger.network.error("Fragment \(piece) cannot be made: \(String(describing: error), privacy: .public)")
    }

    /// In the order of the film. For the film on screen a few at a time: a fragment of a second or two is one or two requests, and a film
    /// with a high bit rate falls behind when every one of them waits for the end of the one before. The store asks in the order that
    /// the fragments were begun, so what the player waits for comes first. Films in the stock leave the connections to others.
    private func loadAhead() {
        guard lastAsked != nil, !isEnded, let opening else { return }
        Task {
            guard let film = try? await opening.value else { return }
            let most = priority.withLock { $0 } == .current ? Self.mostJobs : 1
            while let lastAsked, !isEnded, jobs.count < most {
                let next = (lastAsked..<film.plan.pieces.count).first { !built.contains($0) && jobs[$0] == nil }
                guard let next, isNear(next, film), (try? job(next, film)) != nil else { return }
            }
        }
    }

    private func forgetFarPieces(_ film: IndexedFilm) {
        // The player has what lies behind it, and needs what is ahead soon
        let now = lastAsked ?? 0, asked = lastAsked.map { film.plan.pieces[$0].start }
        let order = made.keys.sorted { ($0 < now ? 0 : 1, -abs($0 - now)) < ($1 < now ? 0 : 1, -abs($1 - now)) }
        // Its playhead is behind what it asked for
        let isNear = { (piece: Int) in asked.map { (-Self.behindSeconds...self.aheadSeconds).contains(film.plan.pieces[piece].start - $0) } ?? false }
        let gone = kept.surplus(of: order.map { ($0, made[$0]?.count ?? 0) }, most: keptBytes, spared: isNear, needed: ledger.needed)
        for piece in gone.prefix(max(0, made.count - 2)) {
            made[piece] = nil
            // The player on screen has it already, or asks. For all others it is not there any more.
            if !isNear(piece), !kept.isBuilding(piece, ledger.needed) { forget(piece..<piece + 1) }
        }
    }
}
