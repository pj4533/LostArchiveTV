//
//  MP4TrackParser.swift
//  LostArchiveTV
//

import Foundation

/// Reads the headers of one track. What it found of the kind stays known when the rest turns out to be damaged.
struct MP4TrackParser {
    var boxes: MP4BoxReader
    let film: (timescale: Int64, length: Int64)
    let missingAtStart: Int64
    private(set) var kind: MP4Track.Kind?

    init(boxes: MP4BoxReader, film: (timescale: Int64, length: Int64), missingAtStart: Int64) {
        self.boxes = boxes
        self.film = film
        self.missingAtStart = missingAtStart
    }

    mutating func parse(_ track: MP4Box) async throws -> MP4Track {
        let parts = try await boxes.children(of: track.body)
        let media = try await boxes.children(of: try Self.find("mdia", in: parts).body)
        let handler = MP4Bytes(try await boxes.read(try Self.find("hdlr", in: media).body))
        let type = try handler.tag(8)
        let kind: MP4Track.Kind = type == "vide" ? .picture : type == "soun" ? .sound : .other(type)
        self.kind = kind

        let headerBox = try Self.find("tkhd", in: parts)
        let header = try await boxes.read(headerBox.start..<headerBox.end)
        let head = MP4Bytes(try MP4Bytes(header).part(Int(headerBox.body.lowerBound - headerBox.start)..<header.count))
        let mediaHead = MP4Bytes(try await boxes.read(try Self.find("mdhd", in: media).body))
        let wide = try mediaHead.u8(0) == 1
        let timescale = Int64(try mediaHead.u32(wide ? 20 : 12))
        guard timescale > 0 else { throw MP4Error.damaged("a track without a timescale") }
        // All bits set means that the length is not known.
        let length = try wide ? max(0, mediaHead.i64(24)) : Int64(mediaHead.u32(16))

        let inner = try await boxes.children(of: try Self.find("minf", in: media).body)
        let tables = try await boxes.children(of: try Self.find("stbl", in: inner).body)
        let descriptionBox = try Self.find("stsd", in: tables)
        let descriptions = try await boxes.read(descriptionBox.start..<descriptionBox.end)
        let (sizes, count) = try await self.sizes(tables)
        let sync = try await table("stss", 4, in: tables)
        return MP4Track(
            id: try head.u32(try head.u8(0) == 1 ? 20 : 12), kind: kind, timescale: timescale, statedDuration: length,
            formats: try Self.formats(try MP4Bytes(descriptions).part(Int(descriptionBox.body.lowerBound - descriptionBox.start)..<descriptions.count)),
            edits: try await edits(parts, timescale: timescale), sampleCount: count, header: header, descriptions: descriptions,
            sizes: sizes, times: try await needed("stts", 8, in: tables), keyframes: sync,
            compositions: try await table("ctts", 8, in: tables).flatMap { $0.count > 0 ? $0 : nil },
            chunkRuns: try await needed("stsc", 12, in: tables),
            chunks: try await chunks(tables), missingAtStart: missingAtStart)
    }

    private static func find(_ type: String, in boxes: [MP4Box]) throws -> MP4Box {
        guard let box = boxes.first(where: { $0.type == type }) else { throw MP4Error.damaged("no \(type)") }
        return box
    }

    /// The table in a box, checked against the size of the box: the number of rows is only a claim.
    private mutating func table(_ type: String, _ width: Int, in boxes: [MP4Box]) async throws -> MP4Table? {
        guard let box = boxes.first(where: { $0.type == type }) else { return nil }
        guard box.body.count >= 8 else { throw MP4Error.damaged("\(type) is too short") }
        let count = try MP4Bytes(try await self.boxes.read(box.body.lowerBound..<box.body.lowerBound + 8)).u32(4)
        let table = MP4Table(start: box.body.lowerBound + 8, count: count, width: width)
        guard table.bytes <= box.end - table.start else { throw MP4Error.damaged("\(type) has \(count) rows") }
        return table
    }

    private mutating func needed(_ type: String, _ width: Int, in boxes: [MP4Box]) async throws -> MP4Table {
        guard let table = try await table(type, width, in: boxes) else { throw MP4Error.damaged("no \(type)") }
        return table
    }

    private mutating func chunks(_ tables: [MP4Box]) async throws -> MP4Table {
        if let wide = try await table("co64", 8, in: tables) { return wide }
        return try await needed("stco", 4, in: tables)
    }

    private mutating func sizes(_ tables: [MP4Box]) async throws -> (MP4Sizes, Int) {
        guard let box = tables.first(where: { $0.type == "stsz" || $0.type == "stz2" }) else { throw MP4Error.damaged("no stsz") }
        guard box.body.count >= 12 else { throw MP4Error.damaged("\(box.type) is too short") }
        let head = MP4Bytes(try await boxes.read(box.body.lowerBound..<box.body.lowerBound + 12)), count = try head.u32(8)
        let compact = box.type == "stz2", value = try compact ? head.u8(7) : head.u32(4)
        if !compact, value > 0 { return (.fixed(value), count) }
        let bits = compact ? value : 32
        guard [4, 8, 16, 32].contains(bits) else { throw MP4Error.damaged("sizes of \(bits) bits") }
        let start = box.body.lowerBound + 12
        guard (Int64(count) * Int64(bits) + 7) / 8 <= box.end - start else { throw MP4Error.damaged("\(box.type) has \(count) rows") }
        return (.rows(start: start, bits: bits), count)
    }

    private mutating func edits(_ parts: [MP4Box], timescale: Int64) async throws -> MP4Edits {
        guard let around = parts.first(where: { $0.type == "edts" }) else { return .none }
        guard let list = try await boxes.children(of: around.body).first(where: { $0.type == "elst" }) else { return .none }
        return try MP4Edits(try await boxes.read(list.body), timescale: timescale, film: film)
    }

    private static func formats(_ body: Data) throws -> [String] {
        let list = MP4Bytes(body), count = try list.u32(4)
        guard count > 0, count <= list.count / 8 else { throw MP4Error.damaged("stsd has \(count) entries") }
        var found: [String] = [], at = 8
        for _ in 0..<count {
            let length = try list.u32(at)
            guard length >= 16, length <= list.count - at else { throw MP4Error.damaged("an entry of stsd has \(length) bytes") }
            found.append(try list.tag(at + 4))
            at += length
        }
        return found
    }
}
