//
//  SwipeWorkTests.swift
//  LostArchiveTVTests
//

import AVKit
import Combine
import Observation
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import LATV

/// Issue #200. While the pages move, the main thread has nothing else to do.
@MainActor
struct PagerPagesTests {
    private typealias Page = PlaybackQueue.Deck.Page

    private func slot(_ name: String) -> QueueSlot {
        QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: name, collection: "test")))
    }

    private func names(_ pages: [Page]) -> [String] { pages.map(\.slot.identifier) }

    @Test
    func atRest_allPagesOfTheQueueExist() {
        let slots = (0..<7).map { slot("\($0)") }
        let deck = PlaybackQueue.Deck(pages: slots.enumerated().map { Page(slot: $1, place: $0) }, place: 3)
        #expect(PagerPages.pages(of: deck, held: nil) == deck.pages)
    }

    @Test
    func whileMoving_aFarPageWaits_andTheOneThatLeftStays() {
        // Arrange - from the fourth video to the fifth
        let all = (0..<8).map { Page(slot: slot("\($0)"), place: $0) }
        let after = PlaybackQueue.Deck(pages: Array(all[1...7]), place: 4)

        // Act
        let pages = PagerPages.pages(of: after, held: Array(all[0...6]))

        // Assert
        #expect(names(pages) == ["0", "1", "2", "3", "4", "5", "6"])
    }

    @Test
    func quickFlicks_alwaysHaveTheNextTwoPages_andDoNotCollectOldOnes() {
        let all = (0..<30).map { Page(slot: slot("\($0)"), place: $0) }
        let after = PlaybackQueue.Deck(pages: Array(all[17...23]), place: 20)
        let pages = PagerPages.pages(of: after, held: Array(all[0...6]))
        #expect(names(pages) == ["18", "19", "20", "21", "22"])
    }

    @Test
    func aVideoThatTakesAPlace_replacesTheOneThatWasThere() {
        let all = (0..<7).map { Page(slot: slot("\($0)"), place: $0) }
        let newcomer = Page(slot: slot("new"), place: 4)
        let after = PlaybackQueue.Deck(pages: Array(all[0...3]) + [newcomer] + Array(all[5...6]), place: 3)
        #expect(names(PagerPages.pages(of: after, held: all)) == ["0", "1", "2", "3", "new", "5", "6"])
    }
}

private final class LineBox: Sendable {
    private let all = Mutex<[(name: String, fields: [String: String])]>([])
    var lines: [(name: String, fields: [String: String])] { all.withLock { $0 } }
    func add(_ name: String, _ fields: [String: String]) { all.withLock { $0.append((name, fields)) } }
}

/// What the log says about a landing after the video has begun to move.
struct LandingWatchTests {
    /// Ten readings a second.
    /// - Parameter playhead: where it is, by the seconds since the landing.
    private func watch(until end: Double, isHeld: (Double) -> Bool = { _ in false }, isFrozen: (Double) -> Bool = { _ in false },
                       playhead: (Double) -> Double?) -> LandingWatch {
        var watch = LandingWatch()
        watch.begins(at: 0.5, playhead: playhead(0.5) ?? 0)
        for step in 6...Int(end * 10) {
            let time = Double(step) / 10
            watch.note(.init(at: time, playhead: playhead(time), isHeld: isHeld(time), isFrozen: isFrozen(time)))
        }
        watch.ends(at: end)
        return watch
    }

    @Test
    func videoThatPlaysOn_hasNoStalls() {
        let result = watch(until: 5) { 100 + $0 }
        #expect(result.movingAfter == 0.5 && result.stalls == 0 && result.stalledFor == 0)
    }

    @Test
    func standingStill_isCountedOnce_withItsLength() {
        let result = watch(until: 8) { $0 < 2 ? $0 : $0 < 5 ? 2 : $0 - 3 }
        #expect(result.stalls == 1)
        #expect(abs(result.stalledFor - 3) < 0.25)
    }

    @Test
    func aMomentThatNobodyNotices_isNoStall() {
        #expect(watch(until: 5) { $0 < 2 ? $0 : $0 < 2.2 ? 2 : $0 - 0.2 }.stalls == 0)
    }

