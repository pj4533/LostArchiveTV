//
//  MP4Shortcuts.swift
//  LostArchiveTV
//

import Foundation

/// A shortcut found no proof for its answer. The table itself has to be read then.
struct ShortcutRefusal: Error, Equatable {
    let reason: String
    /// Only this part of the film cannot be proven, others can.
    let isLocal: Bool

    init(_ reason: String, isLocal: Bool = false) {
        self.reason = reason
        self.isLocal = isLocal
    }
}

/// How long the chunks of a track are. A chunk ends where the next chunk of any track begins.
struct MP4ChunkLengths: Sendable {
    let own: MP4ChunkTable
    let others: [MP4ChunkTable]

    /// Places of chunks and their lengths. The length of the last chunk in the file is not known.
    func lengths(_ chunks: Range<Int>) async throws -> (places: [Int64], lengths: [Int64?]) {
        let known = try await own.places(chunks.lowerBound..<chunks.upperBound + 1)
        let places = Array(known.prefix(chunks.clamped(to: 0..<own.count).count))
        var ends = Array(known.dropFirst()) + (known.count == places.count ? [.max] : [])
        guard zip(places, ends).allSatisfy({ $0 < $1 }) else { throw ShortcutRefusal("chunks are not in the order of their places") }
        for other in others {
            let hint = Checked.estimate(chunks.lowerBound, other.count, own.count, most: other.count)
            ends = zip(ends, try await other.next(after: places, near: hint)).map { min($0, $1) }
        }
        return (places, zip(places, ends).map { $1 == .max ? nil : $1 - $0 })
    }
}

