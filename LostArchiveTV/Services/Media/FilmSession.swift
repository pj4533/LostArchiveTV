//
//  FilmSession.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog

/// One film that is played from the byte store, in one method, for everybody who shows it: slots, rivals, list rows and the
/// trim screen. They all get the same session from `FilmSessions`.
///
/// Whoever keeps one calls `retain()` once, and `release()` once. The last release ends the session. The data is in the
/// session and in the store, not in the assets, so every `AVPlayerItem` gets an asset of its own.
@MainActor
final class FilmSession {
    let source: FilmSource
    let file: StoreFile
    let film: any PlayableFilm
    private(set) var owners = 0
    /// Bytes of made pieces in memory. At most a second old, see `FilmSessions`.
    private(set) var heldBytes: Int64 = 0
    /// Memory for converting pictures: what the film holds now, and what it can come to hold. As old as `heldBytes`.
    private(set) var converter: (held: Int64, room: Int64) = (0, 0)
    /// How many places in the film can be ready at the same time, once more were asked for than fit. As old as `heldBytes`.
    private(set) var fittingPlaces: Int?
    private(set) var isEnded = false
    /// When servers last had sent something worth waiting for, and how much there was by then.
    private(set) var arrivedAt = ProcessInfo.processInfo.systemUptime
    private var arrived: Int64 = 0
    /// Less than this within seconds is as good as nothing: a server can also send a few bytes now and then.
    private static let noticeableBytes: Int64 = 64_000

    private let playback: StoredFilmPlayback
    private let onEnd: @MainActor (FilmSession) -> Void
    /// Assets that somebody still has, with an address that is good.
    private let assets = NSHashTable<AVURLAsset>(options: [.weakMemory, .objectPointerPersonality])
    private let turns = OneAtATime()
    /// The last word to the film. They must arrive in their order.
    private var words: Task<Void, Never>?

    /// - Parameter onEnd: called once, after the last owner has gone.
    init(source: FilmSource, file: StoreFile, film: any PlayableFilm, server: MediaServer, onEnd: @escaping @MainActor (FilmSession) -> Void = { _ in }) {
        self.source = source
        self.file = file
        self.film = film
        self.onEnd = onEnd
        playback = StoredFilmPlayback(film, server: server)
    }

    deinit {
        guard !isEnded else { return }
        let owners = owners
        if owners > 0 { Logger.network.error("\(owners) owners of a film are gone without a word") }
        // `playback` gives the port back by itself
        Task { [film] in await film.finish() }
    }

    // MARK: - Owners

    func retain() {
        guard !isEnded else { return Logger.network.error("A film was taken after its end") }
        owners += 1
    }

    func release() {
        guard owners > 0 else { return Logger.network.error("A film was given back too often") }
        owners -= 1
        guard owners == 0 else { return }
        isEnded = true
        heldBytes = 0
        converter = (0, 0)
        assets.removeAllObjects()
        playback.end()
        onEnd(self)
    }

    // MARK: - Loading

    /// The name under which `MediaServer.resume()` reports this film. Nil until it has a port.
    var serverID: UUID? { playback.serverID }

    /// A new asset with the present address, for one item. Waits until the film is open.
    func asset() async throws -> AVURLAsset {
        guard !isEnded else { throw CancellationError() }
        let asset = try await playback.asset()
        guard !isEnded else {
            // It has just got a port again
            playback.end()
            throw CancellationError()
        }
        assets.add(asset)
        return asset
    }

    /// Loads enough to start from this moment and decodes the first picture, all without a player. Waits as long as it takes.
    ///
    /// - Returns: where the player must begin, so that it shows the same picture. The picture is nil when this kind of film
    ///   gives none, or when it would have to be turned.
    /// - Throws: see `FilmFailure`. With `.needsPlayer` everything is loaded, and only the picture is missing.
    func prepare(from seconds: Double) async throws -> PrimedStart {
        try await turns.run {
            try await self.film.buildAhead(from: seconds)
            let first = try await self.film.picture(at: seconds)
            let place = if let first { first.seconds } else { await self.film.reachable(seconds) }
            let picture = await Self.encoded(first)
            // Opens the port, so that a swipe need not wait for it. Nothing is lost when the app is in the background just now
            do { _ = try await self.asset() } catch where !self.isEnded && !Task.isCancelled && FilmFailure(error) == .interrupted {}
            await self.measure()
            return PrimedStart(time: place, bytes: self.heldBytes, picture: picture)
        }
    }

