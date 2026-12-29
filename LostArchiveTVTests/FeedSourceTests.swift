//
//  FeedSourceTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct ListFeedSourceTests {
    private func walk(_ source: ListFeedSource, from position: FeedPosition?, steps: Int) -> [String] {
        var names: [String] = [], position = position
        for _ in 0..<steps {
            guard let next = source.descriptor(after: position, context: FeedContext()) else { break }
            names.append(next.identifier.identifier)
            position = next.position
        }
        return names
    }

    @Test
    func list_wrapsAtTheEnd_andStopsBeforeTheFirst() throws {
        let source = ListFeedSource(items: { identifiers(["a", "b", "c"]) })
        #expect(walk(source, from: nil, steps: 7) == ["a", "b", "c", "a", "b", "c", "a"])
        let first = try #require(source.position(at: 0))
        #expect(source.descriptor(before: first) == nil)
        let again = FeedPosition(index: 0, identifier: "a", lap: 1)
        #expect(source.descriptor(before: again)?.position == FeedPosition(index: 2, identifier: "c", lap: 0))
    }

    @Test
    func listWithOneEntry_hasNoNeighbours() throws {
        let source = ListFeedSource(items: { identifiers(["a"]) })
        let first = try #require(source.position(at: 0))
        #expect(source.descriptor(after: first, context: FeedContext()) == nil && source.descriptor(before: first) == nil)
        #expect(source.position(at: 1) == nil)
    }

    @Test
    func positions_surviveChangesToTheList() throws {
        var items = identifiers(["a", "b", "c", "d"])
        let source = ListFeedSource(items: { items })
        let c = try #require(source.position(at: 2))
        items.insert(ArchiveIdentifier(identifier: "new", collection: "test"), at: 0)
        #expect(source.descriptor(at: c)?.position?.index == 3)
        #expect(source.descriptor(after: c, context: FeedContext())?.identifier.identifier == "d")
        items.removeAll { $0.identifier == "new" || $0.identifier == "c" }
        #expect(source.descriptor(at: c) == nil)
        // The list is a, b, d now, and d has taken the place of c, at 2
        #expect(source.descriptor(after: c, context: FeedContext())?.identifier.identifier == "d")
        #expect(source.descriptor(before: c)?.identifier.identifier == "b")
    }

    /// Another device can take the current entry off the list and add others at the top, all at once.
    @Test
    func anEntryThatIsGone_isFoundByWhatCameAfterIt() throws {
        var items = identifiers(["a", "b", "c", "d", "e"])
        let source = ListFeedSource(items: { items })
        func neighbours(_ position: FeedPosition) -> [String?] {
            [source.descriptor(before: position), source.descriptor(after: position, context: FeedContext())].map { $0?.identifier.identifier }
        }
        let b = try #require(source.position(at: 1)), e = try #require(source.position(at: 4))

        items = identifiers(["new1", "new2", "a", "c", "d", "e"])
        source.itemsDidChange()
        #expect(neighbours(b) == ["a", "c"])
        // Then what came after it goes too, and the end of the list
        items = identifiers(["new3", "new1", "new2", "a", "d"])
        source.itemsDidChange()
        #expect(neighbours(b) == ["a", "d"])
        #expect(source.descriptor(before: e)?.identifier.identifier == "d")
        #expect(source.descriptor(after: e, context: FeedContext())?.position == FeedPosition(index: 0, identifier: "new3", lap: 1))
        // It comes back somewhere else
        items = identifiers(["b", "a", "d"])
        source.itemsDidChange()
        #expect(source.descriptor(after: b, context: FeedContext())?.identifier.identifier == "a")
    }

    @Test
    func nextPage_isRequestedEarly_andTheListDoesNotWrapWhileItLoads() async throws {
        var items = identifiers(["a", "b", "c", "d", "e"])
        var requests = 0
        let gate = Gate()
        let source = ListFeedSource(items: { items }, hasMore: { items.count < 8 }) {
            requests += 1
            await gate.pass()
            items += identifiers(["f", "g", "h"])
        }
        var changes = 0
        source.onChange = { changes += 1 }
        #expect(walk(source, from: nil, steps: 9) == ["a", "b", "c", "d", "e"])
        #expect(source.isLoading)
        await gate.open()
        await eventually("loaded") { changes == 1 && !source.isLoading }
        #expect(requests == 1)
        #expect(walk(source, from: source.position(at: 4), steps: 4) == ["f", "g", "h", "a"])
    }

    @Test
    func emptyPage_isNotRequestedAgainAndAgain() async throws {
        var requests = 0
        let source = ListFeedSource(items: { identifiers(["a", "b"]) }, hasMore: { true }) { requests += 1 }
        source.onChange = { [unowned source] in _ = source.descriptor(after: source.position(at: 1), context: FeedContext()) }
        _ = source.descriptor(after: source.position(at: 0), context: FeedContext())
        try await Task.sleep(for: .milliseconds(200))
        #expect(requests == 1)
        #expect(walk(source, from: source.position(at: 1), steps: 1) == ["a"])
    }

    // MARK: - In the queue

    @Test
    func startInTheMiddle_loadsBothSides() async throws {
        let names = (0..<10).map { "i\($0)" }
        let source = ListFeedSource(items: { identifiers(names) })
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start(at: source.position(at: 5))
        #expect(queue.current?.identifier == "i5" && queue.next?.identifier == "i6" && queue.previous?.identifier == "i4")
        await eventually("both sides ready") { queue.isPlayingCurrent && queue.readyAhead(3) && queue.readyBehind(2) }
        for index in (0..<5).reversed() { #expect(queue.goBack()?.identifier == "i\(index)") }
        #expect(!queue.canGoBack && queue.goBack() == nil)
        for index in 1..<10 { #expect(queue.advance()?.identifier == "i\(index)") }
        #expect(queue.advance()?.identifier == "i0", "starts over after the last one")
        #expect(queue.goBack()?.identifier == "i9")
        queue.endSession()
    }

    @Test
    func listOrder_isKept_whateverIsReadyFirst() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["b": .never])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "c", "d", "e"]) }), library)
        queue.start()
        await eventually("the ones after the slow one load too") { queue.ahead.filter(\.isReady).count >= 3 }
        #expect(queue.ahead.prefix(4).map(\.identifier) == ["b", "c", "d", "e"])
        queue.endSession()
    }

    @Test
    func twoItems_areAlwaysReadyInBothDirections() async throws {
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b"]) }), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        for index in 0..<6 {
            await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
            #expect(queue.current?.identifier == (index % 2 == 0 ? "a" : "b"))
            queue.advance()
        }
        #expect(queue.keptPlayers <= 7)
        queue.endSession()
    }

    @Test
    func oneItem_cannotMove() async throws {
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a"]) }), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("plays") { queue.isPlayingCurrent }
        #expect(!queue.canAdvance && !queue.canGoBack && queue.advance() == nil && queue.goBack() == nil)
        #expect(queue.isPlayingCurrent && queue.health == .ok)
        queue.endSession()
    }

    @Test
    func changedList_keepsLoadedVideos_andFollowsTheNewOrder() async throws {
        var items = identifiers(["a", "b", "c", "d", "e"])
        let source = ListFeedSource(items: { items })
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start(at: source.position(at: 2))
        await eventually("ready") { queue.readyAhead(2) && queue.readyBehind(2) }
        let a = queue.behind[queue.behind.count - 2], player = try #require(a.player)

        items.removeAll { $0.identifier == "b" || $0.identifier == "d" }
        items.insert(ArchiveIdentifier(identifier: "new", collection: "test"), at: 0)
        source.itemsDidChange()
        #expect(queue.current?.identifier == "c" && queue.isPlayingCurrent)
        #expect(queue.next?.identifier == "e")
        #expect(queue.previous === a && a.player === player, "still loaded")
        #expect(queue.behind.map(\.identifier) == ["new", "a"])
        queue.endSession()
    }

    @Test
    func currentVideoTakenOffTheList_playsOn_andIsGoneAfterTheSwipe() async throws {
        var items = identifiers(["a", "b", "c"])
        let source = ListFeedSource(items: { items })
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start(at: source.position(at: 1))
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        items.remove(at: 1)
        source.itemsDidChange()
        #expect(queue.current?.identifier == "b" && queue.isPlayingCurrent)
        #expect(queue.next?.identifier == "c" && queue.previous?.identifier == "a")
        #expect(queue.advance()?.identifier == "c")
        #expect(queue.goBack()?.identifier == "a")
        queue.endSession()
    }
}
}

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct RandomFeedSourceTests {
    @Test
    func failingPicker_isNotAskedInAHotLoop() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let source = RandomFeedSource(retryDelay: 0.1) { _, _, _ in
            calls.withLock { $0 += 1 }
            throw PlaybackFailure.unknown("database")
        }
        source.onChange = { [unowned source] in
            _ = source.descriptor(after: nil, context: FeedContext())
        }
        let began = ContinuousClock.now
        _ = source.descriptor(after: nil, context: FeedContext())
        try await Task.sleep(for: .milliseconds(550))
        // Other tests can hold up the main thread for longer than that, between any two steps
        await eventually("asks again") { calls.withLock { $0 } >= 2 }
        let count = calls.withLock { $0 }
        #expect(count <= Int(began.duration(to: .now) / .milliseconds(100)) + 2)
        source.onChange = nil
    }

    @Test
    func reset_forgetsPicksOfTheOldPreset() async throws {
        let counter = Counter([])
        let source = RandomFeedSource(stockSize: 4, retryDelay: 0.05) { count, _, _ in await counter.take(count) }
        var changes = 0
        source.onChange = { changes += 1 }
        _ = source.descriptor(after: nil, context: FeedContext())
        await eventually("stocked") { changes == 1 }
        source.reset()
        #expect(source.descriptor(after: nil, context: FeedContext()) == nil)
        await eventually("stocked again") { changes == 2 }
        #expect(source.descriptor(after: nil, context: FeedContext())?.identifier.identifier == "v4")
    }

    @Test
    func smallPreset_neverShowsTheSameVideoTwiceInARow() async throws {
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in
            await identifiers((0..<count).map { ["a", "b", "c"][$0 % 3] })
        }
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 4.4)))
        queue.start()
        await eventually("started") { queue.current != nil }
        for _ in 0..<12 {
            await eventually("has a next one") { queue.canAdvance }
            let left = queue.current?.identifier
            #expect(queue.advance()?.identifier != left)
            try await Task.sleep(for: .milliseconds(30))
        }
        queue.endSession()
    }

    /// The feed is planned as a, b, c, a, b, c. When the first "a" loads late, ready videos going first used to put
    /// both "a" next to each other.
    @Test
    func smallPreset_whoseFirstVideoLoadsLate_staysMixed() async throws {
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in
            await identifiers((0..<count).map { ["a", "b", "c"][$0 % 3] })
        }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let queue = PlaybackQueue(source: source, configuration: .quick, connectivity: AsyncStream { $0.yield(NetworkConditions()) }) {
            // The two that take part in the race at the start. Lookups run side by side, in any order.
            let isFirst = await library.lookupCount("a") < 2
            let video = try await library.resolve($0)
            if isFirst, $0.identifier.identifier == "a" { try await Task.sleep(for: .milliseconds(400)) }
            return video
        }
        queue.start()
        await eventually("started without the late one") { queue.current != nil }
        #expect(queue.current?.identifier != "a")
        await eventually("all loaded") { queue.readyAhead(3) && !queue.ahead.contains { $0.isSlow } }
        try await Task.sleep(for: .milliseconds(600))
        let order = queue.allSlots.prefix(5).map(\.identifier)
        #expect(zip(order, order.dropFirst()).allSatisfy { $0 != $1 }, "\(order)")
        queue.endSession()
    }

    @Test
    func realDatabase_givesDistinctVideos_quickly() async throws {
        let service = ArchiveService()
        let start = Date()
        let picks = try await service.pickHomeIdentifiers(count: 100, recent: [], failed: [])
        let seconds = Date().timeIntervalSince(start)
        #expect(!picks.isEmpty && seconds < 2, "\(seconds) s")
        let again = try await service.pickHomeIdentifiers(count: 5, recent: picks.map(\.identifier), failed: [])
        if Set(picks.map(\.identifier)).count == 100 {
            #expect(Set(again.map(\.identifier)).isDisjoint(with: picks.map(\.identifier)))
        }
    }
}
}
