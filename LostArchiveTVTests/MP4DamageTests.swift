//
//  MP4DamageTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// Files that are cut, altered or made up. Reading them has to end, with samples or with an `MP4Error`, and may never ask for
    /// bytes outside the file or for more than the file could need. A crash ends the whole run, so it needs no expectation.
    @Suite(.timeLimit(.minutes(2))) struct MP4DamageTests {
        private static let limits = [MP4Limits(), MP4Limits(wholeRows: 2, partRows: 3)]

        /// Reads everything a player would, and more. - Returns: how many samples there were.
        @discardableResult
        private func readAll(_ data: Data, _ limits: MP4Limits, indexAt: Int64? = nil) async throws -> Int {
            let source = CountingReader(data)
            var count = 0
            do {
                let index = try await MP4Index.open(source, fileBytes: source.size, indexAt: indexAt)
                for track in index.tracks {
                    do {
                        let reader = try await index.reader(for: track, limits: limits), total = track.sampleCount
                        for start in [0, total / 2, max(0, total - 40)] {
                            let samples = try await reader.samples(start..<start + 40)
                            #expect(samples.map(\.number) == Array(start..<min(total, start + 40)))
                            count += samples.filter(index.holds).count
                        }
                        let group = reader.wholeGroups(around: total / 3..<total / 3 + 1)
                        count += try await reader.samples(group.lowerBound..<min(group.upperBound, group.lowerBound + 2000)).count
                    } catch is MP4Error {}
                }
                try await play(index, source)
            } catch is MP4Error {}
            #expect(await source.bytesRead < 100 * source.size + 1_000_000)
            return count
        }

        /// Opens it as a film that is played, with every table that this takes, and makes the fragments at its ends.
        private func play(_ index: MP4Index, _ source: CountingReader) async throws {
            let began = ProcessInfo.processInfo.systemUptime
            defer { #expect(ProcessInfo.processInfo.systemUptime - began < 5, "Nobody waits for that") }
            let film = try await IndexedFilm(index: index, content: source, pictures: nil, sounds: nil), pieces = film.plan.pieces
            #expect(!pieces.isEmpty && pieces.count <= FragmentPlan.Limits().mostPieces)
            for number in Set([0, pieces.count - 1]) {
                do {
                    let data = try await film.fragment(number)
                    #expect(Int64(data.count) <= IndexedFilm.mostFragment + 32 * Int64(MP4SampleReader.mostSamples))
                } catch is MP4Error {}
            }
        }

        private static func smallFilms() throws -> [Data] {
            let film = MadeUpFilm(.init(pictures: 150, packets: 200, hasLongHeaders: true, pictureEdits: [(100, -1), (4000, 2000)]))
            // One that can be opened for playing, which the first cannot
            let plain = MadeUpFilm(.init(pictures: 150, packets: 0, pictureEdits: [(4000, 2000)]))
            return [film.wholeFile(), plain.wholeFile(), try Data(contentsOf: try MP4IndexTests.clip("mov-h264.mov"))]
        }

        @Test func filesCutAnywhere_giveAnErrorOrWhatIsLeft() async throws {
            for file in try Self.smallFilms() {
                #expect(try await readAll(file, MP4Limits()) > 100)
                for length in stride(from: 0, to: file.count, by: 61) { try await readAll(file.prefix(length), MP4Limits()) }
            }
        }

        /// Every number in the index, one after the other, becomes nothing, too large, negative, or just wrong.
        @Test(arguments: [0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF])
        func everyNumberOfTheIndexAltered_neverBreaksTheReader(value: Int) async throws {
            for file in try Self.smallFilms() {
                let index = try #require(file.range(of: Data("moov".utf8), options: .backwards)).lowerBound - 4
                for place in stride(from: index, to: file.count - 4, by: 4) {
                    var altered = file
                    altered.replaceSubrange(place..<place + 4, with: MP4Writer.number(value, 4))
                    try await readAll(altered, Self.limits[place / 4 % 2], indexAt: Int64(index))
                }
            }
        }

        @Test func bytesAlteredAnywhere_neverBreakTheReader() async throws {
            var random = MadeUpFilm.Random(state: 1225)
            for file in try Self.smallFilms() {
                let index = try #require(file.range(of: Data("moov".utf8), options: .backwards)).lowerBound - 4
                for round in 0..<600 {
                    var altered = file, changes: [Int: UInt8] = [:]
                    for _ in 0...random.next(12) {
                        // The pictures are read too, for their order.
                        let first = round % 4 == 0 ? 0 : index
                        changes[first + random.next(file.count - first)] = UInt8(random.next(256))
                    }
                    for (place, value) in changes { altered[place] = value }
                    try await readAll(altered, Self.limits[round % 2])
                }
            }
        }

        // MARK: - Numbers that promise too much

        /// - Parameter patch: how far behind the name of a box a number lies, and its new value.
        private func film(_ box: String, _ patch: [Int: Int]) throws -> Data {
            var file = MadeUpFilm(.init(pictures: 150, packets: 200)).wholeFile()
            let place = try #require(file.range(of: Data(box.utf8))).upperBound
            for (offset, value) in patch { file.replaceSubrange(place + offset..<place + offset + 4, with: MP4Writer.number(value, 4)) }
            return file
        }

        @Test(arguments: ["stts", "stss", "ctts", "stsc", "stco"])
        func moreRowsThanTheBoxHolds_areDamage(box: String) async throws {
            let index = try await MP4IndexTests.open(try film(box, [4: 0xFFFF_FFF0]))
            #expect(index.tracks.map(\.id) == [2])
            #expect(index.unreadable == [.init(kind: .picture, error: .damaged("\(box) has 4294967280 rows"))])
        }

        /// Four billion samples of the same size need no table, so nothing contradicts the number at first.
        @Test func billionsOfSamples_costNothing() async throws {
            let file = try film("stsz", [4: 1000, 8: 0xFFFF_FFFF]), index = try await MP4IndexTests.open(file)
            #expect(index.tracks[0].sampleCount == 0xFFFF_FFFF)
            let reader = try await index.reader(for: index.tracks[0])
            #expect(try await reader.samples(0..<10).count == 10)
            await #expect(throws: MP4Error.self) { try await reader.samples(4_000_000_000..<4_000_000_010) }
            await #expect(throws: MP4Error.self) { try await reader.samples(0..<Int.max) }
        }

        @Test func aChunkWithBillionsOfSamples_isDamage() async throws {
            let index = try await MP4IndexTests.open(try film("stsc", [12: 0x7FFF_FFFF])), reader = try await index.reader(for: index.tracks[0])
            // The first chunk holds everything then, so its samples have a place, and it is inside the numbers of 64 bits.
            #expect(try await reader.samples(100..<110).count == 10)
        }

        @Test func aFileOfNothingButTinyBoxes_comesToAnEnd() async throws {
            let box = MP4Writer.box("free", Data()), file = Data((0..<400_000).flatMap { _ in box }), source = CountingReader(file)
            await #expect(throws: MP4Error.self) { try await MP4Index.open(source, fileBytes: source.size) }
            #expect(await source.bytesRead < 1_000_000)
        }

        @Test func anIndexThatIsCutOff_saysSo() async throws {
            let film = MadeUpFilm(), file = film.wholeFile().dropLast(100)
            await #expect(throws: MP4Error.cut("the index ends at \(film.size) of \(film.size - 100)")) { try await MP4IndexTests.open(Data(file)) }
        }

        /// The sound of a film must not disappear without a word.
        @Test func damagedSound_isReported() async throws {
            var file = MadeUpFilm().wholeFile()
            let sound = try #require(file.range(of: Data("mp4a".utf8)))
            let box = try #require(file[..<sound.lowerBound].range(of: Data("stsd".utf8), options: .backwards))
            file.replaceSubrange(box, with: Data("skip".utf8))
            let index = try await MP4IndexTests.open(file)
            #expect(index.tracks.map(\.kind) == [.picture])
            #expect(index.unreadable == [.init(kind: .sound, error: .damaged("no stsd"))])
        }

        /// A source that hands out less than it was asked for would move every number after the gap.
        @Test func shortAnswers_areNotTrusted() async throws {
            struct Short: ByteRangeReader {
                let whole: CountingReader
                func bytes(_ range: Range<Int64>) async throws -> Data { try await whole.bytes(range).dropLast() }
            }
            let film = MadeUpFilm()
            await #expect(throws: MP4Error.self) { try await MP4Index.open(Short(whole: film.reader()), fileBytes: film.size) }
        }

        /// Old QuickTime sound says that every sample takes one byte. Reading it as it says would give noise.
        @Test func soundCountedWithoutItsSize_isRefused() async throws {
            var file = try Data(contentsOf: try MP4IndexTests.clip("mov-tiff.mov"))
            let sound = try #require(file.range(of: Data("sowt".utf8))), sizes = try #require(file[sound.upperBound...].range(of: Data("stsz".utf8)))
            file.replaceSubrange(sizes.upperBound + 4..<sizes.upperBound + 8, with: MP4Writer.number(1, 4))
            let index = try await MP4IndexTests.open(file), track = try #require(index.tracks.first { $0.kind == .sound })
            await #expect(throws: MP4Error.unsupported("sound that is counted without its real size")) { try await index.reader(for: track) }
        }
    }
}
