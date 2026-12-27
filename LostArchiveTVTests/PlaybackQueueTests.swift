//
//  PlaybackQueueTests.swift
//  LostArchiveTVTests
//
//  Moving through a feed in both directions, with real players and real files.
//

import AVFoundation
import Combine
import Foundation
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct PlaybackQueueMovementTests {
    @Test
    func home_startsAndKeepsThreeAheadReady() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        #expect(queue.current == nil && !queue.canGoBack)
        await eventually("starts by itself") { queue.isPlayingCurrent }
        await eventually("three ready ahead") { queue.readyAhead(3) }
        #expect(queue.current?.player?.isMuted == false)
        #expect(queue.ahead.allSatisfy { $0.player?.isMuted != false && $0.player?.rate ?? 0 == 0 })
        #expect(queue.ahead.count >= 6, "enough planned for quick flicks")
        queue.endSession()
    }

    /// A player prepares its first picture only while it is in a view.
    @Test
    func firstVideos_havePagesBeforeTheFeedStarts_andKeepThem() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        var before: PlaybackQueue.Deck?
        let watch = queue.$deck.sink { if queue.current == nil, !$0.pages.isEmpty { before = $0 } }
        queue.start()
        await eventually("started") { queue.current != nil }
        watch.cancel()
        let first = try #require(before)
        #expect(first.pages.count == 5, "all that take part in the race")
        #expect(first.pages.contains { $0.slot === queue.current }, "whichever is ready first")
        #expect(queue.deck.pages.first?.slot === queue.current)
        queue.endSession()
        #expect(queue.deck.pages.isEmpty)
    }

    /// The lock screen shows the title of the item, whichever way its video is played.
    @Test
    func everyVideo_tellsTheSystemItsTitle() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("started") { queue.current?.player != nil && queue.next?.player != nil }
        for slot in [queue.current, queue.next] {
            let item = try #require(slot?.player?.currentItem), title = try #require(slot?.video?.title)
            let names = AVMetadataItem.metadataItems(from: item.externalMetadata, filteredByIdentifier: .commonIdentifierTitle)
            #expect(try await names.first?.load(.stringValue) == title)
        }
        queue.endSession()
    }

    @Test
    func tenSwipes_refillEachTime_withoutRepeats() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("started") { queue.current != nil }
        var seen = [try #require(queue.current).identifier]
        for _ in 0..<10 {
            await eventually("three ready ahead") { queue.readyAhead(3) }
            let expected = queue.next
            let landed = queue.advance()
            #expect(landed != nil && landed === expected && queue.current === landed)
            #expect(queue.isPlayingCurrent, "plays at once")
            seen.append(try #require(landed).identifier)
            #expect(queue.keptPlayers <= 7)
        }
        #expect(Set(seen).count == 11)
        await eventually("two ready behind") { queue.readyBehind(2) }
        queue.endSession()
    }

    @Test
    func quickFlicks_moveOneVideoEach_inBothDirections() async throws {
        // Nothing ever loads, which is the hardest case: every landing is on a video that is not ready
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              Dictionary(uniqueKeysWithValues: (1..<200).map { ("v\($0)", .never) }))
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("started") { queue.current != nil }
        var visited = [try #require(queue.current)]
        for _ in 0..<5 { visited.append(try #require(queue.advance())) }
        #expect(Set(visited.map(\.identifier)).count == 6)
        for slot in visited.dropLast().reversed() { #expect(queue.goBack() === slot) }
        #expect(!queue.canGoBack && queue.goBack() == nil && queue.current === visited[0])
        for slot in visited.dropFirst() { #expect(queue.advance() === slot) }
        queue.endSession()
    }

    @Test
    func longRunOfFlicks_isNeverRefused() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("started") { queue.current != nil }
        var durations: [Double] = []
        func timed(_ move: () -> QueueSlot?) -> QueueSlot? {
            let start = ProcessInfo.processInfo.systemUptime
            defer { durations.append(ProcessInfo.processInfo.systemUptime - start) }
            return move()
        }
        for _ in 0..<40 {
            #expect(timed(queue.advance) != nil)
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0..<40 {
            #expect(timed(queue.goBack) != nil)
            try await Task.sleep(for: .milliseconds(20))
        }
        // On a busy Mac the whole process can stand still for a moment, so one or two outliers mean nothing
        let slow = durations.filter { $0 > 0.016 }
        #expect(slow.count <= 2, "a swipe must not hold up the animation: \(slow)")
        #expect(!queue.canGoBack)
        await eventually("settles and plays") { queue.isPlayingCurrent && queue.readyAhead(2) }
        #expect(queue.keptPlayers <= 7)
        queue.endSession()
    }

    @Test
    func goingBack_returnsTheSamePlayerAtTheSamePlace_andSoDoesGoingForwardAgain() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("playing with a neighbour") { queue.isPlayingCurrent && queue.next?.isReady == true }
        let first = try #require(queue.current), player = try #require(first.player)
        await eventually("moved on a little") { player.currentTime().seconds > 0.5 }

        let second = try #require(queue.advance())
        #expect(player.rate == 0 && player.isMuted, "the old video is silent at once")
        let left = player.currentTime().seconds
        let secondPlayer = try #require(second.player)
        await eventually("second plays") { secondPlayer.currentTime().seconds > 0.5 }

        #expect(queue.goBack() === first && first.player === player)
        #expect(abs(player.currentTime().seconds - left) < 0.3)
        #expect(player.rate > 0 && !player.isMuted && secondPlayer.rate == 0 && secondPlayer.isMuted)
        let secondLeft = secondPlayer.currentTime().seconds
        #expect(queue.advance() === second && second.player === secondPlayer)
        #expect(abs(secondPlayer.currentTime().seconds - secondLeft) < 0.3)
        queue.endSession()
    }

    @Test
    func threeQuickBacks_afterALongRun_landOnReadyVideos() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("started") { queue.current != nil }
        for _ in 0..<10 {
            await eventually("next ready") { queue.next?.isReady == true }
            queue.advance()
        }
        for _ in 0..<3 {
            #expect(queue.previous?.isReady == true)
            queue.goBack()
            #expect(queue.isPlayingCurrent)
        }
        await eventually("older ones load on the way back") { queue.readyBehind(3) }
        await eventually("the videos ahead stay ready") { queue.readyAhead(2) }
        #expect(queue.keptPlayers <= 7)
        queue.endSession()
    }

    @Test
    func parkedVideo_resumesWhereTheUserLeftIt() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("playing") { queue.isPlayingCurrent }
        let first = try #require(queue.current)
        _ = await first.player?.seek(to: CMTime(seconds: 12, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        for _ in 0..<8 { queue.advance() }
        await eventually("released") { first.player == nil }
        for _ in 0..<8 { queue.goBack() }
        #expect(queue.current === first)
        await eventually("plays again") { queue.isPlayingCurrent }
        let position = try #require(first.player).currentTime().seconds
        #expect(position > 10.9 && position < 14, "resumed at \(position)")
        queue.endSession()
    }

    @Test
    func finishedVideo_startsOverOnReturn() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 4.4)))
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        let player = try #require(queue.current?.player)
        await eventually("plays to the end") { player.currentTime().seconds > 4.2 }
        queue.advance()
        queue.goBack()
        await eventually("from the top") { player.rate > 0 && player.currentTime().seconds < 2 }
        queue.endSession()
    }

    @Test
    func startPosition_isReachedBeforeTheSwipe() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), startPosition: 15)
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("ready ahead") { queue.readyAhead(3) }
        for slot in queue.ahead.prefix(3) {
            let position = try #require(slot.player).currentTime().seconds
            #expect(position >= 13.9 && position <= 16.1)
        }
        queue.endSession()
    }

    @Test
    func startPastTheRealEnd_playsFromTheTop() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 4.4), startPosition: 900)
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("plays") { queue.isPlayingCurrent && queue.readyAhead(3) }
        #expect((queue.ahead[0].player?.currentTime().seconds ?? 9) < 0.1)
        queue.endSession()
    }

    @Test
    func shortClips_areReadyAndNeverBlock() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 4.4)))
        queue.start()
        await eventually("started") { queue.current != nil }
        for _ in 0..<10 {
            await eventually("ready") { queue.next?.isReady == true }
            #expect(queue.advance()?.isReady == true)
        }
        queue.endSession()
    }

    @Test
    func pausedVideo_staysPaused_untilTheNextSwipe() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        await playsSteadily(queue)
        queue.setPlaying(false)
        await always("paused", for: 0.5) { !queue.isPlayingCurrent }
        queue.advance()
        #expect(queue.isPlayingCurrent)
        queue.endSession()
    }

    /// iOS 26 can start the player once more, for a moment, when it is paused right after it started, and says so.
    /// That notice comes after the pause, and must not count as the user pressing play.
    @Test
    func pause_rightAfterTheStart_isNotUndoneByTheLatePlayingNotice() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        await playsSteadily(queue)
        for _ in 0..<5 {
            queue.setPlaying(false)
            try await Task.sleep(for: .milliseconds(300))
            queue.setPlaying(true)
            queue.setPlaying(false)
            try await Task.sleep(for: .milliseconds(400))
            #expect(!queue.wantsPlayback && !queue.isPlayingCurrent)
        }
        // A play with the player's own controls lasts, so it does count
        queue.current?.player?.play()
        await eventually("taken as the user's wish") { queue.wantsPlayback }
        queue.endSession()
    }

    /// The player's own controls pause without telling the queue, and loading goes on to report.
    @Test
    func pauseWithThePlayersControls_whileStillLoading_isNotUndone() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        // Too little to be ready: the server sends the start of the file and then nothing
        let start = try Data(contentsOf: clip).count / 24
        // Only the first video can win the start, so that the one from the server is landed on while it loads
        let library = Library(good: try server.url("stop-\(start)"),
                              ["v0": .plays([clip]), "v1": .never, "v2": .never, "v3": .never, "v4": .never])
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 30
        configuration.stallDeadline = 30
        let queue = makeQueue(countingSource(), library, configuration)
        queue.start()
        await eventually("first video") { queue.isPlayingCurrent }
        for _ in 0..<5 { queue.advance() }
        await eventually("started, still loading") {
            queue.current?.state == .buffering && queue.isPlayingCurrent && (queue.current?.totalLoaded ?? 0) > 0
        }
        let player = try #require(queue.current?.player)
        player.pause()
        await always("paused", for: 1) { player.rate == 0 }
        queue.endSession()
    }

    @Test
    func handover_reportsEveryPlayerOfTheCurrentVideoOnce() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        var handed: [ObjectIdentifier] = []
        queue.onCurrentPlayer = { slot, player in
            #expect(slot.player === player)
            handed.append(ObjectIdentifier(player))
        }
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        queue.advance()
        #expect(handed.count == 2 && Set(handed).count == 2 && handed.last == queue.current?.player.map(ObjectIdentifier.init))
        queue.endSession()
    }

    @Test
    func endSession_releasesEverything_andTheFeedCanStartAgain() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.readyAhead(2) }
        let slots = queue.allSlots
        let player = try #require(queue.current?.player)
        queue.endSession()
        #expect(queue.current == nil && queue.next == nil && !queue.canAdvance && queue.advance() == nil)
        #expect(slots.allSatisfy { $0.player == nil } && player.currentItem == nil)
        await always("nothing comes back", for: 0.5) { queue.current == nil && queue.livePlayers == 0 }
        queue.start()
        await eventually("starts again") { queue.isPlayingCurrent }
        queue.endSession()
    }

    @Test
    func queue_isFreedWhenItsOwnerIsGone() async throws {
        var queue: PlaybackQueue? = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        weak let weakQueue = queue
        queue?.start()
        await eventually("ready") { queue?.readyAhead(1) == true }
        weak let player = queue?.current?.player
        queue = nil
        await eventually("no leaks") { weakQueue == nil && player == nil }
    }
}
}

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct PlaybackQueueControlTests {
    @Test
    func slowNetworks_keepFewerVideosLoaded() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        for (conditions, expected) in [(NetworkConditions(isExpensive: true), 8), (NetworkConditions(isConstrained: true), 1)] {
            let queue = makeQueue(countingSource(), Library(good: good), configuration, connectivity: AsyncStream { $0.yield(conditions) })
            queue.networkDidChange(conditions)
            queue.start()
            await eventually("ready") { queue.current != nil && queue.ahead.prefix(expected).allSatisfy(\.isSwipeReady) }
            await eventually("nothing downloads but the one on screen", within: 4) { queue.livePlayers == 1 }
            await always("no more than allowed", for: 0.5) {
                queue.livePlayers == 1 && queue.ahead.filter(\.isSwipeReady).count == expected && queue.ahead.filter(\.holdsData).count == expected
            }
            #expect(queue.canAdvance)
            queue.endSession()
        }
    }

    /// On a fast connection a player takes much more than the first seconds of a video, and on cellular somebody pays for it.
    @Test
    func cellular_primesFewer_onceMuchIsWaiting() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.meteredBytes = 1
        let conditions = NetworkConditions(isExpensive: true)
        let good = try await QueueTestClips.shared.clip(seconds: 30), server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for index in 0..<20 { entries["v\(index)"] = .plays([try server.url("v\(index)")]) }
        let queue = makeQueue(ListFeedSource(items: { identifiers((0..<20).map { "v\($0)" }) }), Library(good: good, entries), configuration,
                              connectivity: AsyncStream { $0.yield(conditions) })
        defer { queue.endSession() }
        queue.networkDidChange(conditions)
        queue.start()
        await eventually("ready") { queue.current != nil && queue.ahead.prefix(4).allSatisfy(\.isSwipeReady) }
        // As many as may load at a time can have begun before anything was there
        await always("no more", for: 1.5) { queue.ahead.filter(\.isSwipeReady).count < 8 }
    }

    /// The clock could tick between a video being ready and being shown. Then the first one gave its player up, as neighbours
    /// do on cellular, and the loading screen stayed.
    @Test
    func firstVideo_isShown_evenWhenTheNeighboursAreToldToRestJustBefore() async throws {
        // Arrange
        var configuration = PlaybackQueue.Configuration.quick
        configuration.dwellAfter = 0
        let conditions = NetworkConditions(isConstrained: true)
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration,
                              connectivity: AsyncStream { $0.yield(conditions) })
        defer { queue.endSession() }
        queue.networkDidChange(conditions)
        queue.start()
        await eventually("planned") { !queue.ahead.isEmpty }
        var early = 0
        // Runs after the change and before the update that shows the video
        let observers = queue.ahead.map { slot in
            slot.$state.filter { $0 == .ready }.sink { _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if queue.current == nil { early += 1 }
                        queue.restNeighbours()
                    }
                }
            }
        }

        // Act and assert
        await eventually("on screen", within: 5) { queue.isPlayingCurrent }
        #expect(early > 0, "it was told so before anything was shown")
        observers.forEach { $0.cancel() }
    }

    /// Data costs money on some networks, so fewer videos load in advance there.
    @Test(arguments: [(NetworkConditions(), 12), (NetworkConditions(isExpensive: true), 8), (NetworkConditions(isConstrained: true), 1)])
    func nextVideos_loadInAdvance_asFarAsTheNetworkAllows(conditions: NetworkConditions, opened: Int) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for index in 0..<20 { entries["v\(index)"] = .plays([try server.url("v\(index)")]) }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries)
        let queue = makeQueue(ListFeedSource(items: { identifiers((0..<20).map { "v\($0)" }) }), library,
                              connectivity: AsyncStream { $0.yield(conditions) })
        await eventually("network known") { queue.network == conditions }
        queue.start()
        await eventually("opened") { (0...opened).allSatisfy { server.requestCount("v\($0)") > 0 } }
        await eventually("ready") { queue.ahead.prefix(opened).allSatisfy(\.isSwipeReady) }
        if conditions.isGenerous { await eventually("neighbours ready") { queue.readyAhead(3) } }
        await always("no more than that", for: 0.5) { server.requestCount("v\(opened + 1)") == 0 }
        let requests = (0...opened).map { server.requestCount("v\($0)") }
        for _ in 0..<5 { queue.update() }
        try await Task.sleep(for: .milliseconds(300))
        #expect((0...opened).map { server.requestCount("v\($0)") } == requests, "opened once")
        #expect(queue.ahead.dropFirst(conditions.lookahead(maximum: 3)).allSatisfy { $0.player == nil })
        #expect(queue.ahead.filter(\.isSwipeReady).count == opened)
        queue.endSession()
    }

    @Test
    func pause_stopsLoadingAndPlayback_inEitherOrderOfEvents() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(3) }

        // Trim closed before its late pause arrived, then closed properly: must end up running (#153)
        queue.setPaused(false, reason: .trim)
        queue.setPaused(true, reason: .trim)
        queue.setPaused(true, reason: .background)
        #expect(!queue.isPlayingCurrent)
        queue.advance()
        #expect(!queue.isPlayingCurrent, "a video that is paused by the app does not start on landing")
        let players = queue.livePlayers
        await always("nothing loads", for: 0.5) { queue.livePlayers <= players && !queue.isPlayingCurrent }
        queue.setPaused(false, reason: .trim)
        #expect(!queue.isPlayingCurrent, "one reason is left")
        queue.setPaused(false, reason: .background)
        #expect(queue.isPlayingCurrent)
        await eventually("filled again") { queue.readyAhead(3) }
        queue.endSession()
    }

    @Test
    func longPause_isNotHeldAgainstVideosThatWereLoading() async throws {
        let server = try await TestVideoServer.start(serving: QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let library = Library(good: try server.url("slow-0.4"))
        var configuration = PlaybackQueue.Configuration.quick
        configuration.stallDeadline = 1.5
        configuration.slowAfter = 5
        let queue = makeQueue(countingSource(), library, configuration)
        queue.start()
        await eventually("loading") { queue.ahead.contains { $0.state == .buffering } }
        queue.setPaused(true, reason: .background)
        try await Task.sleep(for: .seconds(2))
        queue.setPaused(false, reason: .background)
        await eventually("ready") { queue.current?.isReady == true && queue.readyAhead(2) }
        #expect(queue.allSlots.allSatisfy { $0.attempts == 0 })
        queue.endSession()
    }

    @Test
    func presetChange_keepsCurrentAndHistory_andReplacesTheRest() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.readyAhead(2) }
        queue.advance()
        let current = queue.current, previous = queue.previous
        let old = Set(queue.ahead.map(\.identifier))
        queue.reset(keepingCurrent: true)
        #expect(queue.current === current && queue.previous === previous && queue.isPlayingCurrent)
        // The old ones stay until there are new ones
        await eventually("all replaced") { !queue.ahead.isEmpty && old.isDisjoint(with: queue.ahead.map(\.identifier)) }
        await eventually("new videos ready") { queue.readyAhead(3) }
        #expect(old.isDisjoint(with: queue.ahead.map(\.identifier)))
        queue.endSession()
    }

    @Test
    func reset_dropsLateAnswers() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let gate = Gate()
        let queue = PlaybackQueue(source: countingSource(), configuration: .quick,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            await gate.pass()
            return try await Library(good: good).resolve(descriptor)
        }
        queue.start()
        await eventually("asked") { queue.ahead.contains { $0.state == .resolving } }
        let old = queue.ahead
        queue.reset(keepingCurrent: false)
        await gate.open()
        await eventually("starts") { queue.current != nil }
        #expect(old.allSatisfy { $0.video == nil && $0.player == nil })
        #expect(!old.contains { $0 === queue.current })
        queue.endSession()
    }

    @Test
    func evictedVideo_leavesBothSides_butNotTheScreen() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.readyAhead(3) }
        let gone = queue.ahead[1], current = try #require(queue.current)
        queue.evict(identifier: gone.identifier)
        #expect(!queue.ahead.contains { $0 === gone } && gone.player == nil)
        queue.evict(identifier: current.identifier)
        #expect(queue.current === current && queue.isPlayingCurrent)
        await eventually("filled again") { queue.readyAhead(3) }
        queue.endSession()
    }

    @Test
    func memoryWarning_releasesTheFarthest_andKeepsBothNeighbours() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("started") { queue.current != nil }
        for _ in 0..<4 {
            await eventually("ready") { queue.readyAhead(3) }
            queue.advance()
        }
        await eventually("full") { queue.readyAhead(3) && queue.readyBehind(3) }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await eventually("smaller") { queue.livePlayers == 5 }
        #expect(queue.readyAhead(2) && queue.readyBehind(2))
        queue.endSession()
    }

    /// The home feed starts once per launch, so nothing else would end the limits.
    @Test
    func memoryWarning_limitsTheQueueOnlyForAWhile() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.memoryQuiet = 1
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration)
        queue.start()
        await eventually("full") { queue.current != nil && queue.readyAhead(3) && queue.ahead.prefix(5).allSatisfy(\.holdsData) }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(queue.memory == .tight && queue.livePlayers == 3)
        await always("small", for: 0.7) { queue.livePlayers == 3 }
        await eventually("the players come back first", within: 1) { queue.memory == .recovering && queue.livePlayers == 4 }
        #expect(!queue.ahead[3].holdsData)
        await eventually("then everything") { queue.memory == .normal && queue.readyAhead(3) && queue.ahead.prefix(5).allSatisfy(\.holdsData) }
        queue.endSession()
    }

    @Test
    func emptyFeed_saysSo_andRecoversWhenVideosAppear() async throws {
        var items: [ArchiveIdentifier] = []
        let source = ListFeedSource(items: { items })
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        #expect(queue.health == .exhausted && !queue.canAdvance)
        items = identifiers(["a", "b"])
        source.itemsDidChange()
        await eventually("plays") { queue.current?.identifier == "a" && queue.isPlayingCurrent }
        #expect(queue.health == .ok)
        queue.endSession()
    }
}
}

actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func pass() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
