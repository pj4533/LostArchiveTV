//
//  StoredFilm.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog

/// A film that this app hands to AVPlayer in pieces, which it makes from the bytes in `RangeStore`.
///
/// Rules for `answer(for:)`, from measurements in `docs/media_server.md`:
/// - A piece that is not complete yet is answered at once with `MediaAnswer.later`. AVPlayer waits for minutes.
/// - A name on the playlist is never answered with nil. AVPlayer passes over such a piece without a word.
/// - The playlist is not asked for before `open()` has returned, because AVPlayer gives up on it after 20 seconds.
protocol StoredFilm: ServedMedia {
    /// Must know of every piece that is asked for and every one that is complete.
    var ledger: PieceLedger { get }

    /// Reads what the playlist needs, and opens the ledger. Waits as long as it takes. Throws only when there will never
    /// be a playlist.
    func open() async throws

    /// Makes the pieces from this moment on until `ledger.stretch(from:)` is enough. Waits and throws like `open()`.
    func build(from seconds: Double) async throws
}

/// Everything that is special about playing a `StoredFilm`. The rest is an ordinary `AVPlayerItem`.
///
/// The way of a film: `asset()`, `configure(_:)` for each item, `isReady(_:at:)` instead of the usual rule, and
/// `renewal(after:at:)` when an item ends with an error. In the end, `end()`.
@MainActor
final class StoredFilmPlayback {
    let film: any StoredFilm
    private let server: MediaServer
    private var id: UUID?
    /// Where the player was at the last renewal that no missing bytes explain, and how many there were at that place.
    private var lastPlace: Double?
    private var fruitless = 0

    /// More renewals than this at one place are no help.
    private static let mostFruitless = 3

    init(_ film: any StoredFilm, server: MediaServer = .shared) {
        self.film = film
        self.server = server
    }

    deinit {
        guard let id else { return }
        Task { [server] in await server.remove(id) }
    }

    /// A new asset with the present address. Needed again when `MediaServer.resume()` names the film.
    func asset() async throws -> AVURLAsset {
        try await film.open()
        return AVURLAsset(url: try await address())
    }

    /// The name under which `MediaServer.resume()` reports this film.
    var serverID: UUID? { id }

    func end() {
        guard let id else { return }
        self.id = nil
        Task { [server] in await server.remove(id) }
    }

    private func address() async throws -> URL {
        if let id { return try await server.address(of: FragmentPlaylist.name, in: id) }
        let new = await server.add(film)
        // Somebody else may have asked meanwhile
        if let id {
            await server.remove(new)
            return try await server.address(of: FragmentPlaylist.name, in: id)
        }
        id = new
        return try await server.address(of: FragmentPlaylist.name, in: new)
    }

    // MARK: - Items

    /// Without this, AVPlayer measures how slowly the pieces come and wants 50 seconds of film before it even gets ready.
    /// The store loads ahead by itself, so the player need not.
    static func configure(_ item: AVPlayerItem) {
        item.preferredForwardBufferDuration = SlotReadiness.neededSeconds
    }

    func isReady(_ snapshot: SlotReadiness.Snapshot, at seconds: Double) -> Bool {
        SlotReadiness.isReady(snapshot, stored: film.ledger.stretch(from: seconds))
    }

    /// The film is late and not broken: bytes are missing that somebody has asked for. Nothing that a player does or
    /// reports meanwhile is a failure of the video.
    func isStarved(at seconds: Double) -> Bool {
        let stretch = film.ledger.stretch(from: seconds)
        return stretch.isAwaited && !stretch.isEnough
    }

    /// An item has failed, or stopped with `AVPlayerItem.failedToPlayToEndTimeNotification`. Such an item never goes on,
    /// not even after a seek.
    ///
    /// - Returns: an asset for a new item at the same place, once enough bytes are there. That can take long, and it does not
    ///   count as an attempt. Nil when the bytes are not to blame: then this way of playing the file has failed.
    /// - Throws: when the bytes can never be had, with the reason of the store.
    func renewal(after error: Error?, at seconds: Double) async throws -> AVURLAsset? {
        if isStarved(at: seconds) {
            fruitless = 0
        } else if Self.isTransport(error), !isFruitless(at: seconds) {
            // The app was in the background, or the port was lost
        } else {
            return nil
        }
        Logger.network.notice("A film ran out of data at \(seconds, format: .fixed(precision: 1)) s, waiting for more")
        try await film.build(from: seconds)
        return try await asset()
    }

    private func isFruitless(at seconds: Double) -> Bool {
        if let lastPlace, abs(lastPlace - seconds) < 0.5 { fruitless += 1 } else { fruitless = 1 }
        lastPlace = seconds
        return fruitless > Self.mostFruitless
    }

    /// The player could not reach the server in this app. For such a film, that never says anything about its content.
    static func isTransport(_ error: Error?) -> Bool {
        var next = error as NSError?
        while let error = next {
            if error.domain == NSURLErrorDomain { return true }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
