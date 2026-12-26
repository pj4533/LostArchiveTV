//
//  RepeatedFilm.swift
//  LostArchiveTVTests
//

import Foundation
@testable import LATV

/// A long film with an index of megabytes: the four seconds of `carried-aac.mp4` again and again. Its picture turns white, and a tone
/// sounds, one and three seconds after every fourth second.
struct RepeatedFilm: Sendable {
    let data: Data
    let index: Range<Int>
    let seconds: Double
    /// Where the bytes of the pictures end and those of the sound begin. Nil when they lie next to each other.
    let split: Int?
    /// Where the keyframes begin. There is one every two seconds.
    let keyframes: [Int]

    static let secondsEach = 4.0

    /// Whether the film turns white at this moment.
    static func isFlash(_ time: Double) -> Bool {
        let place = time.truncatingRemainder(dividingBy: secondsEach)
        return [1, 3].contains { abs(place - $0) < 0.02 }
    }

    /// 100 minutes: 9 MB, with an index of 2 MB.
    static func long(isApart: Bool = false) async throws -> RepeatedFilm { try await (isApart ? apart : together).value }
    private static let together = Task { try await RepeatedFilm(times: 1500, isApart: false) }
    private static let apart = Task { try await RepeatedFilm(times: 1500, isApart: true) }

