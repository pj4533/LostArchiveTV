//
//  DamagedPlaybackTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
    /// Damaged films in a real AVPlayer, from their first picture to their end, through a web server, the byte store and the server in the app.
    @MainActor @Suite(.timeLimit(.minutes(3))) struct DamagedPlaybackTests {
        enum Damage: String, CaseIterable, Sendable {
            case onlyTheEnd, onlyTheEndWithLateSound, onlyTheEndUncompressed, startOverwritten, indexOverwritten, noIndex

            /// The film turns white after one second and then every two seconds, and a tone sounds at the same moment. The damage
            /// takes away the first two seconds, or nothing, so that this stays true.
            struct Film {
                let data: Data
                let seconds: Double
                var known = UnindexedFilm.Settings.periscope
            }

            func film() async throws -> Film {
                let isInFront = self == .indexOverwritten
                if self == .onlyTheEndUncompressed {
                    // The last ten seconds of a minute
                    let whole = try await RepeatedFilm(times: 15, hasIndexAtEnd: true, isPlain: true)
                    return Film(data: Data(whole.data.dropFirst(whole.keyframes[25])), seconds: 10)
                }
                let whole = try await RepeatedFilm(times: 3, hasIndexAtEnd: !isInFront, soundAhead: self == .onlyTheEndWithLateSound ? 10 : 0)
                let page = DamagedFilmTests.page.prefix(325)
                switch self {
                case .onlyTheEnd, .onlyTheEndWithLateSound, .onlyTheEndUncompressed: return Film(data: Data(whole.data.dropFirst(whole.keyframes[1])), seconds: 10)
                case .startOverwritten: return Film(data: page + whole.data.dropFirst(page.count), seconds: 10)
                case .indexOverwritten: return Film(data: page + whole.data.dropFirst(page.count), seconds: 12)
                case .noIndex:
                    let clip = try await DamagedFilmTests.Unindexed(of: whole.data)
                    return Film(data: clip.data, seconds: 12, known: [clip.settings])
                }
            }
        }

        @MainActor private final class Ending {
            private(set) var isReached = false
            private var observer: NSObjectProtocol?

            init(of item: AVPlayerItem) {
                observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.isReached = true }
                }
            }

            func end() { observer.map(NotificationCenter.default.removeObserver) }
        }

        /// From the start, with one jump, to the end.
        ///
        /// - Parameter tolerance: how far a tone may be from its flash. Nil for a film without sound.
        private func play(_ stored: any StoredFilm, _ film: Damage.Film, tolerance: Double?) async throws {
            let playback = StoredFilmPlayback(stored, server: MediaServer()), watched = WatchedPlayer(try await playback.asset())
            let ending = Ending(of: watched.item)
            defer {
                ending.end()
                watched.end()
                playback.end()
            }
            watched.player.play()
            await eventually("two flashes") { watched.time > 3.5 }
            #expect(watched.flashes.count == 2, "\(watched.flashes)")

            #expect(await watched.seek(to: 6.3))
            #expect(abs(watched.time - 6.3) < 0.3)
            await eventually("the end") { ending.isReached }

            #expect(!watched.isDead, "\(String(describing: watched.error))")
            #expect(abs(watched.time - film.seconds) < 0.3, "\(watched.time)")
            let expected = [1, 3] + stride(from: 7, to: film.seconds, by: 2)
            #expect(watched.flashes.count == expected.count && zip(watched.flashes, expected).allSatisfy { abs($0 - $1) < 0.02 }, "\(watched.flashes)")
            #expect(Set(watched.item.tracks.compactMap { $0.assetTrack?.mediaType }) == (tolerance == nil ? [.video] : [.video, .audio]))
            guard let tolerance, let tones = watched.tones else { return }
            for flash in expected { #expect(tones.contains { abs($0 - flash) < tolerance }, "\(flash) in \(tones)") }
        }

        @Test(arguments: Damage.allCases.filter { $0 != .noIndex })
        func film_playsFromItsIndex(_ damage: Damage) async throws {
            let film = try await damage.film(), (session, web) = try await IndexedSession.serving(film.data)
            try await play(session, film, tolerance: 0.05)
            await session.end()
            withExtendedLifetime(web) {}
        }

        /// The same as `filmWithManyHolesInItsSound_playsPackaged`.
        @Test func filmWithManyHolesInItsSound_playsFromItsIndex() async throws {
            let film = Damage.Film(data: try await RepeatedFilm(times: 5, hasHoles: true).data, seconds: 20)
            let (session, web) = try await IndexedSession.serving(film.data)
            try await play(session, film, tolerance: 0.05)
            await session.end()
            withExtendedLifetime(web) {}
        }

        #if canImport(Packager)
        @Test(arguments: Damage.allCases)
        func film_playsPackaged(_ damage: Damage) async throws {
            // The metadata state the length of the whole film
            let film = try await damage.film(), clip = try await PackagedClip("", type: "", content: film.data, statedSeconds: 12, unindexed: .init(known: film.known))
            try await play(clip.film, film, tolerance: damage == .noIndex ? nil : 0.05)
            await clip.film.close()
        }

        /// Five holes in every fourth second, none of them a whole number of packets. The player closes what is left of each, until
        /// the next jump: without silence that makes up for it, the last tone comes a second early.
        @Test func filmWithManyHolesInItsSound_playsPackaged() async throws {
            let film = Damage.Film(data: try await RepeatedFilm(times: 5, hasHoles: true).data, seconds: 20)
            let clip = try await PackagedClip("", type: "", content: film.data, statedSeconds: film.seconds)
            try await play(clip.film, film, tolerance: 0.05)
            await clip.film.close()
        }

        /// Old Flash with VP6 and MP3, whole and with its header written over. The app converts the picture.
        @Test(arguments: [0, 40]) func flashWithVP6_playsConverted(damage: Int) async throws {
            let whole = try DamagedFilmTests.clip("flv-vp6.flv")
            let film = Damage.Film(data: DamagedFilmTests.noise.prefix(damage) + whole.dropFirst(damage), seconds: 12)
            let clip = try await PackagedClip("", type: "", content: film.data, converts: true)
            try await clip.film.open()
            let description = try #require(await clip.film.description)
            #expect(description.picture == "vp6f" && description.sound == "mp3" && description.convertsPicture)

            try await play(clip.film, film, tolerance: 0.05)
            await clip.film.close()
        }

        /// This clip has a tone all the time, and no flashes.
        @Test func flashWithADamagedHeader_playsPackaged() async throws {
            let whole = try DamagedFilmTests.clip("flv-h264.flv")
            let clip = try await PackagedClip("", type: "", content: DamagedFilmTests.noise + whole.dropFirst(DamagedFilmTests.noise.count))
            let playback = StoredFilmPlayback(clip.film, server: MediaServer()), watched = WatchedPlayer(try await playback.asset())
            let ending = Ending(of: watched.item)
            watched.player.play()
            await eventually("moving") { watched.time > 1.5 }
            #expect(watched.pictures > 10)
            #expect(await watched.seek(to: 3.7))
            #expect(abs(watched.time - 3.7) < 0.3)
            await eventually("the end") { ending.isReached }
            #expect(!watched.isDead, "\(String(describing: watched.error))")
            #expect(abs(watched.time - 6) < 0.3, "\(watched.time)")
            #expect(watched.pictures > 28, "\(watched.pictures)")
            if let level = watched.level { #expect(level > -40) }
            ending.end()
            watched.end()
            playback.end()
            await clip.film.close()
        }
        #endif
    }
}
