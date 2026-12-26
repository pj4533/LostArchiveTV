#if canImport(Packager)
import Foundation
import Testing
@testable import LATV

/// What a packaged film makes before its player asks for it.
@MainActor @Suite(.timeLimit(.minutes(2)))
struct PackagedAheadTests {
    /// Thirty seconds, a piece about every two. Playing starts at 20 s.
    /// - Returns: also the piece that is played first.
    private func film(keptBytes: Int = PackagedFilm.keptBytes) async throws -> (PackagedClip, first: Int) {
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4", start: 20, keptBytes: keptBytes)
        try await clip.film.build(from: 20)
        let first = try #require(await clip.film.description?.firstPiece)
        #expect(first > 3)
        return (clip, first)
    }

    @Test func beginning_isMade_onceThereIsAPlayer() async throws {
        let (clip, first) = try await film()
        try await Task.sleep(for: .milliseconds(500))
        #expect(clip.film.ledger.stretch(from: 0).pieces == 0, "Nobody plays it")

        _ = try await clip.served(FragmentPlaylist.pieceName(first))

        #expect(await eventually { clip.film.ledger.stretch(from: 0).pieces >= 2 })
        #expect(clip.film.ledger.stretch(from: 20).seconds >= 8, "What comes next is needed first")
        let marks = try #require(await clip.film.description?.marks)
        #expect(clip.film.ledger.stretch(from: marks[2]).pieces == 0, "Nobody needs what lies between")
    }

    @Test func moreIsMadeAhead_atDoubleSpeed() async throws {
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
        try await clip.film.build(from: 0)
        _ = try await clip.served("0.m4s")
        #expect(await eventually { clip.film.ledger.stretch(from: 0).seconds >= 10 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(clip.film.ledger.stretch(from: 0).seconds == 10)

        await clip.film.keep(ahead: 16)

        #expect(await eventually { clip.film.ledger.stretch(from: 0).seconds == 18 })
    }

    /// The way back to the beginning of a film is a search in some containers.
    @Test func beginningAndStart_staysInMemory() async throws {
        let (clip, first) = try await film(keptBytes: 1)
        _ = try await clip.served(FragmentPlaylist.pieceName(first))
        #expect(await eventually { clip.film.ledger.stretch(from: 0).pieces >= 2 && clip.film.ledger.stretch(from: 20).seconds >= 8 })
        for piece in [0, 1, first, first + 1] {
            // A length is known only for what is there
            #expect(await clip.film.answer(for: FragmentPlaylist.pieceName(piece))?.length != nil, "\(piece)")
        }
        #expect(await clip.film.answer(for: FragmentPlaylist.pieceName(first + 3))?.length == nil)
        let bytes = await clip.film.madeBytes()
        #expect(bytes > 0)
        await clip.film.dropMemory()
        #expect(await clip.film.madeBytes() < bytes)
    }

    @Test func jump_takesTheLoadingWithIt() async throws {
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
        try await clip.film.build(from: 0)
        _ = try await clip.served("0.m4s")
        _ = try await clip.served("9.m4s")
        #expect(await eventually { clip.film.ledger.stretch(from: 18).seconds >= 10 })
        #expect(clip.film.ledger.stretch(from: 0).seconds < 18, "What was jumped over is not made")
    }
}
#endif
