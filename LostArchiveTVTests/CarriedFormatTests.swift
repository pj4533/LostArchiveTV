//
//  CarriedFormatTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension SideBySideSuites {
    /// What AVPlayer plays when the app hands it over in fragments. `CarriedFormats` holds exactly what is seen and heard here.
    @MainActor @Suite(.timeLimit(.minutes(3))) struct CarriedFormatTests {
        /// Clips whose picture turns white after 1 and 3 s, with a tone at the same moments. See scripts/testclips/make.sh.
        private static let clips = [
            "carried-aac.mp4", "carried-aac.mov", "carried-aac-surround.mp4", "carried-ac3.mp4", "carried-eac3.mp4", "carried-mp3.mp4",
            "carried-mp3-half.mp4", "carried-mp3.mov", "carried-alac.mp4", "carried-opus.mp4", "carried-flac.mp4", "carried-little.mov",
            "carried-big.mov", "carried-ulaw.mov", "carried-alaw.mov", "carried-ima.mov", "carried-none.mp4", "carried-hevc.mp4",
            "carried-mpeg4.mp4", "carried-mjpeg.mov", "carried-mjpeg.mp4",
        ]

        /// What was seen and heard of a clip.
        struct Observation: Sendable {
            var picture = "", sound: String?
            var flashes: [Double] = []
            /// Nil before iOS 27, where nothing can be heard of a film in fragments.
            var tones: [Double]?, level: Double?
            var error: String?

            var hasPicture: Bool { error == nil && flashes.first.map { abs($0 - 1) < 0.25 } ?? false }
            /// MP3 at the low rate blurs the start of a tone by up to three of its frames of 26 ms.
            var hasSound: Bool { error == nil && level ?? -99 > -40 && tones?.first.map { abs($0 - 1) < 0.08 } ?? false }
        }

        /// All clips, several at a time: one after the other they would take two minutes. Every test looks at the same run.
        private static let run = Task { @MainActor in
            var seen: [String: Observation] = [:], waiting = clips[...]
            while !waiting.isEmpty {
                let some = waiting.prefix(6)
                waiting = waiting.dropFirst(6)
                let tasks = some.map { name in (name, Task { @MainActor in await observe(name) }) }
                for (name, task) in tasks { seen[name] = await task.value }
            }
            return seen
        }

        private static func observe(_ name: String) async -> Observation {
            var seen = Observation()
            do {
                let (session, web) = try await IndexedSession.serving(name, pictures: nil, sounds: nil), film = try await session.film()
                seen.picture = try SampleEntry(film.picture.track.descriptions, kind: .picture).format
                seen.sound = try film.sound.map { try SampleEntry($0.track.descriptions, kind: .sound).format }
                let playback = StoredFilmPlayback(session, server: MediaServer())
                let watched = WatchedPlayer(try await playback.asset())
                watched.player.play()
                let deadline = Date().addingTimeInterval(12)
                while !watched.isDead, watched.time < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
                (seen.flashes, seen.tones, seen.level) = (watched.flashes, watched.tones, watched.level)
                seen.error = watched.isDead ? String(describing: watched.error) : watched.time < 2 ? "stands at \(watched.time)" : nil
                watched.end()
                playback.end()
                // It would close with its last user
                withExtendedLifetime(web) {}
            } catch {
                seen.error = "\(error)"
            }
            print("CARRIED \(name) \(seen)")
            return seen
        }

        @Test(arguments: clips) func carriedKind_isSeenAndHeard(name: String) async throws {
            let seen = try #require(await Self.run.value[name])
            let isCarried = CarriedFormats.pictures.contains(seen.picture) && seen.sound.map(CarriedFormats.sounds.contains) ?? true
            guard isCarried else { return }
            #expect(seen.hasPicture, "\(seen)")
            guard seen.sound != nil, #available(iOS 27.0, macOS 27.0, *) else { return }
            #expect(seen.hasSound, "\(seen)")
        }

        /// So nothing is on the list that no test has seen, and nothing is missing that would work.
        @Test func list_isWhatWorks() async throws {
            let seen = await Self.run.value.values
            #expect(Set(seen.filter(\.hasPicture).map(\.picture)) == CarriedFormats.pictures)
            guard #available(iOS 27.0, macOS 27.0, *) else { return }
            #expect(Set(seen.filter(\.hasSound).compactMap(\.sound)) == CarriedFormats.sounds)
        }

        @Test(arguments: [
            "unknown-sound.mp4", "mov-cinepak.mov", "mov-tiff.mov", "mpeg4-asp.mp4", "prores.mov", "carried-mp2.mp4", "carried-flac.mp4",
            // Its silence is not known, and without any AVPlayer would stop where the sound ends
            "carried-short-ac3.mp4",
        ])
        func otherKind_isRefused(name: String) async throws {
            let (session, web) = try await IndexedSession.serving(name)
            let error = await #expect(throws: MP4Error.self) { try await session.film() }
            guard case .unsupported = error else { Issue.record("\(String(describing: error))"); return }
            // Asking again does not load it again
            let count = web.requests.count
            await #expect(throws: MP4Error.self) { try await session.open() }
            #expect(web.requests.count == count)
        }
    }
}

extension IndexedSession {
    /// A session for a clip on a web server of its own.
    static func serving(_ name: String, pace: Int? = nil, delay: Double = 0, pictures: Set<String>? = CarriedFormats.pictures,
                        sounds: Set<String>? = CarriedFormats.sounds, script: @escaping RangeServer.Script = { _ in .content }) async throws -> (IndexedSession, RangeServer) {
        let data = try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name))
        return try await serving(data, pace: pace, delay: delay, pictures: pictures, sounds: sounds, script: script)
    }

    static func serving(_ data: Data, pace: Int? = nil, delay: Double = 0, pictures: Set<String>? = CarriedFormats.pictures,
                        sounds: Set<String>? = CarriedFormats.sounds, script: @escaping RangeServer.Script = { _ in .content }) async throws -> (IndexedSession, RangeServer) {
        let web = try await RangeServer(data, delay: delay, pace: pace, script: script)
        let file = StoreFile(identifier: UUID().uuidString, name: "film.mp4", mirrors: [try web.url()], size: Int64(data.count))
        let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
        return (IndexedSession(file, store: store, priority: .current, pictures: pictures, sounds: sounds), web)
    }
}
