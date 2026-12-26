//
//  StoredRecoveryTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Network
import os
import SwiftUI
import Testing
import VideoToolbox
@testable import LATV

extension QueueSuites {
/// What the life of the app does to films from the byte store: leaving and coming back, another network, a reset of the media
/// services, double speed and playing from the beginning.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct StoredRecoveryTests {
    /// A list that begins with films, which are all the same file. Behind them are direct videos.
    @MainActor private struct Scene {
        let films: FilmScene
        let queue: PlaybackQueue
        let server: TestVideoServer
        /// While this is set, the Archive takes requests and does not answer.
        let isSilent: OSAllocatedUnfairLock<Bool>

        /// Everything that hears about it in the app, the queue first, which is the harder order.
        func leave() {
            queue.setInBackground(true)
            LostArchiveTVApp.tell(films.films, about: .background)
        }

        func comeBack() {
            queue.setInBackground(false)
            LostArchiveTVApp.tell(films.films, about: .active)
        }

        var time: Double { queue.current?.player?.currentTime().seconds ?? -1 }

        /// Goes to a place that has not loaded, while the server is silent.
        func starve(at place: Double) async throws -> QueueSlot {
            let slot = try #require(queue.current)
            isSilent.withLock { $0 = true }
            // Ends only when there is a picture
            slot.player?.seek(to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            await eventually("waits for bytes") { queue.isStarved(slot) && (slot.lastReading?.time ?? 0) >= place - 0.1 }
            return slot
        }

        func end() {
            queue.endSession()
            server.stop()
        }
    }

    /// - Parameters:
    ///   - content: of the films. Nil is 100 minutes in pieces of two seconds.
    ///   - count: how many films there are before the direct videos.
    private func scene(_ content: Data? = nil, seconds: Double? = nil, start: Double, count: Int = 1,
                       configure: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> Scene {
        let long = try await RepeatedFilm.long(), isSilent = OSAllocatedUnfairLock(initialState: false)
        let films = try await FilmScene(content: content ?? long.data, script: { _ in isSilent.withLock { $0 } ? .silence : .content })
        let good = try await QueueTestClips.shared.clip(seconds: 30), server = try await TestVideoServer.start(serving: good), library = Library(good: good)
        let mirror = try films.web.url(), permanent = try server.url("ok", "permanent.mp4")
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: "\(seconds ?? long.seconds)")
        let sources = [PlaybackSource.stored(file: file, method: .indexed, mirrors: [mirror], download: permanent),
                       .direct(file: file, url: permanent, download: permanent)]
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, .indexed]
        configure(&configuration)
        let names = (0..<count).map { "film\($0)" } + (1...30).map { "good\($0)" }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier
            guard name.hasPrefix("film") else { return try await library.resolve(descriptor) }
            let video = CachedVideo(identifier: name, collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: permanent, asset: sources[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        return Scene(films: films, queue: queue, server: server, isSilent: isSilent)
    }

    private func playing(_ scene: Scene, from start: Double) async throws -> QueueSlot {
        scene.queue.start()
        await eventually("plays") { scene.queue.current?.isReady == true && scene.time > start + 0.3 }
        let slot = try #require(scene.queue.current)
        #expect(slot.isStored && slot.session != nil)
        return slot
    }

    /// Nothing went wrong, as far as the queue knows.
    private func expectNoFailure(_ slot: QueueSlot, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(slot.attempts == 0 && slot.failures.isEmpty && slot.tried.isEmpty && slot.source?.method == .indexed, sourceLocation: sourceLocation)
    }

    // MARK: - The app

    /// Control Centre, or a call that comes in, leaves the video running. Only leaving closes the ports.
    @Test func films_followTheApp() async throws {
        let scene = try await FilmScene(), session = try scene.session()
        session.retain()
        defer { session.release() }
        let asset = try await session.asset()
        LostArchiveTVApp.tell(scene.films, about: .inactive)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await FilmScene.isServed(asset.url))
        LostArchiveTVApp.tell(scene.films, about: .background)
        await FilmScene.eventually("the port is closed") { await !FilmScene.isServed(asset.url) }
        #expect(await scene.store.isSuspended)
        LostArchiveTVApp.tell(scene.films, about: .active)
        await FilmScene.eventually("the port is open") { await FilmScene.isServed(asset.url) }
        #expect(await !scene.store.isSuspended)
    }

    // MARK: - Leaving and coming back