    /// For an item that failed or stopped: an asset for a new one at the same place, once enough is there. That can take
    /// minutes and does not count as an attempt.
    ///
    /// - Returns: nil when no missing bytes explain it. Then this method has failed for the file.
    func renewal(after error: Error?, at seconds: Double) async throws -> AVURLAsset? {
        // While this waits for its turn, somebody else may load what was missing
        if isStarved(at: seconds) { return try await reopened(at: seconds) }
        let asset = try await turns.run { try await self.playback.renewal(after: error, at: seconds) }
        guard let asset else { return nil }
        guard !isEnded else {
            playback.end()
            throw CancellationError()
        }
        assets.add(asset)
        await measure()
        return asset
    }

    /// The same without a verdict on the film: for an item whose asset `needsNewAsset(_:)`. It has no error to explain.
    func reopened(at seconds: Double) async throws -> AVURLAsset {
        try await turns.run {
            try await self.film.build(from: seconds)
            let asset = try await self.asset()
            await self.measure()
            return asset
        }
    }

    // MARK: - What is there

    func stretch(from seconds: Double) -> PieceLedger.Stretch { film.ledger.stretch(from: seconds) }
    func isReady(_ snapshot: SlotReadiness.Snapshot, at seconds: Double) -> Bool { playback.isReady(snapshot, at: seconds) }
    func isStarved(at seconds: Double) -> Bool { playback.isStarved(at: seconds) }
    func reachable(_ seconds: Double) async -> Double { await film.reachable(seconds) }

    /// Somebody plays the film, or is about to.
    var hasPlayer: Bool { !assets.allObjects.isEmpty }

    /// The item with this asset is dead or will be: its port has moved, or the app was away for too long.
    func needsNewAsset(_ asset: AVAsset) -> Bool { !((asset as? AVURLAsset).map(assets.contains) ?? false) }

    /// All items that exist now need a new asset.
    func outdateAssets() { assets.removeAllObjects() }

    func measure() async {
        let bytes = await film.madeBytes(), converter = await film.converterMemory()
        fittingPlaces = await film.fittingPlaces()
        heldBytes = isEnded ? 0 : Int64(bytes)
        self.converter = isEnded ? (0, 0) : (Int64(converter.held), Int64(converter.room))
    }

    /// Before the film was asked: what converting it will probably take.
    func expectConverter(_ room: Int64) { converter.room = max(converter.room, room) }

    func note(received bytes: Int64) {
        guard bytes >= arrived + Self.noticeableBytes || bytes < arrived else { return }
        arrived = bytes
        arrivedAt = ProcessInfo.processInfo.systemUptime
    }

    // MARK: - Around the player

    func use(_ priority: StorePriority) { tell { await $0.setPriority(priority) } }
    func keep(ahead seconds: Double) { tell { await $0.keep(ahead: seconds) } }

    /// Where the slots with this film begin or are, the most urgent first. When its pieces do not all fit in memory, the last ones go first.
    func keep(places: [Double]) { tell { await $0.keep(places: places) } }

    func dropMemory() async {
        await film.dropMemory()
        await measure()
    }

    private func tell(_ word: @escaping @Sendable (any PlayableFilm) async -> Void) {
        words = Task { [words, film] in
            await words?.value
            await word(film)
        }
    }

    /// See `StoredFilmPlayback.configure(_:)`. At double speed the same time needs twice as much film.
    static func configure(_ item: AVPlayerItem, rate: Float) {
        StoredFilmPlayback.configure(item)
        item.preferredForwardBufferDuration *= Double(max(1, rate))
    }

    private static func encoded(_ picture: FirstPicture?) async -> Data? {
        guard let picture else { return nil }
        return await Task.detached(priority: .userInitiated) { VideoPicture.data(from: picture) }.value
    }
}

// MARK: - The trim screen

extension FilmSession {
    /// For the trim screen, which is one more owner until it lets go of the clip. The queue may drop the video in the meantime.
    ///
    /// While the part is being written, the store goes on loading, also after the user has left the app.
    func clip(at seconds: Double, films: FilmSessions) -> FilmClip {
        let share = Share(self)
        return FilmClip(film: film, place: seconds) { [weak films] in
            let open = films?.holdOpen()
            return {
                withExtendedLifetime(share) {}
                open?.release()
            }
        }
    }

    /// One owner, for as long as this object exists.
    @MainActor
    private final class Share {
        private let session: FilmSession

        init(_ session: FilmSession) {
            self.session = session
            session.retain()
        }

        deinit {
            Task { @MainActor [session] in session.release() }
        }
    }
}
