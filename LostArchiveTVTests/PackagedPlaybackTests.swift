#if canImport(Packager)
import AVFoundation
import Foundation
import os
import Testing
import UIKit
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

        @Test(arguments: PackagedFilmTests.kinds + WaitingSuites.ConvertedFilmTests.kinds)
        func film_playsJumpsAndEnds(_ kind: PackagedFilmTests.Kind) async throws {
            try await withScene(PackagedClip(kind.name, type: kind.type, converts: kind.converts)) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.5 && scene.shown != nil }, "\(String(describing: scene.item.error))")
                #expect(Set(scene.item.tracks.compactMap { $0.assetTrack?.mediaType }) == [.video, .audio])
                #expect(await eventually { scene.playback.isReady(SlotReadiness.Snapshot(item: scene.item), at: scene.time) })
                #expect(abs(scene.item.duration.seconds - 6) < 0.3)

                for place in [4.5, 0.5, 2.8] {
                    #expect(await scene.jump(to: place) < 3)
                    let shown = try #require(scene.shown)
                    #expect(abs(scene.time - shown) < 0.15 + 1 / kind.rate, "The picture is from \(shown) at \(scene.time)")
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

        // MARK: - Converted films

        /// All of them, one after the other as when somebody swipes. None may wait for memory that an earlier one kept.
        @Test func manyConvertedFilms_oneAfterTheOther_startSoon_andLeaveNothingBehind() async throws {
            var starts: [Double] = [], memory: [Int] = []
            for kind in WaitingSuites.ConvertedFilmTests.kinds {
                try await withScene(PackagedClip(kind.name, type: kind.type, converts: true)) { scene in
                    let began = ProcessInfo.processInfo.systemUptime
                    scene.player.play()
                    #expect(await eventually { scene.time > 0.1 && scene.shown != nil }, "\(kind)")
                    starts.append(ProcessInfo.processInfo.systemUptime - began)
                }
                memory.append(MemoryGauge.footprintMB)
            }
            Logger.network.notice("CONVERTED starts \(starts.map { String(format: "%.2f", $0) }.joined(separator: " "), privacy: .public), MB \(memory, privacy: .public)")
            #expect(starts.sorted()[starts.count / 2] < 2)
            let last = try #require(memory.last)
            #expect(last - memory[2] < 60, "MB: \(memory)")
        }

        /// Ten old kinds in a feed: they share one turn, the film before stays as it is while the next one plays, and somebody goes
        /// back to it. None may fail or stand, and in the end nothing is left of them.
        @Test func tenOldKinds_shareOneTurn_withJumpsAndWaysBack() async throws {
            let kinds = [("avi-msmpeg4", "avi"), ("wmv1", "wmv"), ("wmv2", "wmv"), ("flv-h263", "flv"), ("flv-vp6", "flv"), ("mpeg1-ps", "mpg"),
                         ("mpeg2-ps", "mpg"), ("mov-cinepak", "mov"), ("rm-rv10", "rm"), ("theora-ogv", "ogv")]
            let turns = ConverterTurn(), level = MemoryGauge.footprintMB
            var before: Scene?, report: [String] = [], firsts: [Double] = [], memory: [Int] = []

            for (name, type) in kinds {
                let began = ProcessInfo.processInfo.systemUptime
                func seconds() -> Double { ProcessInfo.processInfo.systemUptime - began }
                let clip = try await PackagedClip(name, type: type, converts: true, turns: turns)
                before?.player.pause()
                await before?.clip.film.setPriority(.neighbour)
                try await clip.film.open()
                let opened = seconds(), film = try #require(await clip.film.description)
                _ = try await clip.served(FragmentPlaylist.pieceName(film.firstPiece))
                firsts.append(seconds())
                #expect(film.convertsPicture)

                let scene = try await Scene(clip)
                scene.player.play()
                #expect(await eventually { scene.time > 0.1 && scene.shown != nil }, "\(name): \(String(describing: scene.item.error))")
                let moving = seconds(), jump = await scene.jump(to: 4), place = scene.time
                #expect(jump < 3, "\(name)")

                // Back to the one before, and to this one again. Both go on where they were
                var back = 0.0
                if let before {
                    scene.player.pause()
                    await clip.film.setPriority(.neighbour)
                    await before.clip.film.setPriority(.current)
                    let left = before.time, start = ProcessInfo.processInfo.systemUptime
                    before.player.play()
                    #expect(await before.jump(to: 1) < 3, "\(name): the one before, left at \(left)")
                    back = ProcessInfo.processInfo.systemUptime - start
                    before.player.pause()
                    await before.clip.film.setPriority(.neighbour)
                    await clip.film.setPriority(.current)
                    scene.player.play()
                    #expect(await eventually { scene.time > place + 0.2 }, "\(name) stands after the way back")
                }
                for one in [scene, before].compactMap({ $0 }) { #expect(!one.hasFailed && one.item.error == nil, "\(name): \(String(describing: one.item.error))") }
                await before?.end()
                before = scene
                memory.append(MemoryGauge.footprintMB)
                report.append(name + String(format: " open %.2f fragment %.2f moving %.2f jump %.2f back %.2f", opened, firsts.last ?? 0, moving, jump, back))
            }
            #expect(await before?.clip.film.converterBytes ?? 0 > 0, "The last one still has its converter")
            await before?.end()
            for _ in 0..<250 where await before?.clip.film.converterBytes ?? 0 > 0 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(await before?.clip.film.converterBytes == 0)
            before = nil
            #expect(await eventually { MemoryGauge.footprintMB - memory[1] < 40 }, "MB: \(memory)")

            print("TEN \(report.joined(separator: "; ")), MB \(level) \(memory) \(MemoryGauge.footprintMB)")
            #expect(firsts.allSatisfy { $0 < 1 }, "\(report)")
        }

        @Test(arguments: ["flash-and-beep.wmv", "mpeg2-ps.mpg"])
        func convertedFilm_keepsUpWithDoubleSpeed(_ name: String) async throws {
            let parts = name.split(separator: ".").map(String.init)
            try await withScene(PackagedClip(parts[0], type: parts[1], converts: true)) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.2 })
                scene.player.rate = 2
                let began = ProcessInfo.processInfo.systemUptime, from = scene.time
                #expect(await eventually { scene.hasEnded })
                let seconds = ProcessInfo.processInfo.systemUptime - began
                #expect(seconds < (scene.time - from) / 2 + 1, "\(seconds) s for \(scene.time - from) s of film")
            }
        }

        /// The app leaves the screen in the middle of a film, and the system takes the encoder away.
        @Test func convertedFilm_goesOnAfterTheAppWasAway() async throws {
            let center = NotificationCenter(), turns = ConverterTurn(center: center)
            try await withScene(PackagedClip("flash-and-beep", type: "wmv", converts: true, turns: turns)) { scene in
                scene.player.play()
                #expect(await eventually { scene.time > 0.3 })
                scene.player.pause()
                center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                for _ in 0..<500 where await scene.clip.film.converterBytes > 0 { try await Task.sleep(for: .milliseconds(20)) }
                #expect(await scene.clip.film.converterBytes == 0)
                center.post(name: UIApplication.willEnterForegroundNotification, object: nil)

                scene.player.play()
                #expect(await scene.jump(to: 9.4) < 3)
                #expect(await eventually { scene.hasEnded })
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
