//
//  PackagedPicture.swift
//  LostArchiveTV
//

import Foundation

/// The first picture of a piece of a packaged film, without a player: so a film in the stock takes no player's place, and a
/// swipe to it finds the picture that its player starts with.
///
/// The pieces are MP4 fragments, whoever made them, so this reads the header and one piece and knows nothing of the packager.
enum PackagedPicture {
    /// What `FirstPicture.decode` needs, cut out of a header and a piece.
    struct Parts: Equatable {
        /// The first picture of the piece, as it lies in the piece.
        let sample: Data
        /// The entry of `stsd` that describes it, with its own header.
        let entry: Data
        /// The box `tkhd` of the pictures, with its header.
        let header: Data
    }

    /// - Parameters:
    ///   - header: `ftyp` and `moov` of the film.
    ///   - piece: `moof` and `mdat` of a piece that begins with a keyframe.
    ///   - seconds: when the piece begins for the player.
    /// - Throws: `FirstPicture.Failure.noDecoder` when the piece does not begin with the picture that is shown first: it leans on
    ///   others, or the piece begins between two keyframes and has the pictures from the keyframe on for decoding only. Then only a
    ///   player can show what the film begins with. `MP4Error` for bytes that make no sense.
    static func decode(header: Data, piece: Data, seconds: Double) async throws -> FirstPicture {
        let parts = try parts(header: header, piece: piece)
        return try await FirstPicture.decode(parts.sample, entry: parts.entry, header: parts.header, seconds: seconds)
    }

    /// A picture that lasts less than this share of a second is none that anybody sees.
    private static let shortest: Int64 = 2000

    static func parts(header: Data, piece: Data) throws -> Parts {
        let bytes = MP4Bytes(header)
        guard let movie = try FragmentReader.boxes(bytes).first(where: { $0.type == "moov" }) else { throw MP4Error.damaged("a header without moov") }
        for track in try FragmentReader.boxes(bytes, in: movie.body) where track.type == "trak" {
            guard let found = try pictures(bytes, track) else { continue }
            let runs = try FragmentReader(header: header).runs(of: piece).filter { $0.track == found.id }
            // In the order of decoding, which is the order in the piece
            guard let run = runs.min(by: { $0.bytes.lowerBound < $1.bytes.lowerBound }), let first = run.samples.first else {
                throw MP4Error.damaged("a piece without pictures")
            }
            // A picture that leans on others, or one that is shown after a later one: decoding it alone gives another picture
            // than the player starts with
            let shown = runs.flatMap { run in
                var time = run.time
                return run.samples.map { sample in defer { time += sample.duration }; return time + sample.offset }
            }
            // Pictures that are only there for decoding lie in the last moment before the piece, one unit of the clock apart
            // (`squeeze` in the packager). No film has two thousand pictures a second.
            let isShown = first.duration * shortest >= Int64(found.clock)
            guard first.isKey, first.size > 0, isShown, shown.min() == run.time + first.offset else { throw FirstPicture.Failure.noDecoder(0) }
            let start = run.bytes.lowerBound
            return Parts(sample: try MP4Bytes(piece).part(start..<start + first.size), entry: found.entry, header: found.header)
        }
        throw MP4Error.damaged("a header without pictures")
    }

    /// The track with the pictures: its number, `tkhd` and the first entry of `stsd`. Nil for any other track.
    private static func pictures(_ bytes: MP4Bytes, _ track: FragmentReader.Box) throws -> (id: Int, clock: Int, header: Data, entry: Data)? {
        func child(_ type: String, of box: FragmentReader.Box) throws -> FragmentReader.Box? {
            try FragmentReader.boxes(bytes, in: box.body).first { $0.type == type }
        }
        guard let head = try child("tkhd", of: track), let media = try child("mdia", of: track),
              let handler = try child("hdlr", of: media), try bytes.tag(handler.body.lowerBound + 8) == "vide",
              let times = try child("mdhd", of: media)?.body.lowerBound,
              let info = try child("minf", of: media), let table = try child("stbl", of: info),
              let kinds = try child("stsd", of: table) else { return nil }
        // Version and flags, then the number of entries
        let entries = try FragmentReader.boxes(bytes, in: kinds.body.lowerBound + 8..<kinds.body.upperBound)
        guard let entry = entries.first else { throw MP4Error.damaged("pictures of no kind") }
        let id = try bytes.u32(head.body.lowerBound + (try bytes.u8(head.body.lowerBound) == 1 ? 20 : 12))
        let clock = try bytes.u32(times + (try bytes.u8(times) == 1 ? 20 : 12))
        return (id, clock, try bytes.part(head.whole), try bytes.part(entry.whole))
    }
}
