#if canImport(Packager)
import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
    /// Packaged films in a real AVPlayer, through the byte store, FFmpeg and the server in the app.
    @MainActor @Suite(.timeLimit(.minutes(3))) struct PackagedPlaybackTests {
        @MainActor private final class Scene {
            let clip: PackagedClip
            let playback: StoredFilmPlayback
            let player = AVPlayer()
            let item: AVPlayerItem
            private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            private var observers: [NSObjectProtocol] = []
            private(set) var hasEnded = false
            private(set) var hasFailed = false

            init(_ clip: PackagedClip) async throws {
                self.clip = clip
                playback = StoredFilmPlayback(clip.film, server: MediaServer())
                item = AVPlayerItem(asset: try await playback.asset())
                StoredFilmPlayback.configure(item)
                item.add(output)
                observe(AVPlayerItem.didPlayToEndTimeNotification) { $0.hasEnded = true }
                observe(AVPlayerItem.failedToPlayToEndTimeNotification) { $0.hasFailed = true }
                player.volume = 0
                player.replaceCurrentItem(with: item)
            }

            private func observe(_ name: Notification.Name, _ note: @escaping @MainActor (Scene) -> Void) {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { note(self) } }
                })
            }

            var time: Double { item.currentTime().seconds }

            /// The time of the picture that is on screen now.
            var shown: Double? {
                var time = CMTime.invalid
                guard output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &time) != nil else { return nil }
                return time.seconds
            }

            /// - Returns: seconds until the film moves at the new place.
            func jump(to place: Double) async -> Double {
                let began = ProcessInfo.processInfo.systemUptime
                let target = CMTime(seconds: place, preferredTimescale: 600)
                #expect(await item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero))
                #expect(abs(time - place) < 0.3, "Landed at \(time) instead of \(place)")
                #expect(await eventually { self.time > place + 0.2 }, "Does not move at \(place): \(String(describing: item.error))")
                return ProcessInfo.processInfo.systemUptime - began
            }

            func end() async {
                observers.forEach(NotificationCenter.default.removeObserver)
                player.replaceCurrentItem(with: nil)
                playback.end()
                await clip.film.close()
            }
        }

        private func withScene(_ clip: PackagedClip, _ body: (Scene) async throws -> Void) async throws {
            let scene = try await Scene(clip)
            do { try await body(scene) } catch { await scene.end(); throw error }
            await scene.end()
        }

        // MARK: - Playing

        @Test(arguments: PackagedFilmTests.kinds)
        func film_playsJumpsAndEnds(_ kind: PackagedFilmTests.Kind) async throws {
            try await withScene(PackagedClip(kind.name, type: kind.type)) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.5 && scene.shown != nil }, "\(String(describing: scene.item.error))")
                #expect(Set(scene.item.tracks.compactMap { $0.assetTrack?.mediaType }) == [.video, .audio])
                #expect(await eventually { scene.playback.isReady(SlotReadiness.Snapshot(item: scene.item), at: scene.time) })
                #expect(abs(scene.item.duration.seconds - 6) < 0.3)

                for place in [4.5, 0.5, 2.8] {
                    #expect(await scene.jump(to: place) < 3)
                    let shown = try #require(scene.shown)
                    #expect(abs(scene.time - shown) < 0.25, "The picture is from \(shown) at \(scene.time)")
                }
                #expect(await eventually { scene.hasEnded })
                #expect(scene.time > 5.7)
                #expect(!scene.hasFailed)
            }
        }

        /// The player takes the first picture it gets for the beginning of the piece. All later jumps would miss.
        @Test func jumpsBetweenKeyframes_landExactly_andLoadOnlyWhatIsThere() async throws {
            try await withScene(PackagedClip("ts-keyframes-10s", type: "mp4")) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.3 })
                for place in [25.5, 7.3, 17.9] {
                    #expect(await scene.jump(to: place) < 3)
                    let shown = try #require(scene.shown)
                    #expect(abs(scene.time - shown) < 0.25, "The picture is from \(shown) at \(scene.time)")
                }
            }
        }

        @Test func film_beginsWhereItIsToBegin() async throws {
            try await withScene(PackagedClip("ts-keyframes-10s", type: "mp4", start: 21)) { scene in
                let start = try #require(await scene.clip.film.description?.start)
                #expect(start == 20)
                #expect(await eventually { scene.item.status == .readyToPlay })
                scene.player.play()
                #expect(await eventually { scene.time > start + 0.3 })
                #expect(scene.time < start + 3)
                // The first two pieces are made for who goes back to the beginning
                let third = try #require(await scene.clip.film.description?.marks[2])
                #expect(scene.clip.film.ledger.stretch(from: third).pieces == 0, "What lies before the start was not needed")
            }
        }

        // MARK: - The end

        /// The list was written before anybody knew that the film breaks off.
        @Test func jumpBehindTheRealEnd_endsTheFilm() async throws {
            let whole = try Data(contentsOf: QueueTestClips.file("mkv-h264", type: "mkv"))
            try await withScene(PackagedClip("", type: "", content: whole.prefix(whole.count / 2))) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.3 })
                // The player may have the empty piece behind the end by now, and would wait in it for ever
                let place = await scene.clip.film.reachable(5.5)
                await scene.item.seek(to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                scene.player.play()
                #expect(await eventually { scene.hasEnded }, "Stands at \(scene.time)")
            }
        }

        @Test func film_startsAgainAfterItsEnd_withoutLoading() async throws {
            try await withScene(PackagedClip("mkv-h264", type: "mkv")) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.2 })
                _ = await scene.jump(to: 5)
                #expect(await eventually { scene.hasEnded })
                let requests = scene.clip.web.requests.count

                _ = await scene.item.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                scene.player.play()
                #expect(await eventually { scene.time > 0.3 && scene.time < 3 })
                #expect(scene.clip.web.requests.count == requests)
            }
        }

        // MARK: - Speed

        /// Each request to the web server takes 0.3 seconds, as with the Archive.
        @Test(arguments: ["ts-as-mp4.mp4", "flv-h264.flv", "ts-keyframes-10s.mp4"])
        func jumps_moveWithinThreeSeconds(_ name: String) async throws {
            let parts = name.split(separator: ".").map(String.init)
            try await withScene(PackagedClip(parts[0], type: parts[1], delay: 0.3)) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.3 })
                let length = scene.item.duration.seconds
                var times: [Double] = []
                for share in [0.7, 0.1, 0.5, 0.8, 0.3] { times.append(await scene.jump(to: length * share)) }
                let median = times.sorted()[times.count / 2]
                #expect(median < 3)
                Logger.network.notice("JUMPS \(name, privacy: .public): \(times.map { String(format: "%.2f", $0) }.joined(separator: " "), privacy: .public)")
            }
        }
    }
}
#endif
