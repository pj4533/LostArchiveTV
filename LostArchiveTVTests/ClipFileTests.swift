//
//  ClipFileTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

/// Parts of films that only play in pieces, written to plain files. Apple's own readers say what is in the files.
@Suite(.serialized, .timeLimit(.minutes(3)))
struct ClipFileTests {
    private static func data(_ name: String) throws -> Data { try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name)) }

    /// An indexed film on a web server, with its store.
    private struct Film {
        let web: RangeServer
        let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
        let session: IndexedSession

        init(_ data: Data, pace: Int? = nil, script: @escaping RangeServer.Script = { _ in .content }) async throws {
            web = try await RangeServer(data, pace: pace, script: script)
            session = IndexedSession(StoreFile(identifier: UUID().uuidString, name: "film.mp4", mirrors: [try web.url()], size: Int64(data.count)), store: store)
        }
    }

    /// Writes the part, looks at the file and deletes it.
    private static func seen(_ film: any ClipPieces, around place: Double, longest: Double = ClipFile.longest) async throws -> (part: Range<Double>, file: SeenFile) {
        let clip = try await ClipFile.write(film, around: place, longest: longest)
        defer { try? FileManager.default.removeItem(at: clip.url) }
        return (try #require(clip.seconds), try await SeenFile(clip.url))
    }

    static var leftFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("trim_") }.sorted()
    }

    // MARK: - The part

    @Test(arguments: [
        (100.0, 50.0, 0, 10), (600, 10, 0, 60),         // Short enough: all of it
        (2000, 1000, 70, 130), (2000, 1005, 70, 131),   // Around the place, with every piece that has something of it
        (2000, 20, 0, 60), (2000, 1999, 140, 200), (2000, 5000, 140, 200),
    ])
    func window_isTheFilmOrTenMinutesOfIt(length: Double, place: Double, first: Int, last: Int) {
        let marks = Array(stride(from: 0, through: length, by: 10))
        #expect(ClipFile.window(marks, around: place) == first..<last)
    }

    @Test func window_ofAFilmWithoutPieces_isEmpty() {
        #expect(ClipFile.window([], around: 5).isEmpty && ClipFile.window([0], around: 5).isEmpty)
    }

    // MARK: - Indexed films

    /// HEVC under the name hev1, which AVFoundation refuses to show. Its pictures are those of `ordinary.mp4`.
    @Test func relabelledFilm_hasItsPicturesAtTheirTimes() async throws {
        let original = try await SeenFile(try MP4Suites.MP4IndexTests.clip("ordinary.mp4"))
        let film = try await Film(Self.data("hevc-hev1.mp4"))

        let (part, file) = try await Self.seen(film.session, around: 13, longest: 7)

        // Pictures that come before the keyframe but need it are left out
        #expect(abs(part.lowerBound - 8) < 0.001 && abs(part.upperBound - 20) < 0.1, "From keyframe to keyframe: \(part)")
        #expect(file.pictures.first?.time == 0)
        #expect(abs(file.seconds - (part.upperBound - part.lowerBound)) < 0.01)
        #expect(file.pictures.count == 120)
        for (index, picture) in file.pictures.enumerated() {
            #expect(abs(picture.time - Double(index) / 10) < 0.001)
        }
        #expect(file.shows(original, from: 80))
    }

    /// 100 minutes, of which the clip takes two. A flash and a tone every other second show what belongs together.
    @Test func longFilm_givesItsPart_inSync_andLoadsNothingElse() async throws {
        let long = try await RepeatedFilm.long(), film = try await Film(long.data)
        let progress = OSAllocatedUnfairLock(initialState: [Double]())

        let clip = try await ClipFile.write(film.session, around: 4000.5, longest: 120) { share in progress.withLock { $0.append(share) } }
        defer { try? FileManager.default.removeItem(at: clip.url) }

        let part = try #require(clip.seconds), file = try await SeenFile(clip.url)
        #expect(abs(part.lowerBound - 3940) < 2.1 && abs(part.upperBound - 4060) < 2.6)
        #expect(file.pictures.first?.time == 0)
        #expect(abs(Double(file.flashes.count) - file.seconds / 2) <= 1 && abs(file.tones.count - file.flashes.count) < 2, "\(file.flashes.count) and \(file.tones.count)")
        for flash in file.flashes { #expect(RepeatedFilm.isFlash(part.lowerBound + flash), "\(flash)") }
        for tone in file.tones { #expect(file.flashes.contains { abs($0 - tone) < 0.05 }, "A tone at \(tone)") }
        #expect(film.web.sentBytes < long.index.count + long.data.count / 8)
        let shares = progress.withLock { $0 }
        #expect(shares == shares.sorted() && abs((shares.last ?? 0) - 1) < 0.001)
    }

    /// Every kind that the player gets in fragments, and films whose tracks begin or end at different times.
    @Test(arguments: [
        "carried-aac.mp4", "carried-aac-surround.mp4", "carried-ac3.mp4", "carried-eac3.mp4", "carried-mp3.mp4", "carried-mp3-half.mp4",
        "carried-alac.mp4", "carried-opus.mp4", "carried-hevc.mp4", "carried-mpeg4.mp4", "carried-no-edit.mp4", "carried-long-sound.mp4",
        "carried-short-sound.mp4", "carried-none.mp4",
    ])
    func everyKind_isSeenAndHeard(name: String) async throws {
        let film = try await Film(Self.data(name))
        let (part, file) = try await Self.seen(film.session, around: 2)
        #expect(part.lowerBound == 0 && file.pictures.first?.time == 0)
        #expect(file.flashes.count == 2 && zip(file.flashes, [1, 3]).allSatisfy { abs($0 - $1) < 0.11 }, "\(file.flashes)")
        guard name != "carried-none.mp4" else { return }
        // MP3 at the low rate blurs the start of a tone
        #expect(file.tones.count == 2 && zip(file.tones, file.flashes).allSatisfy { abs($0 - $1) < 0.08 }, "\(file.tones) with \(file.flashes)")
    }

    // MARK: - Trouble

    @Test func tooLittleSpace_isSaidBeforeAnythingIsLoaded() async throws {
        let film = try await Film(try await RepeatedFilm.long().data), before = Self.leftFiles
        try await film.session.open()
        let sent = film.web.sentBytes, needed = Int64(Double(film.web.content.count) * 0.2)

        await #expect(throws: CocoaError(.fileWriteOutOfSpace)) { try await ClipFile.write(film.session, around: 3000, free: { _ in needed * 9 / 10 }) }

        #expect(film.web.sentBytes == sent && Self.leftFiles == before)
        let clip = try await ClipFile.write(film.session, around: 3000, free: { _ in needed * 11 / 10 })
        try FileManager.default.removeItem(at: clip.url)
    }

    /// The user leaves the app, iOS stops it for a while, and all connections are gone when it comes back.
    @Test func writing_goesOnAfterTheAppWasAway() async throws {
        let long = try await RepeatedFilm.long(), film = try await Film(long.data, pace: 60_000)
        let share = OSAllocatedUnfairLock(initialState: 0.0)
        let writing = Task { try await ClipFile.write(film.session, around: 3000, longest: 120) { new in share.withLock { $0 = new } } }
        while share.withLock({ $0 }) < 0.1 { try await Task.sleep(for: .milliseconds(10)) }

        await film.store.suspend()
        try await Task.sleep(for: .seconds(1))
        let before = share.withLock { $0 }
        try await Task.sleep(for: .seconds(1))
        #expect(share.withLock { $0 } == before && before < 1, "It waits")
        await film.store.resume()

        let clip = try await writing.value
        defer { try? FileManager.default.removeItem(at: clip.url) }
        let file = try await SeenFile(clip.url)
        #expect(file.flashes.count > 58 && file.flashes.allSatisfy { RepeatedFilm.isFlash((clip.seconds?.lowerBound ?? 0) + $0) })
    }

    @Test func cancelling_endsWriting_andLeavesNothing() async throws {
        let film = try await Film(try await RepeatedFilm.long().data, pace: 100_000), before = Self.leftFiles
        try await film.session.open()
        let writing = Task { try await ClipFile.write(film.session, around: 3000) }
        while Self.leftFiles == before { try await Task.sleep(for: .milliseconds(5)) }

        writing.cancel()

        await #expect(throws: CancellationError.self) { _ = try await writing.value }
        #expect(Self.leftFiles == before)
    }

    /// The index of the film never comes, and others may be waiting for it, too.
    @Test func cancelling_doesNotWaitForASilentServer() async throws {
        let film = try await Film(Self.data("ordinary.mp4")) { _ in .silence }
        let writing = Task { try await ClipFile.write(film.session, around: 1) }
        while film.web.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let began = ProcessInfo.processInfo.systemUptime
        writing.cancel()
        await #expect(throws: CancellationError.self) { _ = try await writing.value }
        #expect(ProcessInfo.processInfo.systemUptime - began < 2)
        await film.session.end()
    }

    @Test func fileThatIsGone_givesItsError_andLeavesNothing() async throws {
        let before = Self.leftFiles, index = try await RepeatedFilm.long().index
        let film = try await Film(try await RepeatedFilm.long().data) { $0.range.lowerBound > index.upperBound + 2_000_000 ? .status(404) : .content }
        try await film.session.open()
        await #expect(throws: RangeStoreError.self) { try await ClipFile.write(film.session, around: 5000) }
        #expect(Self.leftFiles == before)
    }

    // MARK: - Packaged films

    #if canImport(Packager)
    @Test(arguments: QueueSuites.PackagedFilmTests.kinds)
    func packagedFilm_hasItsPicturesAndSound(_ kind: QueueSuites.PackagedFilmTests.Kind) async throws {
        let original = try await SeenFile(try MP4Suites.MP4IndexTests.clip("ordinary.mp4"))
        let clip = try await PackagedClip(kind.name, type: kind.type)

        let (part, file) = try await Self.seen(clip.film, around: 3)

        #expect(abs(part.lowerBound) < 0.002 && abs(part.upperBound - 6) < 0.3)
        #expect(file.pictures.count == 60 && file.pictures.first?.time == 0)
        for (index, picture) in file.pictures.enumerated() {
            #expect(abs(picture.time - Double(index) / 10) < 0.002)
        }
        #expect(file.shows(original, from: 0))
        #expect(file.peak > 0.05 && abs(file.soundSeconds - 6) < 0.3)
    }

    /// Keyframes are ten seconds apart, so the part begins between two. The pictures from the keyframe on are in the file, unseen.
    @Test(arguments: [15.0, 24]) func packagedFilm_canBeginBetweenKeyframes(place: Double) async throws {
        let original = try await SeenFile(try MP4Suites.MP4IndexTests.clip("ordinary.mp4"))
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
        // The player was at the piece before, so the packager could simply go on
        let window = ClipFile.window(try await clip.film.clipMarks(), around: place, longest: 6)
        for piece in 0..<window.lowerBound { _ = try await clip.film.piece(piece, alone: piece == 0) }

        let (part, file) = try await Self.seen(clip.film, around: place, longest: 6)

        #expect(part.contains(place) && part.upperBound - part.lowerBound < 10.5, "\(part)")
        #expect(file.pictures.first?.time == 0)
        for (index, picture) in file.pictures.enumerated() { #expect(abs(picture.time - Double(index) / 10) < 0.002) }
        #expect(file.shows(original, from: Int((part.lowerBound * 10).rounded())))
    }

    /// The player jumped about before, so the film holds pieces that begin with the pictures since the keyframe. A clip with such a
    /// piece in the middle has pictures twice, and iOS cannot save a part of it.
    @Test func packagedFilm_isWhole_afterThePlayerJumped() async throws {
        let original = try await SeenFile(try MP4Suites.MP4IndexTests.clip("ordinary.mp4"))
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
        try await clip.film.open()
        for piece in [7, 3, 4, 2, 9, 8] { _ = try await clip.served(FragmentPlaylist.pieceName(piece)) }

        let written = try await ClipFile.write(clip.film, around: 10)
        defer { try? FileManager.default.removeItem(at: written.url) }
        let file = try await SeenFile(written.url)

        for (index, picture) in file.pictures.enumerated() { #expect(abs(picture.time - Double(index) / 10) < 0.002) }
        #expect(file.shows(original, from: 0))
        try await VideoTrimManager().withTrimmedVideo(from: written.url, startTime: CMTime(value: 3, timescale: 1), endTime: CMTime(value: 17, timescale: 1)) { url in
            let seconds = try await AVURLAsset(url: url).load(.duration).seconds
            #expect(abs(seconds - 14) < 0.2)
        }
        // The film on screen is as it was
        #expect(await clip.film.madeBytes() > 0)
    }

    /// The film promises more than there is, and only its end tells.
    @Test func packagedFilm_thatBreaksOff_endsWithItsLastPicture() async throws {
        let whole = try Data(contentsOf: QueueTestClips.file("mkv-h264", type: "mkv"))
        let clip = try await PackagedClip("", type: "", content: whole.prefix(whole.count / 2))
        let (part, file) = try await Self.seen(clip.film, around: 1), last = try #require(file.pictures.last?.time)
        try await clip.film.open()
        // A clip is made by a film of its own. This one learns its end by itself
        for piece in 0..<(try #require(await clip.film.description).pieces) { _ = try await clip.film.piece(piece, alone: piece == 0) }
        let end = try #require(await clip.film.end)
        // Its sound goes on a little longer than its pictures
        #expect(end < 5 && last > 1 && last < end)
        #expect(abs(part.upperBound - end) < 0.05 && abs(file.seconds - end) < 0.05, "\(file.seconds) of \(end)")
    }
    #endif
}