    /// Six seconds away. The film on screen had what it needed, so it goes on with its player.
    @Test func background_samePort() async throws {
        let place = 1000.0, scene = try await scene(start: place)
        defer { scene.end() }
        let slot = try await playing(scene, from: place), player = try #require(slot.player), session = try #require(slot.session)
        await eventually("nothing is missing") { session.stretch(from: scene.time).isEnough }
        scene.leave()
        let left = scene.time
        #expect(!scene.queue.isPlayingCurrent)
        try await Task.sleep(for: .seconds(6))
        #expect(abs(scene.time - left) < 0.2)
        let requests = scene.films.web.requests.count

        scene.comeBack()

        await eventually("goes on", within: 1) { scene.queue.isPlayingCurrent && scene.time > left + 0.1 }
        let began = Date()
        await eventually("far beyond what the player had", within: 12) { scene.time > left + 9 }
        #expect(Date().timeIntervalSince(began) < 9.8, "it stopped on the way")
        #expect(slot.player === player && slot.session === session)
        #expect(slot.picture == nil)
        #expect(scene.films.web.requests.count >= requests)
        expectNoFailure(slot)
    }

    /// It waited for a piece when the user left. Its player would ask for that one again only after seconds.
    @Test func background_whileTheFilmWaits() async throws {
        let place = 1000.0, scene = try await scene(start: place)
        defer { scene.end() }
        _ = try await playing(scene, from: place)
        let slot = try await scene.starve(at: 3000), session = try #require(slot.session)
        scene.leave()
        try await Task.sleep(for: .seconds(6))
        scene.isSilent.withLock { $0 = false }

        scene.comeBack()

        await eventually("goes on", within: 2) { slot.isReady && scene.queue.isPlayingCurrent && scene.time > 3000.2 }
        #expect(scene.time < 3003 && slot.session === session && !session.isEnded)
        expectNoFailure(slot)
    }

    /// Somebody else has the port now. The next player starts where the old one was, also when the user had paused it, and until it
    /// shows something, the page has the last picture.
    @Test(arguments: [false, true]) func background_newPort(isPausedByUser: Bool) async throws {
        let place = 1000.0, scene = try await scene(start: place, count: 2)
        defer { scene.end() }
        let slot = try await playing(scene, from: place), player = try #require(slot.player), session = try #require(slot.session)
        await eventually("the next one is ready") { scene.queue.next?.isReady == true }
        let next = try #require(scene.queue.next), nextSession = try #require(next.session)
        if isPausedByUser { scene.queue.setPlaying(false) }
        let port = try #require((player.currentItem?.asset as? AVURLAsset)?.url.port)
        scene.leave()
        await eventually("a picture of the place") { slot.picture != nil }
        try await Task.sleep(for: .milliseconds(300))
        let left = scene.time, thief = try await FilmSessionsTests.take(port)
        defer { thief.cancel() }

        scene.comeBack()

        await eventually("the old player is gone", within: 2) { slot.player !== player }
        #expect(slot.picture != nil && slot.session === session && !session.isEnded)
        await eventually("ready again", within: 3) { slot.isReady }
        #expect(abs(slot.startTime - left) < 0.05, "\(slot.startTime) instead of \(left)")
        #expect((slot.player?.currentItem?.asset as? AVURLAsset)?.url.port != port)
        if isPausedByUser {
            await always("paused", for: 0.5) { !scene.queue.isPlayingCurrent && abs(scene.time - left) < 0.05 }
        } else {
            await eventually("far beyond what the player had", within: 12) { scene.time > left + 8 }
        }
        expectNoFailure(slot)
        // The neighbour, whose port nobody took, is as ready as before
        #expect(scene.queue.next === next && next.isReady && next.session === nextSession)
    }

    /// The items are dead by then, and one that had started does not say so.
    @Test func background_fortySeconds() async throws {
        let place = 1000.0, scene = try await scene(start: place, count: 2)
        defer { scene.end() }
        _ = try await playing(scene, from: place)
        await eventually("the next one is ready") { scene.queue.next?.isReady == true }
        let next = try #require(scene.queue.next), old = [try #require(scene.queue.current?.player), try #require(next.player)]
        let slot = try await scene.starve(at: 3000)
        scene.leave()
        try await Task.sleep(for: .seconds(40))
        scene.isSilent.withLock { $0 = false }

        scene.comeBack()

        await eventually("goes on", within: 3) { slot.isReady && scene.queue.isPlayingCurrent && scene.time > 3000.2 }
        #expect(scene.time < 3004 && slot.player !== old[0])
        await eventually("the next one is ready again", within: 3) { scene.queue.next === next && next.isReady }
        #expect(next.player !== old[1])
        scene.queue.advance()
        await eventually("the next one plays", within: 3) { scene.queue.current === next && scene.time > place + 0.3 }
        expectNoFailure(slot)
        expectNoFailure(next)
    }

