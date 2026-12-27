//
//  ClipWriter.swift
//  LostArchiveTV
//

import Foundation

/// Puts fragments together to a plain MP4 file. The bytes go to disk as they come; the index follows at the end.
struct ClipWriter {
    private let file: FileHandle
    private let reader: FragmentReader
    private var tracks: [ClipTrack] = []
    private var place: Int64
    private let mediaStart: Int64
    private var hasBegun = false

    /// Pictures of a film are further apart than this. Those that are closer are only there for decoding, see `ClipWriter.start`.
    private static let instant = 0.002
    /// Sound before a first picture that comes no later than this is left out. Else the clip would begin black.
    private static let moment = 1.0

    /// - Parameter header: of the fragments.
    init(_ url: URL, header: Data) throws {
        reader = try FragmentReader(header: header)
        let bytes = MP4Bytes(header)
        for movie in try FragmentReader.boxes(bytes) where movie.type == "moov" {
            for track in try FragmentReader.boxes(bytes, in: movie.body) where track.type == "trak" { tracks.append(try ClipTrack(bytes, track)) }
        }
        guard tracks.contains(where: \.isPicture) else { throw MP4Error.unsupported("no pictures") }

        try Data().write(to: url)
        file = try FileHandle(forWritingTo: url)
        let type = MP4Build.box("ftyp", Data("mp42".utf8), Data(count: 4), Data("mp42isom".utf8))
        mediaStart = Int64(type.count)
        // The size is a long number, filled in at the end
        let head = type + MP4Build.number(1, 4) + Data("mdat".utf8) + Data(count: 8)
        try file.write(contentsOf: head)
        place = Int64(head.count)
    }

    func close() { try? file.close() }

    /// Adds the next piece. Empty ones leave a gap, in which the last picture stays.
    mutating func add(_ piece: Data) throws {
        guard !piece.isEmpty else { return }
        for run in try reader.runs(of: piece) {
            guard let index = tracks.firstIndex(where: { $0.id == run.track }) else { continue }
            let bytes = try MP4Bytes(piece).part(run.bytes)
            try file.write(contentsOf: bytes)
            tracks[index].add(run, at: place, isFirst: !hasBegun)
            place += Int64(bytes.count)
        }
        hasBegun = true
    }

    /// Writes the index.
    /// - Parameters:
    ///   - from, to: the part of the film that the pieces were asked for.
    /// - Returns: the part that is in the file.
    func finish(from: Double, to: Double, clock: Int) throws -> Range<Double> {
        let base = Double(FragmentWriter.base), start = start(near: from + base)
        let boxes = tracks.compactMap { track in track.box(from: start, to: to + base, clock: clock).map { (track, $0) } }
        guard boxes.contains(where: { $0.0.isPicture }) else { throw MP4Error.damaged("no pictures in the part") }
        let end = min(to + base, boxes.map { Double($0.0.shownTo) / Double($0.0.timescale) }.max() ?? start)

        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].reduce(Data()) { $0 + MP4Build.number($1, 4) }
        let movie = MP4Build.full("mvhd", version: 1, Data(count: 16), MP4Build.number(clock, 4), MP4Build.number(Int(((end - start) * Double(clock)).rounded()), 8),
                                  MP4Build.number(0x10000, 4), MP4Build.number(0x100, 2), Data(count: 10), matrix, Data(count: 24),
                                  MP4Build.number((tracks.map(\.id).max() ?? 0) + 1, 4))
        try file.write(contentsOf: MP4Build.box("moov", [movie] + boxes.map(\.1)))
        try file.seek(toOffset: UInt64(mediaStart + 8))
        try file.write(contentsOf: MP4Build.number(Int(place - mediaStart), 8))
        return start - base..<end - base
    }

    /// The time of the first picture that is to be seen, so that the file does not begin with nothing.
    ///
    /// Before a piece that begins between two keyframes, the packager puts the pictures from the keyframe on, each a tick after the
    /// other. They must not show. Neither can pictures that are decoded after the keyframe at the beginning and shown before it: they
    /// need others that are not in the file.
    private func start(near mark: Double) -> Double {
        guard let picture = tracks.first(where: { $0.isPicture && $0.count > 0 }) else { return mark }
        let shown = picture.firstShown.map { Double($0) / Double(picture.timescale) }, first = max(mark - Self.instant, shown.first ?? mark)
        let inOrder = shown.sorted()
        for (index, time) in inOrder.enumerated() where time >= first {
            if index + 1 < inOrder.count, inOrder[index + 1] - time <= Self.instant { continue }
            return time - mark < Self.moment || tracks.count == 1 ? time : mark
        }
        return mark
    }
}
