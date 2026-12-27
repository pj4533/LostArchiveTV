//
//  FragmentWriter.swift
//  LostArchiveTV
//

import Foundation

/// Writes a film as fragments (`moof` and `mdat`) with one common header. Samples are copied as they are.
///
/// The samples of a track lie in one run. With a run for each chunk of the file, AVPlayer refuses the fragment (-19602).
struct FragmentWriter: Sendable {
    struct Track: Sendable {
        let id: Int
        let isPicture: Bool
        let timescale: Int64
        let entry: SampleEntry
        /// The box `tkhd` of the film. It has the size and the rotation of the picture.
        let header: Data
        /// Added to the times of the samples.
        let shift: Int64
    }

    struct Run: Sendable {
        let track: Track
        var samples: [MP4Sample]
        /// When the last sample ends, in the time of the track.
        let end: Int64

        /// What all samples have in common, when they follow each other and are equally large and long.
        fileprivate var alike: (duration: Int64, size: Int)? {
            guard !track.isPicture, let first = samples.first, first.duration > 0, end - first.time == Int64(samples.count) * first.duration,
                  samples.allSatisfy({ $0.size == first.size && $0.duration == first.duration }) else { return nil }
            return (first.duration, first.size)
        }
    }

    /// Sound begins a little before the film, and pictures are decoded before they are shown. The times in a fragment cannot be
    /// negative, so all of them are later by this many seconds. AVPlayer begins to count at the first one.
    static let base: Int64 = 10

    let tracks: [Track]

    // MARK: - The header

    func header() throws -> Data {
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].reduce(Data()) { $0 + MP4Build.number($1, 4) }
        let movie = MP4Build.full("mvhd", Data(count: 8), MP4Build.number(1000, 4), Data(count: 4), MP4Build.number(0x10000, 4),
                                  MP4Build.number(0x100, 2), Data(count: 10), matrix, Data(count: 24), MP4Build.number(0xFFFF_FFFF, 4))
        let extends = tracks.map { MP4Build.full("trex", MP4Build.number($0.id, 4), MP4Build.number(1, 4), Data(count: 12)) }
        return MP4Build.box("ftyp", Data("iso6".utf8), MP4Build.number(1, 4), Data("iso6mp41".utf8))
            + MP4Build.box("moov", [movie] + (try tracks.map(Self.box)) + [MP4Build.box("mvex", extends)])
    }

    private static func box(_ track: Track) throws -> Data {
        // Its length has to go: the film is as long as its fragments. And the track has to be switched on.
        var head = [UInt8](track.header)
        guard head.count >= 92 else { throw MP4Error.damaged("tkhd is too short") }
        let isLong = head[8] == 1
        head[11] |= 3
        for index in isLong ? 36..<44 : 28..<32 { head[index] = 0 }

        let mediaHeader = MP4Build.full("mdhd", Data(count: 8), MP4Build.number(Int(track.timescale), 4), Data(count: 4), MP4Build.number(0x55C4, 2), Data(count: 2))
        let handler = MP4Build.full("hdlr", Data(count: 4), Data((track.isPicture ? "vide" : "soun").utf8), Data(count: 13))
        let kind = track.isPicture ? MP4Build.full("vmhd", flags: 1, Data(count: 8)) : MP4Build.full("smhd", Data(count: 4))
        let place = MP4Build.box("dinf", MP4Build.full("dref", MP4Build.number(1, 4), MP4Build.full("url ", flags: 1)))
        let tables = MP4Build.box("stbl", MP4Build.full("stsd", MP4Build.number(1, 4), track.entry.box),
                                  MP4Build.full("stts", Data(count: 4)), MP4Build.full("stsc", Data(count: 4)),
                                  MP4Build.full("stsz", Data(count: 8)), MP4Build.full("stco", Data(count: 4)))
        let edits = MP4Build.box("edts", MP4Build.full("elst", MP4Build.number(1, 4), Data(count: 8), MP4Build.number(0x10000, 4)))
        return MP4Build.box("trak", Data(head), edits, MP4Build.box("mdia", mediaHeader, handler, MP4Build.box("minf", kind, place, tables)))
    }

    // MARK: - Fragments

    /// The fragment without the bytes of its samples. They follow run by run, each in the order of its samples.
    static func head(piece: Int, runs: [Run]) throws -> Data {
        let runs = runs.filter { !$0.samples.isEmpty }
        let length = try index(piece: piece, runs: runs, firstByte: 0).count + 8
        let bytes = runs.reduce(0) { $0 + $1.samples.reduce(0) { $0 + $1.size } }
        guard bytes < Int(Int32.max) else { throw MP4Error.tooLarge("a fragment of \(bytes) bytes") }
        return try index(piece: piece, runs: runs, firstByte: length) + MP4Build.number(bytes + 8, 4) + Data("mdat".utf8)
    }

    private static func index(piece: Int, runs: [Run], firstByte: Int) throws -> Data {
        var parts = [MP4Build.full("mfhd", MP4Build.number(piece + 1, 4))], place = firstByte
        for run in runs {
            let track = run.track, time = (run.samples.first?.time ?? 0) + track.shift + base * track.timescale
            guard time >= 0 else { throw MP4Error.damaged("a sample long before the film") }
            if let (duration, size) = run.alike {
                // Every moment of uncompressed sound is a sample. With a row for each, AVPlayer needs longer to read a fragment than to play it
                parts.append(MP4Build.box("traf", MP4Build.full("tfhd", flags: 0x20018, MP4Build.number(track.id, 4), MP4Build.number(Int(duration), 4), MP4Build.number(size, 4)),
                                          MP4Build.full("tfdt", version: 1, MP4Build.number(Int(time), 8)),
                                          MP4Build.full("trun", version: 1, flags: 1, MP4Build.number(run.samples.count, 4), MP4Build.number(place, 4))))
                place += run.samples.count * size
                continue
            }
            // What a row holds: duration, size, and for pictures flags and the time until it is shown
            var rows = Data(capacity: run.samples.count * 16)
            for (index, sample) in run.samples.enumerated() {
                let next = index + 1 < run.samples.count ? run.samples[index + 1].time : run.end
                rows.append32(max(0, next - sample.time))
                rows.append32(Int64(sample.size))
                guard track.isPicture else { continue }
                rows.append32(sample.isKey ? 0x0200_0000 : 0x0101_0000)
                rows.append32(sample.offset)
            }
            parts.append(MP4Build.box("traf", MP4Build.full("tfhd", flags: 0x20000, MP4Build.number(track.id, 4)),
                                      MP4Build.full("tfdt", version: 1, MP4Build.number(Int(time), 8)),
                                      MP4Build.full("trun", version: 1, flags: track.isPicture ? 0xF01 : 0x301,
                                                    MP4Build.number(run.samples.count, 4), MP4Build.number(place, 4), rows)))
            place += run.samples.reduce(0) { $0 + $1.size }
        }
        return MP4Build.box("moof", parts)
    }
}