/// Finds out which samples lie in which chunk without the table that says so (`stsc`), which can be 7 MB long and only be read
/// from one of its ends.
///
/// The length of a chunk is known, see `MP4ChunkLengths`. The sizes of the samples are known too. Only
/// one alignment makes the sizes add up to the lengths of twelve chunks in a row. If none does, or several do, this refuses.
actor MP4ChunkFit {
    /// Neighbouring chunks whose first samples are known. The last number is the first sample after them.
    private struct Island {
        var firstChunk: Int
        var samples: [Int]
        var places: [Int64]
        var nextChunk: Int { firstChunk + places.count }
    }

    /// The chunks that hold a range, with their first samples.
    struct Chunk: Equatable, Sendable {
        let firstSample: Int
        let place: Int64
    }

    private static let fewestChunks = 12
    private static let mostChunks = 192
    /// Equal sizes fit everywhere. Sound at a constant rate has two sizes in turn, which fit at every turn.
    private static let fewestDifferentSizes = 8
    private static let mostSearched = 1 << 16
    private static let keptChunks = 20_000

    private let lengths: MP4ChunkLengths
    private var chunkCount: Int { lengths.own.count }
    private let sizes: MP4Sizes
    private let sampleCount: Int
    private let source: any ByteRangeReader
    private var islands: [Island] = []

    init(lengths: MP4ChunkLengths, track: MP4Track, source: any ByteRangeReader) {
        self.lengths = lengths
        self.source = source
        sizes = track.sizes
        sampleCount = track.sampleCount
    }

    func chunks(for samples: Range<Int>) async throws -> [Chunk] {
        let known = islands.first { ($0.samples.first ?? .max) <= samples.lowerBound && samples.lowerBound - ($0.samples.last ?? 0) < 20_000 }
        var island: Island
        if let known { island = known } else { island = try await anchor(near: samples.lowerBound) }
        try await extend(&island, to: samples.upperBound)
        keep(island)
        let first = island.samples.countUpTo(samples.lowerBound) - 1, last = island.samples.countBelow(samples.upperBound)
        return (first..<last).map { Chunk(firstSample: island.samples[$0], place: island.places[$0]) }
    }

    private func keep(_ island: Island) {
        var island = island
        if island.places.count > Self.keptChunks {
            let old = island.places.count - Self.keptChunks / 2
            island.firstChunk += old
            island.places.removeFirst(old)
            island.samples.removeFirst(old)
        }
        islands.removeAll { $0.firstChunk <= island.firstChunk && $0.nextChunk <= island.nextChunk && $0.nextChunk >= island.firstChunk }
        islands.append(island)
        if islands.count > 4 { islands.removeFirst() }
    }

    /// The bytes before each sample of a range, and after the last one.
    private func sums(_ samples: Range<Int>) async throws -> [Int64] {
        var sum: Int64 = 0, sums: [Int64] = [0]
        sums.reserveCapacity(samples.count + 1)
        for size in try await sizes.read(samples, from: source) {
            sum += size
            sums.append(sum)
        }
        return sums
    }

    /// Finds a chunk before a sample, and the sample that chunk begins with.
    private func anchor(near sample: Int) async throws -> Island {
        guard chunkCount > Self.fewestChunks else { throw ShortcutRefusal("too few chunks") }
        var guess = Checked.estimate(sample, chunkCount, sampleCount, most: chunkCount - 1)
        var reach = 4096, wanted = Self.fewestChunks
        for _ in 0..<12 {
            guess = max(0, min(guess, chunkCount - 1 - wanted))
            let low = max(0, sample - reach), high = min(sampleCount, sample + reach + 1024)
            let tested = guess..<min(chunkCount, guess + wanted)
            async let measured = self.lengths.lengths(tested)
            async let added = self.sums(low..<high)
            let (places, lengths) = try await measured, sums = try await added
            var fits = Array(0..<sums.count), ends = fits
            for case let length? in lengths {
                (fits, ends) = Self.advance(fits, ends, by: length, in: sums)
                if fits.isEmpty { break }
            }
            guard let fit = fits.first, let end = ends.first else {
                guard reach < Self.mostSearched, low > 0 || high < sampleCount else { throw ShortcutRefusal("the sizes fit nowhere") }
                reach *= 4
                continue
            }
            // Without a size, a sample could belong to the chunk before or after, and the only fit would be none.
            let chain = max(0, fit - 1)..<min(sums.count - 1, end + 1)
            let sizes = Set(chain.map { sums[$0 + 1] - sums[$0] })
            guard fits.count == 1, sizes.count >= Self.fewestDifferentSizes, !sizes.contains(0) else {
                guard wanted < Self.mostChunks, wanted < chunkCount - 1 else { throw ShortcutRefusal("the sizes fit in several places") }
                wanted *= 4
                continue
            }
            let first = low + fit
            if first <= sample, sample - first < 60_000, let place = places.first, lengths.first != nil {
                return Island(firstChunk: guess, samples: [first, first + Self.count(in: sums, from: fit, length: lengths[0])], places: [place])
            }
            // The chunk was found, but it is not close before the sample. The distance tells where to look.
            let move = Double(sample - first) * Double(chunkCount) / Double(sampleCount)
            guess = max(0, min(chunkCount - 1, guess + Int(move) - (sample < first ? 8 : 0)))
            reach = 4096
            wanted = Self.fewestChunks
        }
        throw ShortcutRefusal("no chunk was found near the place")
    }

    private static func count(in sums: [Int64], from start: Int, length: Int64?) -> Int {
        guard let length else { return 0 }
        return sums.countBelow(sums[start] + length) - start
    }

    /// Of all starts those that a further chunk fits to, with where it ends.
    private static func advance(_ fits: [Int], _ ends: [Int], by length: Int64, in sums: [Int64]) -> ([Int], [Int]) {
        var newFits: [Int] = [], newEnds: [Int] = [], next = 0
        for (fit, end) in zip(fits, ends) {
            let target = sums[end] + length
            while next < sums.count, sums[next] < target { next += 1 }
            if next == sums.count { break }
            if sums[next] == target, next > end {
                newFits.append(fit)
                newEnds.append(next)
            }
        }
        return (newFits, newEnds)
    }

    /// Goes on chunk by chunk until a sample is reached. Every chunk has to fit exactly.
    private func extend(_ island: inout Island, to end: Int) async throws {
        while let first = island.samples.last, first < end {
            let chunk = island.nextChunk
            // No chunk is empty, so more of them than samples are never needed.
            let missing = end + 64 - first, startWidth = min(4096, missing + 256)
            async let measured = self.lengths.lengths(chunk..<min(chunkCount, chunk + min(512, missing)))
            async let added = self.sums(first..<min(sampleCount, first + startWidth))
            let (places, lengths) = try await measured
            var width = startWidth, sums = try await added, start = 0
            guard !places.isEmpty else { throw ShortcutRefusal("samples are left after the last chunk") }
            for (place, length) in zip(places, lengths) where first + start < end + 64 {
                guard let length else {
                    if first + start >= end { return }
                    throw ShortcutRefusal("the length of the last chunk is not known", isLocal: true)
                }
                // One more than the chunk needs, to see that the next sample is not empty.
                while sums[start] + length >= sums[sums.count - 1], first + sums.count - 1 < sampleCount {
                    width *= 2
                    guard width <= 1 << 20 else { throw ShortcutRefusal("a chunk of too many samples") }
                    sums = try await self.sums(first..<min(sampleCount, first + width))
                }
                let next = sums.countBelow(sums[start] + length)
                guard next < sums.count, sums[next] == sums[start] + length, next > start,
                      (start...next).allSatisfy({ $0 + 1 >= sums.count || sums[$0] < sums[$0 + 1] }) else {
                    throw ShortcutRefusal("the sizes stop fitting at chunk \(island.nextChunk)")
                }
                island.places.append(place)
                island.samples.append(first + next)
                start = next
            }
        }
    }
}
