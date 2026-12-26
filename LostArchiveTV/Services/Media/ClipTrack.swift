//
//  ClipTrack.swift
//  LostArchiveTV
//

import Foundation

/// One track of a clip that is being written: what the film says about it, and the tables of the samples written so far.
struct ClipTrack {
    let id: Int
    let isPicture: Bool
    let timescale: Int64
    /// `tkhd`, `hdlr` and what `minf` has besides the tables, as the film has them.
    private let head: Data
    private let handler: Data
    private let media: [Data]
    /// `stsd`: the kind of picture or sound.
    private let kinds: Data

    /// Equal values in a row, as the tables of a file have them. Plain sound has 48,000 samples a second.
    private struct Rows {
        var rows: [(count: Int, value: Int64)] = []

        mutating func add(_ value: Int64) {
            if let last = rows.last, last.value == value { rows[rows.count - 1].count += 1 } else { rows.append((1, value)) }
        }
    }

    private(set) var count = 0
    private var durations = Rows()
    private var offsets = Rows()
    private var sizes = Rows()
    /// Numbers of the keyframes, from 1.
    private var keys: [Int] = []
    private var chunks: [(place: Int64, count: Int)] = []
    /// When the first sample is decoded.
    private var began: Int64 = 0
    /// When the last one is, and how long it lasts by itself.
    private var last: (time: Int64, duration: Int64) = (0, 0)
    /// When each picture of the first piece is shown.
    private(set) var firstShown: [Int64] = []
    private(set) var shownFrom = Int64.max
    private(set) var shownTo = Int64.min

    /// - Parameter track: the box `trak` of a header for fragments.
    init(_ bytes: MP4Bytes, _ track: FragmentReader.Box) throws {
        func inside(_ box: FragmentReader.Box) throws -> [String: FragmentReader.Box] {
            Dictionary(try FragmentReader.boxes(bytes, in: box.body).map { ($0.type, $0) }) { first, _ in first }
        }
        func needed(_ type: String, _ boxes: [String: FragmentReader.Box]) throws -> FragmentReader.Box {
            guard let box = boxes[type] else { throw MP4Error.damaged("no \(type) in the header") }
            return box
        }
        let parts = try inside(track), content = try inside(try needed("mdia", parts)), info = try needed("minf", content)
        let tkhd = try needed("tkhd", parts), mdhd = try needed("mdhd", content).body.lowerBound, hdlr = try needed("hdlr", content)
        id = try bytes.u32(tkhd.body.lowerBound + (try bytes.u8(tkhd.body.lowerBound) == 1 ? 20 : 12))
        timescale = Int64(try bytes.u32(mdhd + (try bytes.u8(mdhd) == 1 ? 20 : 12)))
        guard timescale > 0, tkhd.whole.count >= 92 else { throw MP4Error.damaged("a track without a clock") }
        isPicture = try bytes.tag(hdlr.body.lowerBound + 8) == "vide"
        head = try bytes.part(tkhd.whole)
        handler = try bytes.part(hdlr.whole)
        media = try FragmentReader.boxes(bytes, in: info.body).filter { $0.type != "stbl" }.map { try bytes.part($0.whole) }
        kinds = try bytes.part(try needed("stsd", try inside(try needed("stbl", try inside(info)))).whole)
    }

    // MARK: - Samples

    /// - Parameters:
    ///   - place: where the bytes of the run are in the clip.
    ///   - isFirst: the run belongs to the first piece.
    mutating func add(_ run: FragmentReader.Run, at place: Int64, isFirst: Bool) {
        var time = run.time
        for sample in run.samples {
            // Decoding never goes back. When a sample is shown does not change by this
            let decoded = count == 0 ? time : max(time, last.time), shown = time + sample.offset
            if count == 0 { began = decoded } else { durations.add(decoded - last.time) }
            count += 1
            offsets.add(shown - decoded)
            sizes.add(Int64(sample.size))
            if isPicture {
                if sample.isKey { keys.append(count) }
                if isFirst { firstShown.append(shown) }
            }
            shownFrom = min(shownFrom, shown)
            shownTo = max(shownTo, shown + sample.duration)
            last = (decoded, sample.duration)
            time += sample.duration
        }
        chunks.append((place, run.samples.count))
    }

    // MARK: - The box

