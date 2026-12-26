//
//  MP4IndexTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// Every suite about the index of a film, one test at a time. They keep a processor busy for half a minute: side by side they would
/// take the threads from tests that measure time, and `AVAssetReader` blocks the thread that asks it.
@Suite(.serialized) enum MP4Suites {}

extension MP4Suites {
    struct MP4IndexTests {
        /// Every MP4 and QuickTime clip with one index.
        static let clips = [
            "cut-off.mp4", "h264-10bit.mp4", "h264-444.mp4", "h264-avc3.mp4", "h264-interlaced.mp4", "h264-lossless.mp4",
            "hevc-hev1-opus.mp4", "hevc-hev1.mp4", "index-at-end.mp4", "large-index.mp4", "mov-cinepak.mov", "mov-h264.mov",
            "mov-mjpeg-ulaw.mov", "mov-tiff.mov", "mp3-in-mp4.mp4", "mpeg4-asp.mp4", "mpeg4-part2.mp4", "one-keyframe.mp4",
            "ordinary.mp4", "prores.mov", "slow-pictures.mp4", "sound-apart.mp4", "uneven-keyframes.mp4", "unknown-sound.mp4",
            "wrong-length.mp4",
        ]

        static func clip(_ name: String) throws -> URL {
            let parts = name.split(separator: ".").map(String.init)
            return try QueueTestClips.file(parts[0], type: parts[1])
        }

        static func open(_ data: Data, indexAt: Int64? = nil, missingAtStart: Int64 = 0) async throws -> MP4Index {
            try await MP4Index.open(CountingReader(data), fileBytes: Int64(data.count), indexAt: indexAt, missingAtStart: missingAtStart)
        }

        // MARK: - Against Apple's reader

        @Test(arguments: clips)
        func everySample_isTheOneThatAppleReads(name: String) async throws {
            // Arrange
            let url = try Self.clip(name), data = try Data(contentsOf: url)
            let asset = AVURLAsset(url: url), theirs = try await asset.load(.tracks)

            // Act
            let index = try await Self.open(data)

            // Assert
            #expect(index.unreadable.isEmpty)
            // Apple does not show sound that it cannot decode.
            #expect(index.tracks.count == theirs.count + (["mp3-in-mp4.mp4", "unknown-sound.mp4"].contains(name) ? 1 : 0))
            for their in theirs {
                let track = try #require(index.tracks.first { $0.id == Int(their.trackID) })
                #expect(track.kind == (their.mediaType == .video ? .picture : .sound))
                let samples = try await index.reader(for: track).samples(0..<track.sampleCount)
                let expected = try AppleSamples.read(their, of: asset, isCut: name == "cut-off.mp4")
                try #require(!expected.isEmpty)
                // Of an upload that broke off, Apple hands out what is there, or a little less.
                let held = samples.filter(index.holds), isCut = name == "cut-off.mp4"
                #expect(isCut ? held.count < track.sampleCount && expected.count > held.count / 2 : held.count == track.sampleCount)
                try #require(isCut ? expected.count <= held.count : expected.count == held.count)
                guard case .single(let delay, let start, _) = track.edits else { Issue.record("several edits"); continue }
                for (sample, apple) in zip(held, expected) {
                    let media = CMTime(value: sample.time + sample.offset, timescale: CMTimeScale(track.timescale))
                    #expect(media == apple.media, "\(name) \(sample.number)")
                    if let shown = apple.shown {
                        let ours = Double(sample.time + sample.offset - start + delay) / Double(track.timescale)
                        #expect(abs(max(0, ours) - shown) < 0.0001, "\(name) \(sample.number)")
                    }
                    #expect(sample.duration == apple.duration || apple.isLast, "\(name) \(sample.number)")
                    #expect(sample.isKey == apple.isKey, "\(name) \(sample.number)")
                    #expect(data.subdata(in: Int(sample.place)..<Int(sample.place) + sample.size) == apple.data, "\(name) \(sample.number)")
                }
            }
        }

        // MARK: - Other shapes of an index

