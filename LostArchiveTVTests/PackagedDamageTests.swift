//
//  PackagedDamageTests.swift
//  LostArchiveTVTests
//

#if canImport(Packager)
import AVFoundation
import Foundation
import os
import Testing
import VideoToolbox
@testable import LATV

/// Damaged films all the way through the packager, as Apple's decoders see and hear them.
@Suite(.timeLimit(.minutes(2)))
struct PackagedDamageTests {
    /// - Parameter pictures: how many are left of sixty.
    @Test(arguments: [("end-only", "mov", 40), ("start-overwritten", "mov", 40)])
    func film_playsFromItsFirstKeyframe_withSound(name: String, type: String, pictures: Int) async throws {
        // The metadata state the length of the whole film
        let clip = try await PackagedClip(name, type: type, statedSeconds: 6)

        try await clip.film.open()

        let film = try #require(await clip.film.description)
        #expect(film.picture == "h264" && film.sound == "aac" && film.copiesSound)
        let decoded = try await DecodedFile(clip.file(of: Array(0..<film.pieces)))
        #expect(decoded.pictures.count == pictures)
        for (index, time) in decoded.pictures.enumerated() { #expect(abs(time - Double(index) / 10) < 0.002) }
        #expect(decoded.loudness > -40, "\(decoded.loudness) dB")
        #expect(abs(decoded.soundFrom) < 0.15)
        #expect(abs(decoded.soundSeconds - 4) < 0.3)
        #expect(abs(try #require(await clip.film.end) - 4) < 0.15)
    }

    @Test func flashWithADamagedHeader_plays() async throws {
        let whole = try DamagedFilmTests.clip("flv-h264.flv"), noise = DamagedFilmTests.noise
        let clip = try await PackagedClip("flv-h264", type: "flv", content: noise + whole.dropFirst(40))

        try await clip.film.open()

        let film = try #require(await clip.film.description)
        let decoded = try await DecodedFile(clip.file(of: Array(0..<film.pieces)))
        #expect(decoded.pictures.count == 60)
        #expect(decoded.loudness > -40, "\(decoded.loudness) dB")
    }

    /// The film is opened in the background, and again when the app is back.
    @Test func filmWithoutAnIndex_opensOnceThereIsADecoder() async throws {
        let unindexed = try await DamagedFilmTests.Unindexed(), isRefused = OSAllocatedUnfairLock(initialState: true)
        let clip = try await PackagedClip("", type: "", content: unindexed.data, unindexed: .init(known: [unindexed.settings]) {
            isRefused.withLock { $0 } ? .failure(.init(status: kVTInvalidSessionErr)) : UnindexedFilm.Means.decoder(for: $0)
        })
        await #expect(throws: UnindexedFilm.NoDecoder.self) { try await clip.film.open() }
        isRefused.withLock { $0 = false }
        try await clip.film.open()
        #expect(await clip.film.description?.picture == "h264")
        await clip.film.close()
    }

    /// Pictures and nothing else: they come at the speed that they state themselves, and a jump lands on a keyframe.
    @Test func picturesWithoutAnIndex_playAtTheirSpeed_fromAnyPlace() async throws {
        // Arrange
        let clip = try await DamagedFilmTests.Unindexed(), film = try await clip.restored()
        for start in [0.0, 20] {
            let session = PackagerSession(PackagerSource(film, priority: .current))

            // Act
            let description = try await session.open(start: start, statedSeconds: film.seconds, copiesAV1: false, converts: false)
            var data = try await session.header(), end: Double?, piece = description.firstPiece
            while end == nil, piece < description.pieces {
                let next = try await session.piece(piece, alone: piece == description.firstPiece)
                (end, piece) = (next.end, piece + 1)
                data += next.data
            }

            // Assert
            #expect(description.picture == "h264" && description.sound == nil)
            #expect(abs(description.start - start) < 3)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
            try data.write(to: url)
            let decoded = try await DecodedFile(url)
            #expect(start > 0 || decoded.pictures.count == clip.pictures.count)
            #expect(decoded.pictures.count > 100)
            for (one, next) in zip(decoded.pictures, decoded.pictures.dropFirst()) { #expect(abs(next - one - 0.1) < 0.005, "\(one)") }
        }
    }
}
#endif

/// The same films in fragments that are made from the index.
@Suite(.timeLimit(.minutes(2)))
struct IndexedDamageTests {
    @Test(arguments: ["end-only.mov", "start-overwritten.mov"])
    func damagedFilm_opensWithPictureAndSound(name: String) async throws {
        let (session, web) = try await IndexedSession.serving(try DamagedFilmTests.clip(name))
        let film = try await session.film()
        #expect(film.sound != nil)
        #expect(abs(film.plan.seconds.reduce(0, +) - 4) < 0.15)
        #expect(try await session.firstPicture(at: 0).seconds < 0.11)
        try await session.build(from: 0)
        #expect(web.requests.count > 0)
        await session.end()
    }

    @Test func filmWithoutAnIndex_isNotForThisWay() async throws {
        let (session, web) = try await IndexedSession.serving(try DamagedFilmTests.clip("no-index.mp4"))
        await #expect(throws: MP4Error.noIndex) { try await session.film() }
        #expect(web.requests.count > 0)
        await session.end()
    }
}
