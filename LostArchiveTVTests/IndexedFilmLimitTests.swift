//
//  IndexedFilmLimitTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// Films that lack their end, and films that promise more than a phone can hold.
    @Suite(.timeLimit(.minutes(2))) struct IndexedFilmLimitTests {
        // MARK: - Uploads that broke off

        /// A player that is offered a fragment waits for it. So everything on the list has to be in the file, down to the last byte.
        @Test(arguments: ["ordinary.mp4", "sound-apart.mp4", "large-index.mp4", "carried-long-sound.mp4"], [1, 100, 0.1])
        func everyFragmentOnTheList_canBeMade(name: String, missing: Double) async throws {
            let whole = try Data(contentsOf: try MP4IndexTests.clip(name)), count = try await FragmentWriterTests.film(whole).plan.pieces.count
            let lost = missing < 1 ? Int(Double(whole.count) * missing) : Int(missing)

            let film = try await FragmentWriterTests.film(whole.dropLast(lost))

            #expect((1..<count).contains(film.plan.pieces.count), "\(film.plan.pieces.count) of \(count)")
            if missing >= 1 { #expect(film.plan.pieces.count >= count - 2, "No more than what is lost") }
            for number in film.plan.pieces.indices {
                await #expect(throws: Never.self, "\(number)") { try await film.fragment(number) }
            }
        }

        // MARK: - Too much

        private static func open(_ options: MadeUpFilm.Options) async throws -> (IndexedFilm, CountingReader) {
            let made = MadeUpFilm(options), source = made.reader(), index = try await MP4Index.open(source, fileBytes: made.size)
            return (try await IndexedFilm(index: index, content: source, pictures: nil, sounds: nil), source)
        }

        @Test func hugePicture_isNotLoaded() async throws {
            await #expect(throws: MP4Error.self) { try await Self.open(.init(packets: 0, largePicture: (0, 20 << 20))) }
            // One further on does not stand in the way of the rest
            let keyframe = try await Self.open(.init(packets: 0)).0.plan.pieces[2].pictures.lowerBound
            let (film, source) = try await Self.open(.init(packets: 0, largePicture: (keyframe, 20 << 20)))
            let piece = try #require(film.plan.pieces.firstIndex { $0.pictures.lowerBound == keyframe })
            await #expect(throws: MP4Error.self) { try await film.firstPicture(of: piece) }
            #expect(await source.bytesRead < 1_000_000)
        }

        @Test func hugeFragment_isNotLoaded() async throws {
            let (film, source) = try await Self.open(.init(packets: 0, largePicture: (100, 40 << 20)))
            let number = try #require(film.plan.pieces.firstIndex { $0.pictures.contains(100) })
            await #expect(throws: MP4Error.self) { try await film.fragment(number) }
            #expect(await source.bytesRead < 1_000_000)
            #expect(try await film.fragment(number == 0 ? 1 : 0).count > 1000, "The others are fine")
        }

        /// A minute of 4K film at 100 Mbit/s has to work.
        @Test func largePicture_isLoaded() async throws {
            let (film, _) = try await Self.open(.init(packets: 0, largePicture: (0, 12 << 20)))
            #expect(try await film.fragment(0).count > 12 << 20)
        }

        /// Billions of samples are allowed, because nothing contradicts them at first. Going through them one by one would take minutes.
        @Test func billionsOfSamples_areRefusedAtOnce() throws {
            let count = 0xFFFF_FFFF, began = ProcessInfo.processInfo.systemUptime
            let times = try MP4Times(words: [UInt32(count), 1000], sampleCount: count)
            #expect(throws: MP4Error.self) {
                try FragmentPlan(picture: .init(timescale: 30_000, times: times, keyframes: nil), sound: nil, bytes: 1_000_000)
            }
            // As many, and an ordinary length: each lasts next to nothing
            let short = try MP4Times(words: [UInt32(count), 1], sampleCount: count)
            let plan = try FragmentPlan(picture: .init(timescale: 1_000_000, times: short, keyframes: nil), sound: nil, bytes: 1_000_000)
            #expect(plan.pieces.count < 3000)
            #expect(ProcessInfo.processInfo.systemUptime - began < 1)
        }

        /// 30 seconds in one fragment, as between keyframes that lie far apart.
        @Test func hugeAmountOfUncompressedSound_isRefusedAtOnce() async throws {
            let data = try await RepeatedFilm(times: 15, isPlain: true).data
            await #expect(throws: MP4Error.self) { try await FragmentWriterTests.film(data, limits: .init(bytes: 1e9, seconds: 30...30)) }
            _ = try await FragmentWriterTests.film(data, limits: .init(bytes: 1e9, seconds: 20...20))
        }

        @Test func yearsOfSound_areRefused() throws {
            let picture = FragmentPlan.Track(timescale: 30_000, times: try MP4Times(words: [900, 1000], sampleCount: 900), keyframes: nil)
            let sound = FragmentPlan.Track(timescale: 8000, times: try MP4Times(words: [900, 0x7FFF_FFFF], sampleCount: 900), keyframes: nil)
            #expect(throws: MP4Error.self) { try FragmentPlan(picture: picture, sound: sound, bytes: 1_000_000) }
        }
    }
}
