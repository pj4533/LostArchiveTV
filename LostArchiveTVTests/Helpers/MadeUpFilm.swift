//
//  MadeUpFilm.swift
//  LostArchiveTVTests
//

import Foundation
@testable import LATV

/// An H.264 film with sound of any length, with an index as large as that of a real one. Its data exists only as far as somebody
/// reads it: the start of every picture is real, everything else is zeros. The samples are known because they were made here.
struct MadeUpFilm: Sendable {
    struct Options: Sendable {
        var pictures = 600
        var packets = 900
        /// Positions of 64 bits, and the film far behind the first 4 GB.
        var isWide = false
        /// Version 1 of the boxes that have one.
        var hasLongHeaders = false
        var pictureEdits: [(length: Int64, start: Int64)] = []
        /// Bytes that belong to nothing behind each chunk. No sizes add up to the length of a chunk then.
        var gap = 0
        /// Every sample is as long as every other. Then they fit into the chunks everywhere.
        var hasEqualSizes = false
        /// From this picture on every picture is shown so much later than its order says.
        var lateFrom: (picture: Int, by: Int)?
        /// Counts of the pictures as if one were missing in each group from this picture on.
        var countsJumpFrom: Int?
        /// Samples too many in the last row of `ctts`. Whoever counts from its end is wrong by that many.
        var surplusOffsets = 0
        /// The same for the samples in the last chunk of each track (`stsc`).
        var surplusInLastChunk = 0
        var hasUnevenTimes = false
        /// All pictures in one chunk.
        var isOneChunk = false
        /// One picture takes this many bytes. They exist only when somebody reads them.
        var largePicture: (number: Int, size: Int)?
    }

    let options: Options
    let index: Data
    let indexStart: Int64
    let size: Int64
    let pictures: [MP4Sample]
    let packets: [MP4Sample]
    /// What the headers of the pictures say.
    private let heads: [Head]

    private struct Head {
        let isIDR: Bool
        let isReference: Bool
        var count: Int
    }

    static let duration: Int64 = 1000

    init(_ options: Options = Options()) {
        self.options = options
        var random = Random(state: 7)
        // Groups of 24 to 60 pictures: a keyframe, then a picture that others refer to after each run of 0 to 3 that refer to it.
        var ranks: [Int] = [], keys: [Int] = [], heads: [Head] = []
        while ranks.count < options.pictures {
            let first = ranks.count, length = min(options.pictures - first, 24 + random.next(37))
            keys.append(first)
            ranks.append(first)
            heads.append(Head(isIDR: true, isReference: true, count: 0))
            var shown = 1
            while shown < length {
                let between = min(random.next(4), length - shown - 1)
                for (step, reference) in [(between, true)] + (0..<between).map({ ($0, false) }) {
                    ranks.append(first + shown + step)
                    heads.append(Head(isIDR: false, isReference: reference, count: 2 * (shown + step)))
                }
                shown += between + 1
            }
        }
        let count = ranks.count
        var time: Int64 = 0, times: [Int64] = [], durations: [Int64] = []
        for _ in 0..<count {
            times.append(time)
            durations.append(options.hasUnevenTimes ? 900 + Int64(random.next(200)) : Self.duration)
            time += durations[durations.count - 1]
        }
        times.append(time)

        // Chunks of picture and sound in turn, with a changing number of samples.
        let base: Int64 = 48 + (options.isWide ? 5 << 32 : 0)
        var place = base, pictures: [MP4Sample] = [], packets: [MP4Sample] = []
        var pictureChunks: [(place: Int64, count: Int)] = [], soundChunks: [(place: Int64, count: Int)] = []
        while pictures.count < count || packets.count < options.packets {
            let some = min(count - pictures.count, options.isOneChunk ? count : 1 + random.next(3))
            if some > 0 { pictureChunks.append((place, some)) }
            for _ in 0..<some {
                let number = pictures.count, isKey = heads[number].isIDR
                var size = options.hasEqualSizes ? 80 : (isKey ? 900 : 60) + random.next(300)
                if let large = options.largePicture, large.number == number { size = large.size }
                var offset = times[ranks[number]] + 2 * Self.duration - times[number]
                if let late = options.lateFrom, number >= late.picture { offset += Int64(late.by) }
                pictures.append(MP4Sample(number: number, time: times[number], duration: durations[number], offset: offset, place: place,
                                          size: size, isKey: isKey, description: 1))
                if let jump = options.countsJumpFrom, number >= jump, heads[number].count > 20 { heads[number].count += 2 }
                place += Int64(size)
            }
            place += Int64(options.gap)
            let packed = min(options.packets - packets.count, 1 + random.next(4))
            if packed > 0 { soundChunks.append((place, packed)) }
            for _ in 0..<packed {
                let number = packets.count, size = options.hasEqualSizes ? 40 : 90 + random.next(120)
                packets.append(MP4Sample(number: number, time: Int64(number) * 1024, duration: 1024, offset: 0, place: place, size: size,
                                         isKey: true, description: 1))
                place += Int64(size)
            }
            place += Int64(options.gap)
        }
        self.pictures = pictures
        self.packets = packets
        self.heads = heads
        indexStart = place
        let writer = MP4Writer(options: options)
        index = writer.index(pictures: pictures, pictureChunks: pictureChunks, packets: packets, soundChunks: soundChunks, keys: keys)
        size = place + Int64(index.count)
    }

