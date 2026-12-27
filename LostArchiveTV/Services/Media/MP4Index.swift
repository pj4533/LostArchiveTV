//
//  MP4Index.swift
//  LostArchiveTV
//

import Foundation

/// The index of an MP4 or QuickTime film, opened without loading its tables. For six hours of film they are 18 to 26 MB, of
/// which a start needs a few hundred kB: `MP4SampleReader` reads the rows for one part of the film.
struct MP4Index: Sendable {
    let source: any ByteRangeReader
    /// Bytes of the file as it is, which can be less than the index promises.
    let fileBytes: Int64
    /// Where the index lies.
    let place: Range<Int64>
    /// Units per second of the lengths in `mvhd` and `elst`.
    let timescale: Int64
    let tracks: [MP4Track]
    /// Tracks with samples or an index that cannot be read. A film must not lose its sound without anybody noticing.
    let unreadable: [UnreadableTrack]

    struct UnreadableTrack: Equatable, Sendable {
        let kind: MP4Track.Kind?
        let error: MP4Error
    }

    private static let mostTracks = 100

    /// - Parameters:
    ///   - indexAt: where the index begins, for a file whose boxes do not lead to it. Otherwise it is searched for.
    ///   - missingAtStart: bytes that the file lacks at its start while its index counts them.
    static func open(_ source: any ByteRangeReader, fileBytes: Int64, indexAt: Int64? = nil,
                     missingAtStart: Int64 = 0) async throws -> MP4Index {
        guard fileBytes > 0, missingAtStart >= 0 else { throw MP4Error.noIndex }
        var boxes = MP4BoxReader(source: source, size: fileBytes)
        let index: MP4Box
        if let indexAt {
            guard let box = try await boxes.box(at: indexAt, end: fileBytes), box.type == "moov" else { throw MP4Error.noIndex }
            index = box
        } else {
            index = try await boxes.findIndex()
        }
        guard index.end <= fileBytes else { throw MP4Error.cut("the index ends at \(index.end) of \(fileBytes)") }

        let parts = try await boxes.children(of: index.body)
        if parts.contains(where: { $0.type == "mvex" }) { throw MP4Error.fragmented }
        if parts.contains(where: { $0.type == "cmov" }) { throw MP4Error.unsupported("a compressed index") }
        guard let header = parts.first(where: { $0.type == "mvhd" }) else { throw MP4Error.damaged("no mvhd") }
        let head = MP4Bytes(try await boxes.read(header.body))
        let isLong = try head.u8(0) == 1, timescale = Int64(try head.u32(isLong ? 20 : 12))
        guard timescale > 0 else { throw MP4Error.damaged("no timescale") }
        // All bits set, or a sign, means that the length is not known.
        let length = try isLong ? max(0, head.i64(24)) : Int64(head.i32(16))

        let boxed = parts.filter { $0.type == "trak" }
        guard boxed.count <= mostTracks else { throw MP4Error.tooLarge("\(boxed.count) tracks") }
        // Within a track every header tells where the next one is, megabytes further on. The tracks do not have to wait for each other.
        let start = boxes
        let parsed = try await withThrowingTaskGroup(of: ParsedTrack.self) { group in
            for (number, track) in boxed.enumerated() {
                group.addTask {
                    try await parse(track, number, MP4TrackParser(boxes: start, film: (timescale, length), missingAtStart: missingAtStart))
                }
            }
            return try await group.reduce(into: [ParsedTrack]()) { $0.append($1) }.sorted { $0.number < $1.number }
        }
        guard parsed.map(\.number) == Array(boxed.indices) else { throw MP4Error.damaged("a track was lost") }
        return MP4Index(source: source, fileBytes: fileBytes, place: index.start..<index.end, timescale: timescale,
                        tracks: parsed.compactMap(\.track), unreadable: parsed.compactMap(\.unreadable))
    }

    private struct ParsedTrack: Sendable {
        let number: Int
        var track: MP4Track?
        var unreadable: UnreadableTrack?
    }

    /// A function with a result of its own type, on purpose. Written as a tuple inside the closure of the task, the optimizer of
    /// Swift 6.4.4 gives every task the number 0, and tracks disappear in release builds only.
    private static func parse(_ box: MP4Box, _ number: Int, _ parser: MP4TrackParser) async throws -> ParsedTrack {
        var parser = parser
        do {
            return ParsedTrack(number: number, track: try await parser.parse(box))
        } catch let error as MP4Error {
            return ParsedTrack(number: number, unreadable: UnreadableTrack(kind: parser.kind, error: error))
        }
    }

    /// Reads the samples of one track. Keep it for as long as the film is used: it remembers what it found.
    func reader(for track: MP4Track, limits: MP4Limits = MP4Limits()) async throws -> MP4SampleReader {
        try await MP4SampleReader(index: self, track: track, limits: limits)
    }

    /// Whether the file holds the data of a sample. An upload that broke off has an index for more than there is.
    func holds(_ sample: MP4Sample) -> Bool {
        sample.place >= 0 && Int64(sample.size) <= fileBytes && sample.place <= fileBytes - Int64(sample.size)
    }
}

/// How much is read at a time.
struct MP4Limits: Sendable {
    /// A table of runs with more rows than this is read in parts, or not at all when a shortcut finds the way.
    var wholeRows = 20_000
    /// Rows of the first part. Each further part is twice as long.
    var partRows = 16_384
    /// Off, every answer comes from the tables themselves.
    var usesShortcuts = true
}

/// One picture or one packet of sound. Times are in units of the track.
struct MP4Sample: Equatable, Sendable {
    /// Counted from 0.
    let number: Int
    /// When it is decoded.
    let time: Int64
    let duration: Int64
    /// How much later than decoded it is shown.
    let offset: Int64
    /// Where it lies in the file, which can be outside, see `MP4Index.holds`.
    let place: Int64
    let size: Int
    /// Whether playing can begin here.
    let isKey: Bool
    /// Which entry of `stsd` describes it, counted from 1.
    let description: Int
}
