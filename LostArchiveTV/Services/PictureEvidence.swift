//
//  PictureEvidence.swift
//  LostArchiveTV
//

import Foundation

/// What is known about the bars of one file, and whether that is enough to cut them off.
///
/// Every condition that is not met means the whole file. A part of the picture must never be lost, and a bar that stays is no
/// harm. The conditions and the films that they were tried on are in docs/black_bars.md.
struct PictureEvidence: Sendable {
    /// Lit pictures that a player or a decoder made of the file. They are exact, and mostly there is one.
    private(set) var decoded: [PictureBars] = []
    /// The Archive's small pictures, from all over the film.
    private(set) var small: [PictureBars] = []
    /// Of the file, as it is shown.
    private(set) var aspect = 0.0
    /// The smallest bars of every decoded picture, also of those that are forgotten.
    private var least: [Double]?

    private static let mostDecoded = 8
    /// Both bars together. Less is not worth it, and more is hardly a film.
    private static let useful = 0.05...0.6
    /// More of a difference between two opposite bars is a film gate or a crooked tape.
    private static let unevenness = 0.01
    /// Around the place where a bar ends.
    private static let tolerance = 0.006
    private static let neededSmall = 3

    mutating func add(decoded bars: PictureBars?, aspect: Double) {
        self.aspect = aspect
        guard let bars, !decoded.contains(bars) else { return }
        decoded.append(bars)
        if decoded.count > Self.mostDecoded { decoded.removeFirst() }
        least = PictureBars.Edge.allCases.map { min(least?[$0.rawValue] ?? 1, bars[$0]) }
    }

    mutating func add(small bars: PictureBars) { small.append(bars) }

    /// The decoded pictures alone show a pair of bars, so the small ones are worth loading.
    var showsBars: Bool {
        guard let least else { return false }
        return Self.pairs.contains { isPair($0, of: least) && hasDecodedWitnesses($0, of: least) }
    }

    /// - Returns: nil when the whole file has to be shown.
    var crop: PictureCrop? {
        guard var bars = least else { return nil }
        // One picture with something in the bar is enough to keep that part
        for picture in small {
            for edge in PictureBars.Edge.allCases where picture[edge] < bars[edge.rawValue] - 1.5 * picture.grain(edge) {
                bars[edge.rawValue] = max(0, picture[edge] - picture.grain(edge))
            }
        }
        func cut(_ pair: Pair) -> Double {
            guard isPair(pair, of: bars), hasDecodedWitnesses(pair, of: bars), hasSmallWitnesses(pair, of: bars) else { return 0 }
            // Two lines stay, for the rounding and for pictures that are not quite still
            let line = decoded.map { $0.grain(pair.0) }.min() ?? 0
            return max(0, min(bars[pair.0.rawValue], bars[pair.1.rawValue]) - 2 * line)
        }
        let crop = PictureCrop(aspect: aspect, x: cut(Self.sides), y: cut(Self.topAndBottom))
        return crop.x > 0 || crop.y > 0 ? crop : nil
    }

    // MARK: - Conditions

    private typealias Pair = (PictureBars.Edge, PictureBars.Edge)
    private static let sides: Pair = (.left, .right)
    private static let topAndBottom: Pair = (.top, .bottom)
    private static let pairs = [sides, topAndBottom]

    private func isPair(_ pair: Pair, of bars: [Double]) -> Bool {
        let one = bars[pair.0.rawValue], other = bars[pair.1.rawValue]
        return abs(one - other) <= Self.unevenness && Self.useful.contains(one + other)
    }

    private func hasDecodedWitnesses(_ pair: Pair, of bars: [Double]) -> Bool {
        [pair.0, pair.1].allSatisfy { edge in
            decoded.contains { $0.isWitness(edge) && $0[edge] - bars[edge.rawValue] <= max(Self.tolerance, 2 * $0.grain(edge)) }
        }
    }

    private func hasSmallWitnesses(_ pair: Pair, of bars: [Double]) -> Bool {
        [pair.0, pair.1].allSatisfy { edge in
            small.count { $0.isWitness(edge) && $0[edge] - bars[edge.rawValue] <= max(Self.tolerance, 1.5 * $0.grain(edge)) + Self.tolerance }
                >= Self.neededSmall
        }
    }
}
