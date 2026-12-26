//
//  MP4StretchTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// Samples counted in stretches are the same samples as one by one.
    struct MP4StretchTests {
        private static func samples(_ stretches: [MP4Stretch]) -> [MP4Sample] {
            stretches.flatMap { stretch in
                (0..<stretch.count).map { index in
                    let first = stretch.first
                    return MP4Sample(number: first.number + index, time: first.time + Int64(index) * first.duration, duration: first.duration, offset: first.offset,
                                     place: first.place + Int64(index * first.size), size: first.size, isKey: first.isKey, description: first.description)
                }
            }
        }

        @Test(arguments: MP4IndexTests.clips)
        func stretchesOfATrack_areItsSamples(name: String) async throws {
            let source = try CountingReader(try MP4IndexTests.clip(name)), index = try await MP4Index.open(source, fileBytes: source.size)
            for track in index.tracks {
                let all = try await index.reader(for: track).samples(0..<track.sampleCount), stretches = try await index.reader(for: track).stretches()
                #expect(Self.samples(stretches) == all)
                if case .fixed = track.sizes, track.kind == .sound { #expect(stretches.count <= track.chunks.count + 2) }
            }
        }

        @Test func aMinuteOfUncompressedSound_isAFewHundredStretches() async throws {
            let film = try await RepeatedFilm(times: 15, isPlain: true), source = CountingReader(film.data)
            let index = try await MP4Index.open(source, fileBytes: source.size), track = try #require(index.tracks.first { $0.kind == .sound })
            #expect(track.sampleCount > MP4SampleReader.mostSamples)
            let stretches = try await index.reader(for: track).stretches()
            #expect(stretches.count == 600)
            #expect(stretches.reduce(0) { $0 + $1.count } == track.sampleCount)
        }

        /// What is there of a damaged film, compared with looking at each sample.
        @Test func rest_beginsAndEndsWithAWholeSample() {
            var random = MadeUpFilm.Random(state: 3), found = 0
            for _ in 0..<3000 {
                var stretches: [MP4Stretch] = [], place = Int64(random.next(20)), time: Int64 = 0, number = 0
                for _ in 0..<1 + random.next(6) {
                    let count = 1 + random.next(5), duration = Int64(random.next(4))
                    let first = MP4Sample(number: number, time: time, duration: duration, offset: 0, place: place, size: random.next(4), isKey: true, description: 1)
                    let stretch = MP4Stretch(first: first, count: count)
                    stretches.append(stretch)
                    (number, time) = (number + count, stretch.endTime)
                    // Not always in order
                    place = max(0, stretch.endPlace + Int64(random.next(12)) - 4)
                }
                let moment = Int64(random.next(30)) - 5, low = Int64(random.next(40)), bytes = low..<low + Int64(random.next(60))
                func isHere(_ sample: MP4Sample) -> Bool { sample.place >= bytes.lowerBound && sample.place + Int64(sample.size) <= bytes.upperBound }
                let expected = Self.samples(stretches).drop { $0.time + $0.duration <= moment || !isHere($0) }.prefix(while: isHere)

                let rest = Self.samples(MP4Stretch.rest(of: stretches, after: moment, within: bytes))

                #expect(rest == Array(expected))
                found += rest.isEmpty ? 0 : 1
            }
            #expect(found > 500)
        }
    }
}
