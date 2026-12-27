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

        /// So much sooner or later than stated, in units of 1/48000 s, may a packet be heard: half of one, and a little so that rounded
        /// times change nothing.
        private static let most = duration / 2 + duration / 16

        private static func silence(_ times: MP4Times, _ sound: Range<Int>) throws -> SilentPackets {
            let layout = try #require(SoundLayout(times, sound: sound, timescale: 48_000))
            return SilentPackets(packet: Data([1, 2]), layout: layout, sound: sound, mostBytes: 1 << 20, moment: 9600)
        }

        private static func samples(_ range: Range<Int>, _ times: MP4Times) -> [MP4Sample] {
            range.map { MP4Sample(number: $0, time: times.time(of: $0), duration: times.time(of: $0 + 1) - times.time(of: $0), offset: 0, place: 5, size: 9, isKey: true, description: 1) }
        }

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
                let silence = try Self.silence(times, sound)
                // The film begins with the sound, or up to two seconds before it
                var cuts = [500 - Int64(random.next(3) == 0 ? random.next(1000) : random.next(100_000))]
                while (cuts.last ?? 0) < times.end { cuts.append((cuts.last ?? 0) + 4000 + Int64(random.next(90_000))) }

                // Act
                var packets: [MP4Sample] = [], ends: Int64?
                for (start, end) in zip(cuts, cuts.dropFirst()) {
                    let range = (start == cuts[0] ? 0 : times.firstSample(from: start))..<times.firstSample(from: end)
                    let (filled, end) = try silence.filled(Self.samples(range, times), range, from: start, to: end)
                    let first = try #require(filled.first)
                    // Behind the last sound a moment more or less changes nothing
                    #expect(ends == nil || ends == first.time || range.lowerBound == count, "One fragment goes on where the other ended: \(ends ?? 0), \(first.time), \(range) of \(count)")
                    packets += filled
                    ends = end
                }

                // Assert
                #expect(packets.filter { $0.number >= 0 }.map(\.number) == Array(sound))
                let moved = packets.filter { $0.number >= 0 }.map { abs($0.time - times.time(of: $0.number)) }
                #expect(moved.allSatisfy { $0 <= Self.most }, "\(moved.max() ?? 0)")
                // The player would close what lies between two packets
                let heard = packets[...(packets.lastIndex { $0.number >= 0 } ?? 0)]
                #expect(zip(heard, heard.dropFirst()).allSatisfy { $0.time + $0.duration == $1.time })
                #expect(heard.allSatisfy { abs($0.duration - Self.duration) <= 1 })
                #expect((packets.first?.time ?? 0) - cuts[0] < Self.duration)
            }
            #expect(pauses > 500)
        }

        /// Pauses of which none is worth a whole packet, or is a little longer or shorter than some. What is left of each must not add up,
        /// because the player goes on without a jump for as long as somebody watches.
        @Test(arguments: [300, 700, 1300, 1434, 1700, 2047]) func smallPauses_doNotAddUp(pause: Int64) throws {
            let pauses = 500, times = try MP4Times(words: (0..<pauses).flatMap { _ in [9, 1024, 1, UInt32(Self.duration + pause)] }, sampleCount: pauses * 10)
            let sound = 0..<times.sampleCount

            let (packets, _) = try Self.silence(times, sound).filled(Self.samples(sound, times), sound, from: 0, to: times.end)

            // One right after the other, as they are played
            for (number, packet) in packets.enumerated() where packet.number >= 0 {
                let off = Int64(number) * Self.duration - times.time(of: packet.number)
                guard abs(off) > Self.most else { continue }
                Issue.record("\(off) of 48000 at packet \(packet.number)")
                break
            }
            #expect(packets.count { $0.number >= 0 } == sound.count)
        }

        /// A film whose sound states too little time, packet by packet: some are left out, or it would come later and later.
        @Test func soundThatStatesTooLittleTime_staysWithThePicture() throws {
            let times = try MP4Times(words: (0..<200).flatMap { _ in [19, 1024, 1, 100] as [UInt32] }, sampleCount: 4000), sound = 0..<4000

            let (packets, _) = try Self.silence(times, sound).filled(Self.samples(sound, times), sound, from: 0, to: times.end)

            #expect(packets.enumerated().allSatisfy { $1.number < 0 || abs(Int64($0) * Self.duration - times.time(of: $1.number)) <= Self.most + Self.duration / 2 })
            #expect((150...200).contains(4000 - packets.count { $0.number >= 0 }))
        }

        /// 21.33 ms, written in milliseconds, are no pauses and no reason to move anything by a packet.
        @Test func roundedTimes_changeNothing() throws {
            let times = try MP4Times(words: (0..<1000).flatMap { _ in [2, 21, 1, 22] as [UInt32] }, sampleCount: 3000)
            let layout = try #require(SoundLayout(times, sound: 0..<3000, timescale: 1000))
            #expect(layout.stretches.count == 1 && layout.leftOut.isEmpty)
            #expect(abs(layout.duration - 64 / 3) < 0.001)
        }

        /// One packet with an odd length at the start does not make a pause of every other.
        @Test func usualDuration_isThatOfMostPackets() throws {
            let times = try MP4Times(words: [1, 1, 5, 1024, 1, 9000, 7, 1024], sampleCount: 14)
            #expect(times.usualDuration == 1024)
        }

        /// Without silence of its own kind, a pause cannot be filled, and the rest of the sound would come early.
        @Test(arguments: [0..<0, 40..<41, 40..<50]) func pauseInAKindWithoutKnownSilence_isRefused(pause: Range<Int>) async throws {
            var data = try await RepeatedFilm(times: 2, pause: pause).data
            let tag = try #require(data.range(of: Data("mp4a".utf8)))
            data.replaceSubrange(tag, with: Data("ac-3".utf8))
            guard !pause.isEmpty else { _ = try await FragmentWriterTests.film(data); return }
            await #expect(throws: MP4Error.unsupported("sound of kind ac-3 with a pause")) { try await FragmentWriterTests.film(data) }
        }
    }
}
