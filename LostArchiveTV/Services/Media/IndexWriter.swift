//
//  IndexWriter.swift
//  LostArchiveTV
//

import Foundation

/// Writes a new index (`moov`) for the part of a film that is there, from the index of the whole film.
struct IndexWriter {
    /// Less picture than this is not a film. Uploads exist of which only the sound and the last black pictures arrived.
    static let fewSeconds = 2.0
    /// A chunk is a stretch of one track without a gap. Not too long, because readers add up the sizes in it.
    private static let mostInChunk = 64

    let index: MP4Index
    /// The bytes that can be used, in the positions of `index`.
    let usable: Range<Int64>
    let content: any ByteRangeReader

    private struct Track {
        let track: MP4Track
        let stretches: [MP4Stretch]
        /// What the film begins with, in the time of the track.
        let start: Int64
    }

    /// The whole restored file: a header, the new index, and the data as it is.
    ///
    /// - Throws: `MP4Error` when too little of the picture is there, or when the index does not fit the file.
    func restored(_ damage: RestoredFile.Damage) async throws -> RestoredFile {
        guard !index.unreadable.contains(where: { $0.kind == .picture || $0.kind == .sound || $0.kind == nil }) else {
            throw index.unreadable.first?.error ?? MP4Error.damaged("a track that cannot be read")
        }
        let pictures = index.tracks.filter { $0.kind == .picture && $0.sampleCount > 0 }
        guard let picture = pictures.first(where: \.isEnabled) ?? pictures.first else { throw MP4Error.unsupported("no pictures") }
        let (first, begins) = try await self.first(picture)
        var tracks = [first]
        for sound in index.tracks where sound.kind == .sound && sound.sampleCount > 0 {
            let part = try await self.part(of: sound, from: begins)
            if !part.stretches.isEmpty { tracks.append(part) }
        }

        let used = tracks.flatMap(\.stretches)
        guard let low = used.map(\.place).min(), let high = used.map(\.endPlace).max() else { throw MP4Error.cut("everything") }
        let front = MP4Build.box("ftyp", Data("isom".utf8), MP4Build.number(0x200, 4), Data("isomiso2mp41".utf8))
        // The positions do not change the length of the index, so it is written twice
        let length = try box(tracks, moving: 0).count
        let head = Int64(front.count + length + 16)
        let data = front + (try box(tracks, moving: head - low)) + MP4Build.number(1, 4) + Data("mdat".utf8) + MP4Build.number(Int(high - low) + 16, 8)
        return RestoredFile(damage, [.made(data), .original(low..<high)], content: content)
    }

    // MARK: - What is there

    private func isHere(_ sample: MP4Sample) -> Bool {
        sample.place >= usable.lowerBound && Int64(sample.size) <= usable.upperBound - sample.place
    }

    /// The pictures from the first keyframe on that is there, and when the film begins, in seconds.
    private func first(_ track: MP4Track) async throws -> (Track, Double) {
        let samples = try await reader(track).samples(0..<track.sampleCount)
        guard let first = samples.firstIndex(where: { $0.isKey && $0.size > 0 && isHere($0) }) else { throw MP4Error.cut("every keyframe") }
        let here = Array(samples[first...].prefix(while: isHere))
        try await check(here, of: track)
        let start = here[0].time + here[0].offset, end = here.reduce(start) { max($0, $1.time + $1.offset + $1.duration) }
        let seconds = Double(end - start) / Double(track.timescale)
        // A film can be that short, but not what is left of a longer one
        guard seconds >= Self.fewSeconds || first == 0 else { throw MP4Error.cut("all pictures but the last \(here.count)") }
        let (delay, begin) = try shift(track)
        return (Track(track: track, stretches: here.map { MP4Stretch(first: $0, count: 1) }, start: start), Double(start - begin + delay) / Double(track.timescale))
    }

