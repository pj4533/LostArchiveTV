//
//  MP4ShortcutTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// The two ways around tables that cannot be read in the middle. Each has to be right, or to refuse.
    struct MP4ShortcutTests {
        /// The tables of small films count as long ones.
        private static let eager = MP4Limits(wholeRows: 4, partRows: 8)

        private typealias Ways = (chunk: MP4SampleReader.Way, order: MP4SampleReader.Way)

        /// Reads every place of a film with the shortcuts, each with a new reader, and compares.
        private func ways(_ film: MadeUpFilm, from share: Double = 0.4, limits: MP4Limits = eager) async throws -> [Ways] {
            let index = try await MP4Index.open(film.reader(), fileBytes: film.size)
            var ways: [Ways] = []
            for (track, expected) in zip(index.tracks, [film.pictures, film.packets]) {
                let reader = try await index.reader(for: track, limits: limits), first = Int(Double(track.sampleCount) * share)
                for start in [first, first + 400, first + 100] {
                    let range = reader.wholeGroups(around: start..<start + 60)
                    #expect(try await reader.samples(range) == Array(expected[range]))
                }
                ways.append((await reader.chunkWay, await reader.orderWay))
            }
            return ways
        }

        private func isRefused(_ way: MP4SampleReader.Way) -> Bool { if case .refused = way { true } else { false } }

        @Test func ordinaryFilm_needsNeitherTable() async throws {
            let ways = try await ways(MadeUpFilm(.init(pictures: 6000, packets: 9000)))
            #expect(ways[0] == (.shortcut, .shortcut))
            #expect(ways[1].chunk == .shortcut)
        }

        @Test func bytesBetweenTheChunks_theFitRefuses() async throws {
            let ways = try await ways(MadeUpFilm(.init(pictures: 6000, packets: 9000, gap: 3)))
            #expect(isRefused(ways[0].chunk))
            #expect(isRefused(ways[1].chunk))
            #expect(ways[0].order == .shortcut)
        }

        @Test func samplesOfEqualSize_theFitRefuses() async throws {
            let ways = try await ways(MadeUpFilm(.init(pictures: 6000, packets: 9000, hasEqualSizes: true)))
            #expect(isRefused(ways[0].chunk))
            #expect(isRefused(ways[1].chunk))
        }

        @Test(arguments: [500, 1000])
        func picturesLaterThanTheirOrderSays_theOrderRefuses(by: Int) async throws {
            let ways = try await ways(MadeUpFilm(.init(pictures: 60_000, packets: 90_000, lateFrom: (20_000, by))))
            #expect(isRefused(ways[0].order))
        }

        @Test func aGapInTheCounts_theOrderRefuses() async throws {
            let ways = try await ways(MadeUpFilm(.init(pictures: 6000, packets: 9000, countsJumpFrom: 1000)))
            #expect(isRefused(ways[0].order))
            #expect(ways[0].chunk == .shortcut)
        }

        @Test func unevenTimes_theOrderRefuses() async throws {
            let ways = try await ways(MadeUpFilm(.init(pictures: 6000, packets: 9000, hasUnevenTimes: true)))
            #expect(isRefused(ways[0].order))
        }

        /// Counted from the end, every offset and every place would belong to another sample.
        @Test(arguments: [true, false])
        func rowsThatDoNotAddUp_areCountedFromTheStart(usesShortcuts: Bool) async throws {
            let film = MadeUpFilm(.init(pictures: 6000, packets: 9000, surplusOffsets: 5, surplusInLastChunk: 5))
            _ = try await ways(film, from: 0.8, limits: MP4Limits(wholeRows: 4, partRows: 8, usesShortcuts: usesShortcuts))
        }

        @Test(arguments: MP4IndexTests.clips)
        func realClips_giveTheSameWithAndWithoutShortcuts(name: String) async throws {
            let source = try CountingReader(try MP4IndexTests.clip(name)), index = try await MP4Index.open(source, fileBytes: source.size)
            for track in index.tracks {
                for place in MP4SampleReaderTests.places(in: try await index.reader(for: track)) {
                    let reader = try await index.reader(for: track, limits: MP4Limits(wholeRows: 0, partRows: 8))
                    let exact = try await index.reader(for: track, limits: MP4Limits(wholeRows: 0, partRows: 8, usesShortcuts: false))
                    #expect(try await reader.samples(place) == (try await exact.samples(place)), "\(name) \(place)")
                }
            }
        }

        /// These were made by an encoder and not by a test, with pictures that refer to later ones.
        @Test(arguments: ["ordinary.mp4", "h264-444.mp4", "h264-10bit.mp4", "h264-interlaced.mp4", "uneven-keyframes.mp4"])
        func orderInRealPictures_isFound(name: String) async throws {
            let source = try CountingReader(try MP4IndexTests.clip(name)), index = try await MP4Index.open(source, fileBytes: source.size)
            let reader = try await index.reader(for: index.tracks[0], limits: MP4Limits(wholeRows: 0, partRows: 8))
            let group = reader.wholeGroups(around: 30..<31)
            #expect(Set(try await reader.samples(group).map(\.offset)).count > 2)
            #expect(await reader.orderWay == .shortcut)
        }
    }
}
