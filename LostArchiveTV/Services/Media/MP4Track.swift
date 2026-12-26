//
//  MP4Track.swift
//  LostArchiveTV
//

import Foundation

/// What the index says about one track. Its large tables are only located.
struct MP4Track: Sendable {
    enum Kind: Equatable, Sendable { case picture, sound, other(String) }

    let id: Int
    let kind: Kind
    /// Units per second of all times of the track.
    let timescale: Int64
    /// The length that the header states. The samples can say otherwise.
    let statedDuration: Int64
    /// Codec tag of every entry in `stsd`, for example `avc1`.
    let formats: [String]
    let edits: MP4Edits
    let sampleCount: Int
    /// The boxes `tkhd` and `stsd` as they are, with their headers.
    let header: Data
    let descriptions: Data

    let sizes: MP4Sizes
    let times: MP4Table
    let keyframes: MP4Table?
    let compositions: MP4Table?
    let chunkRuns: MP4Table
    let chunks: MP4Table
    /// Subtracted from every position.
    let missingAtStart: Int64
}

/// Rows of a fixed size somewhere in the file.
struct MP4Table: Equatable, Sendable {
    let start: Int64
    let count: Int
    /// Bytes of a row.
    let width: Int

    var bytes: Int64 { Int64(count) * Int64(width) }

    func place(of rows: Range<Int>) -> Range<Int64> {
        start + Int64(rows.lowerBound) * Int64(width)..<start + Int64(rows.upperBound) * Int64(width)
    }

    func words(_ rows: Range<Int>, from source: any ByteRangeReader) async throws -> [UInt32] {
        MP4Bytes.words(try await source.exactly(place(of: rows)))
    }
}

/// The sizes of the samples: one for all (`stsz`), or a row for each (`stsz`, `stz2`).
enum MP4Sizes: Equatable, Sendable {
    case fixed(Int)
    case rows(start: Int64, bits: Int)

    func read(_ samples: Range<Int>, from source: any ByteRangeReader) async throws -> [Int64] {
        switch self {
        case .fixed(let size):
            return Array(repeating: Int64(size), count: samples.count)
        case .rows(let start, let bits):
            let first = Int64(samples.lowerBound) * Int64(bits) / 8, last = (Int64(samples.upperBound) * Int64(bits) + 7) / 8
            let data = try await source.exactly(start + first..<start + last)
            if bits == 32 { return MP4Bytes.words(data).map(Int64.init) }
            let odd = samples.lowerBound % 2
            return data.withUnsafeBytes { raw in
                (0..<samples.count).map { index in
                    switch bits {
                    case 16: Int64(raw[2 * index]) << 8 | Int64(raw[2 * index + 1])
                    case 8: Int64(raw[index])
                    default: Int64((index + odd) % 2 == 0 ? raw[(index + odd) / 2] >> 4 : raw[(index + odd) / 2] & 15)
                    }
                }
            }
        }
    }
}

/// Which part of a track is shown, and when (`elst`). Times are in units of the track.
enum MP4Edits: Equatable, Sendable {
    /// The film shows `delay` of nothing and then the track from `start` on, for `length` or to its end. A sample is on screen
    /// at its own time minus `start` plus `delay`.
    case single(delay: Int64, start: Int64, length: Int64?)
    /// Pieces in another order, or at another speed.
    case several

    static let none = MP4Edits.single(delay: 0, start: 0, length: nil)

    /// - Parameter film: units per second of the film, and its length. Pieces behind its end are not shown, and films exist that
    ///   list their whole picture a second time there.
    init(_ data: Data, timescale: Int64, film: (timescale: Int64, length: Int64)) throws {
        let movieTimescale = film.timescale
        var shown: Int64 = 0
        let list = MP4Bytes(data), wide = try list.u8(0) == 1, count = try list.u32(4), row = wide ? 20 : 12
        guard count <= (list.count - 8) / row else { throw MP4Error.damaged("elst has \(count) rows") }
        var delay: Int64 = 0, start: Int64?, length: Int64 = 0
        for index in 0..<count {
            let at = 8 + index * row
            if start != nil, film.length > 0, shown >= film.length { break }
            let stated = try wide ? list.u64(at) : Int64(list.u32(at))
            shown = try Checked.sum(shown, stated)
            let long = try Checked.scaled(stated, by: timescale, over: movieTimescale)
            let from = try wide ? list.i64(at + 8) : Int64(list.i32(at + 4))
            if from < 0 {
                // Nothing is shown. In front of the film that delays it, between pieces it is a gap.
                if start != nil { if index == count - 1 { break } else { self = .several; return } }
                delay = try Checked.sum(delay, long)
                continue
            }
            guard try list.u32(at + row - 4) == 0x10000 else { self = .several; return }
            if let start {
                // Two pieces that follow each other in the track are one. The two clocks can round differently.
                let next = try Checked.time(Checked.sum(start, length))
                guard length > 0, abs(try Checked.time(from) - next) <= 1 + timescale / movieTimescale else { self = .several; return }
                length = try Checked.sum(length, long)
            } else {
                start = from
                length = long
            }
        }
        self = .single(delay: try Checked.time(delay), start: try Checked.time(start ?? 0), length: length > 0 ? length : nil)
    }
}
