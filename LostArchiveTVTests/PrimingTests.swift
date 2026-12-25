//
//  PrimingTests.swift
//  LostArchiveTVTests
//
//  Videos further away than the players keep their first seconds without a player.
//

import AVFoundation
import Foundation
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct PrimingTests {
    /// Loads the start of a video and lets the player go.
    private func load(_ asset: AVURLAsset, at start: Double) async -> (seconds: Double, player: AVPlayer) {
        let began = ProcessInfo.processInfo.systemUptime
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        item.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 10, preferredTimescale: 600),
                  toleranceAfter: CMTime(seconds: 2, preferredTimescale: 600), completionHandler: nil)
        var isReady = false
        let observer = PlayerItemObserver(item: item, start: start) { event in
            if case .changed(let snapshot) = event, SlotReadiness.isReady(snapshot) { isReady = true }
        }
        await eventually("loaded") {
            observer.report()
            return isReady
        }
        observer.invalidate()
        return (ProcessInfo.processInfo.systemUptime - began, player)
    }

    /// The fact that priming is built on: the asset keeps what a released player has loaded.
    @Test
    func releasedPlayer_leavesItsDataWithTheAsset() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let asset = AVURLAsset(url: try server.url("slow-0.8"))
        let cold = await load(asset, at: 12)
        cold.player.replaceCurrentItem(with: nil)
        try await Task.sleep(for: .seconds(1))
        let requests = server.requestCount("slow-0.8")
        let warm = await load(asset, at: 12)
        #expect(cold.seconds > 0.8 && warm.seconds < 0.4)
        #expect(server.requestCount("slow-0.8") == requests)
        warm.player.replaceCurrentItem(with: nil)
    }

    // MARK: - In the queue

    /// Videos p0, p1 ... from a server with the given behaviour, each at its own address.
    private func library(_ server: TestVideoServer, _ behaviour: String, count: Int = 80, start: Double = 0,
                         _ others: [String: Library.Entry] = [:]) async throws -> Library {
        var entries: [String: Library.Entry] = [:]
        for index in 0..<count { entries["p\(index)"] = .plays([try server.url(behaviour, "p\(index).mp4")]) }
        return Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries.merging(others) { $1 }, startPosition: start)
    }

    private func list(_ count: Int = 80) -> ListFeedSource { ListFeedSource(items: { identifiers((0..<count).map { "p\($0)" }) }) }

    private var patient: PlaybackQueue.Configuration {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        return configuration
    }

    @Test
    func primesBeyondThePlayers() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.lookahead = 2
        configuration.keep = 2
        configuration.primeDepth = 5
        let queue = makeQueue(list(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration)
        queue.start()
        await eventually("stocked") { queue.readyAhead(2) && queue.ahead.prefix(5).allSatisfy(\.isSwipeReady) }
        await eventually("only the neighbours have players") { queue.livePlayers == 3 }
        #expect(queue.ahead[2...4].allSatisfy { $0.isPrimed && $0.player == nil && $0.holdsData })
        #expect(!queue.ahead[5].isPrimed && !queue.ahead[5].holdsData)
        queue.endSession()
    }

    /// The server needs 0.8 seconds for every answer, and then gives none at all.
    @Test
    func primedVideoIsReadyWithoutTheServer() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "slow-0.8", start: 12), patient)
        queue.start()
        await eventually("stocked") { queue.readyAhead(3) && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        server.isCutOff = true
        for _ in 0..<4 {
            let entering = queue.ahead[3]
            #expect(entering.isPrimed && entering.player == nil)
            let primedAt = try #require(entering.primedTime)
            queue.advance()
            await eventually("ready at once", within: 0.4) { entering.isReady }
            let place = try #require(entering.lastReading).time
            #expect(primedAt > 1.9 && primedAt < 14.1 && abs(place - primedAt) < 0.05, "\(place) instead of \(primedAt)")
        }
        queue.endSession()
    }

    /// A paused player goes on downloading. One that is gone must not.
    @Test
    func primedVideoStopsDownloading() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let size = try Data(contentsOf: clip).count
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "paced-400000"), patient)
        queue.start()
        await eventually("primed", within: 30) { queue.ahead.count > 5 && queue.ahead[4].isPrimed && queue.ahead[4].player == nil }
        let path = "/paced-400000/\(queue.ahead[4].identifier).mp4"
        // The connection closes about a second after the player is gone
        try await Task.sleep(for: .seconds(2))
        let sent = server.sentBytes(path: path)
        #expect(sent > 0 && sent < size / 2, "\(sent) of \(size)")
        await always("quiet", for: 2) { server.sentBytes(path: path) == sent }
        queue.endSession()
    }

    /// The stock is only the beginning. The rest has to follow, from a server that has closed the connection since.
    @Test
    func primedVideo_loadsOnOnceItHasAPlayer() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "paced-400000"), patient)
        queue.start()
        await eventually("primed", within: 30) { queue.ahead.count > 5 && queue.ahead[3].isPrimed && queue.ahead[3].player == nil }
        let slot = queue.ahead[3]
        try await Task.sleep(for: .seconds(2))
        for _ in 0..<4 { queue.advance() }
        #expect(queue.current === slot)
        await eventually("plays at once", within: 0.5) { slot.isReady && queue.isPlayingCurrent }
        let stock = slot.bufferedAhead
        await eventually("loads more", within: 5) { slot.bufferedAhead > stock + 5 }
        #expect(slot.attempts == 0)
        queue.endSession()
    }

    @Test
    func twentyFlicksForwardAndBack() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "slow-0.3", start: 12), patient)
        queue.start()
        await eventually("stocked") { queue.current?.isReady == true && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        var unready: [String] = [], late: [String] = []
        for step in 0..<40 {
            let landed = try #require(step < 20 ? queue.advance() : queue.goBack())
            let began = ProcessInfo.processInfo.systemUptime
            if !landed.isSwipeReady { unready.append("\(step) \(landed.identifier) \(landed.state)") }
            var readyAfter: Double?
            while ProcessInfo.processInfo.systemUptime - began < 0.3 {
                if readyAfter == nil, landed.isReady { readyAfter = ProcessInfo.processInfo.systemUptime - began }
                try await Task.sleep(for: .milliseconds(5))
            }
            if readyAfter == nil { late.append("\(step) \(landed.identifier) \(landed.state)") }
        }
        #expect(unready.isEmpty && late.isEmpty, "unready \(unready), late \(late)")
        queue.endSession()
    }

    /// Archive.org often slows every connection down, so waiting for one load before starting the next wastes the line.
    @Test
    func moreVideosLoadAtOnce_whenEachTakesLong() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = patient
        configuration.makesRoomAfter = 0.5
        // Too little data for a picture during this test, but always some
        let library = try await library(server, "paced-20000", ["p0": .plays([try await QueueTestClips.shared.clip(seconds: 30)])])
        let queue = makeQueue(list(), library, configuration)
        queue.start()
        func loading() -> Int { queue.ahead.filter { $0.state == .buffering }.count }
        await eventually("the usual number") { loading() == configuration.parallelLoads }
        await eventually("more") { loading() == configuration.mostLoads }
        await always("never more than that", for: 1) { loading() <= configuration.mostLoads }
        queue.endSession()
    }

    /// The way back is as long as the way there.
    @Test(arguments: [(Int64(40_000_000), 20), (0, 12)])
    func longRunOfFlicks_keepsTheWayBackLoaded_asFarAsMemoryAllows(spare: Int64, expected: Int) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        var configuration = patient
        configuration.spareBytes = spare
        let queue = makeQueue(list(), try await library(server, "ok"), configuration)
        queue.start()
        for _ in 0..<20 {
            await eventually("stocked") { queue.current?.isReady == true && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
            queue.advance()
        }
        await eventually("settled") { queue.readyBehind(2) && queue.behind.filter(\.isSwipeReady).count == expected }
        #expect(queue.behind.suffix(expected).allSatisfy { $0.isSwipeReady && $0.holdsData })
        #expect(queue.behind.dropLast(expected).allSatisfy { !$0.holdsData })
        queue.endSession()
    }

    /// Never dropped, only overtaken.
    @Test
    func primedVideoGoesAheadOfALoadingOne() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["v2": .never, "v5": .never])
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("stocked") { queue.current != nil && queue.ahead.prefix(10).allSatisfy(\.isSwipeReady) }
        for name in ["v2", "v5"] { #expect(queue.ahead.contains { $0.identifier == name && !$0.isSwipeReady }) }
        queue.endSession()
    }

    @Test
    func listOrder_isKept_whenVideosFurtherOnArePrimed() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["p1": .never, "p6": .never])
        let queue = makeQueue(list(), library)
        queue.start()
        await eventually("the others are primed") { queue.ahead.prefix(12).filter(\.isSwipeReady).count == 10 }
        #expect(queue.ahead.prefix(12).map(\.identifier) == (1...12).map { "p\($0)" })
        queue.endSession()
    }

    @Test
    func memoryWarning_releasesPrimedData_andTheStockComesBack() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.memoryQuiet = 0.5
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration)
        queue.start()
        await eventually("stocked") { queue.current != nil && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(!queue.ahead.contains { $0.isPrimed } && queue.ahead.filter(\.holdsData).count == 2)
        await eventually("stocked again") { queue.memory == .normal && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        queue.endSession()
    }

    /// The data of a primed video is in an asset that can no longer play after this.
    @Test
    func mediaServicesReset_loadsTheStockAgain() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("stocked") { queue.current != nil && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        let slot = queue.ahead[8], asset = slot.video?.asset
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        await eventually("a new asset, primed") { slot.isSwipeReady && slot.video?.asset !== asset }
        queue.endSession()
    }

    // MARK: - Short of decoders

    @Test
    func deviceWithoutDecoders_freesItsNeighbours_andNeverGivesTheVideoUp() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.shortageQuiet = 1.5
        let url = try await QueueTestClips.shared.clip(seconds: 30)
        let queue = makeQueue(list(), Library(good: url), configuration)
        queue.start()
        await eventually("stocked") { queue.readyAhead(3) && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
        let next = try #require(queue.next)
        for _ in 0..<8 {
            await eventually("has a player") { next.player != nil }
            queue.playbackFailed(next, .noResources)
            #expect(!next.isUnavailable && next.failures.isEmpty)
            await eventually("made room") { queue.livePlayers <= 2 }
        }
        #expect(queue.next === next && queue.ahead[5].isPrimed, "the stock needs no decoders")
        await eventually("plays after all") { next.isReady }
        #expect(next.video?.videoURL == url)
        await eventually("full again") { queue.readyAhead(3) }
        queue.endSession()
    }

    /// Decoding can also fail because the file is broken. That shows when it fails with few other players around.
    @Test
    func failedDecoding_countsAgainstTheVideo_onlyWithRoomToDecode() async throws {
        let queue = makeQueue(list(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.readyAhead(3) }
        let next = try #require(queue.next), second = queue.ahead[1]
        // Both fail in the same moment, from the same shortage
        queue.playbackFailed(next, .decodeFailed)
        queue.playbackFailed(second, .decodeFailed)
        #expect(next.failures.isEmpty && second.failures.isEmpty)
        for _ in 0..<12 where !next.isUnavailable {
            await eventually("tried again") { next.player != nil || next.isUnavailable }
            queue.playbackFailed(next, .decodeFailed)
        }
        #expect(next.state == .unavailable(.decodeFailed))
        await eventually("the other one is fine") { second.isReady }
        queue.endSession()
    }
}
}
