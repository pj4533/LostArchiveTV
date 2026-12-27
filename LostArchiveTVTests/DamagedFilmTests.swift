//
//  DamagedFilmTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import os
import Testing
import VideoToolbox
@testable import LATV

/// Damaged uploads as intact files. What is restored has to be the same pictures and sounds, at the same moments, as in the whole film.
@Suite(.timeLimit(.minutes(2)))
struct DamagedFilmTests {
    static func clip(_ name: String) throws -> Data {
        let parts = name.split(separator: ".").map(String.init)
        return try Data(contentsOf: QueueTestClips.file(parts[0], type: parts[1]))
    }

    static func restored(_ data: Data) async throws -> RestoredFile? {
        let reader = CountingReader(data)
        return try await DamagedFilm(source: reader, content: reader, size: reader.size).restored()
    }

    /// One sample with its bytes, and when it is played: a film can begin in the middle of a sound.
    struct Content: Equatable {
        let bytes: Data
        let seconds: Double
        static func == (a: Content, b: Content) -> Bool { a.bytes == b.bytes && abs(a.seconds - b.seconds) < 0.0015 }
    }

    static func content(_ kind: MP4Track.Kind, of film: any ByteRangeReader, _ size: Int64) async throws -> [Content] {
        let index = try await MP4Index.open(film, fileBytes: size), track = try #require(index.tracks.first { $0.kind == kind })
        guard case .single(let delay, let start, _) = track.edits else { throw MP4Error.unsupported("several edits") }
        var content: [Content] = []
        for sample in try await index.reader(for: track, limits: MP4Limits()).samples(0..<track.sampleCount) {
            content.append(Content(bytes: try await film.exactly(sample.place..<sample.place + Int64(sample.size)),
                                   seconds: Double(sample.time + sample.offset - start + delay) / Double(track.timescale)))
        }
        return content
    }

    static func content(_ kind: MP4Track.Kind, of data: Data) async throws -> [Content] {
        try await content(kind, of: CountingReader(data), Int64(data.count))
    }

    // MARK: - Intact films

    @Test(arguments: MediaProbeTests.table.keys.sorted())
    func onlyDamagedFilms_areRestored(name: String) async throws {
        let isDamaged = ["end-only.mov", "start-overwritten.mov", "no-index.mp4"].contains(name)
        do {
            let film = try await Self.restored(try Self.clip(name))
            #expect((film != nil) == isDamaged)
        } catch MP4Error.unsupported, MP4Error.noIndex {
            #expect(name == "no-index.mp4", "It was made with settings that are not known")
        }
    }

    // MARK: - Only the end

    @Test func onlyTheEnd_isTheRestOfTheFilm_withTheSoundInStep() async throws {
        // Arrange
        let whole = try Self.clip("mov-h264.mov")

        // Act
        let film = try #require(try await Self.restored(try Self.clip("end-only.mov")))

        // Assert
        #expect(film.damage == .onlyTheEnd)
        let pictures = try await Self.content(.picture, of: whole), left = try await Self.content(.picture, of: film, film.size)
        #expect(left.count == 40)
        let shift = pictures[pictures.count - left.count].seconds - left[0].seconds
        #expect(left.map(\.bytes) == pictures.suffix(left.count).map(\.bytes))
        #expect(abs(left.map(\.seconds).min() ?? 1) < 0.001)
        let sounds = try await Self.content(.sound, of: whole), heard = try await Self.content(.sound, of: film, film.size)
        #expect(heard.count > 30)
        #expect(heard == sounds.suffix(heard.count).map { Content(bytes: $0.bytes, seconds: $0.seconds - shift) })
        #expect(try #require(heard.first).seconds <= 0, "No silence at the start")
    }