    /// For small films only.
    func wholeFile() -> Data { bytes(0..<size) }

    func reader() -> CountingReader { CountingReader(size: size) { self.bytes($0) } }

    private func bytes(_ range: Range<Int64>) -> Data {
        var data = Data(count: range.count)
        func put(_ part: Data, at place: Int64) {
            let shared = range.clamped(to: place..<place + Int64(part.count))
            guard !shared.isEmpty else { return }
            data.replaceSubrange(Int(shared.lowerBound - range.lowerBound)..<Int(shared.upperBound - range.lowerBound),
                                 with: part.subdata(in: Int(shared.lowerBound - place)..<Int(shared.upperBound - place)))
        }
        let type = Data("ftypisom".utf8), length = indexStart - 32
        put(MP4Writer.number(32, 4) + type + Data(count: 20), at: 0)
        put(MP4Writer.number(1, 4) + Data("mdat".utf8) + MP4Writer.number(Int(length), 8), at: 32)
        put(index, at: indexStart)
        var low = 0, high = pictures.count
        while low < high {
            let middle = (low + high) / 2
            if pictures[middle].place + Int64(pictures[middle].size) <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        while low < pictures.count, pictures[low].place < range.upperBound {
            let head = heads[low]
            put(H264Writer.picture(size: pictures[low].size, idr: head.isIDR, reference: head.isReference, count: head.count), at: pictures[low].place)
            low += 1
        }
        return data
    }

    /// The same numbers in every run.
    struct Random {
        var state: UInt64
        mutating func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
    }
}

/// Writes the index of a made-up film.
struct MP4Writer {
    let options: MadeUpFilm.Options

