//
//  MP4ChunkTable.swift
//  LostArchiveTV
//

import Foundation

/// Where the chunks of one track begin (`stco`, `co64`). Small tables are kept, large ones searched with a few small reads.
actor MP4ChunkTable {
    private static let keptRows = 8192

    nonisolated let count: Int
    private let table: MP4Table
    private let source: any ByteRangeReader
    private let missingAtStart: Int64
    private var kept: [Int64]?
    /// The chunk that was looked for last. The next one is mostly close to it.
    private var lastFound: Int?

    init(track: MP4Track, source: any ByteRangeReader) {
        table = track.chunks
        count = track.chunks.count
        missingAtStart = track.missingAtStart
        self.source = source
    }

    /// Positions of chunks, as far as the table has them.
    func places(_ chunks: Range<Int>) async throws -> [Int64] {
        let chunks = chunks.clamped(to: 0..<count)
        guard !chunks.isEmpty else { return [] }
        if count <= Self.keptRows {
            if let kept { return Array(kept[chunks]) }
            let all = try await read(0..<count)
            kept = all
            return Array(all[chunks])
        }
        return try await read(chunks)
    }

    private func read(_ rows: Range<Int>) async throws -> [Int64] {
        let words = try await table.words(rows, from: source), missing = missingAtStart
        if table.width == 4 { return words.map { Int64($0) - missing } }
        return try (0..<rows.count).map {
            guard words[2 * $0] < 1 << 30 else { throw MP4Error.damaged("a chunk is behind any end") }
            return (Int64(words[2 * $0]) << 32 | Int64(words[2 * $0 + 1])) - missing
        }
    }

    /// For each position, given in order, the first chunk that begins behind it. `Int64.max` where there is none.
    func next(after positions: [Int64], near hint: Int) async throws -> [Int64] {
        guard let first = positions.first, let last = positions.last else { return [] }
        guard count > 0 else { return positions.map { _ in .max } }
        let start = try await find(first, near: lastFound ?? hint)
        lastFound = start
        var rows = 256
        while true {
            let places = try await self.places(start..<min(count, start + rows))
            guard places.isInOrder else { throw ShortcutRefusal("chunks are not in the order of their places") }
            if start + rows >= count || (places.last ?? 0) > last {
                return positions.map {
                    let index = places.countUpTo($0)
                    return index < places.count ? places[index] : .max
                }
            }
            rows *= 4
            guard rows <= 1 << 18 else { throw ShortcutRefusal("too many chunks of another track in between") }
        }
    }

    /// The first chunk that begins behind a position. Chunks lie almost evenly in a film, so a guess comes close at once.
    private func find(_ position: Int64, near hint: Int) async throws -> Int {
        let reach = count <= Self.keptRows ? count : lastFound == nil ? 2048 : 256
        var guess = min(max(0, hint), count - 1)
        for _ in 0..<24 {
            let low = max(0, guess - reach), high = min(count, guess + reach)
            let places = try await self.places(low..<high)
            guard let first = places.first, let last = places.last, places.isInOrder else {
                throw ShortcutRefusal("chunks are not in the order of their places")
            }
            let step = max(1, Double(last - first) / Double(max(1, places.count - 1)))
            if position < first {
                if low == 0 { return 0 }
                let back = min(Double(count), Double(first - position) / step)
                guess = min(low - 1, max(0, low - Int(back) - 64))
            } else if position >= last {
                if high == count { return count }
                let ahead = min(Double(count), Double(position - last) / step)
                guess = min(count - 1, high + Int(ahead) + 64)
            } else {
                return low + places.countUpTo(position)
            }
        }
        throw ShortcutRefusal("chunks are not in the order of their places")
    }
}

private extension Array where Element == Int64 {
    var isInOrder: Bool { zip(self, dropFirst()).allSatisfy { $0 < $1 } }
}