        @Test(arguments: [false, true], [false, true])
        func longPositionsAndLongHeaders_areRead(isWide: Bool, hasLongHeaders: Bool) async throws {
            let film = MadeUpFilm(.init(isWide: isWide, hasLongHeaders: hasLongHeaders, pictureEdits: [(500, -1), (4000, 2000)]))

            let index = try await MP4Index.open(film.reader(), fileBytes: film.size)

            #expect(index.timescale == 1000)
            #expect(index.place == film.indexStart..<film.size)
            #expect(index.tracks.map(\.id) == [1, 2])
            #expect(index.tracks.map(\.timescale) == [30_000, 48_000])
            #expect(index.tracks.map(\.formats) == [["avc1"], ["mp4a"]])
            let last = try #require(film.pictures.last)
            #expect(index.tracks[0].statedDuration == last.time + last.duration)
            #expect(index.tracks[0].edits == .single(delay: 15_000, start: 2000, length: 120_000))
            #expect(try await index.reader(for: index.tracks[0]).samples(0..<Int.max) == film.pictures)
            #expect(try await index.reader(for: index.tracks[1]).samples(0..<Int.max) == film.packets)
            #expect(!isWide || film.pictures[0].place > 1 << 32)
        }

        @Test func fileInFragments_isRefused() async throws {
            let data = try Data(contentsOf: try Self.clip("av1-fragments.mp4"))
            await #expect(throws: MP4Error.fragmented) { try await Self.open(data) }
        }

        @Test(arguments: ["no-index.mp4", "ts-as-mp4.mp4", "start-overwritten.mov", "end-only.mov", "avi-xvid.avi"])
        func fileWithoutAWayToAnIndex_saysSo(name: String) async throws {
            let data = try Data(contentsOf: try Self.clip(name))
            await #expect(throws: MP4Error.noIndex) { try await Self.open(data) }
        }

        /// Both clips were made from `mov-h264.mov`. Whoever finds the index in them can say where it is, and what is missing.
        @Test(arguments: ["start-overwritten.mov", "end-only.mov"])
        func indexAtAKnownPlace_isReadWithoutTheBoxesBefore(name: String) async throws {
            let whole = try Data(contentsOf: try Self.clip("mov-h264.mov")), data = try Data(contentsOf: try Self.clip(name))
            let tag = try #require(data.range(of: Data("moov".utf8), options: .backwards))
            let original = try await Self.open(whole)

            let index = try await Self.open(data, indexAt: Int64(tag.lowerBound - 4), missingAtStart: Int64(whole.count - data.count))

            for (track, before) in zip(index.tracks, original.tracks) {
                let samples = try await index.reader(for: track).samples(0..<Int.max), held = samples.filter(index.holds)
                let expected = try await original.reader(for: before).samples(0..<Int.max)
                #expect(samples.count == expected.count)
                #expect(held.count > samples.count / 2)
                for sample in held where sample.place > 400 {
                    let other = Int(expected[sample.number].place)
                    #expect(data.subdata(in: Int(sample.place)..<Int(sample.place) + sample.size) == whole.subdata(in: other..<other + sample.size))
                }
            }
        }

        // MARK: - Edits

        private func edits(_ rows: [(length: Int, start: Int, rate: Int)], version: Int = 0, film: Int64 = 0) throws -> MP4Edits {
            let width = version == 1 ? 8 : 4
            let data = rows.reduce(MP4Writer.number(version << 24, 4) + MP4Writer.number(rows.count, 4)) {
                $0 + MP4Writer.number($1.length, width) + MP4Writer.number($1.start, width) + MP4Writer.number($1.rate, 4)
            }
            return try MP4Edits(data, timescale: 30_000, film: (1000, film))
        }