    /// The box `trak`. Nil when nothing of the track lies between the two times.
    ///
    /// - Parameters:
    ///   - start, end: of the clip, in the seconds of the samples.
    ///   - clock: units of the movie per second.
    func box(from start: Double, to end: Double, clock: Int) -> Data? {
        let from = max(Int64((start * Double(timescale)).rounded()), shownFrom), to = min(Int64((end * Double(timescale)).rounded()), shownTo)
        guard count > 0, to > from else { return nil }
        func units(_ seconds: Double) -> Int { max(0, Int((seconds * Double(clock)).rounded())) }
        // What is decoded before the clip begins is hidden, and where the track begins later, nothing comes first
        let wait = units(Double(from) / Double(timescale) - start), length = units(Double(to - from) / Double(timescale))
        func edit(_ length: Int, _ media: Int) -> Data { MP4Build.number(length, 8) + MP4Build.number(media, 8) + MP4Build.number(0x10000, 4) }
        let edits = (wait > 0 ? edit(wait, -1) : Data()) + edit(length, Int(from - began))
        let list = MP4Build.full("elst", version: 1, MP4Build.number(wait > 0 ? 2 : 1, 4), edits)

        var head = [UInt8](head)
        let isLong = head[8] == 1, seconds = [UInt8](MP4Build.number(wait + length, isLong ? 8 : 4))
        head.replaceSubrange(isLong ? 36..<44 : 28..<32, with: seconds)

        let clock = MP4Build.full("mdhd", version: 1, Data(count: 16), MP4Build.number(Int(timescale), 4),
                                  MP4Build.number(Int(last.time - began + last.duration), 8), MP4Build.number(0x55C4, 2), Data(count: 2))
        return MP4Build.box("trak", Data(head), MP4Build.box("edts", list),
                            MP4Build.box("mdia", clock, handler, MP4Build.box("minf", media + [tables()])))
    }

    private func tables() -> Data {
        var durations = durations
        durations.add(last.duration)
        var boxes = [kinds, Self.table("stts", durations.rows)]
        if offsets.rows.contains(where: { $0.value != 0 }) { boxes.append(Self.table("ctts", version: 1, offsets.rows)) }
        if isPicture, keys.count < count { boxes.append(MP4Build.full("stss", MP4Build.number(keys.count, 4), Self.list(keys))) }

        var steps: [(first: Int, count: Int)] = []
        for (index, chunk) in chunks.enumerated() where steps.last?.count != chunk.count { steps.append((index + 1, chunk.count)) }
        boxes.append(MP4Build.full("stsc", MP4Build.number(steps.count, 4), Self.list(steps.flatMap { [$0.first, $0.count, 1] })))

        let isEven = sizes.rows.count == 1
        boxes.append(MP4Build.full("stsz", MP4Build.number(isEven ? Int(sizes.rows[0].value) : 0, 4), MP4Build.number(count, 4),
                                   isEven ? Data() : Self.list(sizes.rows.flatMap { [Int](repeating: Int($0.value), count: $0.count) })))
        var places = Data(capacity: chunks.count * 8)
        for chunk in chunks { places.append(MP4Build.number(Int(chunk.place), 8)) }
        boxes.append(MP4Build.full("co64", MP4Build.number(chunks.count, 4), places))
        if (try? MP4Bytes(kinds).tag(20)) == "mp4a" {
            // Every packet of AAC needs the one before it. Only with this note AVFoundation believes the edit list; without it, it takes
            // the first 2112 samples for the lead-in of an encoder and plays all sound that much too early.
            let kind = Data("roll".utf8), one = MP4Build.number(1, 4)
            boxes.append(MP4Build.full("sgpd", version: 1, kind, MP4Build.number(2, 4), one, MP4Build.number(-1, 2)))
            boxes.append(MP4Build.full("sbgp", kind, one, MP4Build.number(count, 4), one))
        }
        return MP4Build.box("stbl", boxes)
    }

    private static func table(_ type: String, version: Int = 0, _ rows: [(count: Int, value: Int64)]) -> Data {
        MP4Build.full(type, version: version, MP4Build.number(rows.count, 4), list(rows.flatMap { [$0.count, Int($0.value)] }))
    }

    private static func list(_ values: [Int]) -> Data {
        var data = Data(capacity: values.count * 4)
        for value in values { data.append32(Int64(value)) }
        return data
    }
}
