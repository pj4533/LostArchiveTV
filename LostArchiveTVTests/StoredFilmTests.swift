import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
    /// Films in pieces, all the way: a web server that misbehaves, the byte store, the server in the app, and AVPlayer.
    @MainActor @Suite(.timeLimit(.minutes(3))) struct StoredFilmTests {
        /// One film in one player.
        @MainActor private final class Scene {
            let film: FragmentedFilm
            let playback: StoredFilmPlayback
            let web: RangeServer
            let player = AVPlayer()
            private(set) var item: AVPlayerItem
            private var output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            private(set) var endings: [Error?] = []
            private var observer: NSObjectProtocol?

            init(server: MediaServer = MediaServer(), pace: Int? = nil, damage: @escaping @Sendable (Data) -> Data = { $0 },
                 script: @escaping RangeServer.Script = { _ in .content }) async throws {
                let clip = try await FragmentedClip.shared()
                web = try await RangeServer(clip.content, pace: pace, script: script)
                let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
                film = FragmentedFilm(clip, at: try web.url(), store: store, damage: damage)
                playback = StoredFilmPlayback(film, server: server)
                item = AVPlayerItem(asset: try await playback.asset())
                player.volume = 0
                use(item)
            }

            func use(_ asset: AVURLAsset, at seconds: Double) {
                item = AVPlayerItem(asset: asset)
                use(item)
                item.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero,
                          completionHandler: nil)
            }

            private func use(_ item: AVPlayerItem) {
                StoredFilmPlayback.configure(item)
                output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                item.add(output)
                observer.map(NotificationCenter.default.removeObserver)
                observer = NotificationCenter.default.addObserver(
                    forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
                ) { [weak self] note in
                    let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    MainActor.assumeIsolated { self?.endings.append(error) }
                }
                player.replaceCurrentItem(with: item)
            }

            var time: Double { item.currentTime().seconds }
            var hasPicture: Bool { output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil }
            var isReady: Bool { playback.isReady(SlotReadiness.Snapshot(item: item), at: time) }
            /// The item has come to an end that no waiting mends.
            var isDead: Bool { item.status == .failed || !endings.isEmpty }

            func end() {
                observer.map(NotificationCenter.default.removeObserver)
                player.replaceCurrentItem(with: nil)
                playback.end()
            }
        }

        private static var now: Double { ProcessInfo.processInfo.systemUptime }

        // MARK: - Playing and jumping

        @Test func film_playsWithPictureAndSound_andKnowsItsLength() async throws {
            let scene = try await Scene()
            defer { scene.end() }
            scene.player.play()
            await eventually("a picture") { scene.hasPicture }
            await eventually("moving") { scene.time > 1 }
            #expect(scene.isReady)
            #expect(abs(scene.item.duration.seconds - 40) < 0.2)
            #expect(Set(scene.item.tracks.compactMap { $0.assetTrack?.mediaType }) == [.video, .audio])
        }

        @Test func jump_loadsOnlyWhatIsThere_andLandsExactly() async throws {
            let scene = try await Scene()
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.time > 0.3 }

            for place in [31.3, 12.7, 36.1] {
                let began = Self.now
                let target = CMTime(seconds: place, preferredTimescale: 600)
                #expect(await scene.item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero))
                #expect(abs(scene.time - place) < 0.3)
                await eventually("a picture at \(place)") { scene.hasPicture }
                await eventually("moving at \(place)") { scene.time > place + 0.5 }
                #expect(Self.now - began < 5)
                let asked = await scene.film.asked
                #expect(asked.contains(Int(place / 4)))
                #expect(!asked.contains(6), "What was jumped over is not made: \(asked)")
            }
        }

        @Test(arguments: [true, false]) func filmThatIsOver_givesItsPortBack(isEnded: Bool) async throws {
            let clip = try await FragmentedClip.shared()
            let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
            let film = FragmentedFilm(clip, at: URL(fileURLWithPath: "/"), store: store)
            var playback: StoredFilmPlayback? = StoredFilmPlayback(film, server: MediaServer())
            let url = try #require(try await playback?.asset()).url
            _ = try await URLSession(configuration: .ephemeral).data(from: url)

            if isEnded { playback?.end() } else { playback = nil }
            let deadline = Self.now + 5
            var isOpen = true
            while isOpen, Self.now < deadline {
                isOpen = (try? await URLSession(configuration: .ephemeral).data(from: url)) != nil
            }
            #expect(!isOpen)
        }

        // MARK: - Slow

        /// AVPlayer says after one piece that it will keep up, which is not true.
        @Test func halfSpeedSource_isNotReadyWithOneFragment_andNeverFails() async throws {
            let clip = try await FragmentedClip.shared()
            let scene = try await Scene(pace: Int(clip.bytesPerSecond / 2))
            defer { scene.end() }
            scene.player.play()

            await eventually("the player believes in it", within: 20) {
                scene.item.status == .readyToPlay && scene.item.isPlaybackLikelyToKeepUp
            }
            #expect(scene.film.ledger.stretch(from: 0).pieces == 1)
            #expect(!scene.isReady)
            await eventually("the second piece is awaited", within: 3) { scene.playback.isStarved(at: scene.time) }
            #expect(scene.film.ledger.stretch(from: 0).pieces == 1)
            await eventually("two pieces", within: 20) { scene.film.ledger.stretch(from: 0).pieces >= 2 }

            // The player goes on after every piece, without waiting for a large stock and without help
            var stands = 0, stood = false
            await eventually("12 seconds of film", within: 45) {
                let stands_ = scene.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if stands_, !stood { stands += 1 }
                stood = stands_
                return scene.time > 12
            }
            #expect(stands >= 2, "The source was too fast to test anything")
            #expect(!scene.isDead)
        }

        /// The archive says nothing for a minute, in the middle of the film.
        @Test func silentSourceForAMinute_goesOn() async throws {
            let clip = try await FragmentedClip.shared()
            let limit = Int(clip.places[1].upperBound), began = Self.now, silence = 60.0
            let scene = try await Scene(script: { request in
                guard ProcessInfo.processInfo.systemUptime - began < silence else { return .content }
                return request.range.upperBound <= limit ? .content : .stop(max(0, limit - request.range.lowerBound))
            })
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.time > 1 }
            await eventually("standing") { scene.player.timeControlStatus == .waitingToPlayAtSpecifiedRate }
            let place = scene.time
            await eventually("out of pieces") { scene.playback.isStarved(at: scene.time) }

            await eventually("moving again by itself", within: silence + 90) { scene.time > place + 1 || scene.isDead }
            #expect(!scene.isDead)
            #expect(Self.now - began > silence)
            #expect(scene.time > place + 1)
        }

        /// All players of an app share a few connections to one port. Each film has its own, or the last one here would wait
        /// for the others.
        @Test func silentFilms_doNotHoldUpAnotherOne() async throws {
            let server = MediaServer()
            var silent: [Scene] = []
            for _ in 0..<8 { silent.append(try await Scene(server: server, script: { _ in .silence })) }
            defer { silent.forEach { $0.end() } }
            for scene in silent {
                let deadline = Self.now + 10
                while await scene.film.asked.isEmpty, Self.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
                #expect(await !scene.film.asked.isEmpty)
            }

            let scene = try await Scene(server: server)
            defer { scene.end() }
            scene.player.play()
            await eventually("moving", within: 5) { scene.time > 0.5 }
            #expect(silent.allSatisfy { !$0.isDead && !$0.isReady && $0.playback.isStarved(at: 0) })
        }

        // MARK: - The background, and new items

        @Test func samePortAfterTheBackground_theSameItemPlaysOn() async throws {
            let server = MediaServer()
            let scene = try await Scene(server: server)
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.time > 1 }
            await server.suspend()
            scene.player.pause()
            let count = await scene.film.asked.count
            try await Task.sleep(for: .seconds(2))
            #expect(await server.resume().isEmpty)
            scene.player.play()
            // Beyond everything that was loaded before
            await eventually("playing on", within: 20) { scene.time > 17 }
            #expect(await scene.film.asked.count > count)
            #expect(!scene.isDead)
        }

        /// AVPlayer tries for 30 seconds to reach the server, and then the item is dead.
        @Test func longBackground_needsANewItem_atTheSamePlace() async throws {
            let server = MediaServer()
            let scene = try await Scene(server: server)
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.time > 1 }
            await server.suspend()
            await eventually("the item gives up", within: 60) { scene.isDead }
            let place = scene.time
            #expect(await server.resume().isEmpty)

            let error = scene.endings.last ?? scene.item.error
            let asset = try #require(try await scene.playback.renewal(after: error, at: place), "\(String(describing: error))")
            scene.use(asset, at: place)
            scene.player.play()
            await eventually("playing on") { scene.time > place + 1 }
            #expect(scene.time < place + 5)
        }

        /// The web server refuses until the item has failed. Then the bytes come.
        @Test func itemThatFailedWhileBytesWereMissing_isRenewedWhenTheyAreThere() async throws {
            let opens = OSAllocatedUnfairLock(initialState: false)
            let scene = try await Scene(script: { _ in opens.withLock { $0 } ? .content : .status(503) })
            defer { scene.end() }
            await eventually("asked for") { scene.playback.isStarved(at: 0) }

            // Whatever the player may have to say about it
            let error = NSError(domain: "CoreMediaErrorDomain", code: -12881)
            let renewal = Task { try await scene.playback.renewal(after: error, at: 0) }
            let early = OSAllocatedUnfairLock(initialState: false)
            let watch = Task { _ = try await renewal.value; early.withLock { $0 = true } }
            defer { watch.cancel() }
            try await Task.sleep(for: .seconds(2))
            #expect(!early.withLock { $0 }, "Not before the bytes are there")
            opens.withLock { $0 = true }

            scene.use(try #require(try await renewal.value), at: 0)
            #expect(scene.film.ledger.stretch(from: 0).isEnough)
            scene.player.play()
            await eventually("moving") { scene.time > 0.5 }
        }

        @Test func brokenPieces_areNotBlamedOnTheNetwork() async throws {
            let scene = try await Scene(damage: FragmentedClip.withBrokenContent)
            defer { scene.end() }
            scene.player.play()
            await eventually("failure") { scene.isDead }
            let error = scene.endings.last ?? scene.item.error
            try await scene.film.build(from: 0)
            #expect(try await scene.playback.renewal(after: error, at: 0) == nil, "\(String(describing: error))")
        }

        @Test func serverThatIsNeverReached_isNotAskedForEver() async throws {
            let scene = try await Scene()
            defer { scene.end() }
            try await scene.film.build(from: 0)
            let error = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: URLError(.cannotConnectToHost)])
            for _ in 0..<3 { #expect(try await scene.playback.renewal(after: error, at: 0) != nil) }
            #expect(try await scene.playback.renewal(after: error, at: 0) == nil)
            // At another place it starts again
            try await scene.film.build(from: 20)
            #expect(try await scene.playback.renewal(after: error, at: 20) != nil)
        }
    }
}
