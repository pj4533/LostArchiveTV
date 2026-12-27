//
//  IndexedSessionTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
    /// Films played from their index, all the way: a slow or failing web server, the byte store, the server in the app, and AVPlayer.
    @MainActor @Suite(.timeLimit(.minutes(3))) struct IndexedSessionTests {
        @MainActor private final class Scene {
            let session: IndexedSession
            let web: RangeServer
            let playback: StoredFilmPlayback
            let watched: WatchedPlayer
            let began = ProcessInfo.processInfo.systemUptime

            init(_ data: Data, pace: Int? = nil, delay: Double = 0, script: @escaping RangeServer.Script = { _ in .content }) async throws {
                (session, web) = try await IndexedSession.serving(data, pace: pace, delay: delay, script: script)
                playback = StoredFilmPlayback(session, server: MediaServer())
                watched = WatchedPlayer(try await playback.asset())
            }

            var player: AVPlayer { watched.player }
            var passed: Double { ProcessInfo.processInfo.systemUptime - began }

            func end() {
                watched.end()
                playback.end()
                Task { [session] in await session.end() }
            }
        }

        private static func clip(_ name: String) throws -> Data { try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name)) }

        /// Where the player can be listened to, every flash has its tone at the same moment.
        private func expectSync(_ watched: WatchedPlayer, sourceLocation: SourceLocation = #_sourceLocation) {
            guard let tones = watched.tones else { return }
            for flash in watched.flashes {
                #expect(tones.contains { abs($0 - flash) < 0.05 }, "\(flash) in \(tones)", sourceLocation: sourceLocation)
            }
        }

        // MARK: - The start

        /// 100 minutes with an index of 2 MB, from a server that needs 13 seconds for it. AVPlayer alone would wait for all of it.
        @Test func longFilm_playsBeforeItsIndexCouldHaveCome() async throws {
            let film = try await RepeatedFilm.long(), place = 4000.0
            let scene = try await Scene(film.data, pace: 150_000)
            defer { scene.end() }

            let first = try await scene.session.firstPicture(at: place)
            #expect(scene.web.sentBytes < film.index.count / 2)
            #expect(abs(first.seconds - place) < 2.01)
            print("SESSION long: picture after \(scene.passed) s, \(scene.web.sentBytes) bytes, \(scene.web.requests.count) requests")

            #expect(await scene.watched.seek(to: first.seconds))
            scene.player.play()
            await eventually("moving", within: 20) { scene.watched.time > first.seconds + 0.2 }
            print("SESSION long: moving after \(scene.passed) s, \(scene.web.sentBytes) bytes of an index of \(film.index.count)")
            #expect(scene.web.sentBytes < film.index.count)
            #expect(abs(scene.watched.item.duration.seconds - film.seconds) < 0.2)
            await eventually("a flash") { !scene.watched.flashes.isEmpty }
            #expect(scene.watched.flashes.allSatisfy(RepeatedFilm.isFlash), "\(scene.watched.flashes)")
            expectSync(scene.watched)
        }

        /// All pictures come first in the file, then all sound. A real one: `WizardOfOzX264`, which AVPlayer alone never started.
        @Test func soundFarFromThePicture_isHeard() async throws {
            let film = try await RepeatedFilm.long(isApart: true), split = try #require(film.split)
            let scene = try await Scene(film.data, pace: 1_000_000)
            defer { scene.end() }
            #expect(await scene.watched.seek(to: 2000))
            scene.player.play()
            await eventually("moving", within: 20) { scene.watched.time > 2003.5 }
            print("SESSION apart: \(scene.passed) s, \(scene.web.sentBytes) bytes")
            #expect(scene.web.requests.contains { $0.range.lowerBound > split } && scene.web.requests.contains { film.index.upperBound..<split ~= $0.range.lowerBound })
            #expect(scene.web.sentBytes < film.data.count / 2)
            #expect(scene.watched.flashes.first.map(RepeatedFilm.isFlash) == true, "\(scene.watched.flashes)")
            if let level = scene.watched.level { #expect(level > -40) }
            expectSync(scene.watched)
        }

        /// The clips made after films that AVPlayer alone has trouble with, at 1 MB/s for each connection.
        @Test(arguments: ["large-index", "sound-apart", "wrong-length", "cut-off"]) func difficultClip_movesAndIsHeard(name: String) async throws {
            let scene = try await Scene(try Data(contentsOf: try QueueTestClips.file(name, type: "mp4")), pace: 1_000_000)
            defer { scene.end() }
            scene.player.play()
            await eventually("moving", within: 15) { scene.watched.time > 2 }
            #expect(!scene.watched.isDead)
            // The one with the large index has two pictures a second, and nothing to hear
            #expect(scene.watched.pictures > 3)
            if let level = scene.watched.level, try await scene.session.film().sound != nil { #expect(level > -40) }
        }

        // MARK: - Sound that is not all there, or very much

        /// AVPlayer plays packets one right after the other. A pause that is not filled exactly makes all sound behind it come early, until
        /// the next jump. Here it did by up to 1.5 s.
        @Test(arguments: [40..<133, 47..<60]) func soundAfterAPause_isInStep(pause: Range<Int>) async throws {
            let film = try await RepeatedFilm(times: 4, pause: pause), scene = try await Scene(film.data)
            defer { scene.end() }
            scene.player.play()
            // The first packet belongs before the film
            let quiet = Double(pause.lowerBound - 1) * 0.064..<Double(pause.upperBound - 1) * 0.064
            await eventually("two flashes after the pause", within: 25) { scene.watched.time > quiet.upperBound + 4.2 }
            let heard = scene.watched.flashes.filter { !quiet.contains($0) }
            #expect(heard.count >= 3)
            guard let tones = scene.watched.tones else { return }
            for flash in heard { #expect(tones.contains { abs($0 - flash) < 0.05 }, "\(flash) in \(tones)") }
            #expect(!tones.contains { quiet.contains($0 + 0.05) }, "\(tones)")
        }

        /// 48,000 samples a second. With a row for each, AVPlayer took longer to read a fragment than to play it, and stood still after a jump.
        @Test func uncompressedSound_playsAndJumps() async throws {
            let film = try await RepeatedFilm(times: 10, isPlain: true), scene = try await Scene(film.data)
            defer { scene.end() }
            scene.player.play()
            await eventually("two flashes") { scene.watched.time > 3.3 }
            for place in [22.2, 10.3] {
                #expect(await scene.watched.seek(to: place))
                await eventually("a flash after \(place)", within: 6) { scene.watched.flashes.contains { $0 > place && $0 < place + 2 } }
            }
            #expect(scene.watched.flashes.allSatisfy(RepeatedFilm.isFlash), "\(scene.watched.flashes)")
            expectSync(scene.watched)
        }

        // MARK: - Controls

        @Test func jump_landsExactly_andLoadsNothingBetween() async throws {
            let film = try await RepeatedFilm.long(), scene = try await Scene(film.data, pace: 1_000_000)
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.watched.time > 0.3 }
            // Each more than half a second before a flash: the listener gets nothing of the first moment after a jump
            for place in [3000.2, 1201.3, 5900.0] {
                let before = scene.web.sentBytes, began = ProcessInfo.processInfo.systemUptime
                #expect(await scene.watched.seek(to: place))
                #expect(abs(scene.watched.time - place) < 0.3)
                await eventually("a flash after \(place)") { scene.watched.flashes.contains { $0 > place && $0 < place + 4 } }
                print("SESSION jump to \(place): \(ProcessInfo.processInfo.systemUptime - began) s, \(scene.web.sentBytes - before) bytes")
                #expect(scene.web.sentBytes - before < 1_500_000)
            }
            #expect(scene.watched.flashes.allSatisfy(RepeatedFilm.isFlash), "\(scene.watched.flashes)")
            expectSync(scene.watched)
        }

        @Test func doubleSpeed_andPause() async throws {
            let film = try await RepeatedFilm.long(), scene = try await Scene(film.data, pace: 500_000)
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.watched.time > 1 }
            await scene.session.keep(ahead: 16)
            scene.player.rate = 2
            let start = scene.watched.time, began = ProcessInfo.processInfo.systemUptime
            await eventually("eight seconds more") { scene.watched.time > start + 8 }
            #expect(ProcessInfo.processInfo.systemUptime - began < 5.5)
            scene.player.pause()
            let place = scene.watched.time
            try await Task.sleep(for: .milliseconds(500))
            #expect(abs(scene.watched.time - place) < 0.05)
            scene.player.play()
            await eventually("moving again", within: 2) { scene.watched.time > place + 0.3 }
            #expect(scene.watched.flashes.allSatisfy(RepeatedFilm.isFlash), "\(scene.watched.flashes)")
        }

        @Test func doubleSpeed_isHeard() async throws {
            let film = try await RepeatedFilm.long(), scene = try await Scene(film.data)
            defer { scene.end() }
            #expect(await scene.watched.seek(to: 2000))
            scene.player.rate = 2
            await eventually("moving") { scene.watched.time > 2003.5 }
            if let level = scene.watched.level { #expect(level > -40) }
            expectSync(scene.watched)
        }

        /// Also when the sound is much longer or shorter than the picture.
        @Test(arguments: [("carried-aac.mp4", 4.0), ("carried-none.mp4", 4), ("carried-long-sound.mp4", 16), ("carried-short-sound.mp4", 16)])
        func film_playsToItsEnd(name: String, length: Double) async throws {
            let scene = try await Scene(try Self.clip(name))
            defer { scene.end() }
            let ended = OSAllocatedUnfairLock(initialState: false)
            let observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: scene.watched.item, queue: nil) { _ in
                ended.withLock { $0 = true }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            scene.player.play()
            await eventually("moving") { scene.watched.time > 0.5 }
            #expect(abs(scene.watched.item.duration.seconds - length) < 0.3)
            if length > 10 { #expect(await scene.watched.seek(to: length - 3)) }
            await eventually("the end") { ended.withLock { $0 } }
            #expect(!scene.watched.isDead)
            #expect(abs(scene.watched.time - length) < 0.3)
        }

        // MARK: - Trouble

        /// The server refuses for five seconds in the middle of the film, while the player waits.
        @Test func serverInTrouble_isWaitedFor() async throws {
            let film = try await RepeatedFilm.long(), isDown = OSAllocatedUnfairLock(initialState: false)
            let scene = try await Scene(film.data, pace: 1_000_000) { _ in isDown.withLock { $0 } ? .status(503) : .content }
            defer { scene.end() }
            scene.player.play()
            await eventually("moving") { scene.watched.time > 1 }
            isDown.withLock { $0 = true }
            let place = 3000.0
            scene.watched.item.seek(to: CMTime(value: 3000, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            try await Task.sleep(for: .seconds(5))
            #expect(scene.playback.isStarved(at: place))
            #expect(!scene.watched.isDead)
            isDown.withLock { $0 = false }
            await eventually("moving again", within: 25) { scene.watched.time > place + 1.5 }
            #expect(!scene.watched.isDead)
            #expect(scene.watched.flashes.last.map(RepeatedFilm.isFlash) == true)
            expectSync(scene.watched)
        }

        /// What was asked for before a jump gives way to what is needed after it.
        @Test func jump_endsTheLoadingForTheOldPlace() async throws {
            let film = try await RepeatedFilm.long(), old = film.index.upperBound + (film.data.count - film.index.upperBound) / 2
            let blocks = old..<old + 1_000_000
            // The server never answers for the old place
            let scene = try await Scene(film.data) { blocks.overlaps($0.range) ? .silence : .content }
            defer { scene.end() }
            scene.watched.item.seek(to: CMTime(value: 3010, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            await eventually("asked") { scene.web.requests.contains { blocks.overlaps($0.range) } }
            scene.player.play()
            #expect(await scene.watched.seek(to: 5000))
            await eventually("moving", within: 5) { scene.watched.time > 5001.5 }
            await eventually("nobody waits for the old place") { scene.web.abandoned > 0 }
        }

        /// The upload ended after two fifths. Only what is there is offered, and it plays to its end.
        @Test(arguments: [false, true]) func uploadThatBrokeOff_isAsLongAsWhatThereIs(isApart: Bool) async throws {
            let film = try await RepeatedFilm.long(isApart: isApart), media = film.data.count - film.index.upperBound
            let kept = film.split.map { $0 + (film.data.count - $0) * 2 / 5 } ?? film.index.upperBound + media * 2 / 5
            let scene = try await Scene(film.data.prefix(kept))
            defer { scene.end() }
            let length = try #require(try await scene.session.film().plan.pieces.last.map { $0.start + $0.length })
            #expect(abs(length - 2400) < 15, "\(length)")
            #expect(await scene.watched.seek(to: length - 1.5))
            scene.player.play()
            await eventually("the end") { scene.watched.time > length - 0.1 }
            #expect(!scene.watched.isDead)
        }

        @Test func uploadWithoutItsSound_isRefused() async throws {
            let film = try await RepeatedFilm.long(isApart: true), split = try #require(film.split)
            let (session, web) = try await IndexedSession.serving(film.data.prefix(split))
            await #expect(throws: MP4Error.cut("everything after the index")) { try await session.open() }
            withExtendedLifetime(web) {}
        }

        // MARK: - Without a player

        @Test(arguments: ["carried-aac.mp4", "carried-hevc.mp4", "carried-mpeg4.mp4", "carried-mjpeg.mov", "h264-avc3.mp4", "hevc-hev1.mp4"])
        func firstPicture_isTheOneThatThePlayerShows(name: String) async throws {
            let (session, web) = try await IndexedSession.serving(name)
            let first = try await session.firstPicture(at: 3.5)
            #expect(first.size == CGSize(width: 128, height: 96))
            #expect(first.image.width == 128 && first.image.height == 96)
            #expect(first.transform == .identity)
            #expect(first.seconds <= 3.5)

            let playback = StoredFilmPlayback(session, server: MediaServer())
            defer { playback.end() }
            let item = AVPlayerItem(asset: try await playback.asset()), player = AVPlayer(playerItem: item)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(output)
            await eventually("ready") { item.status == .readyToPlay }
            _ = await item.seek(to: CMTime(seconds: first.seconds, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
            var shown: CVPixelBuffer?, time = CMTime.invalid
            await eventually("a picture") {
                shown = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &time)
                return shown != nil
            }
            #expect(abs(time.seconds - first.seconds) < 0.002)
            #expect(Self.distance(first.image, try #require(shown)) < 6)
            player.replaceCurrentItem(with: nil)
            withExtendedLifetime(web) {}
        }

        /// The keyframe at 8 s of this film is shown after a picture that follows it in the file and needs the pictures before
        /// it. The piece begins with that picture, at 7.9 s. The first picture is the keyframe, and it says so: a player that
        /// starts there shows it from this piece alone, and has no reason to ask for the one before.
        @Test func firstPicture_ofAnOpenGroup_isWhereItsKeyframeIsShown() async throws {
            let (session, web) = try await IndexedSession.serving("hevc-hev1.mp4")
            let film = try await session.film(), piece = film.plan.piece(at: 9)
            #expect(abs(film.plan.pieces[piece].start - 7.9) < 0.002, "The clip has changed: \(film.plan.pieces[piece].start)")
            let first = try await session.firstPicture(at: 9)
            #expect(abs(first.seconds - 8) < 0.002, "\(first.seconds)")
            try await session.build(from: first.seconds)

            let playback = StoredFilmPlayback(session, server: MediaServer())
            defer { playback.end() }
            let item = AVPlayerItem(asset: try await playback.asset()), player = AVPlayer(playerItem: item)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(output)
            // As the queue does for a film that was prepared without a player
            _ = await item.seek(to: PlayerItemObserver.exact(first.seconds), toleranceBefore: .zero, toleranceAfter: .zero)
            var shown: CVPixelBuffer?, time = CMTime.invalid
            await eventually("a picture") {
                shown = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &time)
                return shown != nil
            }
            #expect(abs(time.seconds - first.seconds) < 0.002, "\(time.seconds)")
            #expect(Self.distance(first.image, try #require(shown)) < 6)
            let before = session.ledger.stretch(from: 5)
            #expect(before.pieces == 0 && !before.isAwaited, "The player asked for the piece before: \(before)")
            player.replaceCurrentItem(with: nil)
            withExtendedLifetime(web) {}
        }

        /// How different two pictures are on average, of 255.
        private static func distance(_ image: CGImage, _ buffer: CVPixelBuffer) -> Double {
            let (width, height) = (image.width, image.height)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            pixels.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                          space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 255 }
            var sum = 0
            for y in 0..<height {
                for x in 0..<width {
                    let other = base.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4 + 1, as: UInt8.self)
                    sum += abs(Int(pixels[(y * width + x) * 4 + 1]) - Int(other))
                }
            }
            return Double(sum) / Double(width * height)
        }

        @Test func preparedFilm_startsWithoutAskingAgain() async throws {
            let film = try await RepeatedFilm.long()
            let (session, web) = try await IndexedSession.serving(film.data)
            try await session.build(from: 3002)
            #expect(session.ledger.stretch(from: 3002).isEnough)
            let sent = web.sentBytes
            try await Task.sleep(for: .milliseconds(300))
            #expect(web.sentBytes == sent, "Nothing more is loaded for a film that nobody plays")
            let playback = StoredFilmPlayback(session, server: MediaServer())
            defer { playback.end() }
            web.content = Data()
            let watched = WatchedPlayer(try await playback.asset())
            defer { watched.end() }
            #expect(await watched.seek(to: 3002))
            watched.player.play()
            await eventually("moving", within: 3) { watched.time > 3003.5 }
        }

        /// Half a megabyte in two seconds. After a piece was asked for, the next ones are loaded, and given up when the player jumps.
        @Test func loadingAhead_followsThePlayer() async throws {
            let film = try await RepeatedFilm(times: 20, ballast: 500_000), isStuck = OSAllocatedUnfairLock(initialState: false)
            let (session, web) = try await IndexedSession.serving(film.data) { _ in isStuck.withLock { $0 } ? .silence : .content }
            func ask(_ piece: Int) async throws {
                let answer = try #require(await session.answer(for: FragmentPlaylist.pieceName(piece)))
                while let part = try await answer.next() { #expect(!part.isEmpty) }
            }
            try await ask(0)
            await eventually("eight seconds more") { session.ledger.stretch(from: 0).seconds > 9 }
            #expect(session.ledger.stretch(from: 0).seconds < 14)

            isStuck.withLock { $0 = true }
            let old = Task { try await ask(5) }
            await eventually("asked") { web.openCount > 0 }
            old.cancel()
            await eventually("given up", within: 2) { web.openCount == 0 }
            // The same while nobody waits for the piece
            isStuck.withLock { $0 = false }
            try await ask(5)
            isStuck.withLock { $0 = true }
            await session.keep(ahead: 20)
            await eventually("asked ahead") { web.openCount > 0 }
            let before = web.abandoned
            let new = Task { try await ask(30) }
            await eventually("given up", within: 2) { web.abandoned > before }
            new.cancel()
            await session.end()
        }

        /// The next fragments of the film on screen do not wait for the end of the one before: each is only a request or two, and a film with
        /// a high bit rate fell behind. A film in the stock leaves the connections to others.
        @Test(arguments: [(StorePriority.current, 3), (.stock, 1)]) func onlyTheFilmOnScreen_loadsSeveralFragmentsAtATime(priority: StorePriority, count: Int) async throws {
            let film = try await RepeatedFilm(times: 20, ballast: 500_000), isStuck = OSAllocatedUnfairLock(initialState: false)
            let (session, web) = try await IndexedSession.serving(film.data) { _ in isStuck.withLock { $0 } ? .silence : .content }
            session.use(priority)
            #expect(try await session.film().plan.pieces.count == film.keyframes.count)
            isStuck.withLock { $0 = true }
            let asking = Task { try await #require(await session.answer(for: FragmentPlaylist.pieceName(10))).next() }
            /// The fragments whose middle somebody has asked for.
            func asked() -> [Int] {
                (10..<20).filter { piece in
                    let middle = (film.keyframes[piece] + film.keyframes[piece + 1]) / 2
                    return web.requests.contains { $0.range.contains(middle) && $0.range.count < 2_000_000 }
                }
            }
            await eventually("asks for \(count)") { asked().count >= count }
            try await Task.sleep(for: .milliseconds(300))
            #expect(asked() == Array(10..<10 + count))
            asking.cancel()
            await session.end()
        }

        /// The server says nothing any more, and what was in memory is gone. Nobody may take such a film for ready, or for broken.
        @Test func droppedFragments_areMissing_untilTheyAreMadeAgain() async throws {
            let film = try await RepeatedFilm(times: 20, ballast: 500_000), isSilent = OSAllocatedUnfairLock(initialState: false)
            let web = try await RangeServer(film.data) { _ in isSilent.withLock { $0 } ? .silence : .content }
            let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
            let session = IndexedSession(StoreFile(identifier: "item", name: "film.mp4", mirrors: [try web.url()]), store: store)
            let playback = StoredFilmPlayback(session, server: MediaServer())
            defer { playback.end() }
            try await session.build(from: 0)
            isSilent.withLock { $0 = true }
            await session.dropMemory()
            await store.dropMemory()
            #expect(session.ledger.stretch(from: 0).isEnough, "A player can still have it")

            let asking = Task { try await #require(await session.answer(for: FragmentPlaylist.pieceName(0))).next() }

            await eventually("late, not broken") { playback.isStarved(at: 0) }
            #expect(!session.ledger.stretch(from: 0).isEnough)
            isSilent.withLock { $0 = false }
            await store.suspend()
            await store.resume()
            _ = try await asking.value
            // Without a player it is made as well
            await session.dropMemory()
            await store.dropMemory()
            let sent = web.sentBytes
            try await session.build(from: 0)
            #expect(web.sentBytes > sent)
            #expect(session.ledger.stretch(from: 0).isEnough)
            await session.end()
        }

        @Test func sessionThatIsOver_loadsNothingMore() async throws {
            let film = try await RepeatedFilm.long()
            let (session, web) = try await IndexedSession.serving(film.data, pace: 20_000)
            let building = Task { try await session.build(from: 0) }
            await eventually("asked") { web.requests.count > 2 }
            await session.end()
            await eventually("no request is left", within: 1) { web.openCount == 0 }
            await #expect(throws: (any Error).self) { try await building.value }
        }
    }
}
