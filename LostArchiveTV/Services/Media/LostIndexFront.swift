//
//  LostIndexFront.swift
//  LostArchiveTV
//

import Foundation

/// A film with its index at the start, of which the first few hundred bytes were overwritten. What says where the samples of the first
/// track lie comes later in the index and is whole, and so are all other tracks. What is lost can be worked out from them.
///
/// Not known afterwards: the edits of the first track. Pictures begin with the first one that is shown, as in nearly all films. Of sound
/// the edits leave out the start-up of the encoder, so it can come 20 to 50 ms late.
struct LostIndexFront {
    let source: any ByteRangeReader
    let content: any ByteRangeReader
    let size: Int64

    private static let afterTracks: Set<String> = ["trak", "udta", "meta", "iods", "free", "uuid"]
    /// The boxes that are made anew, without anything in between.
    private static let leastBytes = 24 + 108 + 8 + 92 + 8 + 32 + 33

    func restored(_ head: MediaHead) async throws -> RestoredFile? {
        // In a small file all of the head is here, and with it an index that lost nothing
        guard head.find(Array("mvhd".utf8), from: 0) == nil else { return nil }
        var from = 0
        while let at = head.find(Array("minf".utf8), from: from) {
            from = at + 4
            if at >= 4, let file = try await restored(tablesAt: Int64(at - 4)) { return file }
        }
        return nil
    }

    private func restored(tablesAt place: Int64) async throws -> RestoredFile? {
        var boxes = MP4BoxReader(source: source, size: size)
        guard let minf = try? await boxes.box(at: place, end: size), minf.end <= size, let inner = try? await boxes.children(of: minf.body),
              let kind = inner.first(where: { ["vmhd", "smhd"].contains($0.type) }), inner.contains(where: { $0.type == "stbl" }) else { return nil }
        var others: [MP4Box] = [], end = minf.end
        while let box = try? await boxes.box(at: end, end: size), Self.afterTracks.contains(box.type), box.end <= size {
            if box.type == "trak" { others.append(box) }
            end = box.end
        }
        try Task.checkCancellation()
        guard place >= Int64(Self.leastBytes) else { throw MP4Error.damaged("no room for the lost part of the index") }

        // The film's own unit: the other tracks state their length in it and in their own
        var filmUnit = 1000, longest = 0.0, used: Set<Int> = []
        for track in others {
            let parts = try await boxes.children(of: track.body)
            guard let header = parts.first(where: { $0.type == "tkhd" }), let media = parts.first(where: { $0.type == "mdia" }),
                  let timing = try await boxes.children(of: media.body).first(where: { $0.type == "mdhd" }) else { continue }
            let head = MP4Bytes(try await boxes.read(header.body)), time = MP4Bytes(try await boxes.read(timing.body))
            let isLong = try head.u8(0) == 1, isLongTime = try time.u8(0) == 1
            used.insert(try head.u32(isLong ? 20 : 12))
            let length = try isLong ? Double(head.u64(28)) : Double(head.u32(20))
            let seconds = try (isLongTime ? Double(time.u64(24)) : Double(time.u32(16))) / Double(max(1, time.u32(isLongTime ? 20 : 12)))
            guard seconds > longest else { continue }
            longest = seconds
            if length > 0 { filmUnit = max(1, Int(try Checked.whole(length / seconds))) }
        }

        let tables = try await boxes.children(of: inner.first { $0.type == "stbl" }?.body ?? 0..<0)
        guard let times = tables.first(where: { $0.type == "stts" }), let entries = tables.first(where: { $0.type == "stsd" }) else { return nil }
        let rows = MP4Bytes.words(try await boxes.read(times.body, most: 32 << 20)).dropFirst(2)
        var units: Int64 = 0, step = (length: Int64(0), count: Int64(0))
        for row in stride(from: rows.startIndex, to: rows.endIndex - 1, by: 2) {
            if Int64(rows[row]) > step.count { step = (Int64(rows[row + 1]), Int64(rows[row])) }
            units = try Checked.sum(units, Checked.product(Int64(rows[row]), Int64(rows[row + 1])))
        }
        let entry = MP4Bytes(try await boxes.read(entries.body)), isPicture = kind.type == "vmhd"
        guard let unit = try Self.unit(of: units, seconds: longest, step: step.length, entry, isPicture: isPicture) else {
            throw MP4Error.damaged("nothing tells how fast the first track runs")
        }
        let number = (1...).first { !used.contains($0) } ?? 1
        let made = try front(upTo: Int(place), indexEnd: end, minf: minf, track: number, isPicture: isPicture, unit: unit, units: units, filmUnit: filmUnit,
                             begin: isPicture ? try await firstShown(tables, rows) : 0, entry)
        return RestoredFile(.startOverwritten, [.made(made), .original(place..<size)], content: content)
    }

