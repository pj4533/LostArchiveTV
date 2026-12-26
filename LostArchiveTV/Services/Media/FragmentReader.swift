//
//  FragmentReader.swift
//  LostArchiveTV
//

import Foundation

/// What is in the fragments that this app makes, whoever wrote them: `FragmentWriter` or the packager.
struct FragmentReader {
    struct Sample {
        let duration: Int64
        let size: Int
        let isKey: Bool
        /// From when it is decoded until it is shown.
        let offset: Int64
    }

    /// Samples of one track that follow each other.
    struct Run {
        let track: Int
        /// When the first one is decoded, in units of the track.
        let time: Int64
        let samples: [Sample]
        /// Where their bytes are in the piece.
        let bytes: Range<Int>
    }

    struct Box {
        let type: String
        let whole: Range<Int>
        let body: Range<Int>
    }

    /// Values for what a run does not state.
    private struct Usual {
        var duration = 0, size = 0, flags = 0
    }

    private var usual: [Int: Usual] = [:]

    /// - Parameter header: `ftyp` and `moov`.
    init(header: Data) throws {
        let bytes = MP4Bytes(header)
        for movie in try Self.boxes(bytes) where movie.type == "moov" {
            for extends in try Self.boxes(bytes, in: movie.body) where extends.type == "mvex" {
                for box in try Self.boxes(bytes, in: extends.body) where box.type == "trex" {
                    let start = box.body.lowerBound
                    usual[try bytes.u32(start + 4)] = Usual(duration: try bytes.u32(start + 12), size: try bytes.u32(start + 16), flags: try bytes.u32(start + 20))
                }
            }
        }
    }

    /// The boxes that follow each other in a part of the data.
    static func boxes(_ bytes: MP4Bytes, in range: Range<Int>? = nil) throws -> [Box] {
        let range = range ?? 0..<bytes.count
        var found: [Box] = [], place = range.lowerBound
        while place + 8 <= range.upperBound {
            var length = Int64(try bytes.u32(place)), head = 8
            if length == 1 {
                length = try bytes.u64(place + 8)
                head = 16
            }
            guard length >= head, length <= range.upperBound - place else { throw MP4Error.damaged("a box in a fragment") }
            found.append(Box(type: try bytes.tag(place + 4), whole: place..<place + Int(length), body: place + head..<place + Int(length)))
            place += Int(length)
        }
        return found
    }

    func runs(of piece: Data) throws -> [Run] {
        let bytes = MP4Bytes(piece)
        var runs: [Run] = []
        for fragment in try Self.boxes(bytes) where fragment.type == "moof" {
            for track in try Self.boxes(bytes, in: fragment.body) where track.type == "traf" {
                runs += try self.runs(bytes, try Self.boxes(bytes, in: track.body), from: fragment.whole.lowerBound)
            }
        }
        return runs
    }

    private func runs(_ bytes: MP4Bytes, _ boxes: [Box], from fragment: Int) throws -> [Run] {
        guard let head = boxes.first(where: { $0.type == "tfhd" })?.body.lowerBound else { throw MP4Error.damaged("a fragment without tfhd") }
        let flags = try bytes.u32(head) & 0xFF_FFFF, id = try bytes.u32(head + 4)
        guard flags & 1 == 0 else { throw MP4Error.unsupported("a fragment with places in the file") }
        var usual = usual[id] ?? Usual(), place = head + 8
        func next() throws -> Int { defer { place += 4 }; return try bytes.u32(place) }
        if flags & 0x2 != 0 { _ = try next() }
        if flags & 0x8 != 0 { usual.duration = try next() }
        if flags & 0x10 != 0 { usual.size = try next() }
        if flags & 0x20 != 0 { usual.flags = try next() }

        guard let start = boxes.first(where: { $0.type == "tfdt" })?.body.lowerBound else { throw MP4Error.damaged("a fragment without tfdt") }
        var time = try bytes.u8(start) == 1 ? try bytes.u64(start + 4) : Int64(try bytes.u32(start + 4))
        var runs: [Run] = [], end = fragment
        for box in boxes where box.type == "trun" {
            let run = try Self.run(bytes, box.body, track: id, time: time, usual, from: fragment, after: end)
            time = try run.samples.reduce(time) { try Checked.sum($0, $1.duration) }
            end = run.bytes.upperBound
            if !run.samples.isEmpty { runs.append(run) }
        }
        return runs
    }

    private static func run(_ bytes: MP4Bytes, _ body: Range<Int>, track: Int, time: Int64, _ usual: Usual, from fragment: Int, after: Int) throws -> Run {
        let start = body.lowerBound, version = try bytes.u8(start), flags = try bytes.u32(start) & 0xFF_FFFF, count = try bytes.u32(start + 4)
        var place = start + 8, first = after, firstFlags: Int?
        if flags & 0x1 != 0 {
            first = fragment + (try bytes.i32(place))
            place += 4
        }
        if flags & 0x4 != 0 {
            firstFlags = try bytes.u32(place)
            place += 4
        }
        let fields = [0x100, 0x200, 0x400, 0x800].map { flags & $0 != 0 }, width = fields.count { $0 }
        guard count <= bytes.count, body.upperBound - place >= count * width * 4 else { throw MP4Error.damaged("a run is too short") }
        // Plain sound has a hundred thousand rows in a piece, so they are read at once
        let words = MP4Bytes.words(try bytes.part(place..<place + count * width * 4))
        var samples: [Sample] = [], next = 0, size = 0
        samples.reserveCapacity(count)
        for number in 0..<count {
            func value(_ field: Int, else usual: Int) -> Int {
                guard fields[field] else { return usual }
                defer { next += 1 }
                return Int(words[next])
            }
            let duration = value(0, else: usual.duration), bytes = value(1, else: usual.size)
            let marks = value(2, else: number == 0 ? firstFlags ?? usual.flags : usual.flags), offset = value(3, else: 0)
            samples.append(Sample(duration: Int64(duration), size: bytes, isKey: marks & 0x1_0000 == 0,
                                  offset: version == 0 ? Int64(offset) : Int64(Int32(truncatingIfNeeded: offset))))
            size += bytes
        }
        guard first >= 0, first <= bytes.count, size <= bytes.count - first else { throw MP4Error.cut("samples of a fragment") }
        return Run(track: track, time: time, samples: samples, bytes: first..<first + size)
    }
}