    /// Back for a moment, and away again before the films were there.
    @Test func leavingAgainAtOnce_staysPaused() async throws {
        let place = 1000.0, scene = try await scene(start: place)
        defer { scene.end() }
        _ = try await playing(scene, from: place)
        scene.leave()
        scene.comeBack()
        scene.leave()
        await always("paused", for: 0.7) { !scene.queue.isPlayingCurrent && scene.queue.pauseReasons == [.background] }
        scene.comeBack()
        await eventually("goes on", within: 2) { scene.queue.isPlayingCurrent }
    }

    /// A feed without films waits for nobody.
    @Test func directVideo_goesOnAtOnce() async throws {
        let scene = try await scene(start: 0, count: 0)
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays") { scene.queue.isPlayingCurrent && scene.queue.current?.isReady == true }
        scene.leave()
        scene.queue.setInBackground(false)
        #expect(scene.queue.isPlayingCurrent)
    }

    /// The feed is behind another tab. When the user goes there, its film is to be there at once.
    @Test func hiddenFeed_getsItsFilmBack() async throws {
        let place = 1000.0, scene = try await scene(start: place)
        defer { scene.end() }
        _ = try await playing(scene, from: place)
        scene.queue.setPaused(true, reason: .hidden)
        let slot = try await scene.starve(at: 3000), player = slot.player
        scene.leave()
        try await Task.sleep(for: .milliseconds(300))
        scene.isSilent.withLock { $0 = false }
        scene.comeBack()
        // The store gives a small request that got no answer four seconds
        await eventually("ready behind the other tab", within: 8) { slot.isReady && slot.player !== player }
        #expect(!scene.queue.isPlayingCurrent)
        scene.queue.setPaused(false, reason: .hidden)
        #expect(scene.queue.isPlayingCurrent)
    }

    // MARK: - The network and the media services

    /// The way from the player to this app does not change with the network. The store looks after its own connections.
    @Test func networkChange_leavesAStoredPlayerAlone() async throws {
        let scene = try await scene(start: 1000)
        defer { scene.end() }
        let slot = try await playing(scene, from: 1000)
        // A film that loads, and has not got anything for a while
        slot.state = .buffering
        slot.lastProgress = scene.queue.now - 5
        slot.loadStarted = scene.queue.now - 5
        let player = try #require(slot.player), session = try #require(slot.session), number = slot.loadNumber
        scene.queue.networkDidChange(NetworkConditions(isExpensive: true))
        #expect(slot.player === player && slot.session === session && slot.loadNumber == number)
        slot.lastProgress = scene.queue.now
        slot.loadStarted = scene.queue.now
        await eventually("ready again") { slot.isReady }
        #expect(slot.player === player)
        expectNoFailure(slot)
    }

    /// Its film goes on, but the lookup of a new address hangs on the old network.
    @Test func networkChange_startsALookupAgain_andKeepsTheFilm() async throws {
        let scene = try await scene(start: 1000)
        defer { scene.end() }
        let slot = try await playing(scene, from: 1000), session = try #require(slot.session)
        slot.releasePlayer()
        slot.state = .resolving
        slot.lastProgress = scene.queue.now - 5
        slot.loadStarted = scene.queue.now - 5
        let number = slot.loadNumber
        scene.queue.networkDidChange(NetworkConditions(isExpensive: true))
        #expect(slot.loadNumber > number && slot.session === session && !session.isEnded)
        await eventually("plays") { slot.isReady && scene.queue.isPlayingCurrent }
    }

    /// All players are dead then. What the film holds is not.
    @Test func mediaServicesReset_keepsTheFilm() async throws {
        let place = 1000.0, scene = try await scene(start: place)
        defer { scene.end() }
        let slot = try await playing(scene, from: place), player = try #require(slot.player), session = try #require(slot.session)
        await eventually("nothing is missing") { session.stretch(from: scene.time).isEnough }
        // Nothing can be loaded again
        scene.isSilent.withLock { $0 = true }
        let left = scene.time
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        await eventually("goes on with another player", within: 3) { slot.isReady && slot.player !== player && scene.time > left + 0.1 }
        #expect(slot.session === session && !session.isEnded)
        expectNoFailure(slot)
    }

    // MARK: - Memory

    @Test func memoryWarning_reachesTheStore() async throws {
        let scene = try await scene(start: 1000)
        defer { scene.end() }
        _ = try await playing(scene, from: 1000)
        // Nothing comes in again
        scene.isSilent.withLock { $0 = true }
        #expect(await scene.films.store.memoryBytes > 0)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await FilmScene.eventually("the store is empty") { await scene.films.store.memoryBytes == 0 }
    }

