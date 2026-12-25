//
//  RecoveryTests.swift
//  LostArchiveTVTests
//
//  What happens to the feed around a swipe: another preset, a lost network, the background, a phone call, trimming.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct RecoveryTests {
    /// Deadlines so long that only a recovery can explain a video that plays.
    private var patient: PlaybackQueue.Configuration {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.stallDeadline = 60
        configuration.directStallDeadline = 60
        configuration.lookupDeadline = 60
        configuration.slowAfter = 60
        configuration.backoff = [60]
        return configuration
    }

    private func network() -> (stream: AsyncStream<NetworkConditions>, set: (NetworkConditions) -> Void) {
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkConditions.self)
        continuation.yield(NetworkConditions())
        return (stream, { continuation.yield($0) })
    }

    private let offline = NetworkConditions(isSatisfied: false)

    // MARK: - Preset change

    /// A home feed whose pool is "old" until `change` is called, and takes a while to read the new one.
    private actor Pool {
        private var name = "old", count = 0, delay = 0.0
        func change(delay: Double) { name = "new"; self.delay = delay }
        func pick(_ number: Int) async -> [ArchiveIdentifier] {
            let name = name
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            return (0..<number).map { _ in
                count += 1
                return ArchiveIdentifier(identifier: "\(name)\(count)", collection: "test")
            }
        }
    }

    private func isNew(_ slot: QueueSlot?) -> Bool { slot?.identifier.hasPrefix("new") == true }

    @Test
    func presetChange_inMidSwipe_keepsThePageUnderTheFinger_andNeverRefuses() async throws {
        let pool = Pool()
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in await pool.pick(count) }
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.current != nil && queue.readyAhead(2) }
        queue.setInteracting(true)
        let next = queue.next, deck = queue.deck
        await pool.change(delay: 0.3)
        queue.reset(keepingCurrent: true)
        await always("nothing moves under the finger", for: 0.6) { queue.next === next && queue.deck == deck && queue.canAdvance }
        #expect(queue.advance() === next && queue.isPlayingCurrent, "the video the user saw coming plays at once")
        queue.setInteracting(false)
        await eventually("then only new ones come") { !queue.ahead.isEmpty && queue.ahead.allSatisfy(isNew) && queue.readyAhead(3) }
        queue.endSession()
    }

    @Test
    func presetChange_canBeSwipedThrough_whileTheNewVideosAreLookedUp() async throws {
        let pool = Pool()
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in await pool.pick(count) }
        let queue = makeQueue(source, Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.current != nil && queue.readyAhead(3) }
        await pool.change(delay: 0.5)
        queue.reset(keepingCurrent: true)
        #expect(queue.canAdvance)
        #expect(queue.advance() != nil && queue.isPlayingCurrent)
        #expect(queue.goBack() != nil && queue.isPlayingCurrent)
        await eventually("new ones take over") { isNew(queue.next) && queue.ahead.allSatisfy(isNew) }
        queue.endSession()
    }

    @Test
    func presetChange_beforeTheFirstVideo_startsWithTheNewPreset() async throws {
        let pool = Pool()
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in await pool.pick(count) }
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let slow = try server.url("slow-0.3")
        let library = Library(good: slow)
        let queue = makeQueue(source, library)
        queue.start()
        await eventually("planned") { !queue.ahead.isEmpty }
        await pool.change(delay: 0)
        queue.reset(keepingCurrent: true)
        await eventually("started") { queue.current != nil }
        #expect(isNew(queue.current))
        queue.endSession()
    }

    @Test
    func removedVideo_underTheFinger_goesOnlyAfterTheDrag() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.current != nil && queue.readyAhead(2) }
        let next = try #require(queue.next)
        queue.setInteracting(true)
        queue.evict(identifier: next.identifier)
        #expect(queue.next === next)
        queue.setInteracting(false)
        await eventually("gone") { queue.next !== next && !queue.ahead.contains { $0 === next } }
        #expect(queue.canAdvance)
        queue.endSession()
    }

    // MARK: - Network

    @Test
    func lostNetwork_readyVideosStillSwipe_andNothingCountsAsSlow() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let (stream, set) = network()
        // Ready, ready, then one that is caught in the middle
        let library = Library(good: good, ["c": .plays([try server.url("cut-20000")])])
        server.isCutOff = true
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "c", "d", "e"]) }), library, connectivity: stream)
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        set(offline)
        await eventually("knows") { queue.health == .offline }
        // Longer than every deadline of this configuration
        try await Task.sleep(for: .seconds(1.5))
        #expect(queue.advance()?.isReady == true && queue.isPlayingCurrent)
        let caught = try #require(queue.next)
        #expect(caught.identifier == "c" && !caught.isReady && !caught.isUnavailable && !caught.isSlow)
        #expect(queue.goBack()?.isReady == true && queue.isPlayingCurrent)
        server.isCutOff = false
        set(NetworkConditions())
        await eventually("loads", within: 3) { caught.isReady }
        #expect(queue.health == .ok)
        queue.endSession()
    }

    /// The connections made before the loss stay open and silent, as they do on a phone.
    @Test
    func networkReturns_videosCaughtInTheMiddle_loadAtOnce() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let size = try Data(contentsOf: good).count
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        let (stream, set) = network()
        let cut = "cut-\(size / 15)"
        let library = Library(good: good, ["a": .plays([try server.url(cut, "a.mp4")]), "b": .plays([try server.url(cut, "b.mp4")]),
                                           "hang": .never])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "hang", "d", "e", "f"]) }), library, patient, connectivity: stream)
        queue.start()
        await eventually("plays the two seconds it has, then waits") {
            queue.current?.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate && (queue.current?.lastReading?.time ?? 0) > 0.5
        }
        let stoppedAt = queue.current?.lastReading?.time ?? 0
        set(offline)
        await eventually("knows") { queue.health == .offline }
        await library.set("hang", .plays([good]))
        try await Task.sleep(for: .seconds(1.2))
        server.isCutOff = false
        set(NetworkConditions())
        await eventually("goes on where it stopped", within: 3) {
            queue.current?.player?.timeControlStatus == .playing && (queue.current?.lastReading?.time ?? 0) > stoppedAt + 0.3
        }
        #expect(queue.current?.identifier == "a" && queue.current?.attempts == 0)
        await eventually("so do the next ones", within: 3) { queue.readyAhead(2) }
        queue.endSession()
    }

    /// Where data costs money, the next video gives its player up once it has loaded and nobody has swiped for two seconds. By
    /// then that is so here, and it was "ready" for a few milliseconds only. The test failed when it looked at another moment.
    @Test
    func fromWifiToCellular_connectionsAreMadeAnew_andFewerVideosLoad() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        let (stream, set) = network()
        let library = Library(good: good, ["b": .plays([try server.url("cut-20000")])])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b"] + (0..<9).map { "c\($0)" }) }), library, patient, connectivity: stream)
        queue.start()
        await eventually("others ready") { queue.isPlayingCurrent && queue.ahead.count > 2 && queue.ahead[1].isReady }
        try await Task.sleep(for: .seconds(1.2))
        #expect(queue.next?.isSwipeReady == false && queue.livePlayers > 2)
        let requests = server.requestCount("cut-20000")
        server.isCutOff = false
        set(NetworkConditions(isExpensive: true))
        await eventually("loaded on the new network", within: 3) { queue.next?.isSwipeReady == true }
        #expect(queue.next?.identifier == "b" && queue.next?.attempts == 0 && server.requestCount("cut-20000") > requests)
        await eventually("only the video on screen keeps its player", within: 3) { queue.livePlayers == 1 }
        queue.endSession()
    }

    @Test
    func networkThatFlaps_doesNotDisturbPlayback() async throws {
        let (stream, set) = network()
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), connectivity: stream)
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.readyAhead(3) }
        let player = queue.current?.player, next = queue.next
        for _ in 0..<10 {
            set(offline)
            await eventually("lost") { queue.health == .offline }
            set(NetworkConditions())
            await eventually("back") { queue.health == .ok }
        }
        #expect(queue.current?.player === player && queue.isPlayingCurrent)
        #expect(queue.next === next && queue.readyAhead(3))
        queue.endSession()
    }

    // MARK: - Background

    @Test
    func returnFromTheBackground_revivesWhatWasLoading() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        let library = Library(good: good, ["b": .plays([try server.url("cut-20000")]), "hang": .never])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "hang", "d", "e", "f"]) }), library, patient)
        queue.start()
        await eventually("plays") { queue.isPlayingCurrent && queue.next?.state == .buffering }
        let player = queue.current?.player
        queue.setInBackground(true)
        #expect(!queue.isPlayingCurrent)
        try await Task.sleep(for: .seconds(0.4))
        server.isCutOff = false
        await library.set("hang", .plays([good]))
        queue.setInBackground(false)
        #expect(queue.isPlayingCurrent && queue.current?.player === player, "the video on screen goes on at once")
        await eventually("the next ones load", within: 3) { queue.readyAhead(2) }
        queue.endSession()
    }

    @Test
    func swipesRightAfterTheBackground_landOnReadyVideos_bothWays() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        for _ in 0..<3 {
            await eventually("ready") { queue.current != nil && queue.next?.isReady == true }
            queue.advance()
        }
        await eventually("ready") { queue.readyAhead(2) && queue.readyBehind(2) }
        queue.setInBackground(true)
        try await Task.sleep(for: .seconds(0.5))
        queue.setInBackground(false)
        for _ in 0..<2 { #expect(queue.advance()?.isReady == true && queue.isPlayingCurrent) }
        for _ in 0..<4 { #expect(queue.goBack()?.isReady == true && queue.isPlayingCurrent) }
        queue.endSession()
    }

    /// Left within the tenth of a second that a video takes to start, it looked as if it had run out of data.
    @Test
    func videoThatWasJustStarting_goesOnAfterTheBackground_withTheSamePlayer() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.isPlayingCurrent && queue.current?.lastReading != nil }
        let slot = try #require(queue.current), player = slot.player
        queue.setInBackground(true)
        slot.stalledSince = queue.now
        try await Task.sleep(for: .seconds(0.4))
        queue.setInBackground(false)
        #expect(queue.current === slot && slot.player === player && slot.isReady && queue.isPlayingCurrent)
        queue.endSession()
    }

    // MARK: - Interruptions

    private func interrupt(_ player: AVPlayer?) async throws {
        // The system stops the player, says so, and announces the interruption
        player?.pause()
        try await Task.sleep(for: .milliseconds(200))
        NotificationCenter.default.post(name: AVPlayer.rateDidChangeNotification, object: player, userInfo: [
            AVPlayer.rateDidChangeReasonKey: AVPlayer.RateDidChangeReason.audioSessionInterrupted])
        post(.began)
    }

    private func post(_ type: AVAudioSession.InterruptionType) {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: type.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
    }

    @Test(arguments: [false, true])
    func phoneCall_videoGoesOnAfterwards(leavesTheApp: Bool) async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("plays") { queue.current?.player?.timeControlStatus == .playing }
        try await interrupt(queue.current?.player)
        if leavesTheApp {
            queue.noticeUserPause()
            queue.setInBackground(true)
        }
        await always("silent during the call", for: 0.3) { !queue.isPlayingCurrent }
        post(.ended)
        if leavesTheApp { queue.setInBackground(false) }
        await eventually("goes on", within: 2) { queue.isPlayingCurrent }
        queue.endSession()
    }

    @Test
    func phoneCall_leavesAVideoPausedThatTheUserHadPaused() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("plays") { queue.current?.player?.timeControlStatus == .playing }
        // The system controls do not tell the app
        queue.current?.player?.pause()
        try await Task.sleep(for: .milliseconds(200))
        post(.began)
        try await Task.sleep(for: .milliseconds(200))
        post(.ended)
        await always("paused", for: 0.4) { !queue.isPlayingCurrent }
        queue.endSession()
    }

    // MARK: - The player's own controls

    enum Disturbance: CaseIterable { case otherTab, background, phoneCall, brokenSource }

    /// The system controls do not tell the app what the user does with them.
    @Test(arguments: Disturbance.allCases)
    func videoPausedAndResumedWithTheSystemControls_goesOnAfterwards(_ disturbance: Disturbance) async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("plays") { queue.current?.player?.timeControlStatus == .playing }
        let slot = try #require(queue.current), player = try #require(slot.player)
        player.pause()
        // The player announces it a moment later
        try await Task.sleep(for: .milliseconds(200))
        queue.setPaused(true, reason: .hidden)
        queue.setPaused(false, reason: .hidden)
        await always("paused by the user", for: 0.3) { !queue.isPlayingCurrent }

        player.play()
        await eventually("resumed") { player.timeControlStatus == .playing }
        switch disturbance {
        case .otherTab:
            queue.setPaused(true, reason: .hidden)
            #expect(!queue.isPlayingCurrent)
            queue.setPaused(false, reason: .hidden)
        case .background:
            queue.noticeUserPause()
            queue.setInBackground(true)
            #expect(!queue.isPlayingCurrent)
            queue.setInBackground(false)
        case .phoneCall:
            try await interrupt(player)
            await always("silent during the call", for: 0.2) { !queue.isPlayingCurrent }
            post(.ended)
        case .brokenSource:
            queue.playbackFailed(slot, .timedOut)
            #expect(slot.player == nil)
        }
        await eventually("goes on") { queue.current === slot && queue.isPlayingCurrent }
        queue.endSession()
    }

    enum Loss: CaseIterable { case brokenSource, mediaServicesReset }

    /// A new player must not start a video that the user has paused, nor show another picture of it (#198).
    @Test(arguments: Loss.allCases)
    func videoPausedWithTheSystemControls_staysPaused_whenItsPlayerIsRebuilt(_ loss: Loss) async throws {
        let (queue, player) = try await playing()
        let slot = try #require(queue.current)
        player.pause()
        // The player announces it a moment later
        try await Task.sleep(for: .milliseconds(400))
        let place = player.currentTime().seconds
        #expect(place > 15)
        switch loss {
        case .brokenSource: queue.playbackFailed(slot, .timedOut)
        case .mediaServicesReset: NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        }
        await eventually("rebuilt") { slot.isReady && slot.player.map { $0 !== player } == true }
        let rebuilt = try #require(slot.player)
        await always("paused", for: 1) { rebuilt.rate == 0 && queue.current === slot }
        #expect(abs(rebuilt.currentTime().seconds - place) < 0.1, "\(rebuilt.currentTime().seconds) instead of \(place)")

        rebuilt.play()
        await eventually("plays on") { rebuilt.currentTime().seconds > place + 0.3 }
        queue.endSession()
    }

    // MARK: - Restart

    /// Plays a video from its fifteenth second.
    private func playing() async throws -> (queue: PlaybackQueue, player: AVPlayer) {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), startPosition: 15)
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("plays") { queue.current?.isReady == true && queue.isPlayingCurrent && queue.next?.isReady == true }
        await playsSteadily(queue)
        return (queue, try #require(queue.current?.player))
    }

    @Test
    func restart_playsFromTheTop() async throws {
        let (queue, player) = try await playing()
        #expect(player.currentTime().seconds > 10)
        queue.setPlaying(false)
        queue.restart()
        await eventually("from the top") { player.currentTime().seconds < 5 && player.timeControlStatus == .playing }
        queue.endSession()
    }

    @Test
    func restart_thatFinishesBehindAnotherScreen_staysSilent() async throws {
        let (queue, player) = try await playing()
        queue.restart()
        queue.setPaused(true, reason: .hidden)
        await eventually("at the top") { player.currentTime().seconds < 1 }
        await always("silent", for: 1) { player.rate == 0 }
        queue.setPaused(false, reason: .hidden)
        #expect(queue.isPlayingCurrent)
        queue.endSession()
    }

    @Test
    func restart_thatFinishesAfterASwipeOrAPause_startsNothing() async throws {
        let (queue, player) = try await playing()
        queue.restart()
        player.pause()
        await always("paused with the system controls", for: 1) { player.rate == 0 }
        queue.restart()
        queue.advance()
        await playsSteadily(queue)
        queue.current?.player?.pause()
        await always("neither starts", for: 1) { player.rate == 0 && !queue.isPlayingCurrent }
        queue.endSession()
    }

    // MARK: - Trimming

    @Test
    func trimOpenedAndClosedQuickly_neverStopsTheFeed() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
        let queue = model.feedQueue
        await eventually("plays") { queue.isPlayingCurrent }
        for wait in [0, 1, 5, 20, 60, 0] {
            await model.pausePlayback()
            queue.setPaused(true, reason: .trim)
            #expect(!queue.isPlayingCurrent)
            try await Task.sleep(for: .milliseconds(wait))
            queue.setPaused(false, reason: .trim)
            await model.resumePlayback()
            #expect(queue.isPlayingCurrent)
        }
        for _ in 0..<8 {
            await eventually("next ready") { queue.next?.isReady == true }
            #expect(queue.advance() != nil && queue.isPlayingCurrent)
        }
        queue.endSession()
    }

    @Test
    func whileTrimming_nothingElseCanStartTheVideo() async throws {
        let (stream, set) = network()
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), connectivity: stream)
        queue.start()
        await eventually("plays") { queue.isPlayingCurrent && queue.readyAhead(1) }
        await playsSteadily(queue)
        queue.setPaused(true, reason: .trim)
        queue.setInBackground(true)
        queue.setInBackground(false)
        set(offline)
        await eventually("lost") { queue.health == .offline }
        set(NetworkConditions())
        await eventually("back") { queue.health == .ok }
        queue.reset(keepingCurrent: true)
        post(.began)
        post(.ended)
        await always("silent", for: 0.5) { !queue.isPlayingCurrent }
        queue.setPaused(false, reason: .trim)
        #expect(queue.isPlayingCurrent)
        await eventually("and the feed goes on") { queue.readyAhead(3) }
        queue.endSession()
    }
}
}
