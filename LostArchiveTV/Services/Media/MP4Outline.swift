//
//  MP4Outline.swift
//  LostArchiveTV
//

import Foundation

/// What an MP4 or QuickTime file is made of, from its boxes: the kinds of picture and sound, and what is missing.
///
/// `MP4Index` reads the same boxes and more. It looks at the head of every table, and in a long film those lie megabytes apart. Here
/// one place for each track is enough, and nothing about a file is an error.
struct MP4Outline {
    struct Track {
        var isPicture: Bool
        var isEnabled: Bool
        /// The box `stsd`. Nil when it cannot be read.
        var descriptions: Data?
    }

    private(set) var isQuickTime = true
    private(set) var index: Range<Int64>?
    private(set) var tracks: [Track] = []
    private(set) var missingAtEnd: Int64 = 0
    private(set) var findings: Set<Finding> = []

    /// What is read at once, as at the start of the file. In a file without picture or sound, all other boxes together are smaller.
    private static let smallBytes: Int64 = 65_536

    private init() {}

    /// Follows the boxes from the first byte.
    static func read(_ source: any ByteRangeReader, size: Int64) async throws -> MP4Outline {
        var outline = MP4Outline(), boxes = MP4BoxReader(source: source, size: size)
        var place: Int64 = 0, hasMedia = false, isWhole = true, others: Int64 = 0
        while place < size {
            // Most likely the index, and all of it that is needed. Now it comes in one request, however little is asked for first
            if outline.index == nil, place >= smallBytes { _ = try await source.bytes(place..<min(size, place + smallBytes)) }
            let next: MP4Box?
            do { next = try await boxes.box(at: place, end: size) } catch is MP4Error { next = nil }
            guard let box = next else {
                // A few bytes at the end are no box, and nothing is missing without them
                isWhole = size - place < 8
                break
            }
            outline.missingAtEnd = max(0, box.end - size)
            switch box.type {
            case "ftyp": outline.isQuickTime = try await outline.brand(box, &boxes) == "qt  "
            case "moov" where box.end > size:
                outline.missingAtEnd = box.end - size
            case "moov" where outline.index == nil:
                outline.index = box.start..<box.end
                try await outline.readIndex(box, &boxes)
            case "mdat", "moof": hasMedia = true
            default: others += box.body.upperBound - box.body.lowerBound
            }
            // The pieces of such a film follow each other to its end, and there can be thousands
            if hasMedia, outline.findings.contains(.fragmented) { break }
            place = box.end
        }
        if outline.missingAtEnd > 0 { outline.findings.insert(.brokenOff) }
        if outline.index == nil, isWhole {
            outline.findings.insert(hasMedia || others > smallBytes ? .noIndex : .nothingInside)
        }
        return outline
    }

    /// An index whose place is known from elsewhere, because no boxes lead to it.
    static func read(_ source: any ByteRangeReader, size: Int64, indexAt start: Int64) async throws -> MP4Outline? {
        var outline = MP4Outline(), boxes = MP4BoxReader(source: source, size: size)
        guard let box = try? await boxes.box(at: start, end: size), box.type == "moov", box.end <= size else { return nil }
        outline.index = box.start..<box.end
        try await outline.readIndex(box, &boxes)
        return outline.tracks.isEmpty ? nil : outline
    }

    private func brand(_ box: MP4Box, _ boxes: inout MP4BoxReader) async throws -> String? {
        guard box.body.count >= 4, box.end <= boxes.size else { return nil }
        return try MP4Bytes(try await boxes.read(box.body.lowerBound..<box.body.lowerBound + 4)).tag(0)
    }

    private mutating func readIndex(_ box: MP4Box, _ boxes: inout MP4BoxReader) async throws {
        let parts: [MP4Box]
        do { parts = try await boxes.children(of: box.body) } catch is MP4Error { return }
        if parts.contains(where: { $0.type == "mvex" }) { findings.insert(.fragmented) }
        if parts.contains(where: { $0.type == "cmov" }) { findings.insert(.compressedIndex) }
        for part in parts where part.type == "trak" {
            if let track = try await Self.track(part, &boxes) { tracks.append(track) }
        }
    }

    /// Nil for tracks that are neither picture nor sound.
    private static func track(_ box: MP4Box, _ boxes: inout MP4BoxReader) async throws -> Track? {
        var track: Track?
        do {
            let parts = try await boxes.children(of: box.body)
            var isEnabled = true
            if let header = parts.first(where: { $0.type == "tkhd" }), header.body.count >= 4 {
                isEnabled = try MP4Bytes(try await boxes.read(header.body.lowerBound..<header.body.lowerBound + 4)).u8(3) & 1 == 1
            }
            guard let media = parts.first(where: { $0.type == "mdia" }) else { return nil }
            let inner = try await boxes.children(of: media.body)
            guard let handler = inner.first(where: { $0.type == "hdlr" }), handler.body.count >= 12 else { return nil }
            let kind = try MP4Bytes(try await boxes.read(handler.body.lowerBound..<handler.body.lowerBound + 12)).tag(8)
            guard kind == "vide" || kind == "soun" else { return nil }
            track = Track(isPicture: kind == "vide", isEnabled: isEnabled)
            guard let list = inner.first(where: { $0.type == "minf" }),
                  let table = try await boxes.children(of: list.body).first(where: { $0.type == "stbl" }) else { return track }
            // Almost always the first box. The tables after it are not even looked for.
            var place = table.body.lowerBound
            while let next = try await boxes.box(at: place, end: table.end), next.end <= table.end {
                if next.type == "stsd" {
                    track?.descriptions = try await boxes.read(next.start..<next.end)
                    break
                }
                place = next.end
            }
        } catch is MP4Error {
            // What is known of it so far counts. A film must not lose its sound without anybody noticing.
        }
        return track
    }
}

extension MP4Outline {
    static let unreadable = "unreadable"

    /// Those that are switched on. Some writers switch on nothing, and AVPlayer plays such films all the same.
    private func heard(_ isPicture: Bool) -> [Track] {
        let all = tracks.filter { $0.isPicture == isPicture }, enabled = all.filter(\.isEnabled)
        return enabled.isEmpty ? all : enabled
    }

    var sound: [String] {
        heard(false).map { track in
            guard let list = track.descriptions else { return Self.unreadable }
            // Not the name in the file: MP3, for example, is marked as a kind of AAC
            return (try? SampleEntry(list, kind: .sound).format) ?? Self.tag(list) ?? Self.unreadable
        }
    }

    var picture: MediaKind.Picture? {
        guard let track = heard(true).first else { return nil }
        guard let list = track.descriptions, let tag = Self.tag(list) else { return .init(Self.unreadable) }
        let names = ["hev1": "hvc1", "avc3": "avc1"]
        let entry = MP4Bytes(list)
        var picture = MediaKind.Picture((try? SampleEntry(list, kind: .picture).format) ?? names[tag] ?? tag, tag: tag,
                                        width: (try? entry.u16(48)) ?? 0, height: (try? entry.u16(50)) ?? 0)
        // After the fields of a picture entry, in the first entry of the list
        var place = 16 + 86
        while let length = try? entry.u32(place), length >= 8, let name = try? entry.tag(place + 4),
              let body = try? entry.part(place + 8..<place + length) {
            switch name {
            case "avcC": picture.readAVC(body)
            case "hvcC": picture.readHEVC(body)
            case "av1C": picture.readAV1(body)
            default: break
            }
            place += length
        }
        return picture
    }

    private static func tag(_ descriptions: Data) -> String? { try? MP4Bytes(descriptions).tag(20) }
}
