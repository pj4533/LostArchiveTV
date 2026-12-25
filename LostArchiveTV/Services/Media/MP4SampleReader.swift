//
//  MP4SampleReader.swift
//  LostArchiveTV
//

import Foundation

/// Reads the samples of one track for any part of the film, with the rows of the index that this part needs.
///
/// Two tables of a long film cannot be read in the middle. For them `MP4ChunkFit` and `AVCPictureOrder` find the answer another
/// way when they can prove it. Otherwise the table is read, from its nearer end.
actor MP4SampleReader {
    /// How an answer was found, for the log and the tests.
    enum Way: Equatable, Sendable {
        case table
        case shortcut
        /// The shortcut did not prove itself, so the table was used.
        case refused(String)
    }

    /// 100 minutes at 60 pictures a second, or 20 s of uncompressed sound.
    static let mostSamples = 1 << 20

    nonisolated let track: MP4Track
    nonisolated let times: MP4Times
    /// The samples at which playing can begin, in order. Nil when every sample is one.
    nonisolated let keyframes: [Int]?

    var chunkWay = Way.table
    var orderWay = Way.table

    let source: any ByteRangeReader
    let fileBytes: Int64
    let chunks: MP4ChunkTable
    /// Nil when the length of a chunk cannot be known.
    let chunkLengths: MP4ChunkLengths?
    let chunkRuns: MP4RunTable
    let compositionRuns: MP4RunTable?
    var fit: MP4ChunkFit?
    var order: AVCPictureOrder?
    /// Where the pictures from a sample on were found in the table of offsets.
    var foundRow: (sample: Int, row: Int)?
    var isChunkEndProven = false
    /// How far into a chunk a sample lies. One chunk can hold a whole track, and adding up its sizes again would load megabytes.
    var marks: [Mark] = []

    struct Mark {
        let chunk: Int
        let sample: Int
        let bytes: Int64
    }

    init(index: MP4Index, track: MP4Track, limits: MP4Limits) async throws {
        try Self.checkSound(track)
        let source = index.source
        self.track = track
        self.source = source
        fileBytes = index.fileBytes
        async let times = Self.times(of: track, from: source)
        async let keyframes = Self.keyframes(of: track, from: source)
        self.times = try await times
        self.keyframes = try await keyframes
        chunks = MP4ChunkTable(track: track, source: source)
        let others = index.tracks.filter { $0.chunks != track.chunks && $0.chunks.count > 0 }
        chunkLengths = index.unreadable.isEmpty
            ? MP4ChunkLengths(own: chunks, others: others.map { MP4ChunkTable(track: $0, source: source) }) : nil
        chunkRuns = MP4RunTable(table: track.chunkRuns, kind: .chunks(count: track.chunks.count), sampleCount: track.sampleCount,
                                source: source, limits: limits)
        compositionRuns = track.compositions.map {
            MP4RunTable(table: $0, kind: .compositions, sampleCount: track.sampleCount, source: source, limits: limits)
        }
        guard limits.usesShortcuts else { return }
        if track.chunkRuns.count > limits.wholeRows {
            if track.formats.count > 1 {
                chunkWay = .refused("several descriptions")
            } else if case .fixed = track.sizes {
                chunkWay = .refused("samples of one size")
            } else if let chunkLengths {
                fit = MP4ChunkFit(lengths: chunkLengths, track: track, source: source)
            } else {
                chunkWay = .refused("a track that cannot be read")
            }
        }
        if let table = track.compositions, table.count > limits.wholeRows {
            do {
                guard self.times.fixedDuration ?? 0 > 0 else { throw ShortcutRefusal("the times are uneven") }
                order = try AVCPictureOrder(descriptions: track.descriptions)
            } catch let refusal as ShortcutRefusal {
                orderWay = .refused(refusal.reason)
            } catch let error as MP4Error {
                orderWay = .refused("\(error)")
            }
        }
    }

    /// The samples of a range, in the order in which they are decoded. Numbers outside the track are left out.
    func samples(_ range: Range<Int>) async throws -> [MP4Sample] {
        let range = range.clamped(to: 0..<track.sampleCount)
        guard !range.isEmpty else { return [] }
        guard range.count <= Self.mostSamples else { throw MP4Error.tooLarge("\(range.count) samples at once") }
        let data = try await places(of: range)
        let offsets = try await offsets(of: range, places: data)
        var key = keyframes?.countBelow(range.lowerBound) ?? 0
        return zip(times.rows(range), data).enumerated().map { index, row in
            let number = range.lowerBound + index
            var isKey = true
            if let keyframes {
                isKey = key < keyframes.count && keyframes[key] == number
                if isKey { key += 1 }
            }
            return MP4Sample(number: number, time: row.0.time, duration: row.0.duration, offset: offsets.isEmpty ? 0 : offsets[index],
                             place: row.1.place, size: Int(row.1.size), isKey: isKey, description: row.1.description)
        }
    }

    /// The last keyframe that is not after a sample. The first sample when there is none.
    nonisolated func keyframe(atOrBefore sample: Int) -> Int {
        guard let keyframes else { return max(0, min(sample, track.sampleCount - 1)) }
        let count = keyframes.countUpTo(sample)
        return count > 0 ? keyframes[count - 1] : 0
    }

    /// The range, made longer at both ends so that it begins with a keyframe and ends before one.
    nonisolated func wholeGroups(around range: Range<Int>) -> Range<Int> {
        guard let keyframes else { return range }
        let next = keyframes.countBelow(range.upperBound)
        return keyframe(atOrBefore: range.lowerBound)..<(next < keyframes.count ? keyframes[next] : track.sampleCount)
    }
}

// MARK: - Opening

extension MP4SampleReader {
    private static func times(of track: MP4Track, from source: any ByteRangeReader) async throws -> MP4Times {
        guard track.times.count <= MP4Times.mostRows else { throw MP4Error.tooLarge("stts has \(track.times.count) rows") }
        return try MP4Times(words: try await track.times.words(0..<track.times.count, from: source), sampleCount: track.sampleCount)
    }

    private static func keyframes(of track: MP4Track, from source: any ByteRangeReader) async throws -> [Int]? {
        guard let table = track.keyframes else { return nil }
        guard table.count <= MP4Times.mostRows else { throw MP4Error.tooLarge("stss has \(table.count) rows") }
        let numbers = try await table.words(0..<table.count, from: source).map { Int($0) - 1 }.filter { $0 >= 0 && $0 < track.sampleCount }
        guard zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 }) else { throw MP4Error.damaged("stss is not in order") }
        return numbers
    }

    /// Old QuickTime files count sound that way: every sample has the size 1, whatever it really takes. The places inside a chunk
    /// would be wrong.
    private static func checkSound(_ track: MP4Track) throws {
        guard track.kind == .sound, track.sizes == .fixed(1), track.sampleCount > 0 else { return }
        let list = MP4Bytes(track.descriptions), version = try list.u16(32), channels = try list.u16(40), bits = try list.u16(42)
        let isPlain = ["raw ", "twos", "sowt", "NONE"].contains(track.formats.first ?? "")
        let isOneByte: Bool
        switch version {
        case 1: isOneByte = try list.u32(52) == list.u32(60)     // samples in a packet, and bytes in a packet of all channels
        case 0: isOneByte = isPlain ? channels * bits == 8 : channels == 1
        default: isOneByte = false
        }
        guard isOneByte else { throw MP4Error.unsupported("sound that is counted without its real size") }
    }
}