    static func number(_ value: Int, _ width: Int) -> Data {
        Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - $0))) })
    }

    static func box(_ type: String, _ body: Data) -> Data { number(body.count + 8, 4) + Data(type.utf8) + body }

    static func table(_ type: String, _ rows: Int, _ numbers: [Int], width: Int = 4) -> Data {
        var body = Data(capacity: 8 + numbers.count * width)
        body.append(number(0, 4) + number(rows, 4))
        for value in numbers { for shift in stride(from: 8 * (width - 1), through: 0, by: -8) { body.append(UInt8(truncatingIfNeeded: value >> shift)) } }
        return box(type, body)
    }

    func index(pictures: [MP4Sample], pictureChunks: [(place: Int64, count: Int)], packets: [MP4Sample],
               soundChunks: [(place: Int64, count: Int)], keys: [Int]) -> Data {
        let sync = Self.table("stss", keys.count, keys.map { $0 + 1 })
        let film = track(1, "vide", timescale: 30_000, H264Writer.description, pictures, pictureChunks, extra: offsets(pictures) + sync,
                         edits: options.pictureEdits)
        let sound = packets.isEmpty ? Data() : track(2, "soun", timescale: 48_000, Self.soundDescription, packets, soundChunks, extra: Data(), edits: [])
        let zeros = Data(count: options.hasLongHeaders ? 16 : 8), length = Self.number(0, options.hasLongHeaders ? 8 : 4)
        let header = Self.box("mvhd", flags() + zeros + Self.number(1000, 4) + length + Data(count: 80))
        return Self.box("moov", header + film + sound)
    }

    private func flags() -> Data { Self.number(options.hasLongHeaders ? 1 << 24 : 0, 4) }

    private func track(_ id: Int, _ kind: String, timescale: Int, _ description: Data, _ samples: [MP4Sample],
                       _ chunks: [(place: Int64, count: Int)], extra: Data, edits: [(length: Int64, start: Int64)]) -> Data {
        let long = options.hasLongHeaders, dates = Data(count: long ? 16 : 8), lengthBytes = long ? 8 : 4
        let end = Int((samples.last?.time ?? 0) + (samples.last?.duration ?? 0))
        let header = Self.box("tkhd", flags() + dates + Self.number(id, 4) + Data(count: 4 + lengthBytes + 60))
        let mediaHeader = Self.box("mdhd", flags() + dates + Self.number(timescale, 4) + Self.number(end, lengthBytes) + Data(count: 4))
        let handler = Self.box("hdlr", Data(count: 8) + Data(kind.utf8) + Data(count: 13))
        let list = edits.isEmpty ? Data() : Self.box("edts", Self.box("elst", edits.reduce(flags() + Self.number(edits.count, 4)) {
            $0 + Self.number(Int($1.length), lengthBytes) + Self.number(Int($1.start), lengthBytes) + Self.number(0x10000, 4)
        }))
        var times: [Int] = [], runs: [Int] = []
        for sample in samples {
            if times.last == Int(sample.duration) { times[times.count - 2] += 1 } else { times += [1, Int(sample.duration)] }
        }
        var chunks = chunks
        if !chunks.isEmpty { chunks[chunks.count - 1].count += options.surplusInLastChunk }
        for (index, chunk) in chunks.enumerated() where index == 0 || chunks[index - 1].count != chunk.count { runs += [index + 1, chunk.count, 1] }
        let sizes = Self.box("stsz", Self.number(0, 8) + Self.number(samples.count, 4) + Self.table("    ", 0, samples.map(\.size)).dropFirst(16))
        let places = Self.table(options.isWide ? "co64" : "stco", chunks.count, chunks.map { Int($0.place) }, width: options.isWide ? 8 : 4)
        let tables = Self.box("stsd", Self.number(1, 8) + description) + Self.table("stts", times.count / 2, times) + extra
            + Self.table("stsc", runs.count / 3, runs) + sizes + places
        return Self.box("trak", header + list + Self.box("mdia", mediaHeader + handler + Self.box("minf", Self.box("stbl", tables))))
    }

    private func offsets(_ pictures: [MP4Sample]) -> Data {
        var rows: [Int] = []
        for picture in pictures {
            if rows.last == Int(picture.offset) { rows[rows.count - 2] += 1 } else { rows += [1, Int(picture.offset)] }
        }
        if options.surplusOffsets > 0 { rows[rows.count - 2] += options.surplusOffsets }
        return Self.table("ctts", rows.count / 2, rows)
    }

    private static let soundDescription = box("mp4a", Data(count: 6) + number(1, 2) + Data(count: 8) + number(2, 2) + number(16, 2)
        + Data(count: 4) + number(48_000 << 16, 4))
}

/// Just enough of H.264: a parameter set, and the first bytes of a picture.
enum H264Writer {
    private struct Bits {
        var bits: [UInt8] = []
        mutating func put(_ value: Int, _ count: Int) { for shift in (0..<count).reversed() { bits.append(UInt8(value >> shift & 1)) } }
        mutating func exp(_ value: Int) {
            let length = Int.bitWidth - (value + 1).leadingZeroBitCount
            put(0, length - 1)
            put(value + 1, length)
        }
        var data: Data {
            stride(from: 0, to: bits.count, by: 8).reduce(into: Data()) { data, start in
                data.append((0..<8).reduce(0) { $0 << 1 | (start + $1 < bits.count ? bits[start + $1] : 0) })
            }
        }
    }

    private static let countBits = 6

    /// The entry in `stsd`: main profile, frame numbers of 4 bits, picture counts of 6.
    static let description: Data = {
        var set = Bits()
        set.put(77, 8); set.put(0, 8); set.put(30, 8)
        for value in [0, 0, 0, countBits - 4, 4] { set.exp(value) }
        set.put(0, 1); set.exp(19); set.exp(14); set.put(1, 1); set.put(0b1001, 4)
        let bytes = Data([0x67]) + set.data
        let config = Data([1, 77, 0, 30, 0xFF, 0xE1]) + MP4Writer.number(bytes.count, 2) + bytes + Data([1, 0, 1, 0x68])
        let entry = Data(count: 6) + MP4Writer.number(1, 2) + Data(count: 70) + MP4Writer.box("avcC", config)
        return MP4Writer.box("avc1", entry)
    }()

    static func picture(size: Int, idr: Bool, reference: Bool, count: Int) -> Data {
        var slice = Bits()
        slice.exp(0); slice.exp(7); slice.exp(0); slice.put(0, 4)
        if idr { slice.exp(0) }
        slice.put(count & (1 << countBits - 1), countBits); slice.put(0b1011_0111, 8)
        return MP4Writer.number(size - 4, 4) + Data([(reference ? 0x60 : 0) | (idr ? 5 : 1)]) + slice.data
    }
}
