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
    /// Pictures that a player or a decoder made of the file, without the black ones. They are exact, and mostly there is one.
    private(set) var decoded: [PictureBars] = []
    /// The Archive's small pictures, from all over the film.
    private(set) var small: [PictureBars] = []
    /// Of the file, as it is shown.
    private(set) var aspect = 0.0
    /// The smallest bars of every decoded picture, also of those that are forgotten.
    private var least: [Double]?

    private static let mostDecoded = 8
    /// Both bars together, each as wide as the smaller one. Less is not worth it, and more is hardly a film: an upright video in a
    /// 16:9 file has 0.74.
    private static let useful = 0.05...0.8
    /// More of a difference between two opposite bars is a film gate or a crooked tape.
    private static let unevenness = 0.03
    /// Around the place where a bar ends.
    private static let tolerance = 0.006
    /// How many small pictures have to be lit along an edge, and how many when no decoded one is.
    private static let neededSmall = (3, alone: 5)

    mutating func add(decoded bars: PictureBars?, aspect: Double) {
        self.aspect = aspect
        guard let bars, !decoded.contains(bars) else { return }
        decoded.append(bars)
        if decoded.count > Self.mostDecoded { decoded.removeFirst() }
        least = PictureBars.Edge.allCases.map { min(least?[$0.rawValue] ?? 1, bars[$0]) }
    }

    mutating func add(small bars: PictureBars) { small.append(bars) }

    /// Nothing so far speaks against a pair of bars, so more small pictures are worth loading. A film that begins with black or with a
    /// title can have them too.
    var mayHaveBars: Bool {
        guard aspect > 0 else { return false }
        let bars = bars
        return Self.pairs.contains { 2 * min(bars[$0.0.rawValue], bars[$0.1.rawValue]) >= Self.useful.lowerBound }
    }

    /// The smallest bars of all pictures. One with something in the bar is enough to keep that part.
    private var bars: [Double] {
        PictureBars.Edge.allCases.map { edge in
            let exact = least?[edge.rawValue] ?? 1
            guard let coarse = small.min(by: { $0.empty[edge.rawValue] < $1.empty[edge.rawValue] }) else { return exact }
            // The line where the bar ends is lit in a small picture, although a part of it is bar. So one line less says nothing.
            let empty = coarse.empty[edge.rawValue]
            return empty < exact - coarse.grain(edge) ? empty : exact
        }
    }

    /// - Returns: nil when the whole file has to be shown.
    var crop: PictureCrop? {
        guard aspect > 0 else { return nil }
        let bars = bars
        func cut(_ pair: Pair) -> Double {
            guard isPair(pair, of: bars) else { return 0 }
            // Two lines stay, for the rounding and for pictures that are not quite still. Those of a small picture are larger.
            let isExact = hasDecodedWitnesses(pair, of: bars)
            guard hasSmallWitnesses(pair, of: bars, isExact ? Self.neededSmall.0 : Self.neededSmall.alone) else { return 0 }
            let line = isExact ? decoded.map { $0.grain(pair.0) }.min() : small.map { $0.grain(pair.0) }.max()
            return max(0, min(bars[pair.0.rawValue], bars[pair.1.rawValue]) - 2 * (line ?? 0))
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
        return abs(one - other) <= Self.unevenness && Self.useful.contains(2 * min(one, other))
    }

    private func hasDecodedWitnesses(_ pair: Pair, of bars: [Double]) -> Bool {
        [pair.0, pair.1].allSatisfy { edge in
            decoded.contains { $0.isWitness(edge) && $0[edge] - bars[edge.rawValue] <= max(Self.tolerance, 2 * $0.grain(edge)) }
        }
    }

    private func hasSmallWitnesses(_ pair: Pair, of bars: [Double], _ needed: Int) -> Bool {
        [pair.0, pair.1].allSatisfy { edge in
            small.count { $0.isWitness(edge) && $0[edge] - bars[edge.rawValue] <= max(Self.tolerance, 1.5 * $0.grain(edge)) + Self.tolerance }
                >= needed
        }
    }
}
