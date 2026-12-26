//
//  PlayableFilm.swift
//  LostArchiveTV
//

import Foundation

/// A `StoredFilm` with everything that `FilmSession` needs besides playing it. A part of it can be saved as well.
protocol PlayableFilm: StoredFilm, ClipPieces {
    /// Who waits for the film. Counts for what it loads from now on, also before it is open.
    func setPriority(_ priority: StorePriority) async

    /// How much is made beyond what the player has asked for. More at double speed.
    func keep(ahead seconds: Double) async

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
}

extension IndexedSession: PlayableFilm {
    func setPriority(_ priority: StorePriority) { use(priority) }
    func picture(at seconds: Double) async throws -> FirstPicture? { try await firstPicture(at: seconds) }
    func reachable(_ seconds: Double) -> Double { seconds }
    func finish() { end() }
}

#if canImport(Packager)
extension PackagedFilm: PlayableFilm {
    func picture(at seconds: Double) -> FirstPicture? { nil }
    func finish() { close() }
}
#endif
