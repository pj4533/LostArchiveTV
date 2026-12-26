//
//  MP4SampleReaderTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// Reading a part of the film with the rows of the index that this part needs.
    struct MP4SampleReaderTests {
        /// Tables of a few rows are read in parts too.
        static let smallParts = MP4Limits(wholeRows: 4, partRows: 8, usesShortcuts: false)
        /// Two hours, 6 MB of index.
        static let longFilm = MadeUpFilm(.init(pictures: 216_000, packets: 337_500))

        /// Two seconds of samples at five places, from one keyframe to another.
        static func places(in reader: MP4SampleReader) -> [Range<Int>] {
            [0, 0.27, 0.5, 0.81, 1].map { share in
                let count = reader.track.sampleCount, first = min(count - 1, Int(Double(count) * share))
                let end = reader.times.firstSample(from: reader.times.time(of: first) + 2 * reader.track.timescale)
                return reader.wholeGroups(around: first..<max(first + 1, end))
            }
        }

        @Test(arguments: MP4IndexTests.clips)
        func rowsForAPlace_equalTheWholeTables(name: String) async throws {
            let source = try CountingReader(try MP4IndexTests.clip(name)), index = try await MP4Index.open(source, fileBytes: source.size)
            for track in index.tracks {
                let all = try await index.reader(for: track).samples(0..<track.sampleCount)
                #expect(all.count == track.sampleCount)
                for limits in [MP4Limits(), Self.smallParts] {
                    for place in Self.places(in: try await index.reader(for: track)) {
                        let reader = try await index.reader(for: track, limits: limits)
                        let found = try await reader.samples(place)
                        #expect(found == Array(all[place]), "\(name) \(place)")
                    }
                }
            }
        }

        @Test func startOfAFilmWithALargeIndex_readsLittle() async throws {
            let source = try CountingReader(try MP4IndexTests.clip("large-index.mp4"))
            for share in [0, 0.5, 0.9] {
                await source.reset()
                let index = try await MP4Index.open(source, fileBytes: source.size)
                let reader = try await index.reader(for: index.tracks[0]), first = Int(Double(reader.track.sampleCount) * share)
                _ = try await reader.samples(reader.wholeGroups(around: first..<first + 4))
                #expect(await source.bytesRead < 40_000)
            }
        }

        @Test func placesInALongFilm_areRight_andNeedLittleOfTheIndex() async throws {
            let film = Self.longFilm, source = film.reader()
            #expect(film.index.count > 5_000_000)
            for place in 0..<5 {
                await source.reset()
                let index = try await MP4Index.open(source, fileBytes: film.size)
                let opening = await source.bytesRead
                #expect(opening < 30_000)
                for (track, expected) in zip(index.tracks, [film.pictures, film.packets]) {
                    let reader = try await index.reader(for: track), range = Self.places(in: reader)[place]
                    let found = try await reader.samples(range)
                    #expect(found == Array(expected[range]))
                    // How long the very last chunk is, nothing tells. The end of the table is close there.
                    #expect(await reader.chunkWay == .shortcut || place == 4)
                    if track.kind == .picture { #expect(await reader.orderWay == .shortcut) }
                }
                let read = await source.bytesRead(in: index.place)
                #expect(read < 400_000)
            }
        }

        @Test func withoutShortcuts_theTablesGiveTheSame() async throws {
            let film = Self.longFilm, source = film.reader(), index = try await MP4Index.open(source, fileBytes: film.size)
            for (track, expected) in zip(index.tracks, [film.pictures, film.packets]) {
                for place in Self.places(in: try await index.reader(for: track)) {
                    let reader = try await index.reader(for: track, limits: MP4Limits(usesShortcuts: false))
                    await source.reset()
                    let found = try await reader.samples(place)
                    #expect(found == Array(expected[place]))
                    #expect(await reader.chunkWay == .table)
                    // Never more than one half of each table, and the part that goes past it
                    #expect(await source.bytesRead(in: index.place) < 3_000_000)
                }
            }
        }

        @Test func goingOnThroughTheFilm_readsAFewRowsEachTime() async throws {
            let film = Self.longFilm, source = film.reader(), index = try await MP4Index.open(source, fileBytes: film.size)
            for (track, expected) in zip(index.tracks, [film.pictures, film.packets]) {
                let reader = try await index.reader(for: track)
                var range = Self.places(in: reader)[1]
                _ = try await reader.samples(range)
                await source.reset()
                for _ in 0..<40 {
                    range = reader.wholeGroups(around: range.upperBound..<range.upperBound + 90)
                    let found = try await reader.samples(range)
                    #expect(found == Array(expected[range]))
                }
                #expect(await source.bytesRead(in: index.place) / 40 < 25_000)
            }
        }

        /// A player asks for the next piece before it has the last one, and jumps in between.
        @Test(arguments: [true, false])
        func manyCallsAtOnce_getTheirOwnSamples(usesShortcuts: Bool) async throws {
            let film = Self.longFilm, index = try await MP4Index.open(film.reader(), fileBytes: film.size)
            for (track, expected) in zip(index.tracks, [film.pictures, film.packets]) {
                let reader = try await index.reader(for: track, limits: MP4Limits(usesShortcuts: usesShortcuts))
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for number in 0..<24 {
                        group.addTask {
                            let first = number * 7919 % 24 * (track.sampleCount / 24), range = reader.wholeGroups(around: first..<first + 50)
                            let found = try await reader.samples(range)
                            #expect(found == Array(expected[range]))
                        }
                    }
                    try await group.waitForAll()
                }
            }
        }

        /// In `sound-apart` a whole track can be one chunk. Where a sample lies in it is the sum of all sizes before it.
        @Test func oneChunkForTheWholeFilm_isAddedUpOnce() async throws {
            let film = MadeUpFilm(.init(pictures: 200_000, packets: 0, isOneChunk: true)), source = film.reader()
            let index = try await MP4Index.open(source, fileBytes: film.size), reader = try await index.reader(for: index.tracks[0])
            var range = reader.wholeGroups(around: 150_000..<150_050)
            let found = try await reader.samples(range)
            #expect(found == Array(film.pictures[range]))
            await source.reset()
            for _ in 0..<10 {
                range = reader.wholeGroups(around: range.upperBound..<range.upperBound + 50)
                let found = try await reader.samples(range)
                #expect(found == Array(film.pictures[range]))
            }
            #expect(await source.bytesRead(in: index.place) < 100_000)
        }

        @Test func rangesOutsideTheTrack_areCutOff() async throws {
            let film = MadeUpFilm(), index = try await MP4Index.open(film.reader(), fileBytes: film.size)
            let reader = try await index.reader(for: index.tracks[0]), count = film.pictures.count
            #expect(try await reader.samples(-5..<2) == Array(film.pictures[0..<2]))
            #expect(try await reader.samples(count - 1..<count + 9) == Array(film.pictures[(count - 1)...]))
            #expect(try await reader.samples(count..<count + 9).isEmpty)
        }
    }
}