    @Test
    func pausedVideo_isNoStall_butALostPlayerIs() {
        #expect(watch(until: 8, isHeld: { $0 >= 2 }) { min($0, 2) }.stalls == 0)
        #expect(watch(until: 8) { $0 < 2 || $0 > 4 ? $0 : nil }.stalls == 1)
    }

    @Test
    func clockOverAFrozenPicture_isAStall() {
        #expect(watch(until: 8, isFrozen: { $0 > 3 }) { $0 }.stalls == 1)
    }

    @Test
    func onlyTheFirstSecondsCount() {
        let result = watch(until: 30) { min($0, 20) }
        #expect(result.stalls == 0 && result.isOver(at: 15.5) && !result.isOver(at: 15.4))
    }
}

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct SwipeWorkTests {
    private typealias Line = (name: String, fields: [String: String])

    /// Everything that is logged from now on.
    private func listen() -> () -> [Line] {
        let box = LineBox()
        SwipeMetrics.listener.withLock { $0 = { box.add($0, $1) } }
        return { box.lines }
    }

    private func makeModel() async throws -> VideoPlayerViewModel {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        return VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
    }

    @Test
    func landing_andTheRunningClock_doNotDrawEveryPageAgain() async throws {
        // Arrange
        let model = try await makeModel()
        let queue = model.feedQueue
        defer { queue.endSession() }
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(1) }
        var changes = 0
        let subscription = model.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }

        // Act
        let old = queue.current
        queue.advance()
        await eventually("the clock runs") { model.playbackManager.currentTime > 0.5 && model.playbackManager.videoDuration > 0 }

        // Assert
        #expect(queue.current !== old && model.currentIdentifier == queue.current?.identifier)
        #expect(changes == 0)
    }

    /// What `scripts/swipetest.py` reads. A gate for new builds rests on these.
    @Test
    func theLogOfALanding_saysWhatKindItIs_whenItMoved_andHowOftenItStopped() async throws {
        // Arrange: a video that stops after two seconds, then an ordinary one
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        let library = Library(good: good, ["a": .plays([try server.url("cut-\(try Data(contentsOf: good).count / 15)")])])
        let lines = listen()
        defer { SwipeMetrics.listener.withLock { $0 = nil } }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.stallDeadline = 60
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "c"]) }), library, configuration)
        defer { queue.endSession() }

        // Act
        queue.start()
        await eventually("stops") { queue.current?.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate && (queue.current?.lastReading?.time ?? 0) > 0.5 }
        await eventually("next") { queue.next?.isReady == true }
        try await Task.sleep(for: .seconds(1))
        queue.advance()
        await eventually("both moved") { lines().filter { $0.name == "playing" }.count == 2 }
        try await Task.sleep(for: .seconds(0.5))
        queue.setPlaying(false)
        try await Task.sleep(for: .seconds(0.6))
        queue.advance()
        func ended() -> [Line] {
            let own = lines().filter { $0.name == "landed" }.map { $0.fields["landing"] }
            return lines().filter { $0.name == "watched" && own.contains($0.fields["landing"]) }
        }
        await eventually("told") { ended().count == 2 }

        // Assert
        let landed = lines().filter { $0.name == "landed" }.map(\.fields)
        // The end of a landing in the test before this one can come late
        let watched = ended().map(\.fields)
        // The first is on screen before it has been looked up, so its kind is known only at the end
        #expect(landed.map { $0["kind"] } == ["", "mp4", "mp4"] && landed.allSatisfy { $0["method"] == "direct" })
        #expect(watched.prefix(2).allSatisfy { $0["kind"] == "mp4" && $0["method"] == "direct" })
        #expect(landed.first?["prepared"] == "false" && landed.dropFirst().first?["prepared"] == "true")
        #expect(watched.prefix(2).map { $0["landing"] } == landed.prefix(2).map { $0["landing"] })
        let first = try #require(watched.first), second = try #require(watched.dropFirst().first)
        #expect(first["id"] == "a" && first["stalls"] == "1" && Int(first["stalled_ms"] ?? "").map { $0 > 500 } == true)
        #expect(Int(first["moving_ms"] ?? "") != nil)
        #expect(second["id"] == "b" && second["stalls"] == "0", "the user paused it, which is no stall")
    }

    /// `scripts/swipetest.py g1` judges the stored films by these fields.
    @Test
    func theLogOfALanding_tellsAStoredFilmFromAFile() async throws {
        // Arrange: a film in pieces between two ordinary videos
        let films = try await FilmScene("ordinary.mp4")
        let good = try await QueueTestClips.shared.clip(seconds: 30), library = Library(good: good)
        let address = try films.web.url(), file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: "40")
        let source = PlaybackSource.stored(file: file, method: .indexed, mirrors: [address], download: address)
        let lines = listen()
        defer { SwipeMetrics.listener.withLock { $0 = nil } }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, .indexed]
        let names = ["a", "film"] + (1...30).map { "good\($0)" }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "film" else { return try await library.resolve(descriptor) }
            let video = CachedVideo(identifier: "film", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: address, asset: source.asset, startPosition: 0, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: [source])
        }
        defer { queue.endSession() }

        // Act
        queue.start()
        await eventually("the film is ready") { queue.current?.isReady == true && queue.next?.isReady == true }
        queue.advance()
        await eventually("it moved") { lines().contains { $0.name == "playing" && $0.fields["id"] == "film" } }
        let film = try #require(queue.current)
        queue.advance()
        await eventually("told") { lines().contains { $0.name == "watched" && $0.fields["id"] == "film" } }

        // Assert
        func fields(_ name: String, _ id: String) throws -> [String: String] {
            try #require(lines().last { $0.name == name && $0.fields["id"] == id }).fields
        }
        #expect(try fields("landed", "a")["method"] == "direct" && fields("landed", "a")["starved"] == "false")
        let landed = try fields("landed", "film")
        #expect(landed["method"] == "indexed" && landed["prepared"] == "true" && landed["player"] == "true" && landed["starved"] == "false")
        #expect(try fields("watched", "film")["method"] == "indexed")

        // The app has one set of films. The one of this queue has to be named.
        SwipeMetrics.landed(film, how: "next", feed: "test", films: films.films, isOnScreen: { false }, isWanted: { false })
        let counted = try fields("landed", "film")
        #expect(counted["sessions"] == "1" && counted["ports"] == "1")
    }

    /// Late is not the same as slow to start: the report counts these landings apart.
    @Test
    func aStoredFilmWithoutBytes_landsStarved() async throws {
        // Arrange: a server that says nothing
        let films = try await FilmScene("ordinary.mp4", script: { _ in .silence })
        let session = try films.session()
        session.retain()
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "film", collection: "test")))
        let address = try films.web.url(), file = ArchiveFile(name: "film.mp4", format: nil, size: nil, length: nil)
        slot.source = .stored(file: file, method: .indexed, mirrors: [address], download: address)
        slot.session = session
        let opening = Task { try await session.asset() }
        defer {
            opening.cancel()
            slot.session = nil
            session.release()
        }
        let lines = listen()
        defer { SwipeMetrics.listener.withLock { $0 = nil } }

        // Act
        await eventually("asked for") { !films.web.requests.isEmpty }
        SwipeMetrics.landed(slot, how: "next", feed: "test", films: films.films, isOnScreen: { false }, isWanted: { false })

        // Assert
        let landed = try #require(lines().last { $0.name == "landed" && $0.fields["id"] == "film" }).fields
        #expect(landed["starved"] == "true" && landed["player"] == "false" && landed["prepared"] == "false" && landed["method"] == "indexed")
    }

    @Test
    func theClock_isHeardOnlyByWhoShowsIt() async throws {
        // Arrange
        let model = try await makeModel()
        let queue = model.feedQueue
        defer { queue.endSession() }
        await eventually("playing") { model.playbackManager.isPlaying && model.playbackManager.videoDuration > 0 }
        var isPlayingChanged = false, timeChanged = false
        withObservationTracking { _ = (model.playbackManager.isPlaying, model.playbackManager.videoDuration) } onChange: {
            MainActor.assumeIsolated { isPlayingChanged = true }
        }
        withObservationTracking { _ = model.playbackManager.currentTime } onChange: {
            MainActor.assumeIsolated { timeChanged = true }
        }

        // Act
        let time = model.playbackManager.currentTime
        await eventually("goes on") { model.playbackManager.currentTime > time + 1 }

        // Assert
        #expect(timeChanged && !isPlayingChanged)
    }

    @Test
    func forwardBuffers_changeAfterTheSwipe_andNotDuringIt() async throws {
        // Arrange
        let model = try await makeModel()
        let queue = model.feedQueue
        defer { queue.endSession() }
        let neighbour = queue.configuration.neighbourBuffer
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(1) }
        await eventually("on screen without a limit") { queue.current?.player?.currentItem?.preferredForwardBufferDuration == 0 }
        let first = try #require(queue.current?.player?.currentItem)

        // Act
        queue.advance()
        let second = try #require(queue.current?.player?.currentItem)

        // Assert
        #expect(first.preferredForwardBufferDuration == 0 && second.preferredForwardBufferDuration == neighbour)
        await eventually("changed") {
            first.preferredForwardBufferDuration == neighbour && second.preferredForwardBufferDuration == 0
        }
    }

    /// The limit used to wait until the user stopped. The video went on downloading, and the next ones got less.
    @Test
    func videoThatWasWatched_isLimitedSoon_whileTheUserKeepsSwiping() async throws {
        // Arrange
        let model = try await makeModel()
        let queue = model.feedQueue
        defer { queue.endSession() }
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(1) }
        await eventually("on screen without a limit") { queue.current?.player?.currentItem?.preferredForwardBufferDuration == 0 }
        let slot = try #require(queue.current)

        // Act: to and fro between the next two, never still for as long as the video on screen needs
        queue.advance()
        var isLimited = false
        for step in 0..<20 where !isLimited {
            try await Task.sleep(for: .milliseconds(150))
            if step.isMultiple(of: 2) { queue.advance() } else { queue.goBack() }
            isLimited = slot.player == nil || slot.forwardBuffer == queue.configuration.neighbourBuffer
        }

        // Assert
        #expect(isLimited)
    }

    /// The clock that sets the limits stands still while another screen is open.
    @Test
    func videoThatWasJustLeft_isLimited_whenAnotherScreenOpens() async throws {
        // Arrange
        let model = try await makeModel()
        let queue = model.feedQueue
        defer { queue.endSession() }
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(1) }
        await eventually("on screen without a limit") { queue.current?.player?.currentItem?.preferredForwardBufferDuration == 0 }
        let item = try #require(queue.current?.player?.currentItem)

        // Act
        queue.advance()
        queue.setPaused(true, reason: .trim)

        // Assert
        #expect(item.preferredForwardBufferDuration == queue.configuration.neighbourBuffer)
    }

    @Test
    func controls_followTheVideoOnScreen() async throws {
        // Arrange
        let model = try await makeModel()
        let queue = model.feedQueue
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: SwipeablePlayerView(viewModel: model))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            queue.endSession()
        }
        @MainActor func players(in controller: UIViewController?) -> [AVPlayerViewController] {
            guard let controller else { return [] }
            return (controller as? AVPlayerViewController).map { [$0] } ?? controller.children.flatMap { players(in: $0) }
        }
        /// Only the video on screen has them, with everything that belongs to them.
        @MainActor func isRight() -> Bool {
            let all = players(in: window.rootViewController)
            let active = all.filter { $0.showsPlaybackControls && $0.updatesNowPlayingInfoCenter && $0.allowsVideoFrameAnalysis }
            let any = all.filter { $0.showsPlaybackControls || $0.updatesNowPlayingInfoCenter || $0.allowsVideoFrameAnalysis }
            return any.count == 1 && active.count == 1 && active.first?.player === queue.current?.player
        }
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(2) }
        await eventually("controls") { isRight() }

        // Act and assert
        for move in [queue.advance, queue.advance, queue.goBack] {
            _ = move()
            await eventually("controls of the new one") { isRight() }
        }
        // Faster than the pages settle
        for move in [queue.advance, queue.advance, queue.goBack] {
            _ = move()
            try await Task.sleep(for: .milliseconds(100))
        }
        await eventually("controls of the last one") { isRight() }
        await eventually("all pages") { players(in: window.rootViewController).count == queue.deck.pages.filter { $0.slot.player != nil }.count }
    }
}
}