        @Test(arguments: [0, 1])
        func edits_areOneShiftOrTooManyForOne(version: Int) throws {
            let normal = 0x10000
            #expect(try edits([], version: version) == .none)
            #expect(try edits([(0, 0, normal)], version: version) == .none)
            #expect(try edits([(100, -1, normal), (50, -1, normal), (2000, 512, normal)], version: version)
                == .single(delay: 4500, start: 512, length: 60_000))
            // The second piece goes on where the first ends
            #expect(try edits([(1000, 100, normal), (1000, 30_100, normal)], version: version) == .single(delay: 0, start: 100, length: 60_000))
            // The whole picture a second time, behind the end of the film
            #expect(try edits([(2000, 0, normal), (2000, 0, normal)], version: version, film: 2000) == .single(delay: 0, start: 0, length: 60_000))
            #expect(try edits([(2000, 0, normal), (2000, 0, normal)], version: version, film: 4000) == .several)
            // A piece is left out, a gap is shown, a picture stands still, a piece runs at double speed
            #expect(try edits([(1000, 0, normal), (1000, 90_000, normal)], version: version) == .several)
            #expect(try edits([(1000, 0, normal), (500, -1, normal), (1000, 30_000, normal)], version: version) == .several)
            #expect(try edits([(1000, 0, 0)], version: version) == .several)
            #expect(try edits([(1000, 0, 2 * normal)], version: version) == .several)
        }

        // MARK: - Times

        @Test func times_areFoundInBothDirections() throws {
            // 3 samples of 10, one without length, 2 of 7; the table forgets the last one
            let times = try MP4Times(words: [3, 10, 1, 0, 0, 99, 2, 7], sampleCount: 7)

            #expect((0...7).map(times.time(of:)) == [0, 10, 20, 30, 30, 37, 44, 51])
            #expect(times.end == 51)
            #expect(times.fixedDuration == nil)
            #expect(times.rows(2..<6).map(\.duration) == [10, 0, 7, 7])
            for time in Int64(-1)...52 {
                #expect(times.firstSample(from: time) == (0..<7).first { times.time(of: $0) >= time } ?? 7, "\(time)")
            }
        }

        @Test func sizesOfFewBits_areRead() async throws {
            let source = CountingReader(Data([0xFF, 0x12, 0x34, 0x56]))
            #expect(try await MP4Sizes.rows(start: 1, bits: 4).read(1..<5, from: source) == [2, 3, 4, 5])
            #expect(try await MP4Sizes.rows(start: 1, bits: 8).read(1..<3, from: source) == [0x34, 0x56])
            #expect(try await MP4Sizes.rows(start: 0, bits: 16).read(1..<2, from: source) == [0x3456])
        }
    }
}

/// What `AVAssetReader` hands out of a track, sample by sample.
enum AppleSamples {
    struct Sample {
        /// When it is shown, in the time of the track.
        let media: CMTime
        /// The same in the time of the film, after the edits. Known for the first sample of each buffer.
        let shown: Double?
        let duration: Int64
        let isKey: Bool
        let data: Data
        var isLast = false
    }

    static func read(_ track: AVAssetTrack, of asset: AVAsset, isCut: Bool) throws -> [Sample] {
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var found: [Sample] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMSampleBufferGetNumSamples(buffer), bytes = try block.dataBytes()
            var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count), rows = 0
            CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &rows)
            var sizes = [Int](repeating: 0, count: count), sizeRows = 0
            CMSampleBufferGetSampleSizeArray(buffer, entryCount: count, arrayToFill: &sizes, entriesNeededOut: &sizeRows)
            let notes = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[CFString: Any]]
            var place = 0
            for index in 0..<count {
                let timing = timings[rows == 1 ? 0 : index], size = sizes[sizeRows == 1 ? 0 : index]
                let start = timing.presentationTimeStamp + (rows == 1 ? CMTimeMultiply(timing.duration, multiplier: Int32(index)) : .zero)
                let isKey = notes.map { !($0[min(index, $0.count - 1)][kCMSampleAttachmentKey_NotSync] as? Bool ?? false) } ?? true
                found.append(Sample(media: start, shown: index == 0 ? CMSampleBufferGetOutputPresentationTimeStamp(buffer).seconds : nil,
                                    duration: timing.duration.value, isKey: isKey,
                                    data: bytes.subdata(in: place..<place + size)))
                place += size
            }
        }
        // Where the data of a file ends too early, this fails or just stops, not always the same.
        if let error = reader.error, !isCut { throw error }
        if !found.isEmpty { found[found.count - 1].isLast = true }
        return found
    }
}
