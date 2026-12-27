//
//  DamagedFilm.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Uploads that no player opens although the film is in them, at least in part. See `docs/damaged_films.md`.
struct DamagedFilm {
    /// How much of the end is searched for an index that nothing leads to. An hour of film has one of 3 MB.
    private static let tails: [Int64] = [65_536, 1 << 20, 4 << 20]
    private static let headBytes: Int64 = 65_536

    /// For the index and other small parts.
    let source: any ByteRangeReader
    /// For pictures and sound.
    let content: any ByteRangeReader
    let size: Int64
    /// What films without an index can be like, and who decodes them.
    var unindexed = UnindexedFilm.Means()

    /// The film as an intact file. Nil when the file is not damaged in one of these ways, which costs one small read.
    ///
    /// - Throws: `MP4Error` when the film is damaged like that and cannot be restored, else the error of the source.
    func restored() async throws -> RestoredFile? {
        guard size > 256 else { return nil }
        let head = MediaHead(try await source.exactly(0..<min(size, Self.headBytes)))
        let found: RestoredFile?
        if head.isMP4 {
            found = try await withoutIndex()
        } else if head.kind != nil {
            return nil
        } else if let tag = flashTag(in: head) {
            // The readers of Flash find their way from any tag on. Only the header has to be there: picture and sound follow
            let header = Data("FLV".utf8) + Data([1, 5, 0, 0, 0, 9, 0, 0, 0, 0])
            found = RestoredFile(.startOverwritten, [.made(header), .original(Int64(tag)..<size)], content: content)
        } else if let file = try await LostIndexFront(source: source, content: content, size: size).restored(head) {
            found = file
        } else if let index = try await indexAtEnd() {
            found = try await withIndex(index, damaged: head.isWebPage ? Self.textBytes(head) : 0)
        } else {
            found = nil
        }
        if let found { Logger.network.info("Restored a film: \(found.damage.rawValue, privacy: .public), \(found.size) of \(size) bytes") }
        return found
    }

    // MARK: - An index at the end

    private func indexAtEnd() async throws -> Int64? {
        var searched = size
        for length in Self.tails where searched > 0 {
            let start = max(0, size - length), tail = MediaHead(try await source.exactly(start..<min(size, searched + 16)))
            searched = start
            var place = 0
            while let at = tail.find(Array("moov".utf8), from: place) {
                place = at + 4
                guard at >= 4, tail.has("mvhd", at: at + 8), start + Int64(at - 4 + tail.big(at - 4, 4)) <= size else { continue }
                return start + Int64(at) - 4
            }
        }
        return nil
    }

    /// - Parameter damaged: so many bytes at the start are not of the film.
    private func withIndex(_ place: Int64, damaged: Int) async throws -> RestoredFile {
        // The last sample of the whole film ended where its index began. In this file the index lies earlier by what is missing.
        let promised = try await MP4Index.open(source, fileBytes: size, indexAt: place)
        var end: Int64 = 0
        for track in promised.tracks where track.sampleCount > 0 {
            // In chunks that a file writes one after the other, the last sample need not be the one that ends last
            for stretch in try await promised.reader(for: track, limits: MP4Limits(usesShortcuts: false)).stretches() {
                end = max(end, try Checked.sum(stretch.place, Checked.product(Int64(stretch.count), Int64(stretch.first.size))))
            }
        }
        let missing = max(0, end - place)
        let index = missing > 0 ? try await MP4Index.open(source, fileBytes: size, indexAt: place, missingAtStart: missing) : promised
        return try await IndexWriter(index: index, usable: min(Int64(damaged), place)..<place, content: content).restored(missing > 0 ? .onlyTheEnd : .startOverwritten)
    }

    /// How far a text goes with which the file begins. Pictures and sound contain other bytes very soon.
    private static func textBytes(_ head: MediaHead) -> Int {
        head.bytes.prefix { (32..<127).contains($0) || [9, 10, 13].contains($0) }.count
    }

    // MARK: - Flash

    /// The first of three tags in a row, each of which states its size before and after its data.
    private func flashTag(in head: MediaHead) -> Int? {
        func end(_ place: Int) -> Int? {
            guard [8, 9, 18].contains(head.byte(place)), head.big(place + 8, 3) == 0 else { return nil }
            let length = head.big(place + 1, 3), end = place + 11 + length
            return end + 4 <= head.bytes.count && head.big(end, 4) == length + 11 ? end + 4 : nil
        }
        return head.bytes.indices.first { end($0).flatMap(end).flatMap(end) != nil }
    }

    // MARK: - No index

    private func withoutIndex() async throws -> RestoredFile? {
        var boxes = MP4BoxReader(source: source, size: size), place: Int64 = 0, media: MP4Box?
        while let box = try? await boxes.box(at: place, end: size) {
            if box.type == "moov" || box.type == "moof" { return nil }
            if box.type == "mdat", box.body.count > 0, media == nil { media = box }
            place = box.end
        }
        try Task.checkCancellation()
        guard let media else { return nil }
        return try await UnindexedFilm(source: source, content: content, size: size, means: unindexed).restored(media.body)
    }
}
