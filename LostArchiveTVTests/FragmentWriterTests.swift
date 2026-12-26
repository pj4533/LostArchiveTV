//
//  FragmentWriterTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension MP4Suites {
    /// A film cut into fragments is the same film: Apple's reader finds the same pictures and the same sound in both.
    struct FragmentWriterTests {
        static func film(_ data: Data, limits: FragmentPlan.Limits = FragmentPlan.Limits()) async throws -> IndexedFilm {
            let source = CountingReader(data)
            return try await IndexedFilm(index: try await MP4Index.open(source, fileBytes: Int64(data.count)), content: source, limits: limits,
                                         pictures: nil, sounds: nil)
        }

        /// The header and all fragments in a row are a file of their own.
        static func joined(_ film: IndexedFilm) async throws -> Data {
            var data = film.header
            for number in film.plan.pieces.indices { data += try await film.fragment(number) }
            return data
        }

        static func write(_ data: Data) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
            try data.write(to: url)
            return url
        }

        /// Not the one that broke off, and not the two whose sound Apple does not know: it reads only the first fragment of them.
        private static let clips = MP4IndexTests.clips.filter { !["cut-off.mp4", "mp3-in-mp4.mp4", "unknown-sound.mp4"].contains($0) }

        /// When the first sample of a track is shown, as the fragment says it. Apple's reader begins every track at 0.
        static func start(of track: MP4Track, in fragment: Data) throws -> Double {
            // A row for each sample, or one duration and one size for all
            let ids = [(16, 0x20000), (24, 0x20018)].map { MP4Build.number($0, 4) + Data("tfhd".utf8) + MP4Build.number($1, 4) + MP4Build.number(track.id, 4) }
            let place = try #require(fragment.range(of: ids[0])?.upperBound ?? fragment.range(of: ids[1]).map { $0.upperBound + 8 })
            let bytes = MP4Bytes(fragment.subdata(in: place..<fragment.count))
            // tfdt: header, version, time. trun: header, flags, count, place, then the first row
            let time = try bytes.i64(12), offset = track.kind == .picture ? try bytes.i32(20 + 20 + 12) : 0
            return Double(time + Int64(offset)) / Double(track.timescale)
        }

        @Test(arguments: clips)
        func fragments_holdEveryPictureAndAllSound(name: String) async throws {
            // Arrange
            let url = try MP4IndexTests.clip(name), film = try await Self.film(try Data(contentsOf: url))
            let source = AVURLAsset(url: url)

            // Act
            let copyURL = try Self.write(try await Self.joined(film))
            defer { try? FileManager.default.removeItem(at: copyURL) }

            // Assert
            let copy = AVURLAsset(url: copyURL)
            let first = try await film.fragment(0)
            for their in try await source.load(.tracks) {
                let track = try #require(film.index.tracks.first { $0.id == Int(their.trackID) })
                let ours = try #require(try await copy.loadTrack(withTrackID: their.trackID))
                let expected = try AppleSamples.read(their, of: source, isCut: false), found = try AppleSamples.read(ours, of: copy, isCut: false)
                try #require(found.count == expected.count, "\(their.mediaType.rawValue)")
                guard case .single(let delay, let start, _) = track.edits else { Issue.record("several edits"); continue }
                for (one, other) in zip(found, expected) {
                    #expect(one.data == other.data)
                    #expect(one.isKey == other.isKey)
                    #expect(one.duration == other.duration || other.isLast)
                }
                // Every sample keeps its distance from the first, and that one is where the edits of the film put it
                for (one, other) in zip(found, expected) {
                    #expect(abs((one.media.seconds - found[0].media.seconds) - (other.media.seconds - expected[0].media.seconds)) < 0.000_1)
                }
                let shown = expected[0].media.seconds + Double(delay - start) / Double(track.timescale)
                #expect(abs(try Self.start(of: track, in: first) - shown - Double(FragmentWriter.base)) < 0.000_1)
            }
        }
    }
}
