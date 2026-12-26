//
//  SlimmingTests.swift
//  LostArchiveTVTests
//
//  What videos hold is limited, also while somebody watches, and also while the queue is paused.
//

import AVFoundation
import Foundation
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct SlimmingTests {
    /// Fast enough to hold a lot after a few seconds, and slow enough that a small copy is small.
    fileprivate static let pace = "paced-400000"

    fileprivate func library(_ server: TestVideoServer, _ behaviour: String = pace, start: Double = 0) async throws -> Library {
        var entries: [String: Library.Entry] = [:]
        for index in 0..<40 { entries["p\(index)"] = .plays([try server.url(behaviour, "p\(index).mp4")]) }
        return Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries, startPosition: start)
    }

    fileprivate func list(_ count: Int = 40) -> ListFeedSource { ListFeedSource(items: { identifiers((0..<count).map { "p\($0)" }) }) }

    fileprivate var watching: PlaybackQueue.Configuration {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        configuration.fullBytes = 1_000_000
        configuration.slimsAfter = 0.3
        configuration.settledAfter = 0.5
        return configuration
    }

    fileprivate func cellular() -> AsyncStream<NetworkConditions> { AsyncStream { $0.yield(NetworkConditions(isExpensive: true)) } }

    // MARK: - Small copies

    /// Half a minute of watching left 30 MB behind, and the stock that flicks live on had no room.
    @Test
    func watchedVideo_becomesSmall_whileItStaysReady_andGoesOnWhereItWas() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server), watching)
        queue.start()
        await eventually("watched", within: 20) { (queue.current?.heldBytes ?? 0) > 1_500_000 && (queue.current?.lastReading?.time ?? 0) > 2 && queue.next?.isSwipeReady == true }
        let watched = try #require(queue.current)
        queue.advance()
        let asset = watched.video?.asset, place = try #require(watched.lastReading?.time)
        var isAlwaysReady = true
        await eventually("small", within: 20) {
            isAlwaysReady = isAlwaysReady && watched.isSwipeReady
            return watched.video?.asset !== asset
        }
        #expect(isAlwaysReady && watched.isPrimed && watched.heldBytes < 1_000_000, "\(watched.heldBytes)")
        let time = try #require(watched.primedTime)
        #expect(abs(time - place) < 0.3, "\(time) instead of \(place)")
        #expect(watched.picture != nil, "there is nothing else to see until it has a player")
        await always("it rests until somebody comes near", for: 1) { watched.player == nil }
        queue.setInteracting(true)
        await eventually("ready before the finger is gone", within: 0.4) { watched.isReady }
        #expect(queue.goBack() === watched && queue.isPlayingCurrent)
        #expect(abs((watched.lastReading?.time ?? 0) - time) < 0.3)
        queue.setInteracting(false)
        queue.endSession()
    }

    /// One that was swiped to in the meantime plays on from what it has.
    @Test
    func smallCopy_isForgotten_whenTheUserIsFaster() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server), watching)
        queue.start()
        await eventually("watched", within: 20) { (queue.current?.heldBytes ?? 0) > 1_500_000 && queue.next?.isSwipeReady == true }
        let watched = try #require(queue.current), asset = watched.video?.asset
        queue.advance()
        await eventually("begun", within: 10) { queue.slimming?.slot === watched }
        queue.goBack()
        await eventually("given up", within: 1) { queue.slimming == nil }
        await always("plays on", for: 1) { queue.current === watched && watched.video?.asset === asset && queue.isPlayingCurrent }
        #expect(watched.attempts == 0)
        queue.endSession()
    }

    /// The video on screen in Home held all it had downloaded, for as long as a list played.
    @Test
    func feedBehindAnotherOne_holdsLittle_andIsBackAtOnce() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server), watching)
        queue.start()
        await eventually("watched", within: 20) { (queue.current?.heldBytes ?? 0) > 1_500_000 && (queue.current?.lastReading?.time ?? 0) > 2 }
        let current = try #require(queue.current)
        queue.setPaused(true, reason: .hidden)
        queue.rest()
        await eventually("small", within: 20) { queue.livePlayers == 0 && current.isPrimed && current.heldBytes < 1_000_000 }
        let place = try #require(current.primedTime)
        #expect(place > 2)
        queue.prepareReturn()
        await eventually("ready while hidden", within: 1) { current.isReady }
        #expect(!queue.isPlayingCurrent)
        queue.setPaused(false, reason: .hidden)
        #expect(queue.current === current && queue.isPlayingCurrent && abs((current.resumeTime ?? 0) - place) < 0.05)
        queue.endSession()
    }

    /// Loaded again it takes little, so there is room for it much earlier.
    @Test
    func droppedVideo_isExpectedToTakeWhatItsFirstSecondsTook() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = watching
        configuration.fullBytes = 100_000_000
        let queue = makeQueue(list(), try await library(server), configuration)
        queue.start()
        await eventually("primed", within: 20) { queue.ahead.count > 5 && queue.ahead[4].isPrimed && queue.ahead[4].player == nil && queue.readyAhead(1) }
        let slot = queue.ahead[4], size = slot.heldBytes
        for _ in 0..<5 { queue.advance() }
        await eventually("grown", within: 20) { slot.heldBytes > size * 2 }
        #expect(queue.current === slot && slot.knownBytes == size)
        for _ in 0..<3 { queue.advance() }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await eventually("dropped") { !slot.holdsData }
        #expect(slot.knownBytes == size)
        queue.endSession()
    }

    // MARK: - While the queue is paused

    /// The trim screen needs memory for a player and an export of its own.
    @Test(arguments: [PlaybackQueue.PauseReason.trim, .hidden])
    func memoryWarning_countsWhilePausedToo(reason: PlaybackQueue.PauseReason) async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("started") { queue.current != nil && queue.readyAhead(1) }
        queue.advance()
        await eventually("stocked") { queue.readyAhead(3) && queue.readyBehind(1) && queue.ahead.prefix(10).allSatisfy(\.isSwipeReady) }
        let current = try #require(queue.current), player = current.player
        queue.setPaused(true, reason: reason)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(queue.livePlayers == 1 && current.player === player && player != nil)
        #expect((queue.behind + queue.ahead).filter(\.holdsData).count <= 2)
        queue.setPaused(false, reason: reason)
        #expect(queue.isPlayingCurrent)
        await eventually("both neighbours are back") { queue.readyAhead(1) && queue.readyBehind(1) }
        queue.endSession()
    }

    /// The same without a warning: the system may give none.
    @Test
    func tooMuchMemory_isNoticedWhilePaused() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.footprintLimit = MemoryGauge.footprintMB + 150
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration)
        queue.start()
        await eventually("stocked") { queue.readyAhead(3) }
        #expect(queue.memory == .normal)
        queue.setPaused(true, reason: .trim)
        var ballast = [UInt8](repeating: 1, count: 250_000_000)
        for index in stride(from: 0, to: ballast.count, by: 4096) { ballast[index] = UInt8(index % 251) }
        await eventually("noticed", within: 3) { queue.memory == .tight && queue.livePlayers == 1 }
        #expect(ballast[4096] == UInt8(4096 % 251))
        queue.endSession()
    }

    /// Four neighbours could take 100 MB of a data plan while another tab was open.
    @Test
    func cellular_hiddenFeedStopsDownloading_alsoWhatWasStillLoading() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = watching
        configuration.dwellAfter = 60
        let queue = makeQueue(list(), try await library(server), configuration, connectivity: cellular())
        await eventually("network known") { queue.network.isExpensive }
        queue.start()
        await eventually("ready", within: 20) { queue.isPlayingCurrent && queue.next?.isReady == true }
        queue.advance()
        await eventually("some still load") { queue.next?.state == .buffering }
        queue.setPaused(true, reason: .hidden)
        await eventually("no neighbour has a player", within: 10) { (queue.behind + queue.ahead).allSatisfy { $0.player == nil } }
        #expect(queue.next?.isPrimed == true && queue.previous?.isPrimed == true)
        queue.setPaused(false, reason: .hidden)
        await eventually("ready again", within: 1) { queue.next?.isReady == true && queue.previous?.isReady == true }
        queue.endSession()
    }

    // MARK: - Resting neighbours

    /// Only a ready video takes the place of one that cannot be played, and one that rests is not ready.
    @Test
    func cellular_homeGoesOnFromAnUnplayableVideo() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.dwellAfter = 0.2
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration, connectivity: cellular())
        await eventually("network known") { queue.network.isExpensive }
        queue.start()
        await eventually("all rest") { queue.isPlayingCurrent && queue.livePlayers == 1 && queue.ahead.prefix(3).allSatisfy(\.isPrimed) }
        let broken = try #require(queue.current)
        queue.playbackFailed(broken, .noPicture)
        #expect(broken.isUnavailable)
        await eventually("goes on by itself", within: 2) { queue.current !== broken && queue.isPlayingCurrent }
        queue.endSession()
    }

    /// The player of a primed video had nobody to give its second picture to.
    @Test
    func primedVideoThatWasWatched_showsWhereTheUserLeftIt() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = watching
        configuration.dwellAfter = 0.3
        let queue = makeQueue(list(), try await library(server), configuration, connectivity: cellular())
        await eventually("network known") { queue.network.isExpensive }
        queue.start()
        await eventually("next rests", within: 10) { queue.isPlayingCurrent && queue.next?.isPrimed == true && queue.next?.player == nil && queue.next?.picture != nil }
        let slot = try #require(queue.next), first = slot.picture
        queue.advance()
        await eventually("watched", within: 10) { (slot.lastReading?.time ?? 0) > 1 && queue.next?.isSwipeReady == true }
        queue.advance()
        #expect(slot.picture == nil)
        await eventually("rests again", within: 10) { slot.isPrimed && slot.player == nil }
        await eventually("pictured", within: 1) { slot.picture != nil }
        #expect(slot.picture != first)
        queue.endSession()
    }

    /// A video that passes in half a second needs no player, and the stock needs its connection and its memory.
    @Test
    func flicking_onlyTheNextVideoGetsAPlayer() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "ok"))
        queue.start()
        await eventually("stocked", within: 20) { queue.readyAhead(3) && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        for step in 0..<8 {
            queue.advance()
            #expect(queue.current?.isSwipeReady == true)
            try await Task.sleep(for: .milliseconds(500))
            // The first three had their players before
            guard step > 3 else { continue }
            #expect(queue.next?.isReady == true && queue.previous?.isReady == true)
            #expect(queue.ahead[1...2].allSatisfy { $0.player == nil && $0.isPrimed }, "step \(step)")
        }
        await eventually("the usual ones are back", within: 4) { queue.readyAhead(3) && queue.readyBehind(2) }
        queue.endSession()
    }

    /// Every place for a player counts then. The videos that were just left have all they need.
    /// - Parameter seemsStalled: a check comes just when each video begins to play, and takes that for a stall. Until the next one,
    /// the other loads have to wait. They must not wait any longer.
    @Test(arguments: [false, true])
    func flickingWithSlowServers_loadsGetThePlacesOfVideosThatHavePassed(seemsStalled: Bool) async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var configuration = watching
        configuration.fullBytes = 100_000_000
        configuration.makesRoomAfter = 0.3
        configuration.settledAfter = 60
        var entries: [String: Library.Entry] = [:]
        for index in 7..<40 { entries["p\(index)"] = .plays([try server.url("paced-20000", "p\(index).mp4")]) }
        let queue = makeQueue(list(), Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries), configuration)
        queue.start()
        await eventually("all places are taken") { queue.readyAhead(3) && queue.livePlayers == configuration.mostPlayers }
        for _ in 0..<3 {
            queue.advance()
            // Until everything else that follows a swipe is over
            for _ in 0..<30 {
                if seemsStalled { queue.current?.stalledSince = ProcessInfo.processInfo.systemUptime }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        await eventually("given up", within: 1.5) { queue.behind.dropLast().allSatisfy { $0.player == nil && $0.isPrimed } && queue.livePlayers == configuration.mostPlayers }
        #expect(queue.next?.isReady == true && queue.previous?.isReady == true)
        queue.endSession()
    }

    /// The memory does not reach for all, and the ones in the direction of travel run out sooner.
    @Test
    func stock_isLargerWhereTheUserIsGoing_andFollowsATurn() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let size = Int64(try Data(contentsOf: clip).count)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.mostBytes = size * 15
        let queue = makeQueue(list(), try await library(server, "ok"), configuration)
        queue.typicalBytes = size
        queue.start()
        func ahead() -> Int { queue.ahead.prefix { $0.isSwipeReady }.count }
        func behind() -> Int { queue.behind.reversed().prefix { $0.isSwipeReady }.count }
        for _ in 0..<20 {
            await eventually("stocked") { queue.readyAhead(1) }
            queue.advance()
        }
        // The last ones to come in push out those behind, a moment after they have loaded
        await eventually("more ahead", within: 20) { ahead() >= 8 && behind() < ahead() }
        #expect(behind() >= 4, "\(behind()) behind, \(ahead()) ahead")
        await always("it stays so", for: 1) { behind() >= 4 && behind() < ahead() }
        for _ in 0..<4 { queue.goBack() }
        await eventually("more behind", within: 20) { behind() >= 7 && ahead() >= 4 && ahead() < behind() }
        queue.endSession()
    }

    // MARK: - Short lists

    /// The same video is in a short list twice. Each place goes on where the user was there.
    @Test
    func droppedVideo_goesOnWhereItWas_alsoWhenAnotherPlaceLoadsFirst() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        var configuration = watching
        configuration.memoryQuiet = 0.5
        configuration.settledAfter = 60
        let queue = makeQueue(list(6), try await library(server, "slow-0.2"), configuration)
        queue.start()
        await eventually("watched", within: 20) { (queue.current?.lastReading?.time ?? 0) > 2.5 && queue.readyAhead(1) }
        let watched = try #require(queue.current)
        for _ in 0..<3 {
            queue.advance()
            await eventually("ready") { queue.readyAhead(1) }
        }
        let place = try #require(watched.resumeTime ?? watched.lastReading?.time)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await eventually("dropped") { !queue.allSlots.contains { $0.identifier == "p0" && $0.holdsData } }
        await eventually("loaded again") { watched.isSwipeReady && queue.ahead.prefix(5).allSatisfy(\.isSwipeReady) }
        #expect(abs((watched.primedTime ?? watched.startTime) - place) < 1.1, "\(watched.primedTime ?? -1) instead of \(place)")
        for _ in 0..<3 { queue.goBack() }
        #expect(queue.current === watched)
        await eventually("plays") { queue.isPlayingCurrent && watched.isReady }
        let time = watched.lastReading?.time ?? 0
        #expect(time > place - 1.1 && time < place + 3, "\(time) instead of \(place)")
        queue.endSession()
    }

    // MARK: - Servers in trouble

    /// After an error of the server the player waits without asking again, and reports nothing.
    @Test
    func videoOnScreen_asksAgain_afterTheServerWasDown() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = watching
        // The queue would start over with a new player. That has to stay the second choice.
        configuration.stallDeadline = 60
        let queue = makeQueue(list(), try await library(server, "flaky-70000"), configuration)
        queue.start()
        await eventually("plays", within: 20) { queue.isPlayingCurrent && (queue.current?.lastReading?.time ?? 0) > 1 }
        let slot = try #require(queue.current), player = slot.player
        server.isCutOff = true
        await eventually("stands still", within: 40) { slot.stalledSince != nil }
        try await Task.sleep(for: .seconds(8))
        server.isCutOff = false
        await eventually("goes on", within: 5) { slot.stalledSince == nil && player?.timeControlStatus == .playing }
        #expect(slot.player === player && slot.attempts == 0)
        queue.endSession()
    }
}
}

extension WaitingSuites {
@MainActor
struct SlimmingWaitTests {
    private let base = QueueSuites.SlimmingTests()

    @Test
    func cellular_makesNoCopies() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let queue = makeQueue(base.list(), try await base.library(server), base.watching, connectivity: base.cellular())
        await eventually("network known") { queue.network.isExpensive }
        queue.start()
        await eventually("watched", within: 20) { (queue.current?.heldBytes ?? 0) > 1_500_000 && queue.next?.isSwipeReady == true }
        queue.advance()
        await always("no copy", for: 3) { queue.slimming == nil }
        queue.endSession()
    }
}
}
