//
//  KeptPlaces.swift
//  LostArchiveTV
//

import Foundation

/// Which pieces of a film stay in memory when several slots of a feed show it at different places.
///
/// All of them share the memory of one film. The film alone would keep what is near the place that was asked for last, and a place that
/// a swipe is about to reach lost its pieces to one that is ten swipes away.
struct KeptPlaces: Sendable {
    /// Where players are or will begin, the most urgent first.
    var places: [Double] = []
    /// Where pieces are being made now. One that went before the next one is there would be made again and again.
    var building: [Double] = []
    /// So many of them fit, as far as is known. Nil as long as all did. Whoever asks for more only pushes out others.
    private(set) var fitting: Int?

    func isBuilding(_ piece: Int, _ needed: (Double) -> Range<Int>) -> Bool { building.contains { needed($0).contains(piece) } }

    /// - Parameters:
    ///   - pieces: all that are in memory, those first that the film itself needs least.
    ///   - spared: what the player on screen is about to need. Goes last.
    ///   - needed: the pieces for a start at a moment.
    /// - Returns: the pieces to let go of, in this order.
    mutating func surplus(of pieces: [(piece: Int, bytes: Int)], most: Int, spared: (Int) -> Bool, needed: (Double) -> Range<Int>) -> [Int] {
        var ranks: [Int: Int] = [:]
        for (rank, place) in places.enumerated() { for piece in needed(place) where ranks[piece] == nil { ranks[piece] = rank } }
        let wanted = pieces.reduce(0) { $0 + (ranks[$1.piece] == nil ? 0 : $1.bytes) }
        // Films do not take the same everywhere, so there can be room for one more later
        if let fitting, fitting < places.count, wanted < most / 5 * 4 { self.fitting = fitting + 1 }
        var bytes = pieces.reduce(0) { $0 + $1.bytes }
        guard bytes > most else { return [] }
        let last = Set(pieces.map(\.piece).filter { isBuilding($0, needed) || spared($0) }), free = pieces.filter { !last.contains($0.piece) }
        let order = free.filter { ranks[$0.piece] == nil } + free.filter { ranks[$0.piece] != nil }.sorted { ranks[$0.piece, default: 0] > ranks[$1.piece, default: 0] }
            + pieces.filter { last.contains($0.piece) }
        var gone: [Int] = []
        for (piece, size) in order {
            guard bytes > most else { break }
            bytes -= size
            gone.append(piece)
            if let rank = ranks[piece], !last.contains(piece) { fitting = min(fitting ?? .max, rank) }
        }
        return gone
    }
}
