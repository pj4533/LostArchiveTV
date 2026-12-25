//
//  PreloadingIndicatorManagerTests.swift
//  LostArchiveTVTests
//
//  The coloured edge of the screen and the buffer display. Both must agree with the queue.
//

import Foundation
import SwiftUI
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct PreloadingIndicatorManagerTests {
    private func list(_ names: [String], _ entries: [String: Library.Entry] = [:]) async throws -> PlaybackQueue {
        let queue = makeQueue(ListFeedSource(items: { identifiers(names) }),
                              Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries))
        queue.start()
        return queue
    }

    @Test
    func green_exactlyWhileTheNextVideoIsReady() async throws {
        let indicator = PreloadingIndicatorManager()
        let queue = try await list(["a", "b", "stuck", "d"], ["stuck": .never])
        indicator.registerHome(queue)
        #expect(indicator.state == .preloading)
        await eventually("next ready") { queue.next?.isReady == true }
        #expect(indicator.state == .preloaded)
        queue.advance()
        #expect(queue.next?.identifier == "stuck" && indicator.state == .preloading)
        queue.goBack()
        #expect(indicator.state == .preloaded)
        queue.endSession()
        #expect(indicator.state == .preloading)
    }

    @Test
    func listPlayer_takesOver_andGivesBackToTheHomeFeed() async throws {
        let indicator = PreloadingIndicatorManager()
        let home = try await list(["a", "b", "c"])
        let results = try await list(["x", "stuck", "z"], ["stuck": .never])
        indicator.registerHome(home)
        await eventually("home is ready") { indicator.state == .preloaded }
        indicator.show(results)
        await always("the list is not", for: 0.3) { indicator.state == .preloading }
        indicator.showHome()
        #expect(indicator.state == .preloaded)
        home.endSession()
        results.endSession()
    }

    @Test
    func homeFeed_registersItself() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: FavoritesManager(), queue: makeQueue(countingSource(), library))
        await eventually("green") {
            model.feedQueue.next?.isReady == true && PreloadingIndicatorManager.shared.state == .preloaded
        }
        model.feedQueue.endSession()
        #expect(PreloadingIndicatorManager.shared.state == .preloading)
    }
}
}

@MainActor
struct BufferDisplayTests {
    /// Green and yellow promise that a swipe plays at once. A short clip is ready with few seconds.
    @Test(arguments: [
        (true, 0.5, BufferState.sufficient), (true, 12, .sufficient), (true, 25, .good), (true, 40, .excellent),
        (false, 0, .empty), (false, 1, .critical), (false, 5, .low), (false, 40, .low),
    ])
    func barColour_agreesWithTheQueue(isReady: Bool, seconds: Double, expected: BufferState) {
        let state = SlotBufferBar.state(isReady: isReady, seconds: seconds)
        #expect(state == expected && state.isReady == isReady)
    }

    @Test(arguments: [
        (.unknown, .gray), (.empty, .red), (.critical, .red.opacity(0.8)), (.low, .orange), (.sufficient, .yellow),
        (.good, .green.opacity(0.7)), (.excellent, .green),
    ] as [(BufferState, Color)])
    func barColour_followsTheState(state: BufferState, expected: Color) {
        let bar = BufferingProgressBar(videoTitle: "T", bufferProgress: 0.5, bufferSeconds: 15, bufferState: state,
                                       isActivelyBuffering: false, bufferFillRate: 0)
        #expect(bar.colorForState == expected)
    }
}
