//
//  SwipeWorkTests.swift
//  LostArchiveTVTests
//

import AVKit
import Combine
import Observation
import SwiftUI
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

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct SwipeWorkTests {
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
            move()
            await eventually("controls of the new one") { isRight() }
        }
        // Faster than the pages settle
        for move in [queue.advance, queue.advance, queue.goBack] {
            move()
            try await Task.sleep(for: .milliseconds(100))
        }
        await eventually("controls of the last one") { isRight() }
        await eventually("all pages") { players(in: window.rootViewController).count == queue.deck.pages.filter { $0.slot.player != nil }.count }
    }
}
}
