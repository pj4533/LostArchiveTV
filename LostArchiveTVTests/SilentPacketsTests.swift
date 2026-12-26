//
//  SilentPacketsTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// AVPlayer plays packets one right after the other. So with the silence between them they have to be where their times say.
    struct SilentPacketsTests {
        private static let duration: Int64 = 1024

        /// Sound that begins late or early, with pauses, cut into fragments of any length.
        @Test func soundWithPauses_hasNoGap_andKeepsItsTimes() throws {
            var random = MadeUpFilm.Random(state: 71), pauses = 0
            for _ in 0..<300 {
                // Arrange
                var words: [UInt32] = [], count = 0
                for _ in 0..<1 + random.next(4) {
                    let some = 1 + random.next(60), pause = random.next(3) == 0 ? random.next(1400) : random.next(150_000)
                    words += [UInt32(some), UInt32(Self.duration), 1, UInt32(Int(Self.duration) + pause)]
                    count += some + 1
                    pauses += 1
                }
                count += 40
                words += [40, UInt32(Self.duration)]
                let times = try MP4Times(words: words, sampleCount: count), sound = 0..<count
                let silence = SilentPackets(packet: Data([1, 2]), duration: try #require(times.usualDuration), times: times, sound: sound, mostBytes: 1 << 20, moment: 9600)
                // The film begins with the sound, or up to two seconds before it
                var cuts = [500 - Int64(random.next(3) == 0 ? random.next(1000) : random.next(100_000))]
                while (cuts.last ?? 0) < times.end { cuts.append((cuts.last ?? 0) + 4000 + Int64(random.next(90_000))) }

                // Act
                var packets: [MP4Sample] = [], ends: Int64?
                for (start, end) in zip(cuts, cuts.dropFirst()) {
                    let range = (start == cuts[0] ? 0 : times.firstSample(from: start))..<times.firstSample(from: end)
                    let samples = range.map { MP4Sample(number: $0, time: times.time(of: $0), duration: times.time(of: $0 + 1) - times.time(of: $0), offset: 0, place: 5, size: 9, isKey: true, description: 1) }
                    let (filled, end) = try silence.filled(samples, range, from: start, to: end)
                    let first = try #require(filled.first)
                    // Behind the last sound a moment more or less changes nothing
                    #expect(ends == nil || ends == first.time || range.lowerBound == count, "One fragment goes on where the other ended")
                    packets += filled
                    ends = end
                }

                // Assert
                #expect(packets.filter { $0.number >= 0 }.map(\.number) == Array(sound))
                #expect(packets.filter { $0.number >= 0 }.allSatisfy { $0.time == times.time(of: $0.number) })
                // What the player closes, or has too much, between two packets
                let heard = packets[...(packets.lastIndex { $0.number >= 0 } ?? 0)], gaps = zip(heard, heard.dropFirst()).map { $1.time - $0.time - Self.duration }
                #expect(gaps.allSatisfy { abs($0) <= Self.duration / 2 }, "\(gaps.map(abs).max() ?? 0)")
                #expect(gaps.count { $0 != 0 } <= words.count / 4, "Only where a pause begins")
                #expect((packets.first?.time ?? 0) - cuts[0] < Self.duration)
            }
            #expect(pauses > 500)
        }

        /// One packet with an odd length at the start does not make a pause of every other.
        @Test func usualDuration_isThatOfMostPackets() throws {
            let times = try MP4Times(words: [1, 1, 5, 1024, 1, 9000, 7, 1024], sampleCount: 14)
            #expect(times.usualDuration == 1024)
            #expect(times.longestDuration == 9000)
        }

        /// Without silence of its own kind, a pause cannot be filled, and the rest of the sound would come early.
        @Test(arguments: [0..<0, 40..<41, 40..<50]) func pauseInAKindWithoutKnownSilence_isRefused(pause: Range<Int>) async throws {
            var data = try await RepeatedFilm(times: 2, pause: pause).data
            let tag = try #require(data.range(of: Data("mp4a".utf8)))
            data.replaceSubrange(tag, with: Data("ac-3".utf8))
            // One packet of 64 ms that is missing is no pause worth it
            guard pause.count > 3 else { _ = try await FragmentWriterTests.film(data); return }
            await #expect(throws: MP4Error.unsupported("sound of kind ac-3 with a pause")) { try await FragmentWriterTests.film(data) }
        }
    }
}
