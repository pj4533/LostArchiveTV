//
//  PackagedFilm.swift
//  LostArchiveTV
//

#if canImport(Packager)
import Foundation
import OSLog
import Packager
import VideoToolbox

/// A film in a container that iOS does not read, or with sound that it does not play there. FFmpeg reads it from
/// `RangeStore`, and the player gets it as fragments of MP4. Pictures that iOS plays stay as they are. All others become
/// H.264 if the film `converts`, one film at a time: see `ConverterTurn`.
///
/// Pieces are made one after the other, in the order in which they are needed. A piece that the player asks for after a jump
/// goes before everything else. See `scripts/packager/include/Packager.h` for what a piece is.
///
/// Whoever made the film must call `close()` in the end, or a film whose bytes never come waits for ever.
actor PackagedFilm: StoredFilm {
    /// Kept beside the pieces that are never given up, see `kept`, for a player that asks again or goes back a little.
    static let keptBytes = 16_000_000
    /// So many pieces without content in a row are not a hole but a film that cannot be played like this.
    private static let mostBroken = 3
    private static let mostWithoutEncoder = 20

    nonisolated let ledger = PieceLedger()
    private let file: StoreFile
    private let store: RangeStore
    private let wantedStart: Double
    private let statedSeconds: Double?
    private let copiesAV1: Bool
    private let keptBytes: Int
    private let converts: Bool
    private let turns: ConverterTurn
    private var converter: ConverterTurn.Film?
    private let unindexed: UnindexedFilm.Means
    /// Read from outside too, by whoever loads the parts of a damaged film.
    private let priority: OSAllocatedUnfairLock<StorePriority>

    private var opening: Task<Void, Error>?
    private var session: PackagerSession?
    private var source: PackagerSource?
    private var header = Data()
    private var isClosed = false
    private(set) var description: PackagerSession.Description?
    /// The real end of the film. Nil until it was seen: many containers state a wrong length.
    private(set) var end: Double?
    /// Where the next player begins.
    private var entry = 0.0

    private struct Key: Hashable {
        let piece: Int
        let alone: Bool
    }
    private struct Work {
        let key: Key
        let ticket: Int
        let task: Task<PackagerSession.Piece, Error>
    }
    private var pieces: [Key: Data] = [:]
    private var recent: [Key] = []
    private var work: Work?
    private var tickets = 0
    /// The latest wish that waits for its turn. Without this, a piece that made room for it would begin again before it.
    private var next: Int?
    private var brokenInARow = 0
    private var lastAsked = -1
    private var aheadSeconds = 8.0
    private static let behindSeconds = 8.0
    private var waiting = KeptPlaces()
    /// Pieces that need not be made ahead, because they were made before.
    private var made: Set<Int> = []
    /// The films that `again(priority:)` made of this one, while they exist.
    private var others: [Other] = []
    private struct Other {
        weak var film: PackagedFilm?
    }

    /// - Parameters:
    ///   - start: where playing is to begin. The film moves it to a keyframe near it: see `description`.
    ///   - statedSeconds: the length by the metadata, for films that do not know their own.
    ///   - priority: who waits for the film. `setPriority(_:)` changes it at any time.
    ///   - converts: whether pictures that iOS does not play are converted. Else such a film throws `notThisWay`.
    ///   - unindexed: what films without an index can be like, and who decodes them, for the tests of that. The app takes the default.
    init(_ file: StoreFile, start: Double = 0, statedSeconds: Double? = nil, store: RangeStore = .shared, priority: StorePriority = .stock,
         copiesAV1: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1), keptBytes: Int = PackagedFilm.keptBytes,
         converts: Bool = false, turns: ConverterTurn = .shared, unindexed: UnindexedFilm.Means = UnindexedFilm.Means()) {
        self.file = file
        self.store = store
        self.statedSeconds = statedSeconds
        self.copiesAV1 = copiesAV1
        self.keptBytes = keptBytes
        self.converts = converts
        self.turns = turns
        self.unindexed = unindexed
        self.priority = OSAllocatedUnfairLock(initialState: priority)
        wantedStart = start
    }

    // MARK: - StoredFilm

    /// - Throws: `PackagerError` when the film cannot be played this way, else the error of the store.
    func open() async throws {
        while description == nil {
            guard !isClosed else { throw CancellationError() }
            let task = opening ?? Task { try await self.openSession() }
            opening = task
            let result = await Self.result(of: task)
            if opening == task { opening = nil }        // after a failure the next call tries again
            do {
                try result.get()
            } catch is CancellationError where !Task.isCancelled {
                continue        // somebody else who waited for it has given up
            }
        }
    }

    func build(from seconds: Double) async throws { try await build(from: seconds, isAhead: false) }

    /// Without a ticket, as what is made ahead of the player: a piece that the player on screen waits for is not given up for this, and
    /// this gives way to it.
    func buildAhead(from seconds: Double) async throws { try await build(from: seconds, isAhead: true) }

    private func build(from seconds: Double, isAhead: Bool) async throws {
        try await open()
        waiting.building.append(seconds)
        defer { waiting.building.remove(at: waiting.building.firstIndex(of: seconds) ?? 0) }
        entry = seconds
        let first = ledger.piece(at: seconds) ?? 0
        // What was dropped from memory is not there for the player that comes
        for piece in first..<first + ledger.stretch(from: seconds).pieces where !isHeld(piece) { forget(piece) }
        while !ledger.stretch(from: seconds).isEnough {
            try Task.checkCancellation()
            let next = first + ledger.stretch(from: seconds).pieces
            ledger.ask(next, again: true)
            _ = try await piece(Key(piece: next, alone: next == first), ticket: isAhead ? 0 : takeTicket())
        }
        // It has what it needs to start. Until then the memory is better used for others
        if priority.withLock({ $0 }) != .current { await rest() }
    }

    func answer(for name: String) -> MediaAnswer? {
        guard let description else { return nil }
        if name == FragmentPlaylist.name { return .playlist(playlist(description)) }
        if name == FragmentPlaylist.headerName { return MediaAnswer(header, type: MediaAnswer.fragmentType) }
        guard let piece = FragmentPlaylist.piece(named: name), piece < description.pieces else { return nil }

        // The player also begins anew when it asks for the same piece twice
        let key = Key(piece: piece, alone: piece != lastAsked + 1)
        lastAsked = piece
        if let data = stored(key) {
            makeAhead()
            return MediaAnswer(data, type: MediaAnswer.fragmentType)
        }
        // The player has not got it either, or it would not ask
        forget(piece)
        ledger.ask(piece)
        let ticket = takeTicket(), once = OSAllocatedUnfairLock(initialState: false)
        // The length is unknown until the piece is made. AVPlayer accepts that
        return MediaAnswer(type: MediaAnswer.fragmentType, length: nil) {
            guard !once.withLock({ let before = $0; $0 = true; return before }) else { return nil }
            return try await self.piece(key, ticket: ticket)
        }
    }

    // MARK: - Around the player

    /// Whether the film is on screen, next to it or further away. Its bytes come before those of lower films.
    func setPriority(_ priority: StorePriority) async {
        self.priority.withLock { $0 = priority }
        source?.setPriority(priority)
        if let converter { await turns.setPriority(priority, of: converter) }
    }

    /// How much is made beyond what the player has asked for. More at double speed.
    func keep(ahead seconds: Double) {
        aheadSeconds = seconds
        makeAhead()
    }

    func keep(places: [Double]) { waiting.places = places }
    func fittingPlaces() -> Int? { waiting.fitting }

    /// Bytes of the pieces in memory.
    func madeBytes() -> Int { Set(recent.map(\.piece)).reduce(0) { $0 + bytes(of: $1) } }

    /// Bytes that converting takes now, so that the queue can make room. 0 for a film that is copied, or rests.
    var converterBytes: Int { session?.converterBytes ?? 0 }

    /// Bytes that converting this film can come to take, so that room is made before they are taken. From the size of its
    /// pictures once it is open, and what a usual film takes before. 0 for a film that is copied.
    var converterRoom: Int {
        guard converts else { return 0 }
        guard let description else { return Self.usualConverterBytes }
        return description.convertsPicture ? Self.converterRoom(width: description.width, height: description.height) : 0
    }

    /// What the films of docs/packaged_films.md took, about: decoder and encoder each hold some dozen pictures, and what comes
    /// out is never larger than 1920 by 1080.
    static func converterRoom(width: Int, height: Int) -> Int {
        let picture = max(1, width) * max(1, height) * 3 / 2, made = min(picture, 1920 * 1080 * 3 / 2)
        return min(16_000_000 + 34 * made + 4 * picture, mostConverterBytes)
    }

    /// 640 by 480, which most old films are.
    static let usualConverterBytes = 32_000_000
    static let mostConverterBytes = 160_000_000

    /// Lets go of what converting needs, for a film that nobody watches for now. Pieces that are made stay.
    func rest() async { await session?.rest() }

    #if DEBUG
    /// See `PackagerSession.loseEncoder(refusals:)`.
    func loseEncoder(refusals: Int) async { await session?.loseEncoder(refusals: refusals) }
    #endif

    /// Where a jump may go. AVPlayer waits for ever when it jumps to where it was already told that nothing is.
    func reachable(_ seconds: Double) -> Double {
        guard let end else { return seconds }
        return max(0, min(seconds, end - 0.2))
    }

    /// What the picture is decoded from with which a start at this moment begins: the header, the piece, and when that piece
    /// begins for the player. `build(from:)` has made the piece already.
    ///
    /// - Returns: nil behind the end of the film.
    func beginning(at seconds: Double) async throws -> (header: Data, piece: Data, seconds: Double)? {
        try await open()
        guard let description, let piece = ledger.piece(at: seconds), piece < description.pieces else { return nil }
        let data = try await self.piece(Key(piece: piece, alone: true), ticket: 0)
        guard !data.isEmpty else { return nil }
        return (header, data, piece == description.firstPiece ? description.start : description.marks[piece])
    }

    /// A piece for a file. What the player asks for goes first.
    func piece(_ piece: Int, alone: Bool) async throws -> Data { try await self.piece(Key(piece: piece, alone: alone), ticket: 0) }

    /// Nil before the film is open.
    var fileBytes: Int64? { source?.size }

    /// Ends all loading. The film cannot be used any more.
    func close() {
        isClosed = true
        opening?.cancel()
        work?.task.cancel()
        source?.stopLoadingAhead()
        dropMemory()
        guard let converter else { return }
        self.converter = nil
        Task { [turns, session] in
            await turns.forget(converter)
            await session?.rest()
        }
    }

    /// Pieces can be made again, mostly from bytes on disk.
    func dropMemory() {
        pieces = [:]
        recent = []
        made = []
    }

    /// The same film with nothing made yet, and nobody else who asks for its pieces.
    func again(priority: StorePriority) -> PackagedFilm {
        let film = PackagedFilm(file, start: wantedStart, statedSeconds: statedSeconds, store: store, priority: priority, copiesAV1: copiesAV1,
                                keptBytes: 0, converts: converts, turns: turns, unindexed: unindexed)
        others.removeAll { $0.film == nil }
        others.append(Other(film: film))
        return film
    }

    /// Bytes that converting takes now, here and in the films that were made of this one. Those are in no session, so nobody else
    /// counts them: the memory that is announced for this film would not fall by what they have taken of it. They have the same
    /// pictures and take their turns like every film, so the room for one is the room for all of them.
    func converterBytesOfAll() async -> Int {
        var bytes = converterBytes
        for other in others { bytes += await other.film?.converterBytes ?? 0 }
        return bytes
    }

    // MARK: - Opening

    private func openSession() async throws {
        let size = try await store.size(of: file, priority: priority.withLock { $0 })
        guard !isClosed else { throw CancellationError() }
        let restored = try await restored(size), now = priority.withLock { $0 }
        guard !isClosed else { throw CancellationError() }
        let source = restored.map { PackagerSource($0, priority: now) } ?? PackagerSource(file, size: size, store: store, priority: now)
        let session = PackagerSession(source)
        self.source = source        // so that `setPriority` and `close` reach it while the film opens
        // Of a damaged film the metadata state the length of the whole one
        let stated = restored == nil ? statedSeconds : restored?.seconds
        let description = try await session.open(start: wantedStart, statedSeconds: stated, copiesAV1: copiesAV1, converts: converts)
        guard !isClosed else { throw CancellationError() }
        if description.convertsPicture {
            converter = ConverterTurn.Film(priority: priority.withLock { $0 }) { [weak session] in await session?.rest() }
        }
        let header = try await converting { try await session.header() }
        guard !isClosed else { throw CancellationError() }
        self.session = session
        self.header = header
        self.description = description
        entry = description.start
        ledger.open(seconds: zip(description.marks.dropFirst(), description.marks).map { $0 - $1 })
        if description.hasExactEnd { end = description.seconds }
        Logger.network.info("""
            Packaging \(description.container, privacy: .public): \(description.picture, privacy: .public) \
            \(description.convertsPicture ? "converted" : "copied", privacy: .public), \
            \(description.sound ?? "no sound", privacy: .public) \(description.copiesSound ? "copied" : "converted", privacy: .public), \
            \(description.pieces) pieces by \(description.places, privacy: .public)
            """)
        if description.lacksSound {
            Logger.network.warning("sound_missing: nothing was found in the sound track of a film in \(description.container, privacy: .public)")
        }
    }

    /// The film as an intact file, if it is damaged in a way that can be mended. If it cannot, the library may still find a way.
    /// For intact films this loads what the library reads next anyway.
    private func restored(_ size: Int64) async throws -> RestoredFile? {
        let content = StoredFile(store: store, file: file) { [priority] in priority.withLock { $0 } }
        do {
            return try await DamagedFilm(source: content, content: content, size: size, unindexed: unindexed).restored()
        } catch let error as MP4Error {
            Logger.network.info("A damaged film cannot be restored: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func playlist(_ description: PackagerSession.Description) -> String {
        var marks = description.marks
        // A new player need not learn again that the film ends early
        if let end, let first = marks.firstIndex(where: { $0 >= end - 0.05 }), first > 0 { marks = marks[..<first] + [end] }
        let text = FragmentPlaylist.text(seconds: zip(marks.dropFirst(), marks).map { $0 - $1 })
        // Else the player loads the beginning of the film before it goes where it is sent
        let start = String(format: "#EXT-X-START:TIME-OFFSET=%.5f,PRECISE=YES", locale: Locale(identifier: "en_US_POSIX"), entry)
        return text.replacingOccurrences(of: "#EXT-X-PLAYLIST-TYPE:VOD", with: "#EXT-X-PLAYLIST-TYPE:VOD\n\(start)")
    }

    /// Whoever gives up while waiting ends the work. Others who wait for it start it again.
    private static func result<Value>(of task: Task<Value, Error>) async -> Result<Value, Error> {
        await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
    }

    /// Waits until the task has ended, or the caller is cancelled. The task goes on in that case.
    private static func end<Value>(of task: Task<Value, Error>) async {
        let (ended, gate) = AsyncStream<Void>.makeStream()
        let watcher = Task {
            _ = await task.result
            gate.finish()
        }
        defer { withExtendedLifetime(watcher) {} }
        await withTaskCancellationHandler { for await _ in ended {} } onCancel: { gate.finish() }
    }

    // MARK: - Pieces

    private func takeTicket() -> Int {
        tickets += 1
        return tickets
    }

    private func stored(_ key: Key) -> Data? {
        pieces[key]
    }

    /// Whether a player gets this piece at once. Behind the end there is nothing to hold.
    private func isHeld(_ piece: Int) -> Bool {
        if let end, let start = description?.marks[piece], start >= end { return true }
        return pieces[Key(piece: piece, alone: true)] != nil || pieces[Key(piece: piece, alone: false)] != nil
    }

    /// A piece that is not in memory does not count as made.
    private func forget(_ piece: Int) {
        made.remove(piece)
        ledger.dropped(piece)
    }

    /// - Parameter ticket: when the piece was asked for. Later wishes go first, because the player has jumped since.
    private func piece(_ key: Key, ticket: Int) async throws -> Data {
        defer { if next == ticket { next = nil } }
        while true {
            try Task.checkCancellation()
            guard !isClosed else { throw CancellationError() }
            if let data = stored(key) { return data }
            if let work {
                let isNear = (work.key.piece...work.key.piece + 2).contains(key.piece)
                if work.ticket < ticket, !isNear {
                    next = max(next ?? 0, ticket)
                    work.task.cancel()
                } else {
                    source?.setPriority(priority.withLock { $0 })
                }
                // Whoever stops waiting must not be held by a piece that is made for somebody else, or ahead of the player
                await Self.end(of: work.task)
                continue
            }
            if let next, next > ticket {
                try await Task.sleep(for: .milliseconds(10))
                continue
            }
            if next == ticket { next = nil }
            do {
                return try await make(key, ticket: ticket)
            } catch is CancellationError where !Task.isCancelled && !isClosed {
                continue        // it had to wait for a piece that was needed more
            }
        }
    }

    /// Work for which a film that is converted needs its turn. Without an encoder it is tried again for a while: the system
    /// gives one back soon after the app has come back on screen.
    private func converting<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        guard let converter else { return try await work() }
        let asked = ContinuousClock.now
        for attempt in 1... {
            do {
                return try await turns.run(converter) {
                    let began = ContinuousClock.now
                    defer {
                        // How long films wait for each other is what decides whether a feed of such films keeps up
                        Logger.network.debug("Converted for \(Int((ContinuousClock.now - began) / .milliseconds(1))) ms, after waiting \(Int((began - asked) / .milliseconds(1))) ms for the turn")
                    }
                    return try await work()
                }
            } catch PackagerError.noEncoder where attempt < Self.mostWithoutEncoder {
                Logger.network.notice("The system gives no encoder")
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        throw PackagerError.noEncoder
    }

    private func make(_ key: Key, ticket: Int) async throws -> Data {
        guard let session else { throw PackagerError.broken("the film is not open") }
        ledger.ask(key.piece)
        let task = Task { try await converting { try await session.piece(key.piece, alone: key.alone) } }
        work = Work(key: key, ticket: ticket, task: task)
        let result = await Self.result(of: task)
        work = nil

        let piece: PackagerSession.Piece
        do {
            piece = try result.get()
            brokenInARow = 0
        } catch PackagerError.broken(let reason) where brokenInARow < Self.mostBroken {
            // The player passes over an empty piece
            brokenInARow += 1
            Logger.network.notice("Piece \(key.piece) has nothing to play: \(reason, privacy: .public)")
            piece = PackagerSession.Piece(data: Data(), pictures: 0, sounds: 0, beginsWithKeyframe: false, end: nil)
        } catch {
            // Giving way to a piece that is needed more is none
            if !isClosed { ledger.failed(key.piece, error) }
            throw error
        }
        if let found = piece.end { learnEnd(found) }
        keep(piece, as: key)
        ledger.built(key.piece)
        makeAhead()
        return piece.data
    }

    // MARK: - Ahead of the player

    /// One piece after the other, and only while nothing is made that somebody waits for. When such a piece is wanted, this
    /// gives way, and goes on after it.
    private func makeAhead() {
        guard lastAsked >= 0 else { return }
        Task { [weak self] in await self?.makeNextAhead() }
    }

    private func makeNextAhead() async {
        guard work == nil, next == nil, !isClosed, let (key, isBeginning) = nextAhead() else { return }
        // Nobody is known to go back to the beginning. Other films come first
        if isBeginning { source?.setPriority(.stock) }
        // On success this comes back here. After a failure the player has to ask
        _ = try? await make(key, ticket: 0)
        if isBeginning { source?.setPriority(priority.withLock { $0 }) }
    }

    /// What follows the piece that the player asked for last, then the beginning of the film: from the middle of it, the way there
    /// is a search that can take seconds.
    private func nextAhead() -> (Key, isBeginning: Bool)? {
        guard let description, lastAsked < description.pieces else { return nil }
        let marks = description.marks, end = end ?? .infinity
        let next = (lastAsked..<description.pieces).first { !made.contains($0) }
        if let next, marks[next] <= marks[lastAsked] + aheadSeconds, marks[next] < end { return (Key(piece: next, alone: false), false) }
        return (0..<min(2, description.pieces)).first { !made.contains($0) && marks[$0] < end }.map { (Key(piece: $0, alone: $0 == 0), true) }
    }

    /// Never given up: where the player starts, and where the film does.
    private var kept: Set<Int> {
        let first = description?.firstPiece ?? 0
        return [0, 1, first, first + 1]
    }

    private func bytes(of piece: Int) -> Int {
        max(pieces[Key(piece: piece, alone: true)]?.count ?? 0, pieces[Key(piece: piece, alone: false)]?.count ?? 0)
    }

    private func learnEnd(_ found: Double) {
        guard end != found, let description else { return }
        end = found
        for (piece, start) in description.marks.dropLast().enumerated() where start >= found { ledger.built(piece) }
    }

    private func keep(_ piece: PackagerSession.Piece, as key: Key) {
        made.insert(key.piece)
        // Pieces that begin with a keyframe serve both ways. What lies behind the end is only for a player that jumps there
        let isBehind = end.map { (description?.marks[key.piece] ?? 0) >= $0 } ?? false
        let keys = piece.beginsWithKeyframe && !isBehind ? [Key(piece: key.piece, alone: true), Key(piece: key.piece, alone: false)] : [key]
        for key in keys where pieces[key] == nil {
            pieces[key] = piece.data
            recent.append(key)
        }
        let marks = description?.marks ?? [], asked = marks.indices.contains(lastAsked) ? marks[lastAsked] : nil
        let isNear = { (piece: Int) in asked.map { (-Self.behindSeconds...self.aheadSeconds).contains(marks[piece] - $0) } ?? false }
        let kept = kept.union([key.piece])
        var seen = kept
        let others = recent.map(\.piece).filter { seen.insert($0).inserted }.map { ($0, bytes(of: $0)) }
        for gone in waiting.surplus(of: others, most: keptBytes - kept.reduce(0) { $0 + bytes(of: $1) }, spared: isNear, needed: ledger.needed) {
            recent.removeAll { $0.piece == gone }
            pieces[Key(piece: gone, alone: true)] = nil
            pieces[Key(piece: gone, alone: false)] = nil
            // The player on screen has it already, or asks. For all others it is not there any more.
            if !isNear(gone), !waiting.isBuilding(gone, ledger.needed) { forget(gone) }
        }
    }
}
#endif