    /// - Parameters:
    ///   - ballast: bytes that mean nothing in every keyframe, for a film that is not small.
    ///   - soundAhead: so many packets of sound come before the pictures that they belong to. Each lasts 64 ms.
    ///   - isPlain: the sound is not compressed. Each of its 48,000 moments a second is a sample, and a packet is a chunk of them for
    ///     the tenth of a second that a picture lasts.
    ///   - pause: packets of sound that are missing in the middle. The one before lasts until the next one, as in real films.
    ///   - hasHoles: in every fourth second there are five holes of 1.4 packets, as where a recording lost some. The sound has its place
    ///     wherever there is any.
    init(times: Int, isApart: Bool = false, ballast: Int = 0, hasIndexAtEnd: Bool = false, soundAhead: Int = 0, isPlain: Bool = false, pause: Range<Int> = 0..<0,
         hasHoles: Bool = false) async throws {
        let clip = try Data(contentsOf: try MP4Suites.MP4IndexTests.clip("carried-aac.mp4")), index = try await MP4Suites.MP4IndexTests.open(clip)
        guard index.tracks.count == 2, index.tracks[0].kind == .picture else { throw MP4Error.damaged("not the expected clip") }
        let pictures = try await index.reader(for: index.tracks[0]).samples(0..<Int.max)
        let packets = try await index.reader(for: index.tracks[1]).samples(0..<Int.max)
        func bytes(_ sample: MP4Sample) -> Data { clip.subdata(in: Int(sample.place)..<Int(sample.place) + sample.size) }
        let nothing = ballast > 0 ? MP4Build.number(ballast + 2, 4) + Data([12]) + Data(repeating: 0xFF, count: ballast) + Data([0x80]) : Data()
        let pictureBytes = pictures.map { bytes($0) + ($0.isKey ? nothing : Data()) }, packetBytes = isPlain ? (0..<40).map(Self.plainSound) : packets.map(bytes)

        // Four seconds are 62.5 packets of sound, so every other time there is one more
        var order: [(isPicture: Bool, number: Int)] = [], later: [(isPicture: Bool, number: Int)] = [], keys: [Int] = [], offsets: [Int] = []
        for time in 0..<times {
            let count = isPlain ? 40 : time % 2 == 0 ? 62 : 63
            for (number, picture) in pictures.enumerated() {
                if picture.isKey { keys.append(offsets.count + 1) }
                offsets.append(Int(picture.offset))
                order.append((true, number))
                let some = (count * number / pictures.count..<count * (number + 1) / pictures.count).map { (false, $0) }
                if isApart { later += some } else { order += some }
            }
        }
        order += later
        if soundAhead > 0 {
            // The first ones go to the front, and each of the others to where an earlier one was
            let sounds = order.filter { !$0.isPicture }
            var next = soundAhead
            order = sounds.prefix(soundAhead) + order.compactMap { sample in
                guard !sample.isPicture else { return sample }
                defer { next += 1 }
                return next < sounds.count ? sounds[next] : nil
            }
        }

        // How long each packet lasts until the next one, in packets, and which are gone
        var lasting: [Double] = [], gone = Set(pause)
        if hasHoles {
            for time in 0..<times {
                // Between the tone after the first second and the one after the third
                var number = 125 * time / 2 + 21
                for missing in [1, 1, 2, 1, 2] {
                    number += 1
                    gone.formUnion(number + 1...number + missing)
                    number += missing + 1
                }
            }
        }
        var number = -1
        order.removeAll { sample in
            guard !sample.isPicture else { return false }
            number += 1
            guard gone.contains(number) else { lasting.append(1); return false }
            if !hasHoles { lasting[lasting.count - 1] += 1 } else if !gone.contains(number - 1) { lasting[lasting.count - 1] = 2.4 }
            return true
        }

        func moov(_ start: Int) -> (Data, [[Int]]) {
            var place = start, places: [[Int]] = [[], []], sizes: [[Int]] = [[], []]
            for sample in order {
                let track = sample.isPicture ? 0 : 1, size = sample.isPicture ? pictureBytes[sample.number].count : packetBytes[sample.number].count
                places[track].append(place)
                sizes[track].append(size)
                place += size
            }
            let sync = MP4Writer.table("stss", keys.count, keys), shown = MP4Writer.table("ctts", offsets.count, offsets.flatMap { [1, $0] })
            let tracks = zip(index.tracks, [sync + shown, Data()]).enumerated().map { number, row in
                let (track, extra) = row, count = sizes[number].count
                let isPlain = isPlain && number == 1, samples = isPlain ? count * Self.plainChunk : count, unit = isPlain ? 48_000 : Int(track.timescale)
                let duration = isPlain ? 1 : Int(number == 0 ? pictures[0].duration : packets[0].duration), start = number == 0 ? pictures[0].offset : isPlain ? 0 : 1024
                let list = isPlain ? Data() : Data(MP4Writer.table("    ", 0, sizes[number]).dropFirst(16))
                let rows = lasting.reduce(into: [(count: Int, duration: Int)]()) { rows, packets in
                    let long = Int((packets * Double(duration)).rounded())
                    if rows.last?.duration == long { rows[rows.count - 1].count += 1 } else { rows.append((1, long)) }
                }
                let durations = number == 0 || isPlain ? MP4Writer.table("stts", 1, [samples, duration])
                    : MP4Writer.table("stts", rows.count, rows.flatMap { [$0.count, $0.duration] })
                let tables = MP4Build.box("stbl", isPlain ? Self.plainDescription : track.descriptions, durations, extra,
                                          MP4Writer.table("stsc", 1, [1, samples / count, 1]),
                                          MP4Build.full("stsz", MP4Build.number(isPlain ? 2 : 0, 4), MP4Build.number(samples, 4), list),
                                          MP4Writer.table("stco", count, places[number]))
                let head = MP4Build.full("mdhd", Data(count: 8), MP4Build.number(unit, 4), MP4Build.number((samples + (number == 0 ? 0 : gone.count)) * duration, 4), Data(count: 4))
                let handler = MP4Build.full("hdlr", Data(count: 4), Data((number == 0 ? "vide" : "soun").utf8), Data(count: 13))
                let place = MP4Build.box("dinf", MP4Build.full("dref", MP4Build.number(1, 4), MP4Build.full("url ", flags: 1)))
                let kind = number == 0 ? MP4Build.full("vmhd", flags: 1, Data(count: 8)) : MP4Build.full("smhd", Data(count: 4))
                let edits = MP4Build.box("edts", MP4Build.full("elst", MP4Build.number(1, 4), MP4Build.number(times * 4000, 4), MP4Build.number(Int(start), 4), MP4Build.number(0x10000, 4)))
                return MP4Build.box("trak", track.header, edits, MP4Build.box("mdia", head, handler, MP4Build.box("minf", kind, place, tables)))
            }
            let movie = MP4Build.full("mvhd", Data(count: 8), MP4Build.number(1000, 4), MP4Build.number(times * 4000, 4), MP4Build.number(0x10000, 4), Data(count: 76))
            return (MP4Build.box("moov", [movie] + tracks), places)
        }
        let type = MP4Build.box("ftyp", Data("isom".utf8), Data(count: 4), Data("isommp42".utf8))
        let start = type.count + (hasIndexAtEnd ? 0 : moov(0).0.count) + 8, (made, places) = moov(start)
        var data = hasIndexAtEnd ? type : type + made
        let media = order.reduce(0) { $0 + ($1.isPicture ? pictureBytes[$1.number].count : packetBytes[$1.number].count) }
        data.append(MP4Build.number(media + 8, 4) + Data("mdat".utf8))
        data.reserveCapacity(data.count + media)
        for sample in order { data.append(sample.isPicture ? pictureBytes[sample.number] : packetBytes[sample.number]) }
        let indexStart = hasIndexAtEnd ? data.count : type.count
        if hasIndexAtEnd { data.append(made) }
        self.index = indexStart..<indexStart + made.count
        self.data = data
        keyframes = keys.map { places[0][$0 - 1] }
        seconds = Double(times) * Self.secondsEach
        split = isApart ? places[1].first : nil
    }

    // MARK: - Sound that is not compressed

    static let plainChunk = 4800

    /// One channel of 16 bits. The clip has its tones for a fifth of a second.
    private static let plainDescription = MP4Build.full("stsd", MP4Build.number(1, 4), MP4Build.box("sowt", Data(count: 6), MP4Build.number(1, 2), Data(count: 8),
                                                                                                    MP4Build.number(1, 2), MP4Build.number(16, 2), Data(count: 4), MP4Build.number(48_000 << 16, 4)))

    /// A tenth of a second. Where there is no tone, the samples count softly, so that each place of the film can be told from others.
    static func plainSound(_ chunk: Int) -> Data {
        let isTone = [10, 11, 30, 31].contains(chunk)
        return (0..<plainChunk).reduce(into: Data(capacity: 2 * plainChunk)) { data, number in
            let value = isTone ? Int16(16_000 * cos(Double(number) * 2 * .pi * 1000 / 48_000)) : Int16((chunk * 7 + number) % 97)
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
    }
}