    /// When the first picture is shown, in units of the track: pictures are stored in another order than they are shown.
    private func firstShown(_ tables: [MP4Box], _ times: ArraySlice<UInt32>) async throws -> Int64 {
        guard let box = tables.first(where: { $0.type == "ctts" }) else { return 0 }
        let start = box.body.lowerBound, first = MP4Bytes.words(try await source.exactly(start..<min(box.end, start + 8 + 8 * 40)))
        let offsets = first.dropFirst(2)
        let duration = Int64(times.dropFirst().first ?? 0)
        var time: Int64 = 0, least = Int64.max
        for row in stride(from: offsets.startIndex, to: offsets.endIndex - 1, by: 2) {
            guard least > time else { break }       // none is shown before it is decoded
            least = min(least, time + Int64(Int32(truncatingIfNeeded: offsets[row + 1])))
            time = try Checked.sum(time, Checked.product(duration, Int64(offsets[row])))
        }
        return least > 0 && least < 40 * max(1, duration) ? least : 0
    }

    private static let pictureRates = [10, 12, 12.5, 14.985, 15, 18, 20, 24000 / 1001.0, 24, 25, 30000 / 1001.0, 30, 48, 50, 60000 / 1001.0, 60]

    /// Units per second. All tracks of a film are about equally long. Sound most often counts its samples, and pictures come at one of a
    /// few speeds. The nearest is taken, or else sound and picture would drift apart by what one track is longer than the other.
    ///
    /// - Parameter step: how long most samples are.
    private static func unit(of units: Int64, seconds: Double, step: Int64, _ entry: MP4Bytes, isPicture: Bool) throws -> Int? {
        let rate = isPicture ? 0 : try entry.u32(40) >> 16
        guard seconds > 0, units > 0 else { return rate > 0 ? rate : nil }
        let measured = Double(units) / seconds, likely = isPicture ? pictureRates.map { $0 * Double(step) } : [Double(rate)]
        guard measured >= 1, measured < 10_000_000 else { return nil }
        let nearest = likely.min { abs($0 - measured) < abs($1 - measured) } ?? 0
        return Int(try Checked.whole(nearest > 0 && abs(nearest / measured - 1) < (isPicture ? 0.005 : 0.02) ? nearest : measured))
    }

    private func front(upTo place: Int, indexEnd: Int64, minf: MP4Box, track: Int, isPicture: Bool, unit: Int, units: Int64, filmUnit: Int,
                       begin: Int64, _ entry: MP4Bytes) throws -> Data {
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].reduce(Data()) { $0 + MP4Build.number($1, 4) }
        let length = Int(try Checked.whole(Double(units) / Double(unit) * Double(filmUnit)))
        let movie = MP4Build.full("mvhd", Data(count: 8), MP4Build.number(filmUnit, 4), MP4Build.number(length, 4), MP4Build.number(0x10000, 4),
                                  MP4Build.number(0x100, 2), Data(count: 10), matrix, Data(count: 24), MP4Build.number(0xFFFF_FFFF, 4))
        let width = isPicture ? try entry.u16(40) : 0, height = isPicture ? try entry.u16(42) : 0
        let header = MP4Build.full("tkhd", flags: 7, Data(count: 8), MP4Build.number(track, 4), Data(count: 4), MP4Build.number(length, 4), Data(count: 12),
                                   MP4Build.number(isPicture ? 0 : 0x100, 2), Data(count: 2), matrix, MP4Build.number(width << 16, 4), MP4Build.number(height << 16, 4))
        let timing = MP4Build.full("mdhd", Data(count: 8), MP4Build.number(unit, 4), MP4Build.number(Int(units), 4), MP4Build.number(0x55C4, 2), Data(count: 2))
        let handler = MP4Build.full("hdlr", Data(count: 4), Data((isPicture ? "vide" : "soun").utf8), Data(count: 13))
        func opened(_ type: String, _ body: Int) -> Data { MP4Build.number(body + 8, 4) + Data(type.utf8) }

        let tables = Int(minf.end - minf.start), media = timing.count + handler.count + tables
        // Everything behind it keeps its place. What is left over goes into the first box
        let room = place - movie.count - header.count - timing.count - handler.count - 8 - 8 - 8 - 8
        let edits = begin == 0 || room < 36 + 8 ? Data()
            : MP4Build.box("edts", MP4Build.full("elst", MP4Build.number(1, 4), MP4Build.number(length, 4), MP4Build.number(Int(begin), 4), MP4Build.number(0x10000, 4)))
        let inside = header + edits + opened("mdia", media) + timing + handler, brands = room - edits.count
        guard brands >= 8 else { throw MP4Error.damaged("no room for the lost part of the index") }
        let type = opened("ftyp", brands) + Data("isom".utf8) + Data(count: brands - 4)
        return type + opened("moov", Int(indexEnd) - type.count - 8) + movie + opened("trak", inside.count + tables) + inside
    }
}