    /// Many films store their sound a little ahead of the pictures. Of such a film, the sound that belongs to the first pictures is lost.
    @Test func soundThatBeginsAfterThePicture_keepsItsPlace() async throws {
        // Arrange: ten packets of 64 ms before their pictures
        let whole = try await RepeatedFilm(times: 3, hasIndexAtEnd: true, soundAhead: 10)

        // Act: the film breaks in with its second keyframe
        let film = try #require(try await Self.restored(Data(whole.data.dropFirst(whole.keyframes[1]))))

        // Assert
        #expect(film.damage == .onlyTheEnd)
        let pictures = try await Self.content(.picture, of: whole.data), left = try await Self.content(.picture, of: film, film.size)
        #expect(left == pictures.suffix(100).map { Content(bytes: $0.bytes, seconds: $0.seconds - 2) })
        let sounds = try await Self.content(.sound, of: whole.data), heard = try await Self.content(.sound, of: film, film.size)
        #expect(heard == sounds.suffix(heard.count).map { Content(bytes: $0.bytes, seconds: $0.seconds - 2) })
        #expect(abs(try #require(heard.first).seconds - 0.6) < 0.1, "\(heard.first?.seconds ?? -1)")

        // Apple's reader understands it in the same way: first nothing, then the sound
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try await film.exactly(0..<film.size).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first), parts = try await track.load(.segments)
        #expect(parts.map(\.isEmpty) == [true, false])
        #expect(abs(try #require(parts.first).timeMapping.target.duration.seconds - (heard.first?.seconds ?? 0)) < 0.002)
    }

    /// In sound that is not compressed every moment is a sample: 2.9 million of them in this minute.
    ///
    /// - Parameters:
    ///   - lost: so many keyframes, two seconds apart.
    ///   - more: bytes that are lost behind the last of them. Then the film begins with the next one.
    @Test(arguments: [(lost: 5, more: 0), (25, 0), (5, 777)], [0, 7])
    func uncompressedSound_isRestored(_ cut: (lost: Int, more: Int), soundAhead: Int) async throws {
        // Arrange
        let whole = try await RepeatedFilm(times: 15, hasIndexAtEnd: true, soundAhead: soundAhead, isPlain: true)

        // Act
        let film = try #require(try await Self.restored(Data(whole.data.dropFirst(whole.keyframes[cut.lost] + cut.more))))

        // Assert
        #expect(film.damage == .onlyTheEnd)
        let begin = 2 * (cut.lost + (cut.more > 0 ? 1 : 0)), index = try await MP4Index.open(film, fileBytes: film.size)
        #expect(try await Self.content(.picture, of: film, film.size).count == (60 - begin) * 10)
        let track = try #require(index.tracks.first { $0.kind == .sound })
        guard case .single(let delay, let start, _) = track.edits else { Issue.record("several edits"); return }
        // Of the sound ahead of the pictures, what belongs to the first of them did not arrive, unless a later keyframe is the first
        let late = cut.more == 0 ? soundAhead * RepeatedFilm.plainChunk : 0
        #expect(Int(delay - start) == late)
        #expect(track.sampleCount == (60 - begin) * 48_000 - late)
        var sound = Data()
        for stretch in try await index.reader(for: track).stretches() { sound += try await film.exactly(stretch.place..<stretch.endPlace) }
        let period = (0..<40).map(RepeatedFilm.plainSound).reduce(Data(), +), all = (0..<15).reduce(into: Data()) { all, _ in all += period }
        #expect(sound == all.suffix(track.sampleCount * 2))
    }

    /// Real uploads exist of which only the sound and the last black pictures arrived.
    @Test func noKeyframeLeft_isRefused() async throws {
        let clip = try Self.clip("end-only.mov"), index = try #require(clip.range(of: Data("moov".utf8), options: .backwards)).lowerBound - 4
        await #expect(throws: MP4Error.cut("every keyframe")) { try await Self.restored(Data(clip.dropFirst(index - 600))) }
    }

    // MARK: - The start overwritten

    @Test func pageOverTheStart_costsNothingWhenTheIndexIsAtTheEnd() async throws {
        let film = try #require(try await Self.restored(try Self.clip("start-overwritten.mov"))), whole = try Self.clip("mov-h264.mov")
        #expect(film.damage == .startOverwritten)
        for kind in [MP4Track.Kind.picture, .sound] {
            let left = try await Self.content(kind, of: film, film.size), all = try await Self.content(kind, of: whole)
            #expect(left.count > all.count / 2)
            let shift = (all.last?.seconds ?? 0) - (left.last?.seconds ?? 0)
            #expect(left == all.suffix(left.count).map { Content(bytes: $0.bytes, seconds: $0.seconds - shift) })
        }
    }

    static let page = Data("""
        <html>
        <head><title>502 Bad Gateway</title></head>
        <body bgcolor="white">
        <center><h1>502 Bad Gateway</h1></center>
        <hr><center>nginx/1.4.6</center>
        </body>
        </html>
        <!-- a padding to disable MSIE and Chrome friendly error page -->
        <!-- a padding to disable MSIE and Chrome friendly error page -->

        """.utf8)

    @Test func pageOverTheFrontOfTheIndex_losesNoPicture_andNoSound() async throws {
        // Arrange: the headers of the film and of its first track are gone
        let whole = try Self.clip("ordinary.mp4"), page = Self.page.prefix(325), damaged = page + whole.dropFirst(page.count)

        // Act
        let film = try #require(try await Self.restored(Data(damaged)))

        // Assert
        #expect(film.damage == .startOverwritten)
        #expect(film.size == Int64(whole.count))
        for kind in [MP4Track.Kind.picture, .sound] {
            let left = try await Self.content(kind, of: film, film.size), all = try await Self.content(kind, of: whole)
            #expect(left.map(\.bytes) == all.map(\.bytes))
            let shifts = zip(left, all).map { $0.seconds - $1.seconds }
            #expect((shifts.max() ?? 1) - (shifts.min() ?? 0) < 0.001, "They run at the same speed")
            #expect(shifts.allSatisfy { abs($0) < 0.001 }, "\(shifts.first ?? 1)")
        }
    }

    /// What stands over the start of a Flash file.
    static let noise = Data((0..<40).map { UInt8(truncatingIfNeeded: $0 * 73 + 5) | 0x80 })

    @Test func flashWithADamagedHeader_beginsAtItsFirstWholeTag() async throws {
        let whole = try Self.clip("flv-h264.flv"), noise = Self.noise
        let film = try #require(try await Self.restored(noise + whole.dropFirst(40)))
        #expect(film.damage == .startOverwritten)
        let restored = try await film.exactly(0..<film.size)
        #expect(restored.prefix(4) == Data("FLV".utf8) + [1])
        // The first tag holds the metadata only
        #expect(restored.dropFirst(13) == whole.suffix(restored.count - 13))
        let first = Int(MP4Bytes.words(whole.subdata(in: 13..<17))[0] & 0xFF_FFFF)
        #expect(restored.count == whole.count - first - 15)
    }

    // MARK: - No index

    /// A film whose upload stopped: pictures one after the other, then zeros up to the length of the whole film.
    struct Unindexed {
        var data = Data()
        var pictures: [Data] = []
        var settings: UnindexedFilm.Settings
        var media: Range<Int64>

        init(_ name: String = "ordinary.mp4", behind: Data = Data(), zeros: Int = 100_000, cut: Int = 0) async throws {
            try await self.init(of: try DamagedFilmTests.clip(name), behind: behind, zeros: zeros, cut: cut)
        }

        init(of film: Data, behind: Data = Data(), zeros: Int = 100_000, cut: Int = 0) async throws {
            let index = try await MP4Index.open(CountingReader(film), fileBytes: Int64(film.count))
            let track = try #require(index.tracks.first { $0.kind == .picture })
            let config = try #require(track.descriptions.range(of: Data("avcC".utf8))), sets = [UInt8](track.descriptions[config.upperBound...])
            let length = Int(sets[6]) << 8 | Int(sets[7]), next = 8 + length + 1, last = Int(sets[next]) << 8 | Int(sets[next + 1])
            let sequence = Data(sets[8..<8 + length]), picture = Data(sets[next + 2..<next + 2 + last])
            settings = UnindexedFilm.Settings(name: "test", picture: picture, sequence: sequence, silentSequence: sequence, rate: 10, silentRate: 5)
            pictures = try await DamagedFilmTests.content(.picture, of: film).map(\.bytes)
            let content = pictures.reduce(Data(), +).dropLast(cut) + behind + Data(count: zeros)
            data = Data([0, 0, 0, 20]) + Data("ftypqt  ".utf8) + Data(count: 8) + Data([0, 0, 0, 1]) + Data("mdat".utf8) + Data(count: 4)
            let size = UInt32(content.count + 16)
            data += withUnsafeBytes(of: size.bigEndian) { Data($0) }
            media = Int64(data.count)..<Int64(data.count + content.count)
            data += content
        }

        func restored(known: [UnindexedFilm.Settings]? = nil) async throws -> RestoredFile {
            let reader = CountingReader(data)
            return try await UnindexedFilm(source: reader, content: reader, size: reader.size, means: .init(known: known ?? [settings])).restored(media)
        }
    }

    @Test func picturesWithoutAnIndex_areAllThere() async throws {
        for cut in [0, 7] {
            let clip = try await Unindexed(cut: cut)

            let film = try await clip.restored()

            #expect(film.damage == .noIndex && film.hasLostSound)
            let start = UnitStream.startCode, data = try await film.exactly(0..<film.size)
            let head = start + clip.settings.sequence + start + clip.settings.picture
            #expect(data.prefix(head.count) == head)
            // Each picture as before, but for the lengths in front of its units
            var place = head.count
            for picture in cut == 0 ? clip.pictures : clip.pictures.dropLast() {
                var unit = 0
                while unit < picture.count {
                    let length = Int(MP4Bytes.words(picture.subdata(in: unit..<unit + 4))[0])
                    #expect(data.subdata(in: place + unit..<place + unit + 4) == start)
                    #expect(data.subdata(in: place + unit + 4..<place + unit + 4 + length) == picture.subdata(in: unit + 4..<unit + 4 + length))
                    unit += 4 + length
                }
                place += picture.count
            }
            #expect(place == data.count)
            let seconds = try #require(film.seconds)
            #expect(seconds > 40 && seconds < 48, "\(seconds)")
        }
    }

    /// The number of pictures per second and the size would be wrong, or the picture would be damaged.
    @Test func settingsOfOtherFilms_areNotTaken() async throws {
        let clip = try await Unindexed(), other = try await Unindexed("h264-lossless.mp4").settings
        await #expect(throws: MP4Error.unsupported("pictures of an unknown kind without an index")) { try await clip.restored(known: UnindexedFilm.Settings.periscope) }
        await #expect(throws: MP4Error.unsupported("pictures of an unknown kind without an index")) { try await clip.restored(known: [other]) }
        #expect(try await clip.restored(known: [other, clip.settings]).size > 0)
    }

    /// An app in the background gets no decoder. That says nothing about the film.
    @Test func refusedDecoder_isNoVerdict() async throws {
        let clip = try await Unindexed(), reader = CountingReader(clip.data), isRefused = OSAllocatedUnfairLock(initialState: true)
        let means = UnindexedFilm.Means(known: [clip.settings]) { isRefused.withLock { $0 } ? .failure(.init(status: kVTInvalidSessionErr)) : UnindexedFilm.Means.decoder(for: $0) }
        let film = UnindexedFilm(source: reader, content: reader, size: reader.size, means: means)
        await #expect(throws: UnindexedFilm.NoDecoder(status: kVTInvalidSessionErr)) { try await film.restored(clip.media) }
        isRefused.withLock { $0 = false }
        #expect(try await film.restored(clip.media).size > 0)
    }

    /// Sound is never left out without a word.
    @Test func soundBehindThePictures_isNotLostSilently() async throws {
        let sound = try await Self.content(.sound, of: try Self.clip("ordinary.mp4")).map(\.bytes).reduce(Data(), +)
        let clip = try await Unindexed(behind: sound)
        await #expect(throws: MP4Error.unsupported("sound without an index")) { try await clip.restored() }
    }

    @Test func unitsFromAnyPlace_areThoseOfTheWholeFilm() async throws {
        let clip = try await Unindexed(zeros: 0), reader = CountingReader(clip.data)
        let whole = try await UnitStream(reader, film: clip.media).exactly(clip.media)
        #expect(whole != clip.data.subdata(in: Int(clip.media.lowerBound)..<Int(clip.media.upperBound)))
        var random = MadeUpFilm.Random(state: 53), used = UnitStream(reader, film: clip.media)
        for round in 0..<400 {
            if round % 3 == 0 { used = UnitStream(reader, film: clip.media) }
            let from = random.next(whole.count - 1), to = min(whole.count, from + 1 + random.next(round % 2 == 0 ? 12 : 9000))
            let part = try await used.exactly(clip.media.lowerBound + Int64(from)..<clip.media.lowerBound + Int64(to))
            #expect(part == whole.subdata(in: from..<to), "\(from)..<\(to)")
        }
    }

    // MARK: - More damage

    /// Changes four bytes behind the n-th box of a type. `at` counts from the version of the box.
    private static func patch(_ data: inout Data, _ type: String, _ number: Int, at place: Int, _ value: UInt32) throws {
        var from = data.startIndex, found: Range<Data.Index>?
        for _ in 0...number {
            found = data.range(of: Data(type.utf8), in: from..<data.endIndex)
            from = try #require(found).upperBound
        }
        let start = from + place
        data.replaceSubrange(start..<start + 4, with: withUnsafeBytes(of: value.bigEndian) { Data($0) })
    }

    /// The film's own unit comes from the other tracks. Here it would be larger than any number.
    @Test func wildLengthOfTheOtherTrack_isRefused() async throws {
        var clip = try Self.clip("ordinary.mp4")
        try Self.patch(&clip, "tkhd", 1, at: 20, .max)
        try Self.patch(&clip, "mdhd", 1, at: 12, .max)
        try Self.patch(&clip, "mdhd", 1, at: 16, 1)
        let damaged = Self.page + Data(repeating: 0x20, count: max(0, 360 - Self.page.count))
        await #expect(throws: MP4Error.damaged("a time is out of range")) { try await Self.restored(damaged.prefix(360) + clip.dropFirst(360)) }
    }

    /// The picture of a film whose list of edits begins in millions of years.
    @Test(arguments: [(packets: 900, soundUnit: UInt32?.none), (900, 1), (0, nil)])
    func wildEdits_areRefused(packets: Int, soundUnit: UInt32?) async throws {
        let options = MadeUpFilm.Options(packets: packets, hasLongHeaders: true, pictureEdits: [(length: 20_000, start: 1 << 59)]), made = MadeUpFilm(options)
        var clip = made.wholeFile()
        try Self.patch(&clip, "mdhd", 0, at: 20, 1)
        if let soundUnit { try Self.patch(&clip, "mdhd", 1, at: 20, soundUnit) }
        let source = CountingReader(clip), index = try await MP4Index.open(source, fileBytes: source.size)
        let writer = IndexWriter(index: index, usable: 0..<source.size, content: source)
        do {
            _ = try await writer.restored(.onlyTheEnd)
            #expect(packets == 0, "Without sound nothing depends on when the picture began")
        } catch MP4Error.damaged {
            #expect(packets > 0)
        }
    }

    /// Pictures are looked at to check the index. One that is larger than any real picture is not loaded for that.
    @Test func hugePicture_isNotLoaded() async throws {
        let made = MadeUpFilm(.init(packets: 0, largePicture: (0, 20 << 20))), source = made.reader()
        let writer = IndexWriter(index: try await MP4Index.open(source, fileBytes: made.size), usable: 0..<made.size, content: source)
        await #expect(throws: MP4Error.tooLarge("picture 0 with \(20 << 20) bytes")) { try await writer.restored(.onlyTheEnd) }
        #expect(await source.bytesRead < 1_000_000)
    }

    /// Reading has to end, with a film or with an `MP4Error`, and never asks for bytes outside the file. A crash ends the whole run.
    @Test(arguments: ["end-only.mov", "start-overwritten.mov", "ordinary.mp4", "flv-h264.flv", "no-index.mp4"])
    func anyFurtherDamage_isSurvived(name: String) async throws {
        var random = MadeUpFilm.Random(state: 1912)
        let clip = try Self.clip(name), first = Data(Self.page.prefix(325)) + clip.dropFirst(325)
        for round in 0..<250 {
            var data = name == "ordinary.mp4" ? Data(first) : clip
            if round % 3 == 0 { data = Data(data.prefix(random.next(data.count))) }
            if round % 3 == 1 { data = Data(data.dropFirst(random.next(data.count))) }
            for _ in 0..<random.next(12) where !data.isEmpty { data[data.startIndex + random.next(data.count)] = UInt8(random.next(256)) }
            // The largest number there is, somewhere in the headers
            if round % 2 == 1, data.count > 8 {
                let place = data.startIndex + random.next(min(data.count, 6000) - 4)
                data.replaceSubrange(place..<place + 4, with: Data(repeating: 0xFF, count: 4))
            }
            do {
                guard let film = try await Self.restored(data) else { continue }
                #expect(film.size > 0 && film.size < Int64(data.count) + 100_000)
                _ = try await film.exactly(0..<film.size)
            } catch is MP4Error {}
        }
    }
}
