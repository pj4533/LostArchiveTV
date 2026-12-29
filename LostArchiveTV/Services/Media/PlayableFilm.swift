//
//  PlayableFilm.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// A `StoredFilm` with everything that `FilmSession` needs besides playing it. A part of it can be saved as well.
protocol PlayableFilm: StoredFilm, ClipPieces {
    /// Who waits for the film. Counts for what it loads from now on, also before it is open.
    func setPriority(_ priority: StorePriority) async

    /// How much is made beyond what the player has asked for. More at double speed.
    func keep(ahead seconds: Double) async

    /// Where players are or will begin, the most urgent first. See `KeptPlaces`.
    func keep(places: [Double]) async

    /// How many of these can be ready at the same time. Nil as long as all of them were.
    func fittingPlaces() async -> Int?

    /// The same as `build(from:)` for a place that nobody waits for yet. What a player asks for goes first.
    func buildAhead(from seconds: Double) async throws

    /// The picture with which a start at this moment begins. Nil when this kind of film cannot give one without a player.
    func picture(at seconds: Double) async throws -> FirstPicture?

    /// Where a jump to this moment may go.
    func reachable(_ seconds: Double) async -> Double

    /// Bytes of made pieces that are in memory now.
    func madeBytes() async -> Int

    /// Lets go of the made pieces. They are made again when somebody asks for them.
    func dropMemory() async

    /// Ends all loading. The film is not used again.
    func finish() async

    /// Memory for converting pictures, beside the made pieces: what it holds now, and what it can come to hold.
    func converterMemory() async -> (held: Int, room: Int)
}

extension PlayableFilm {
    /// Most films are not converted.
    func converterMemory() async -> (held: Int, room: Int) { (0, 0) }
}

extension IndexedSession: PlayableFilm {
    /// Its pieces are made side by side.
    func buildAhead(from seconds: Double) async throws { try await build(from: seconds) }
    func setPriority(_ priority: StorePriority) { use(priority) }
    func picture(at seconds: Double) async throws -> FirstPicture? { try await firstPicture(at: seconds) }
    func reachable(_ seconds: Double) -> Double { seconds }
    func finish() { end() }
}

#if canImport(Packager)
extension PackagedFilm: PlayableFilm {
    /// - Throws: `FirstPicture.Failure.noDecoder` when the film begins there with pictures that are only there for decoding the
    ///   one that is shown, see `PackagedPicture`. It is then primed through a player, like a file.
    func picture(at seconds: Double) async throws -> FirstPicture? {
        guard let beginning = try await beginning(at: seconds) else { throw FirstPicture.Failure.noDecoder(0) }
        do {
            return try await PackagedPicture.decode(header: beginning.header, piece: beginning.piece, seconds: beginning.seconds)
        } catch let error as MP4Error {
            // Pieces that this reader does not follow say nothing against the film: its player reads them itself
            Logger.network.notice("No first picture from a piece: \(String(describing: error), privacy: .public)")
            throw FirstPicture.Failure.noDecoder(0)
        }
    }
    func finish() { close() }
    func converterMemory() async -> (held: Int, room: Int) { (await converterBytesOfAll(), converterRoom) }
}
#endif
