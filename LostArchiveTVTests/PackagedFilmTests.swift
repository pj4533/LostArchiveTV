#if canImport(Packager)
import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
    /// What comes out of the packager, without a player. Apple's own reader says whether the pieces are good. It occupies
    /// threads while it decodes, so these tests run one at a time like those with players.
    @Suite(.timeLimit(.minutes(2)))
    struct PackagedFilmTests {
        struct Kind: CustomTestStringConvertible, Sendable {
            let name: String, type: String, picture: String, sound: String, copiesSound: Bool, places: String
            var converts = false, rate = 10.0
            var testDescription: String { "\(name).\(type)" }
        }

        /// One film for each way through the packager. All last six seconds, with ten pictures per second and a loud tone.
        static let kinds = [
            Kind(name: "mkv-h264", type: "mkv", picture: "h264", sound: "aac", copiesSound: true, places: "index"),
            Kind(name: "flv-h264", type: "flv", picture: "h264", sound: "aac", copiesSound: true, places: "search"),
            Kind(name: "mp3-in-mp4", type: "mp4", picture: "h264", sound: "mp3", copiesSound: false, places: "index"),
            Kind(name: "ts-hevc-latm", type: "m2ts", picture: "hevc", sound: "aac_latm", copiesSound: false, places: "search"),
            Kind(name: "hevc-hev1-opus", type: "mp4", picture: "hevc", sound: "opus", copiesSound: false, places: "index"),
            Kind(name: "ts-as-mp4", type: "mp4", picture: "h264", sound: "aac", copiesSound: true, places: "search"),
        ]

        // MARK: - Content

        @Test(arguments: kinds)
        func film_hasAllPicturesAtTheirTimes_andItsSound(_ kind: Kind) async throws {
            let clip = try await PackagedClip(kind.name, type: kind.type)

            try await clip.film.open()

            let film = try #require(await clip.film.description)
            #expect(film.picture == kind.picture && film.sound == kind.sound && film.copiesSound == kind.copiesSound)
            #expect(film.places == kind.places)
            let decoded = try await DecodedFile(clip.file(of: Array(0..<film.pieces)))
            #expect(decoded.pictures.count == 60)
            for (index, time) in decoded.pictures.enumerated() { #expect(abs(time - Double(index) / 10) < 0.002) }
            #expect(decoded.loudness > -40, "\(decoded.loudness) dB")
            #expect(abs(decoded.soundFrom) < 0.05)
            #expect(abs(decoded.soundSeconds - 6) < 0.3)
            #expect(abs(try #require(await clip.film.end) - 6) < 0.05)
        }

        @Test(arguments: kinds)
        func piece_afterAJump_isTheSameMoment(_ kind: Kind) async throws {
            let clip = try await PackagedClip(kind.name, type: kind.type)
            try await clip.film.open()
            let film = try #require(await clip.film.description)

            for piece in (0..<film.pieces).reversed() {
                let decoded = try await DecodedFile(clip.file(of: [piece]))
                let from = film.marks[piece], to = piece + 1 < film.pieces ? film.marks[piece + 1] : 6
                let shown = decoded.pictures.filter { $0 > from - 0.05 }
                #expect(abs(try #require(shown.first) - from) < 0.11)
                #expect(abs(try #require(shown.last) - (to - 0.1)) < 0.11)
                #expect(try #require(decoded.pictures.first) > from - 0.11, "Pictures before the piece move the player's clock")
                #expect(decoded.loudness > -40, "\(decoded.loudness) dB in piece \(piece)")
                #expect(abs(decoded.soundFrom - from) < 0.13)
            }
        }

        /// The pictures from the last keyframe on are needed, but must not be shown.
        @Test func piece_betweenTwoKeyframes_beginsAtItsTime() async throws {
            let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
            try await clip.film.open()

            let decoded = try await DecodedFile(clip.file(of: [7]))

            #expect(decoded.pictures.count > 50)
            #expect(abs(try #require(decoded.pictures.first) - 14) < 0.002)
            #expect(zip(decoded.pictures, decoded.pictures.dropFirst()).allSatisfy { $0 <= $1 })
            #expect(abs(try #require(decoded.pictures.last) - 15.9) < 0.002)
        }

        /// The session stands at the wanted piece, but the player has not got the one before it.
        @Test func piece_afterAJump_canBeDecoded_whereverTheSessionStands() async throws {
            let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
            try await clip.film.open()
            for piece in [6, 7, 6] { _ = try await clip.served(FragmentPlaylist.pieceName(piece)) }

            let decoded = try await DecodedFile(clip.file(of: [8]))

            #expect(abs(try #require(decoded.pictures.first) - 16) < 0.002)
        }

        @Test func playlist_beginsWhereTheFilmIsToBegin() async throws {
            let clip = try await PackagedClip("mkv-h264", type: "mkv", start: 4.4)
            try await clip.film.open()

            let text = String(decoding: try await clip.served(FragmentPlaylist.name), as: UTF8.self)

            #expect(text.contains("#EXT-X-START:TIME-OFFSET=4.00000,PRECISE=YES"))
            #expect(text.contains("#EXT-X-ENDLIST"))
            #expect(await clip.film.answer(for: "3.m4s") == nil)
        }

        // MARK: - Sound that is not there at the beginning

        /// At first nobody can tell what this sound is like, or even that there is any. Such films played silently.
        @Test(arguments: [
            ("ts-late-aac", "m2ts", "aac", 20.0), ("ts-late-ac3", "m2ts", "ac3", 35), ("ts-late-mp2", "m2ts", "mp2", 35),
            ("mkv-late-eac3", "mkv", "eac3", 20), ("mkv-late-ac3", "mkv", "ac3", 35),
        ])
        func soundThatBeginsLate_isHeard(name: String, type: String, sound: String, from: Double) async throws {
            let clip = try await PackagedClip(name, type: type)

            try await clip.film.open()

            let film = try #require(await clip.film.description), first = try #require(film.marks.firstIndex { $0 > from - 2 && $0 <= from })
            #expect(film.sound == sound && !film.lacksSound)
            #expect(try await DecodedFile(clip.file(of: [0])).pictures.count == 20, "The film begins at its beginning")
            #expect(try await DecodedFile(clip.file(of: [first - 2])).loudness < -60, "Before it there is silence")
            for piece in [first, film.pieces - 1] {
                let decoded = try await DecodedFile(clip.file(of: [piece]))
                #expect(decoded.loudness > -40, "\(decoded.loudness) dB in piece \(piece)")
                #expect(abs(decoded.soundFrom - film.marks[piece]) < 0.15)
            }
        }

        /// A track without anything in it is no reason to refuse the film, but somebody has to be told.
        @Test func soundThatNeverComes_isNoted() async throws {
            let silent = try await PackagedClip("ts-no-sound", type: "m2ts"), usual = try await PackagedClip("mkv-h264", type: "mkv")
            try await silent.film.open()
            try await usual.film.open()

            let film = try #require(await silent.film.description)
            #expect(film.lacksSound && film.sound == nil)
            #expect(try await DecodedFile(silent.file(of: Array(0..<film.pieces))).pictures.count == 60)
            #expect(await usual.film.description?.lacksSound == false)
        }

        // MARK: - Errors, told apart

        @Test func filmWithOtherPictures_needsAnotherWay() async throws {
            let clip = try await PackagedClip("avi-xvid", type: "avi")
            await #expect { try await clip.film.open() } throws: {
                guard case .notThisWay(let reason) = $0 as? PackagerError else { return false }
                return reason.contains("mpeg4")
            }
        }

        @Test func noFilm_needsAnotherWay() async throws {
            let clip = try await PackagedClip("", type: "", content: RangeServer.content(300_000))
            await #expect { try await clip.film.open() } throws: {
                guard case .notThisWay = $0 as? PackagerError else { return false }
                return true
            }
        }

        @Test func filmWithoutItsIndex_isBroken() async throws {
            let clip = try await PackagedClip("no-index", type: "mp4")
            await #expect { try await clip.film.open() } throws: {
                guard case .broken = $0 as? PackagerError else { return false }
                return true
            }
        }

        /// Nothing was learned about the film, so it must not look like a bad one.
        @Test func refusedBytes_areNotTheFaultOfTheFilm() async throws {
            let clip = try await PackagedClip("mkv-h264", type: "mkv", script: { _ in .status(404) })
            await #expect(throws: RangeStoreError.self) { try await clip.film.open() }
        }

        // MARK: - Giving up

        @Test func openingThatNeverGetsBytes_endsWithItsTask_andWorksLater() async throws {
            let isSilent = OSAllocatedUnfairLock(initialState: true)
            let clip = try await PackagedClip("flv-h264", type: "flv", script: { _ in
                isSilent.withLock { $0 } ? .stop(1000) : .content
            })
            // The first bytes are there, the size is known, and then nothing comes
            let opening = Task { try await clip.film.open() }
            try await Task.sleep(for: .milliseconds(500))
            let began = ProcessInfo.processInfo.systemUptime
            opening.cancel()
            await #expect(throws: CancellationError.self) { try await opening.value }
            #expect(ProcessInfo.processInfo.systemUptime - began < 0.5)

            isSilent.withLock { $0 = false }
            try await clip.film.open()
            #expect(await clip.film.description?.pieces == 3)
        }

        @Test func closedFilm_letsNobodyWait() async throws {
            let clip = try await PackagedClip("flv-h264", type: "flv", script: { _ in .stop(0) })
            let opening = Task { try await clip.film.open() }
            try await Task.sleep(for: .milliseconds(300))

            await clip.film.close()

            await #expect(throws: CancellationError.self) { try await opening.value }
        }

        // MARK: - The end

        /// An upload that broke off in the middle. The container still states its full length.
        private static func half() throws -> Data {
            let whole = try Data(contentsOf: QueueTestClips.file("mkv-h264", type: "mkv"))
            return whole.prefix(whole.count / 2)
        }

        @Test func filmShorterThanItSays_endsWhereItsPicturesEnd() async throws {
            let clip = try await PackagedClip("", type: "", content: Self.half())
            try await clip.film.open()
            let film = try #require(await clip.film.description)
            #expect(film.seconds > 6)

            // All together, as a player loads them
            let decoded = try await DecodedFile(clip.file(of: Array(0..<film.pieces)))

            let end = try #require(await clip.film.end)
            #expect(abs(end - 2.6) < 0.1, "\(end)")
            #expect(await clip.film.reachable(5.5) < end)
            #expect(abs(try #require(decoded.pictures.last) + 0.1 - end) < 0.11)
            #expect(clip.film.ledger.stretch(from: 0).reachesEnd)
            // A new player gets the real length
            let text = String(decoding: try await clip.served(FragmentPlaylist.name), as: UTF8.self)
            let length = text.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.compactMap { Double($0.dropFirst(8).dropLast()) }.reduce(0, +)
            #expect(abs(length - end) < 0.01)
        }

        /// A player that jumps behind the end waits there for ever, unless it gets something to play.
        @Test func pieceBehindTheEnd_isTheLastPicture_onlyAfterAJump() async throws {
            let clip = try await PackagedClip("", type: "", content: Self.half())
            try await clip.film.open()

            let decoded = try await DecodedFile(clip.file(of: [2]))

            #expect(abs(try #require(decoded.pictures.last) - 4.064) < 0.1)
            #expect(decoded.soundSeconds > 0.5)
            #expect(try await !clip.served(FragmentPlaylist.pieceName(1)).isEmpty)
            #expect(try await clip.served(FragmentPlaylist.pieceName(2)).isEmpty)
        }

        /// A film from the beginning has its first picture, wherever the index says that it is.
        @Test(arguments: kinds) func start_isAKeyframeNearThePlaceThatWasAskedFor(_ kind: Kind) async throws {
            // The keyframes are two seconds apart. Without an index, the next one is as good as the last one
            for (wanted, expected) in [(0.0, [0.0]), (2.2, [2, 4]), (5.5, [4])] {
                let clip = try await PackagedClip(kind.name, type: kind.type, start: wanted)
                try await clip.film.open()
                let start = try #require(await clip.film.description?.start)
                #expect(expected.contains { abs(start - $0) < 0.11 }, "\(start) for \(wanted)")
            }
        }

        // MARK: - Work

        @Test func piecesInMemory_areServedAtOnce_andCanBeMadeAgain() async throws {
            let clip = try await PackagedClip("mkv-h264", type: "mkv")
            try await clip.film.build(from: 0)
            #expect(clip.film.ledger.stretch(from: 0).isEnough)
            let answer = try #require(await clip.film.answer(for: "0.m4s"))
            #expect(answer.length != nil, "A piece in memory has a known length")

            await clip.film.dropMemory()
            #expect(try await !clip.served("0.m4s").isEmpty)
        }

        /// The server says nothing any more, and what was in memory is gone. Nobody may take such a film for ready, or for broken.
        @MainActor @Test func droppedPieces_areMissing_untilTheyAreMadeAgain() async throws {
            let isSilent = OSAllocatedUnfairLock(initialState: false)
            let clip = try await PackagedClip("", type: "", content: Self.padded(), script: { _ in isSilent.withLock { $0 } ? .silence : .content })
            let playback = StoredFilmPlayback(clip.film, server: MediaServer())
            try await clip.film.build(from: 0)
            try await clip.film.build(from: 20)
            isSilent.withLock { $0 = true }
            await clip.film.dropMemory()
            await clip.store.dropMemory()
            #expect(clip.film.ledger.stretch(from: 0).isEnough, "A player can still have it")

            let asking = Task { try await clip.served("0.m4s") }

            #expect(await eventually { playback.isStarved(at: 0) })
            #expect(!clip.film.ledger.stretch(from: 0).isEnough)
            isSilent.withLock { $0 = false }
            await clip.store.suspend()
            await clip.store.resume()
            _ = try await asking.value
            // Without a player it is made as well
            await clip.film.dropMemory()
            try await clip.film.build(from: 0)
            for piece in 0...1 { #expect(await clip.film.answer(for: FragmentPlaylist.pieceName(piece))?.length != nil) }
        }

        // MARK: - Whose turn it is

        /// The store lets one request go at a time. - Returns: who came first after the place became free.
        private static func first(film: StorePriority, before opening: StorePriority? = nil, reader: StorePriority) async throws -> String? {
            let web = try await RangeServer(Data(contentsOf: QueueTestClips.file("mkv-h264", type: "mkv"))) { $0.path.contains("held") ? .silence : .content }
            let store = RangeStore(throttle: ArchiveThrottle(limits: .init(perHost: 1, total: 1)), disk: nil, cookie: { nil })
            func file(_ name: String) throws -> StoreFile { StoreFile(identifier: name, name: "film", mirrors: [try web.url("download/\(name)/film")]) }
            let held = try file("held"), film = PackagedFilm(try file("packaged"), store: store, priority: film), other = try file("other")
            if let opening { await film.setPriority(opening) }
            let blocker = Task { try await store.bytes(0..<10, of: held, priority: .current) }
            try await Task.sleep(for: .milliseconds(200))
            let one: @Sendable () async throws -> Void = { try await film.open() }
            let two: @Sendable () async throws -> Void = { _ = try await store.bytes(0..<10, of: other, priority: reader) }
            // The more important one comes last
            let isFilmFirst = (opening ?? .stock) < reader
            let early = Task { try await (isFilmFirst ? one : two)() }
            try await Task.sleep(for: .milliseconds(200))
            let late = Task { try await (isFilmFirst ? two : one)() }
            try await Task.sleep(for: .milliseconds(200))
            blocker.cancel()
            try await early.value
            try await late.value
            await film.close()
            return web.requests.map(\.path).first { !$0.contains("held") }
        }

        /// A film that only might be watched soon once took the place of the one on screen.
        @Test func filmOfTheStock_waitsForTheOneOnScreen() async throws {
            #expect(try await Self.first(film: .stock, reader: .current)?.contains("other") == true)
            #expect(try await Self.first(film: .stock, before: .current, reader: .stock)?.contains("packaged") == true)
        }

        /// Loading ahead goes on in parts, and each used to forget the one before it. That one then went on after the end.
        @Test func closedFilm_loadsNothingMore() async throws {
            let content = try Self.padded(), quiet = 900_000..<content.count - 1_500_000
            let clip = try await PackagedClip("", type: "", content: content, script: { request in
                guard request.range.upperBound > quiet.lowerBound, request.range.lowerBound < quiet.upperBound else { return .content }
                return .stop(max(0, quiet.lowerBound - request.range.lowerBound))
            })
            let reading = Task {
                try await clip.film.open()
                for piece in 0..<8 { _ = try await clip.served(FragmentPlaylist.pieceName(piece)) }
            }
            #expect(await eventually { clip.web.sentBytes >= 900_000 })
            try await Task.sleep(for: .milliseconds(500))
            #expect(clip.web.openCount > 0, "Nobody waits, so this proves nothing")

            await clip.film.close()

            #expect(await eventually(timeout: .seconds(3)) { clip.web.openCount == 0 })
            #expect(await clip.store.counts(of: clip.file).missing == 0)
            await #expect(throws: CancellationError.self) { try await reading.value }
        }

        /// Packets that every reader passes over make the clip larger than what the store loads at once. It lasts 30 s.
        static func padded(_ name: String = "ts-keyframes-10s", type: String = "mp4") throws -> Data {
            let packet = 188, clip = try Data(contentsOf: QueueTestClips.file(name, type: type))
            let nothing = Data([0x47, 0x1f, 0xff, 0x10]) + Data(repeating: 0xff, count: packet - 4)
            let padding = (0..<40).reduce(into: Data()) { all, _ in all += nothing }
            var content = Data()
            for start in stride(from: 0, to: clip.count - packet + 1, by: packet) { content += clip[start..<start + packet] + padding }
            return content
        }

        /// A jump must not wait for a piece that nobody wants any more, whose bytes may never come.
        @Test func jump_goesBeforeWhatWasBegun() async throws {
            let content = try Self.padded(), isHeld = OSAllocatedUnfairLock(initialState: false), held = content.count * 6 / 10..<content.count * 9 / 10
            let film = try await PackagedClip("", type: "", content: content, script: { request in
                isHeld.withLock { $0 } && held.contains(request.range.lowerBound) ? .stop(0) : .content
            })
            try await film.film.open()
            isHeld.withLock { $0 = true }
            let early = Task { try await film.served("12.m4s") }
            try await Task.sleep(for: .seconds(1))
            #expect(film.film.ledger.stretch(from: 24.1).pieces == 0, "Nothing was held back")

            let began = ProcessInfo.processInfo.systemUptime
            #expect(try await !film.served("2.m4s").isEmpty)

            #expect(ProcessInfo.processInfo.systemUptime - began < 2)
            early.cancel()
            await film.film.close()
        }
    }
}
#endif
