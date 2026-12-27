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
            // Quick flicks give a player only to the next one, see `flicking_onlyTheNextVideoGetsAPlayer`
            try await Task.sleep(for: .seconds(1.1))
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
        // Without the look at the start of the file, which finds out its format and may come later than the first seconds
        var configuration = patient
        configuration.methods = [.direct]
        let queue = makeQueue(list(), try await library(server, "paced-400000"), configuration)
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

    /// The start is 5 seconds after a keyframe, and the player goes back to that. What lies between the two did not load by itself: the
    /// player went on to the end of the file, and with less than a second next to the playhead the video counted as primed.
    /// Real: `y-2mate.com-ojays-love-train-line-2-pee-dee-upload`, `passenger_train`.
    @Test
    func startLongAfterAKeyframe_leavesNoGap() async throws {
        let clip = try QueueTestClips.file("late-start")
        let size = try Data(contentsOf: clip).count
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "paced-200000", start: 13), patient)
        queue.start()
        await eventually("primed", within: 30) { queue.ahead.count > 5 && queue.ahead[4].isPrimed && queue.ahead[4].player == nil }
        let slot = queue.ahead[4], place = try #require(slot.primedTime)
        #expect(abs(place - 8) < 0.2, "\(place) is not the keyframe")
        #expect(slot.bufferedAhead >= 4.5, "only \(slot.bufferedAhead) s are loaded there")
        #expect(slot.heldBytes < Int64(size) * 3 / 4, "\(slot.heldBytes) of \(size)")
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

    /// What a video is counted with is what the server sent for it, also after it was primed, lost its player and got
    /// another one. The memory limits rest on this figure.
    @Test
    func primedVideo_isCountedWithWhatTheServerSent_alsoWithItsSecondPlayer() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "paced-400000"), patient)
        queue.start()
        await eventually("primed", within: 30) { queue.ahead.count > 5 && queue.ahead[3].isPrimed && queue.ahead[3].player == nil }
        let slot = queue.ahead[3], primed = slot.heldBytes, path = "/paced-400000/\(slot.identifier).mp4"
        try #require(primed > 100_000)
        // The connection closes about a second after the player is gone
        try await Task.sleep(for: .seconds(2))
        let first = Int64(server.sentBytes(path: path))
        for _ in 0..<4 { queue.advance() }
        await eventually("loads as much again", within: 20) { Int64(server.sentBytes(path: path)) > first * 2 + 400_000 }
        // What is on its way counts for the server and not yet for the player
        try await Task.sleep(for: .milliseconds(300))
        let sent = Int64(server.sentBytes(path: path)), held = slot.heldBytes, second = slot.lastReading?.bytes ?? 0
        #expect(abs(held - sent) < max(sent / 6, 300_000), "counted \(held), sent \(sent): \(first) for priming, where \(primed) were counted, and the second player says \(second)")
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
        // The one on screen takes a player too
        await eventually("more") { loading() == configuration.mostPlayers - 1 }
        await always("never more than that", for: 1) { queue.livePlayers <= configuration.mostPlayers }
        queue.endSession()
    }

    /// The way back is as long as the way there, so everything stays as long as it fits.
    @Test
    func longRunOfFlicks_keepsTheWayBackLoaded() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "ok"), patient)
        queue.start()
        for _ in 0..<20 {
            await eventually("stocked") { queue.current?.isReady == true && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) }
            queue.advance()
        }
        await eventually("settled") { queue.readyBehind(2) && queue.behind.allSatisfy { $0.isSwipeReady && $0.holdsData } }
        #expect(queue.behind.count == 20)
        queue.endSession()
    }

    /// Videos take up to six times as much memory as others, so their number says little.
    @Test
    func stock_isLimitedByItsSize_nearestFirst_andNothingLoadsInVain() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let size = Int64(try Data(contentsOf: clip).count)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var configuration = patient
        configuration.mostBytes = size * 12
        let queue = makeQueue(list(), try await library(server, "ok"), configuration)
        queue.typicalBytes = size
        queue.start()
        func held(_ slots: [QueueSlot]) -> Int64 { slots.reduce(0) { $0 + $1.heldBytes } }
        /// Without a player and with data, besides the neighbours.
        func stock() -> [QueueSlot] { (queue.behind + queue.ahead).filter { $0.holdsData && !queue.liveIDs.contains($0.id) } }
        await eventually("stocked") { queue.readyAhead(3) && stock().filter(\.isPrimed).count >= 5 }
        for _ in 0..<8 {
            queue.advance()
            await eventually("stocked") { queue.readyAhead(3) && queue.readyBehind(1) && stock().filter(\.isPrimed).count >= 5 }
        }
        #expect(held(queue.allSlots) <= size * 12 / 4 * 5, "\(held(queue.allSlots) / size) clips")
        #expect(queue.ahead.prefix(5).allSatisfy(\.isSwipeReady) && queue.behind.suffix(4).allSatisfy(\.isSwipeReady), "both sides")
        #expect(!queue.ahead[10].holdsData)
        let requests = server.requestCount("ok")
        for _ in 0..<20 { queue.update() }
        await always("quiet", for: 1) { server.requestCount("ok") == requests }
        queue.endSession()
    }

    /// A paused player downloads without end. Only next and previous may keep theirs, because a swipe needs them first.
    @Test
    func fullNeighbour_givesItsPlayerUp_untilItIsNext() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = patient
        configuration.fullBytes = 1_000_000
        let queue = makeQueue(list(), try await library(server, "ok"), configuration)
        queue.start()
        await eventually("full") { queue.next?.isReady == true && queue.ahead.count > 5 && queue.ahead[1...2].allSatisfy { $0.isPrimed && $0.player == nil } }
        await always("stays that way", for: 0.5) { queue.next?.player != nil && queue.ahead[1].player == nil && queue.ahead[2].player == nil }
        let second = queue.ahead[1]
        queue.advance()
        await eventually("ready at once", within: 0.4) { second.isReady && queue.next === second }
        queue.advance()
        #expect(queue.current === second && queue.isPlayingCurrent)
        queue.endSession()
    }

    // MARK: - While the user watches

    private func cellular() -> AsyncStream<NetworkConditions> { AsyncStream { $0.yield(NetworkConditions(isExpensive: true)) } }

    /// Four neighbours used to download as much as they could get, up to 33 MB each, while one video was watched.
    @Test
    func cellular_neighboursStopLoadingAfterTheDwell_andATouchWakesThem() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let size = try Data(contentsOf: clip).count
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server, "paced-400000"), patient, connectivity: cellular())
        await eventually("network known") { queue.network.isExpensive }
        queue.start()
        func sent(_ name: String) -> Int { server.sentBytes(path: "/paced-400000/\(name).mp4") }
        for step in 0..<2 {
            await eventually("primed") { queue.current?.isReady == true && queue.ahead.prefix(3).allSatisfy(\.isSwipeReady) }
            if step == 0 { queue.advance() }
        }
        await eventually("no players but the one on screen", within: 6) {
            queue.livePlayers == 1 && queue.ahead.prefix(4).allSatisfy(\.isPrimed) && queue.previous?.isPrimed == true
        }
        // The connections close about a second later
        try await Task.sleep(for: .seconds(2))
        let names = ["p0", "p2", "p3", "p4", "p5"], before = names.map(sent)
        await always("quiet", for: 1.5) { names.map(sent) == before }
        // The first one was on screen for a while
        #expect(before.dropFirst().allSatisfy { $0 > 0 && $0 < size / 2 }, "\(before) of \(size)")

        let next = try #require(queue.next), previous = try #require(queue.previous)
        queue.setInteracting(true)
        #expect(next.player != nil && previous.player != nil && queue.livePlayers == 3)
        await eventually("ready before the finger is gone", within: 0.4) { next.isReady && previous.isReady }
        #expect(queue.advance() === next && queue.isPlayingCurrent)
        queue.setInteracting(false)
        await eventually("quiet again", within: 6) { queue.livePlayers == 1 }
        queue.endSession()
    }

    /// Data is free here, and a swipe needs these two first.
    @Test
    func wifi_nextAndPreviousKeepTheirPlayers() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = patient
        configuration.fullBytes = 1_000_000
        configuration.dwellAfter = 0.2
        let queue = makeQueue(list(), try await library(server, "ok"), configuration)
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        queue.advance()
        await eventually("full, and the others rest") { queue.next?.isReady == true && (queue.next?.heldBytes ?? 0) > 1_000_000 && queue.ahead[1].player == nil && queue.ahead[1].isPrimed }
        await always("both ready", for: 1.5) { queue.next?.isReady == true && queue.previous?.isReady == true }
        queue.endSession()
    }

    /// Without a player there is nothing to see but this picture, so it has to be the very one the video goes on with.
    ///
    /// - Parameter tick: with a short one, a video that rests is asked for its player before the picture has been read, as on a busy device.
    @Test(arguments: [PlaybackQueue.Configuration.quick.tick, 0.005])
    func restingVideos_showThePictureTheyWillStartWith(tick: Double) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = patient
        configuration.tick = tick
        let queue = makeQueue(list(), try await library(server, "ok", start: 12), configuration, connectivity: cellular())
        await eventually("network known") { queue.network.isExpensive }
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isSwipeReady == true }
        queue.advance()
        await eventually("previous rests", within: 6) { queue.previous?.isPrimed == true && queue.previous?.player == nil }
        let previous = try #require(queue.previous), place = try #require(previous.resumeTime)
        #expect(previous.primedTime == place)
        await eventually("pictured", within: 1) { previous.picture != nil }
        #expect(previous.picture.flatMap { UIImage(data: $0) }?.size == CGSize(width: 160, height: 120))
        await eventually("the ones ahead too") { queue.ahead.prefix(4).allSatisfy { $0.isPrimed && $0.picture != nil } }
        queue.setInteracting(true)
        await eventually("ready", within: 0.4) { previous.isReady }
        #expect(abs((previous.lastReading?.time ?? 0) - place) < 0.05)
        #expect(queue.goBack() === previous && queue.isPlayingCurrent)
        #expect(previous.picture != nil, "stays until the player shows its own")
        queue.advance()
        #expect(previous.picture == nil, "it has moved on from there")
        queue.setInteracting(false)
        queue.endSession()
    }

    /// Six favorites come round every six swipes.
    @Test
    func shortList_loadsEachVideoOnce() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let queue = makeQueue(list(6), try await library(server, "slow-0.2", count: 6), patient)
        queue.start()
        func assets(_ name: String) -> Int {
            Set(queue.allSlots.filter { $0.identifier == name && $0.holdsData }.compactMap { $0.video.map { ObjectIdentifier($0.asset) } }).count
        }
        for step in 0..<18 {
            await eventually("all primed") { queue.current?.isReady == true && queue.ahead.prefix(5).allSatisfy(\.isSwipeReady) }
            for index in 0..<6 { #expect(assets("p\(index)") <= 1, "p\(index) at step \(step)") }
            queue.advance()
        }
        for _ in 0..<12 { #expect(queue.goBack()?.isSwipeReady == true) }
        queue.endSession()
    }

    /// The system may stop an app without a warning.
    @Test
    func tooMuchMemory_isLikeAWarning() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.footprintLimit = 1
        configuration.memoryQuiet = 0.5
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration)
        queue.start()
        await eventually("noticed") { queue.memory == .tight }
        await eventually("small") { queue.current != nil && queue.livePlayers <= 5 && !queue.ahead.contains { $0.isPrimed } }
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
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.stallDeadline = 60
        // The first never shows a picture. The other one has, so it can play.
        let queue = makeQueue(list(), Library(good: good, ["p1": .plays([try server.url("silent")])]), configuration)
        queue.start()
        await eventually("ready") { queue.next?.player != nil && queue.ahead.count > 1 && queue.ahead[1].isReady }
        let next = try #require(queue.next), second = queue.ahead[1]
        // Both fail in the same moment, from the same shortage
        queue.playbackFailed(next, .decodeFailed)
        queue.playbackFailed(second, .decodeFailed)
        #expect(next.failures.isEmpty && second.failures.isEmpty)
        for _ in 0..<12 where !next.isUnavailable {
            await eventually("tried again") { next.player != nil || next.isUnavailable }
            queue.playbackFailed(next, .decodeFailed)
        }
        #expect(next.isSetAside)
        await eventually("the other one is fine") { second.isReady }
        queue.endSession()
    }
}
}