    /// In a short list the same film is there twice.
    @Test func filmOfTwoSlots_countsOnce() async throws {
        let scene = try await scene(start: 1000)
        defer { scene.end() }
        let slot = try await playing(scene, from: 1000), session = try #require(slot.session)
        let other = QueueSlot(descriptor: slot.descriptor)
        other.video = slot.video?.playing(from: try #require(slot.source))
        other.share(slot, from: 1000)
        await eventually("counted") { session.heldBytes > 0 }
        slot.heldBytes = session.heldBytes
        other.heldBytes = session.heldBytes
        let once = scene.queue.heldBytes
        scene.queue.ahead.append(other)
        #expect(once >= session.heldBytes && scene.queue.heldBytes == once)
    }

    // MARK: - Double speed

    @Test func doubleSpeed_storedFilm_loadsFurtherAhead() async throws {
        let place = 1000.0, scene = try await scene(start: place)
        defer { scene.end() }
        let slot = try await playing(scene, from: place), session = try #require(slot.session), item = try #require(slot.player?.currentItem)
        func ahead() -> Double { session.stretch(from: scene.time).seconds }
        var most = 0.0
        await always("the usual buffer", for: 3) {
            most = max(most, ahead())
            return item.preferredForwardBufferDuration == 3
        }
        #expect(most > 5 && most < 16, "\(most) s at normal speed")

        slot.player?.rate = 2
        await eventually("more for the player", within: 1) { item.preferredForwardBufferDuration == 6 }
        await eventually("more in the store", within: 4) { ahead() > 18 }
        #expect(scene.queue.isPlayingCurrent)
        // The rule for landings must not take it back
        await always("stays so", for: 1) { item.preferredForwardBufferDuration == 6 }

        slot.player?.rate = 1
        await eventually("as before", within: 1) { item.preferredForwardBufferDuration == 3 }

        // Left at double speed, without a word from the gesture
        slot.player?.rate = 2
        await eventually("more again", within: 1) { item.preferredForwardBufferDuration == 6 }
        scene.queue.advance()
        await eventually("not for a neighbour", within: 2) { slot.player == nil || item.preferredForwardBufferDuration == 3 }
    }

    // MARK: - From the beginning

    /// The very first picture, and not one nearby.
    @Test(arguments: 1...3) func restart_ofAStoredFilm_showsItsFirstPicture(run: Int) async throws {
        let place = 20.0, content = try Data(contentsOf: QueueTestClips.file("ordinary", type: "mp4"))
        let scene = try await scene(content, seconds: 40, start: place)
        defer { scene.end() }
        let slot = try await playing(scene, from: place - 4), session = try #require(slot.session), item = try #require(slot.player?.currentItem)
        let first = try #require(try await session.film.picture(at: 0)).image
        await eventually("the output of the queue is gone") { item.outputs.isEmpty }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)

        scene.queue.restart()

        var shown: CVPixelBuffer?, at = CMTime.invalid
        await eventually("a picture of the beginning", within: 5) {
            let now = item.currentTime()
            guard now.seconds < 2, let picture = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &at) else { return false }
            shown = picture
            return true
        }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(try #require(shown), options: nil, imageOut: &image)
        let near = FilmSessionTests.distance(try #require(image), first)
        #expect(at.seconds < 0.2 && near < 4, "\(near) from the first picture, at \(at.seconds) s, run \(run)")
        await eventually("goes on") { scene.queue.isPlayingCurrent && scene.time > 1 && scene.time < 5 }
        #expect(slot.player?.currentItem === item)
        expectNoFailure(slot)
    }

    /// Nothing of the beginning has loaded, and it comes slowly. The film is late and has not failed.
    @Test func restart_whileTheBeginningIsLate_waits() async throws {
        let scene = try await scene(start: 3000)
        defer { scene.end() }
        let slot = try await playing(scene, from: 3000), player = slot.player
        scene.isSilent.withLock { $0 = true }
        // The beginning came along with the index
        await scene.films.store.dropMemory()
        scene.queue.restart()
        await eventually("waits for the beginning") { scene.queue.isStarved(slot) }
        // Longer than every deadline of this queue
        await always("no failure", for: 3) { slot.player === player && slot.attempts == 0 && slot.isStored }
        scene.isSilent.withLock { $0 = false }
        await eventually("plays from the beginning") { scene.queue.isPlayingCurrent && scene.time > 0.3 && scene.time < 5 }
        expectNoFailure(slot)
    }
}
}
