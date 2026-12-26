#if canImport(Packager)
import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension WaitingSuites {
    /// Films whose pictures no iPhone plays, after the packager has made H.264 of them.
    @Suite(.timeLimit(.minutes(2)))
    struct ConvertedFilmTests {
        typealias Kind = QueueSuites.PackagedFilmTests.Kind

        /// All of these last six seconds and show the same moving picture, with a loud tone.
        static let kinds = [
            converted("mpeg4-asp", "mp4", "mpeg4", "aac", "index", copiesSound: true),
            converted("avi-msmpeg4", "avi", "msmpeg4v3", "mp3", "index"),
            converted("wmv1", "wmv", "wmv1", "wmav1", "reader"),
            converted("wmv2", "wmv", "wmv2", "wmav2", "reader"),
            converted("flv-h263", "flv", "flv1", "mp3", "search"),
            converted("mpeg1-ps", "mpg", "mpeg1video", "mp2", "search", rate: 25),
            converted("mpeg2-ps", "mpg", "mpeg2video", "mp2", "search", rate: 25),
            converted("mov-cinepak", "mov", "cinepak", "adpcm_ima_qt", "index"),
            converted("mov-svq1", "mov", "svq1", "pcm_mulaw", "index"),
            converted("mov-mjpeg-ulaw", "mov", "mjpeg", "pcm_mulaw", "index"),
            converted("prores", "mov", "prores", "pcm_s16le", "index", rate: 5),
            converted("rm-rv10", "rm", "rv10", "ra_144", "search"),
            converted("h264-lossless", "mp4", "h264", "aac", "index", copiesSound: true),
            converted("h264-10bit", "mp4", "h264", "aac", "index", copiesSound: true),
            converted("vp8-webm", "webm", "vp8", "vorbis", "index"),
            converted("vp9-webm", "webm", "vp9", "opus", "index"),
            converted("theora-ogv", "ogv", "theora", "vorbis", "reader"),
        ]

        private static func converted(_ name: String, _ type: String, _ picture: String, _ sound: String, _ places: String,
                                      copiesSound: Bool = false, rate: Double = 10) -> Kind {
            Kind(name: name, type: type, picture: picture, sound: sound, copiesSound: copiesSound, places: places, converts: true, rate: rate)
        }

        private func clip(_ kind: Kind) async throws -> PackagedClip {
            try await PackagedClip(kind.name, type: kind.type, converts: true)
        }

        private func whole(_ clip: PackagedClip) async throws -> DecodedFile {
            try await clip.film.open()
            return try await DecodedFile(clip.file(of: Array(0..<(try #require(await clip.film.description).pieces))))
        }

        /// The same moving picture in a file that is only copied.
        private func original() async throws -> DecodedFile {
            try await whole(PackagedClip("mkv-h264", type: "mkv"))
        }

        // MARK: - Content

        @Test(arguments: kinds)
        func film_hasItsPicturesAtTheirTimes_andItsSound(_ kind: Kind) async throws {
            let clip = try await clip(kind), original = try await original()

            let decoded = try await whole(clip)

            let film = try #require(await clip.film.description)
            #expect(film.convertsPicture)
            #expect(film.picture == kind.picture && film.sound == kind.sound && film.copiesSound == kind.copiesSound)
            #expect(film.places == kind.places)
            #expect(decoded.size == CGSize(width: 128, height: 96))
            // A piece that begins between two pictures repeats the one that is still shown
            #expect((Int(6 * kind.rate)...Int(6 * kind.rate) + film.pieces).contains(decoded.pictures.count), "\(decoded.pictures.count)")
            for number in 0..<Int(6 * kind.rate) {
                let time = Double(number) / kind.rate
                #expect(decoded.pictures.contains { abs($0 - time) < 0.003 }, "No picture at \(time)")
            }
            for (time, look) in zip(decoded.pictures, decoded.looks) {
                let same = try #require(original.pictures.lastIndex { $0 <= time + 0.003 })
                #expect(look.distance(to: original.looks[same]) < 9, "Another picture at \(time)")
            }
            #expect(decoded.loudness > -40, "\(decoded.loudness) dB")
            #expect(abs(decoded.soundFrom) < 0.01)
            #expect(abs(decoded.soundSeconds - 6) < 0.3)
            #expect(abs(try #require(await clip.film.end) - 6) < 0.15)
        }

        @Test(arguments: kinds)
        func piece_afterAJump_isTheSameMoment(_ kind: Kind) async throws {
            let clip = try await clip(kind), original = try await original()
            try await clip.film.open()
            let film = try #require(await clip.film.description)

            for piece in (0..<film.pieces).reversed() {
                let decoded = try await DecodedFile(clip.file(of: [piece]))
                let from = film.marks[piece], first = try #require(decoded.pictures.first), look = try #require(decoded.looks.first)
                #expect(abs(first - from) < 0.002, "Every converted piece begins with a keyframe at its beginning")
                let same = try #require(original.pictures.lastIndex { $0 <= first + 0.021 })
                #expect(look.distance(to: original.looks[same]) < 9)
                #expect(decoded.loudness > -40, "\(decoded.loudness) dB in piece \(piece)")
                // Not later than one packet, of which the clips with the lowest rate have eight in a second
                #expect(abs(decoded.soundFrom - from) < 0.13)
            }
        }

        /// The first piece is short, so that it is there soon. With the second one there is enough for a start.
        @Test func firstPiece_isAboutASecond() async throws {
            let clip = try await PackagedClip("flash-and-beep", type: "wmv", start: 4, converts: true)
            try await clip.film.open()
            let film = try #require(await clip.film.description), first = film.firstPiece

            #expect(abs(film.marks[first + 1] - film.marks[first] - 1.1) < 0.01)
            try await clip.film.build(from: film.start)
            #expect(clip.film.ledger.stretch(from: film.start).pieces == 2)
        }

        /// The search for the sound reads on in the film, and must be over before the first picture is converted. Such films were
        /// refused as if they had no picture.
        @Test(arguments: [("ts-late-ac3-mpeg2", "m2ts", "mpeg2video", 20.0), ("mkv-late-ac3-mpeg4", "mkv", "mpeg4", 35)])
        func soundThatBeginsLate_isHeard(name: String, type: String, picture: String, from: Double) async throws {
            let clip = try await PackagedClip(name, type: type, converts: true)

            try await clip.film.open()

            let film = try #require(await clip.film.description), first = try #require(film.marks.firstIndex { $0 > from - 2 && $0 <= from })
            #expect(film.convertsPicture && film.picture == picture)
            #expect(film.sound == "ac3" && film.copiesSound && !film.lacksSound)
            let begin = try await DecodedFile(clip.file(of: [0]))
            #expect(abs(try #require(begin.pictures.first)) < 0.002, "The film begins at its beginning")
            #expect(begin.pictures.count >= 11 && begin.loudness < -60, "Before the sound there is silence")
            #expect(try await DecodedFile(clip.file(of: [first - 2])).loudness < -60)
            // The piece in which it begins, with the silence before it
            let around = try await DecodedFile(clip.file(of: [first]))
            #expect(abs(around.heardFrom - from) < 0.05, "\(around.heardFrom)")
            let last = try await DecodedFile(clip.file(of: [film.pieces - 1]))
            #expect(last.loudness > -40, "\(last.loudness) dB in the last piece")
            #expect(!last.pictures.isEmpty)
        }

        // MARK: - Picture and sound together

        /// A white picture and a beep at each full second.
        @Test func flashAndBeep_comeTogether() async throws {
            let decoded = try await whole(PackagedClip("flash-and-beep", type: "wmv", converts: true))

            let flashes = zip(decoded.pictures, decoded.looks).filter { $0.1.brightness > 128 }.map(\.0)
            // Decoders of Windows Media sound leave out the very first moment
            #expect(flashes.count == 12 && decoded.beeps.count == 11, "\(flashes) \(decoded.beeps)")
            for (flash, beep) in zip(flashes.dropFirst(), decoded.beeps) { #expect(abs(flash - beep) < 0.01, "\(flash) and \(beep)") }
        }

        @Test func flashAndBeep_comeTogether_alsoAfterJumps() async throws {
            let clip = try await PackagedClip("flash-and-beep", type: "wmv", converts: true)
            try await clip.film.open()

            for piece in [5, 2, 4, 1] {
                let decoded = try await DecodedFile(clip.file(of: [piece]))
                let flashes = zip(decoded.pictures, decoded.looks).filter { $0.1.brightness > 128 }.map(\.0)
                #expect(flashes.count >= 2 && flashes.count == decoded.beeps.count, "\(flashes) \(decoded.beeps)")
                for (flash, beep) in zip(flashes, decoded.beeps) { #expect(abs(flash - beep) < 0.01, "\(flash) and \(beep) in piece \(piece)") }
            }
        }

        /// The same for sound that is only copied. AVPlayer plays AAC earlier than its times say, and HE-AAC still earlier. When the header
        /// names HE-AAC, the reader for files does not leave out as much as the player (`CarriedFormatTests.heAAC_isHeardInTime`).
        @Test(arguments: [("flash-and-beep", "mkv", 0), ("mkv-he-aac", "mkv", 962.0 / 48_000), ("ts-he-aac", "m2ts", 0)])
        func flashAndBeep_comeTogether_whereNothingIsConverted(name: String, type: String, readerIsLate: Double) async throws {
            let clip = try await PackagedClip(name, type: type)

            let decoded = try await whole(clip)

            let film = try #require(await clip.film.description)
            #expect(film.copiesSound && !film.convertsPicture)
            let flashes = zip(decoded.pictures, decoded.looks).filter { $0.1.brightness > 128 }.map(\.0)
            #expect(flashes.count == 12 && decoded.beeps.count == 12, "\(flashes) \(decoded.beeps)")
            for (flash, beep) in zip(flashes, decoded.beeps) { #expect(abs(flash + readerIsLate - beep) < 0.01, "\(flash) and \(beep)") }
        }

        // MARK: - Shape

        @Test func turnedFilmWithWideDots_isUpright_andHasItsTrueShape() async throws {
            let original = try await original()

            let decoded = try await whole(PackagedClip("mpeg4-turned", type: "mp4", converts: true))

            #expect(decoded.size == CGSize(width: 96, height: 170))
            let look = try #require(decoded.looks.first), before = try #require(original.looks.first)
            let right = look.distance(to: before.turned), left = look.distance(to: before.turned.turned.turned)
            #expect(min(right, left) < 25 && max(right, left) > 40, "\(right) and \(left)")
            #expect(left < right, "ffmpeg's 90 degrees are against the clock")
        }

        // MARK: - When the system takes the encoder away

        /// Everything about it that a player would notice.
        private func check(_ piece: DecodedFile, like whole: DecodedFile, from: Double, to: Double) throws {
            let expected = zip(whole.pictures, whole.looks).filter { $0.0 > from - 0.001 && $0.0 < to - 0.001 }
            try #require(piece.pictures.count == expected.count && expected.count > 10)
            for (index, (time, look)) in expected.enumerated() {
                #expect(abs(piece.pictures[index] - time) < 0.002)
                #expect(piece.looks[index].distance(to: look) < 9, "Another picture at \(time)")
            }
            #expect(piece.loudness > -40)
        }

        /// The library itself makes the piece once more. The session is used without the film, which would hide it by trying again.
        @Test func encoderThatIsTakenAway_isReplacedAtOnce() async throws {
            let clip = try await PackagedClip("wmv2", type: "wmv", converts: true), whole = try await whole(clip)
            let source = PackagerSource(clip.file, size: try await clip.store.size(of: clip.file, priority: .current), store: clip.store, priority: .current)
            let session = PackagerSession(source)
            let film = try await session.open(start: 0, statedSeconds: nil, copiesAV1: false, converts: true)
            let header = try await session.header()

            for piece in [0, 1, 2] {
                await session.loseEncoder()
                let data = try await session.piece(piece, alone: piece == 0).data
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
                try (header + data).write(to: url)
                try check(try await DecodedFile(url), like: whole, from: film.marks[piece], to: film.marks[piece + 1])
            }
        }

        /// As in the first moments after the app has come back. Nothing is known against the film, so nobody may hear of it.
        @Test func encoderThatIsRefusedForAWhile_isWaitedFor() async throws {
            let clip = try await PackagedClip("wmv2", type: "wmv", converts: true), whole = try await whole(clip)
            let film = try #require(await clip.film.description)
            await clip.film.dropMemory()
            await clip.film.loseEncoder(refusals: 3)

            let piece = try await DecodedFile(clip.file(of: [1]))

            try check(piece, like: whole, from: film.marks[1], to: film.marks[2])
        }

        /// A jump ends the piece that is being made. Its pictures are still in the encoder, and once came out with the next piece,
        /// which then could not be written.
        @Test func pieceThatWasInterrupted_leavesNothingToTheNextOne() async throws {
            let content = try QueueSuites.PackagedFilmTests.padded("ts-late-ac3-mpeg2", type: "m2ts"), held = content.count / 2..<content.count * 9 / 10
            let isHeld = OSAllocatedUnfairLock(initialState: false)
            let clip = try await PackagedClip("", type: "", content: content, converts: true, script: { request in
                let isMissing = request.range.overlaps(held) && isHeld.withLock { $0 }
                return isMissing ? .stop(max(0, held.lowerBound - request.range.lowerBound)) : .content
            })
            try await clip.film.open()
            // Each piece is to be made by the one who asks for it, so that it ends when that one stops waiting
            await clip.film.keep(ahead: 0)
            let film = try #require(await clip.film.description)
            isHeld.withLock { $0 = true }
            await clip.store.dropMemory()
            var interrupted: Int?
            for piece in film.pieces / 4..<film.pieces where interrupted == nil {
                let asking = Task { try await clip.served(FragmentPlaylist.pieceName(piece)) }
                let isMade = await eventually(timeout: .seconds(1.5)) { clip.film.ledger.stretch(from: film.marks[piece] + 0.01).pieces > 0 }
                guard !isMade else { continue }
                interrupted = piece
                asking.cancel()
                _ = await asking.result
            }
            let piece = try #require(interrupted, "Nothing was held back")
            isHeld.withLock { $0 = false }

            let decoded = try await DecodedFile(clip.file(of: [piece]))

            #expect(abs(try #require(decoded.pictures.first) - film.marks[piece]) < 0.002)
            #expect((50...51).contains(decoded.pictures.count), "\(decoded.pictures.count)")
        }

        // MARK: - Memory

        @Test func memoryForConverting_isReported_andGivenBack() async throws {
            let clip = try await PackagedClip("wmv2", type: "wmv", converts: true)
            try await clip.film.build(from: 0)
            #expect(await clip.film.converterBytes > 128 * 96 * 3 / 2 * 16)

            await clip.film.rest()

            #expect(await clip.film.converterBytes == 0)
            await clip.film.dropMemory()
            #expect(try await !clip.served("1.m4s").isEmpty, "It comes back with the next piece")
        }

        @Test func filmBesideTheScreen_restsOnceItCanStart() async throws {
            let clip = try await PackagedClip("wmv2", type: "wmv", converts: true)
            await clip.film.setPriority(.neighbour)
            try await clip.film.build(from: 0)
            #expect(clip.film.ledger.stretch(from: 0).isEnough)
            #expect(await clip.film.converterBytes == 0)
        }

        @Test func manyFilmsAtOnce_takeTurns() async throws {
            let turns = ConverterTurn()
            let clips = try await withThrowingTaskGroup(of: PackagedClip.self) { group in
                for kind in Self.kinds.prefix(6) {
                    group.addTask {
                        let clip = try await PackagedClip(kind.name, type: kind.type, converts: true, turns: turns)
                        try await clip.film.build(from: 0)
                        return clip
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            var converting = 0
            for clip in clips {
                #expect(clip.film.ledger.stretch(from: 0).isEnough)
                if await clip.film.converterBytes > 0 { converting += 1 }
            }
            #expect(converting <= 1, "\(converting) films keep a decoder and an encoder")
        }
    }
}
#endif
