//
//  CarriedFormatTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
    /// What AVPlayer plays when the app hands it over in fragments. `CarriedFormats` holds exactly what is seen and heard here.
    @MainActor @Suite(.timeLimit(.minutes(3))) struct CarriedFormatTests {
        /// Clips whose picture turns white after 1 and 3 s, with a tone at the same moments. See scripts/testclips/make.sh.
        private static let clips = [
            "carried-aac.mp4", "carried-aac.mov", "carried-aac-surround.mp4", "carried-he-aac.mp4", "carried-he-aac-v2.mp4", "carried-ac3.mp4", "carried-eac3.mp4", "carried-mp3.mp4",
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
            /// MP3 at the low rate is up to 90 ms late until the second fragment, see `SampleEntry.isEarlyBy`.
            var hasSound: Bool { error == nil && level ?? -99 > -40 && tones?.first.map { abs($0 - 1) < 0.1 } ?? false }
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
                let heard = await observe(session)
                (seen.flashes, seen.tones, seen.level, seen.error) = (heard.flashes, heard.tones, heard.level, heard.error)
                // It would close with its last user
                withExtendedLifetime(web) {}
            } catch {
                seen.error = "\(error)"
            }
            print("CARRIED \(name) \(seen)")
            return seen
        }

        private static func observe(_ film: any StoredFilm, until end: Double = 2) async -> Observation {
            var seen = Observation()
            do {
                let playback = StoredFilmPlayback(film, server: MediaServer())
                let watched = WatchedPlayer(try await playback.asset())
                watched.player.play()
                let deadline = Date().addingTimeInterval(12)
                while !watched.isDead, watched.time < end, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
                (seen.flashes, seen.tones, seen.level) = (watched.flashes, watched.tones, watched.level)
                seen.error = watched.isDead ? String(describing: watched.error) : watched.time < end ? "stands at \(watched.time)" : nil
                watched.end()
                playback.end()
            } catch {
                seen.error = "\(error)"
            }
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

        /// When the header names HE-AAC, AVPlayer plays it 962 samples (20 ms) earlier than when it finds out by itself. In one start of
        /// several, and after most jumps up to the next fragment, it does not. The sound is then as much late, which is noticed less.
        private static func isInTime(_ tone: Double, _ flash: Double) -> Bool { (-0.01...0.025).contains(tone - flash) }

        @Test(arguments: ["carried-he-aac.mp4", "carried-he-aac-v2.mp4"]) func heAAC_isHeardInTime(name: String) async throws {
            var all = [try #require(await Self.run.value[name])]
            #if canImport(Packager)
            let clip = try await PackagedClip("", type: "", content: try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name)))
            all.append(await Self.observe(clip.film))
            await clip.film.close()
            #endif
            for seen in all {
                #expect(seen.hasPicture, "\(seen)")
                guard let tones = seen.tones else { continue }
                #expect(tones.first.map { Self.isInTime($0, 1) } ?? false, "\(tones)")
            }
        }

        /// MP3 was 24 ms early, and 48 ms at the low rate, once the second fragment began. The first tone is late, see `Observation`.
        @Test(arguments: ["carried-mp3.mp4", "carried-mp3.mov", "carried-mp3-half.mp4"]) func mp3_isHeardInTime(name: String) async throws {
            let seen = try #require(await Self.run.value[name])
            guard let tones = seen.tones else { return }
            #expect(tones.count == 2 && abs((tones.last ?? 0) - 3) < 0.01, "\(tones)")
        }

        /// Two of every five packets are missing between the tones. The silence in their place has to be HE-AAC as well.
        @Test(arguments: [false, true]) func heAACWithHoles_staysInTime(isPackaged: Bool) async throws {
            let content = try Data(contentsOf: try MP4Suites.MP4IndexTests.clip("he-aac-holes.mp4"))
            let seen: Observation
            if isPackaged {
                #if canImport(Packager)
                let clip = try await PackagedClip("", type: "", content: content)
                seen = await Self.observe(clip.film, until: 7.4)
                await clip.film.close()
                #else
                return
                #endif
            } else {
                let (session, web) = try await IndexedSession.serving(content)
                seen = await Self.observe(session, until: 7.4)
                withExtendedLifetime(web) {}
            }
            #expect(seen.error == nil && seen.flashes.count == 4, "\(seen)")
            guard let tones = seen.tones else { return }
            #expect(tones.count == 4 && zip(tones, [1, 3, 5, 7]).allSatisfy(Self.isInTime), "\(tones)")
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
