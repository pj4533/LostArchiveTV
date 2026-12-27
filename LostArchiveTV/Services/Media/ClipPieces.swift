//
//  ClipPieces.swift
//  LostArchiveTV
//

import Foundation

/// A film that a part can be saved of. Its pieces are the fragments that the player gets, so a clip shows and sounds the same.
protocol ClipPieces: Sendable {
    /// The same film once more, for one clip and for no player. Nil when this one serves both. Whoever asked finishes it.
    func ownForClip() async -> (any PlayableFilm)?
    /// When each piece begins, then the end of the film. The end can turn out to be earlier while pieces are read.
    func clipMarks() async throws -> [Double]
    /// Bytes of the whole film, for an estimate.
    func clipBytes() async throws -> Int64
    /// `ftyp` and `moov`, for all pieces. Times in the pieces are later than in the film by `FragmentWriter.base` seconds.
    func clipHeader() async throws -> Data
    /// Empty where the film has nothing.
    /// - Parameter isFirst: the piece before it is not in the file.
    func clipPiece(_ piece: Int, isFirst: Bool) async throws -> Data
    /// How many pieces to ask for at the same time.
    nonisolated var clipLoads: Int { get }
}

extension ClipPieces {
    func ownForClip() async -> (any PlayableFilm)? { nil }
}

extension IndexedSession: ClipPieces {
    nonisolated var clipLoads: Int { 4 }

    func clipMarks() async throws -> [Double] {
        let pieces = try await film().plan.pieces
        return pieces.map(\.start) + (pieces.last.map { [$0.start + $0.length] } ?? [])
    }

    func clipBytes() async throws -> Int64 { try await film().index.fileBytes }

    func clipHeader() async throws -> Data { try await film().header }

    /// Not through `answer(for:)`: that would make the film load from here on for a player that is somewhere else.
    func clipPiece(_ piece: Int, isFirst: Bool) async throws -> Data { try await film().fragment(piece) }
}

#if canImport(Packager)
extension PackagedFilm: ClipPieces {
    /// A piece is made for whoever asked: after a jump of the player it begins with the pictures since the keyframe, pressed into a
    /// moment. In the middle of a file they are there twice, and `AVAssetExportSession` fails with -16364. The bytes are stored already.
    func ownForClip() async -> (any PlayableFilm)? { again(priority: .current) }

    /// Its pieces are made one after the other.
    nonisolated var clipLoads: Int { 1 }

    func clipMarks() async throws -> [Double] {
        try await open()
        guard let marks = description?.marks else { return [] }
        guard let end, let first = marks.firstIndex(where: { $0 >= end - 0.05 }), first > 0 else { return marks }
        return marks[..<first] + [end]
    }

    func clipBytes() async throws -> Int64 {
        try await open()
        return fileBytes ?? 0
    }

    func clipHeader() async throws -> Data {
        try await open()
        guard let header = try await answer(for: FragmentPlaylist.headerName)?.next() else { throw PackagerError.broken("no header") }
        return header
    }

    func clipPiece(_ piece: Int, isFirst: Bool) async throws -> Data { try await self.piece(piece, alone: isFirst) }
}
#endif