    private func part(of track: MP4Track, from seconds: Double) async throws -> Track {
        let (delay, begin) = try shift(track), start = try Checked.whole(seconds * Double(track.timescale)) + begin - delay
        // Sound before the picture is not played: there would be nothing to see
        return Track(track: track, stretches: MP4Stretch.rest(of: try await reader(track).stretches(), after: start, within: usable), start: start)
    }

    private func reader(_ track: MP4Track) async throws -> MP4SampleReader {
        try await index.reader(for: track, limits: MP4Limits(usesShortcuts: false))
    }

    private func shift(_ track: MP4Track) throws -> (delay: Int64, start: Int64) {
        guard case .single(let delay, let start, _) = track.edits else { throw MP4Error.unsupported("a film with several edits") }
        return (delay, start)
    }

    /// How much is missing was worked out, so it is looked at: the lengths of the units in a picture have to fill it exactly.
    private func check(_ samples: [MP4Sample], of track: MP4Track) async throws {
        guard let lengthBytes = try Self.lengthBytes(track) else { throw MP4Error.unsupported("pictures whose place cannot be checked") }
        for sample in [samples.first, samples[samples.count / 2], samples.last].compactMap({ $0 }) where sample.size > 0 {
            guard sample.size <= IndexedFilm.mostSample else { throw MP4Error.tooLarge("picture \(sample.number) with \(sample.size) bytes") }
            let data = MP4Bytes(try await content.exactly(sample.place..<sample.place + Int64(sample.size)))
            var place = 0
            while place < data.count {
                let length = try (0..<lengthBytes).reduce(0) { $0 << 8 | (try data.u8(place + $1)) }
                guard length > 0, length <= data.count - place - lengthBytes else { throw MP4Error.damaged("picture \(sample.number) is not where the index says") }
                place += lengthBytes + length
            }
        }
    }

    /// How long the numbers are that stand in front of the units of H.264 and HEVC. Nil for other pictures.
    private static func lengthBytes(_ track: MP4Track) throws -> Int? {
        for (type, place) in [("avcC", 4), ("hvcC", 21)] {
            if let box = track.descriptions.range(of: Data(type.utf8)) {
                return (try MP4Bytes(track.descriptions).u8(box.upperBound - track.descriptions.startIndex + place) & 3) + 1
            }
        }
        return nil
    }

    // MARK: - Writing

    private func box(_ tracks: [Track], moving: Int64) throws -> Data {
        let seconds = tracks.map(Self.seconds).max() ?? 0
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].reduce(Data()) { $0 + MP4Build.number($1, 4) }
        let length = Int(try Checked.whole(seconds * 1000)), movie = MP4Build.full("mvhd", Data(count: 8), MP4Build.number(1000, 4), MP4Build.number(length, 4), MP4Build.number(0x10000, 4),
                                  MP4Build.number(0x100, 2), Data(count: 10), matrix, Data(count: 24), MP4Build.number(0xFFFF_FFFF, 4))
        return MP4Build.box("moov", [movie] + (try tracks.map { try Self.box($0, moving: moving) }))
    }

    private static func seconds(_ part: Track) -> Double {
        let end = part.stretches.reduce(part.start) { max($0, $1.endTime) }
        return Double(end - part.start) / Double(part.track.timescale)
    }

    private static func box(_ part: Track, moving: Int64) throws -> Data {
        let track = part.track, isPicture = track.kind == .picture
        var head = [UInt8](track.header)
        guard head.count >= 92, let zero = part.stretches.first?.first.time else { throw MP4Error.damaged("tkhd is too short") }
        let isLong = head[8] == 1, length = Int(try Checked.whole(seconds(part) * 1000))
        for (index, byte) in zip(isLong ? 36..<44 : 28..<32, MP4Build.number(length, isLong ? 8 : 4)) { head[index] = byte }

        let duration = part.stretches.reduce(0) { $0 + Int64($1.count) * $1.first.duration }
        // The film begins inside the first packet of sound, or with the first picture that is shown
        let silence = Int(try Checked.whole(Double(zero - part.start) / Double(track.timescale) * 1000))
        let edits = MP4Build.box("edts", part.start < zero
            ? MP4Build.full("elst", MP4Build.number(2, 4), row(silence, -1), row(length, 0))
            : MP4Build.full("elst", MP4Build.number(1, 4), row(length, Int(part.start - zero))))
        let mediaHeader = MP4Build.full("mdhd", version: 1, Data(count: 16), MP4Build.number(Int(track.timescale), 4), MP4Build.number(Int(duration), 8),
                                        MP4Build.number(0x55C4, 2), Data(count: 2))
        let handler = MP4Build.full("hdlr", Data(count: 4), Data((isPicture ? "vide" : "soun").utf8), Data(count: 13))
        let kind = isPicture ? MP4Build.full("vmhd", flags: 1, Data(count: 8)) : MP4Build.full("smhd", Data(count: 4))
        let place = MP4Build.box("dinf", MP4Build.full("dref", MP4Build.number(1, 4), MP4Build.full("url ", flags: 1)))
        return MP4Build.box("trak", Data(head), edits, MP4Build.box("mdia", mediaHeader, handler, MP4Build.box("minf", kind, place, tables(part, moving: moving))))
    }

    private static func row(_ length: Int, _ start: Int) -> Data {
        MP4Build.number(length, 4) + MP4Build.number(start, 4) + MP4Build.number(0x10000, 4)
    }

    private static func tables(_ part: Track, moving: Int64) -> Data {
        let stretches = part.stretches, isPicture = part.track.kind == .picture, count = stretches.reduce(0) { $0 + $1.count }
        var chunks: [(place: Int64, count: Int, description: Int)] = [], next: Int64 = -1
        for stretch in stretches {
            if let last = chunks.last, stretch.place == next, last.count + stretch.count <= mostInChunk, last.description == stretch.first.description {
                chunks[chunks.count - 1].count += stretch.count
            } else {
                chunks.append((stretch.place, stretch.count, stretch.first.description))
            }
            next = stretch.endPlace
        }
        var chunkRuns: [[Int64]] = []
        for (number, chunk) in chunks.enumerated() where chunkRuns.last.map({ $0[1] != Int64(chunk.count) || $0[2] != Int64(chunk.description) }) ?? true {
            chunkRuns.append([Int64(number + 1), Int64(chunk.count), Int64(chunk.description)])
        }
        let sizes: (one: Int, each: Data)
        if case .fixed(let size) = part.track.sizes { sizes = (size, Data()) } else { sizes = (0, rows(stretches.map { [Int64($0.first.size)] })) }
        var tables = [part.track.descriptions, table("stts", runs(stretches.map { ($0.count, $0.first.duration) })), table("stsc", chunkRuns),
                      MP4Build.full("stsz", MP4Build.number(sizes.one, 4), MP4Build.number(count, 4), sizes.each),
                      table("co64", chunks.map { [($0.place + moving) >> 32, $0.place + moving] })]
        // Each picture is a stretch of its own
        if isPicture {
            if stretches.contains(where: { $0.first.offset != 0 }) { tables.append(table("ctts", version: 1, runs(stretches.map { (1, $0.first.offset) }))) }
            if stretches.contains(where: { !$0.first.isKey }) {
                tables.append(table("stss", stretches.enumerated().filter(\.element.first.isKey).map { [Int64($0.offset + 1)] }))
            }
        }
        return MP4Build.box("stbl", tables)
    }

    private static func runs(_ values: [(count: Int, value: Int64)]) -> [[Int64]] {
        var runs: [[Int64]] = []
        for (count, value) in values {
            if runs.last?[1] == value { runs[runs.count - 1][0] += Int64(count) } else { runs.append([Int64(count), value]) }
        }
        return runs
    }

    private static func table(_ type: String, version: Int = 0, _ list: [[Int64]]) -> Data {
        MP4Build.full(type, version: version, MP4Build.number(list.count, 4), rows(list))
    }

    private static func rows(_ list: [[Int64]]) -> Data {
        var data = Data(capacity: list.count * 12)
        for row in list { row.forEach { data.append32($0) } }
        return data
    }
}
