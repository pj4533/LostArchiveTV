//
//  PlaybackQueueFaultTests.swift
//  LostArchiveTVTests
//
//  Slow, stalled, missing and broken videos. A slow video is never dropped, and nothing is skipped silently.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct PlaybackQueueFaultTests {
    @Test
    func readyVideo_goesAheadOfASlowOne_whichStaysAndComesNext() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["slow": .plays([try server.url("slow-0.8")])])
        let queue = makeQueue(countingSource(first: ["v0", "slow"]), library)
        queue.start()
        await eventually("three others ready") { queue.current != nil && queue.readyAhead(3) }
        let slow = try #require(queue.ahead.first { $0.identifier == "slow" })
        #expect(queue.current !== slow && !slow.isReady, "a ready video went first")
        await eventually("the slow one gets ready") { slow.isReady }
        #expect(queue.ahead.contains { $0 === slow })
        for _ in 0..<8 where queue.current !== slow { queue.advance() }
        #expect(queue.current === slow && queue.isPlayingCurrent)
        queue.endSession()
    }

    @Test
    func order_neverChangesUnderAFinger() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["stuck": .never])
        let queue = makeQueue(countingSource(first: ["v0", "v1", "stuck"]), library)
        queue.start()
        await eventually("started") { queue.current != nil && queue.next?.isReady == true }
        queue.setInteracting(true)
        queue.advance()
        await eventually("others ready") { queue.ahead.filter(\.isReady).count >= 2 }
        let next = queue.next
        await always("unchanged", for: 0.3) { queue.next === next }
        queue.setInteracting(false)
        await eventually("a ready one goes first after that") { queue.next?.isReady == true }
        queue.endSession()
    }

    @Test
    func stalledVideo_isRetriedFromFreshAddress_thenFallback_thenAnotherCopy() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["bad": .plays([
            try server.url("silent"), try server.url("status-503"), try server.url("noise"), try server.url("ok"),
        ])])
        let source = ListFeedSource(items: { identifiers(["a", "bad"] + (0..<20).map { "b\($0)" }) })
        let queue = makeQueue(source, library)
        queue.start()
        await eventually("the last source works") { queue.next?.identifier == "bad" && queue.next?.isReady == true }
        #expect(server.behavioursSeen == ["silent", "status-503", "noise", "ok"])
        #expect(await library.lookupCount("bad") == 2, "looked up again once")
        let asked = await library.lookups.last { $0.identifier.identifier == "bad" }
        #expect(asked?.isRetry == true && asked?.chosenFile != nil)
        let working = try server.url("ok")
        #expect(queue.next?.video?.videoURL == working)
        queue.endSession()
    }

    @Test
    func movedVideo_playsFromItsNewAddress() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["moved": .moves(from: try server.url("status-404"), to: try server.url("ok"))])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "moved"] + (0..<20).map { "b\($0)" }) }), library)
        queue.start()
        await eventually("found again") { queue.next?.isReady == true }
        #expect(queue.next?.identifier == "moved" && server.behavioursSeen == ["status-404", "ok"])
        queue.endSession()
    }

    @Test(arguments: [true, false])
    func videoThatStopsArriving_isRetried(hasSound: Bool) async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30, hasSound: hasSound)
        let size = try Data(contentsOf: good).count
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        // About one second arrives
        let library = Library(good: good, ["half": .plays([try server.url("stop-\(size / 30)"), try server.url("ok")])])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["half"] + (0..<20).map { "b\($0)" }) }), library)
        queue.start()
        #expect(queue.current?.identifier == "half" && queue.current?.isReady == false)
        let watch = MainThreadWatch()
        await eventually("plays from the second source") { queue.isPlayingCurrent && server.behavioursSeen.contains("ok") }
        await eventually("ready") { queue.current?.isReady == true }
        queue.endSession()
        try await Task.sleep(for: .milliseconds(200))
        #expect(watch.stop() < 1, "the main thread was never held up")
    }

    /// Seen with real items: their server opens the video and then sends next to nothing.
    @Test
    func serverThatStopsSending_isLeftSoonForThePermanentAddress() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let size = try Data(contentsOf: good).count
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["half": .direct(try server.url("stop-\(size / 30)"), fallback: try server.url("ok"))])
        var configuration = PlaybackQueue.Configuration.quick
        configuration.stallDeadline = 60
        configuration.directStallDeadline = 0.5
        let queue = makeQueue(ListFeedSource(items: { identifiers(["half"] + (0..<20).map { "b\($0)" }) }), library, configuration)
        queue.start()
        await eventually("plays from the permanent address", within: 10) { queue.current?.isReady == true && queue.isPlayingCurrent }
        #expect(server.behavioursSeen.last == "ok")
        queue.endSession()
    }

    @Test
    func serverThatHangs_isLeftForTheOneWithACopy_withoutAnotherLookup() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["hangs": .mirrored([try server.url("silent"), try server.url("copy")],
                                                              fallback: try server.url("ok"))])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "hangs"] + (0..<20).map { "b\($0)" }) }), library)
        queue.start()
        await eventually("ready from the other server") { queue.next?.isReady == true }
        #expect(server.behavioursSeen == ["silent", "copy"])
        #expect(await library.lookupCount("hangs") == 1)
        let permanent = try server.url("ok")
        #expect(queue.next?.video?.videoURL == permanent, "favorites keep the permanent address")
        queue.endSession()
    }

    /// AVPlayer claims a silent video is loaded in full as soon as it knows its length.
    @Test
    func silentVideoThatHasNotArrived_isNotReady() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30, hasSound: false)
        let size = try Data(contentsOf: good).count
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["half": .plays([try server.url("stop-\(size / 30)")])])
        var configuration = PlaybackQueue.Configuration.quick
        configuration.stallDeadline = 60
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "half"] + (0..<20).map { "b\($0)" }) }), library, configuration)
        queue.start()
        await eventually("length known") { queue.next?.player?.currentItem?.status == .readyToPlay }
        await always("not ready", for: 1) { queue.next?.isReady == false }
        #expect((queue.next?.bufferedAhead ?? 9) < 3)
        queue.endSession()
    }

    @Test
    func serverInTrouble_isRetriedUntilItRecovers_howeverLongItTakes() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["busy": .plays([try server.url("status-503"), try server.url("status-500")])])
        let queue = makeQueue(countingSource(first: ["v0", "busy"]), library)
        queue.start()
        await eventually("many attempts") { server.requestCount("status-503") >= 5 }
        let busy = try #require(queue.allSlots.first { $0.identifier == "busy" }, "never dropped")
        #expect(!busy.isUnavailable && !busy.isReady && queue.readyAhead(3))
        await library.set("busy", .plays([try server.url("ok")]))
        await eventually("ready in the end") { busy.isReady }
        queue.endSession()
    }

    /// A maintenance page or an error message, with HTTP 200. Four of them used to count as proof against the video.
    @Test
    func lookupsWithBadAnswers_areRepeatedUntilTheServerRecovers() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["bad": .fails(.badAnswer)])
        let queue = makeQueue(countingSource(first: ["v0", "bad"]), library)
        queue.start()
        await eventually("asked often") { queue.allSlots.contains { $0.identifier == "bad" && $0.attempts >= 7 } }
        #expect(queue.unplayable.isEmpty && queue.failureStreak == 0)
        await library.set("bad", .plays([library.good]))
        await eventually("loads") { queue.allSlots.contains { $0.identifier == "bad" && $0.isReady } }
        queue.endSession()
    }

    @Test
    func lookupsThatFailOrHang_areRepeated() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              ["hang": .never, "busy": .fails(.server(503)), "late": .fails(.timedOut)])
        let queue = makeQueue(countingSource(first: ["v0", "hang", "busy", "late"]), library)
        queue.start()
        await eventually("others ready") { queue.current != nil && queue.readyAhead(3) }
        let waiting = queue.ahead.filter { ["hang", "busy", "late"].contains($0.identifier) }
        #expect(waiting.count == 3)
        for name in ["hang", "busy", "late"] { await library.set(name, .plays([library.good])) }
        // Two slow videos load at a time, and every one gets its turn
        await eventually("all have loaded") { waiting.allSatisfy { $0.video != nil && !$0.isSlow } }
        for _ in 0..<12 where !waiting.allSatisfy(\.isVisited) {
            await eventually("next ready") { queue.next?.isReady == true }
            queue.advance()
        }
        #expect(waiting.allSatisfy { $0.isVisited }, "every slow video was shown")
        queue.endSession()
    }

    @Test
    func landingOnAVideoThatIsNotReady_startsItByItself() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["slow": .plays([try server.url("slow-0.4")])])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "slow", "b", "c"]) }), library)
        var handed: [String] = []
        queue.onCurrentPlayer = { slot, _ in handed.append(slot.identifier) }
        queue.start()
        await eventually("first plays") { queue.isPlayingCurrent }
        let slow = try #require(queue.advance())
        #expect(slow.identifier == "slow" && !slow.isReady && slow.stillFrames.first != nil)
        await eventually("starts by itself, with sound") {
            slow.isReady && queue.isPlayingCurrent && slow.player?.isMuted == false
        }
        #expect(handed.last == "slow")
        queue.endSession()
    }

    @Test
    func missingFile_isPassedOverAtHome_withoutBlocking() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["gone": .plays([try server.url("status-404")]), "removed": .fails(.itemIsDark),
                                           "empty": .fails(.noVideoInItem)])
        let queue = makeQueue(countingSource(first: ["v0", "gone", "removed", "empty"]), library)
        queue.start()
        await eventually("proven") { Set(queue.unplayable.keys) == ["gone", "removed", "empty"] }
        await eventually("ready") { queue.readyAhead(3) }
        #expect(queue.allSlots.allSatisfy { queue.unplayable[$0.identifier] == nil })
        #expect(await library.lookupCount("removed") == 1, "the Archive says so itself")
        #expect(await library.lookupCount("gone") >= 3, "looked up again before each question")
        #expect(server.requestCount("status-404") >= 4)
        queue.endSession()
    }

    @Test
    func brokenFile_isSetAside_onlyAfterEveryCopyWasTried() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["noise": .plays([try server.url("noise"), try server.url("noise", "copy.mp4")])])
        let queue = makeQueue(countingSource(first: ["v0", "noise"]), library)
        queue.start()
        await eventually("proven") { queue.unplayable["noise"] != nil }
        if case .proven = queue.unplayable["noise"] { Issue.record("an error of the player is no proof") }
        #expect(server.requestCount("noise") >= 2)
        queue.endSession()
    }

    @Test
    func longVideos_getMoreTimeToOpen() {
        #expect(PlaybackQueue.openingTime(nil) == 8)
        #expect(PlaybackQueue.openingTime(60) < 9)
        #expect(PlaybackQueue.openingTime(3600) > 25)
        #expect(PlaybackQueue.openingTime(60500) > 300)
    }

    /// The status of an item can change while it is being read. One early "ready" is enough to let a black video through.
    @Test
    func videoWithoutAPicture_isNeverReportedAsReady_howeverFastItOpens() async throws {
        let bad = try await QueueTestClips.shared.clipWithUnknownPicture(seconds: 30)
        var opened = 0, wronglyReady = 0
        for _ in 0..<30 {
            var isOpen = Set<Int>()
            let players = (0..<8).map { _ in AVPlayer(url: bad) }
            let observers = players.enumerated().compactMap { index, player in
                player.currentItem.map {
                    PlayerItemObserver(item: $0, start: 0) { event in
                        guard case .changed(let snapshot) = event, snapshot.status == .readyToPlay else { return }
                        isOpen.insert(index)
                        if SlotReadiness.isReady(snapshot) { wronglyReady += 1 }
                    }
                }
            }
            await eventually("opened") { isOpen.count == players.count }
            opened += isOpen.count
            observers.forEach { $0.invalidate() }
        }
        #expect(opened == 240 && wronglyReady == 0)
    }

    @Test
    func videoWithoutAPicture_playsFromAnotherCopy() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let bad = try await QueueTestClips.shared.clipWithUnknownPicture(seconds: 30)
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "black"] + (0..<20).map { "b\($0)" }) }),
                              Library(good: good, ["black": .plays([bad, good])]))
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        #expect(queue.next?.video?.videoURL == good)
        queue.endSession()
    }

    @Test
    func unplayableVideoOnScreen_isReplacedAtHome() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["v1": .failsLate(.itemIsDark, seconds: 0.6), "v2": .never])
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("started") { queue.isPlayingCurrent }
        for _ in 0..<12 where queue.current?.identifier != "v1" { queue.advance() }
        #expect(queue.current?.identifier == "v1")
        await eventually("another video plays") { queue.current?.identifier != "v1" && queue.isPlayingCurrent }
        #expect(!queue.allSlots.contains { $0.identifier == "v1" })
        queue.endSession()
    }

    /// Nothing else is ready at the moment the video on screen proves unplayable.
    @Test
    func unplayableVideoOnScreen_givesWayOnlyToAReadyOne_andSkipsNothing() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        var entries: [String: Library.Entry] = ["v1": .failsLate(.itemIsDark, seconds: 0.2), "v2": .never]
        for index in 3..<30 { entries["v\(index)"] = .plays([try server.url("slow-1", "v\(index).mp4")]) }
        let queue = makeQueue(countingSource(), Library(good: good, entries))
        queue.start()
        await eventually("started") { queue.isPlayingCurrent }
        #expect(queue.advance()?.identifier == "v1")
        await eventually("known to be gone") { queue.current?.isUnavailable == true }
        #expect(!queue.ahead.contains { $0.isReady })
        #expect(queue.canAdvance, "the user can still move on")
        await eventually("replaced") { queue.current?.identifier != "v1" }
        #expect(queue.current?.isReady == true)
        #expect(queue.ahead.contains { $0.identifier == "v2" }, "the slow one keeps its turn")
        queue.endSession()
    }

    @Test
    func unplayableVideoInAList_keepsItsPlace_andNeverBlocks() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["b": .fails(.itemIsDark)])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "c", "d"]) }), library)
        queue.start()
        await eventually("known to be gone, and the ones after it ready") {
            queue.isPlayingCurrent && queue.next?.isUnavailable == true && queue.ahead[1].isReady && queue.ahead[2].isReady
        }
        #expect(queue.advance()?.proven == .takenDown, "the user gets to see it")
        await always("stays", for: 0.4) { queue.current?.identifier == "b" }
        #expect(queue.advance()?.identifier == "c" && queue.isPlayingCurrent)
        #expect(queue.goBack()?.identifier == "b")
        #expect(queue.goBack()?.identifier == "a" && queue.isPlayingCurrent)
        queue.endSession()
    }

    @Test
    func playbackThatBreaksOnScreen_resumesFromAnotherSource() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, ["a": .plays([try server.url("ok"), try server.url("ok", "copy.mp4")])])
        var configuration = PlaybackQueue.Configuration.quick
        configuration.tick = 1
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b"]) }), library, configuration)
        queue.start()
        await eventually("plays") { queue.isPlayingCurrent }
        let first = try #require(queue.current?.player)
        _ = await first.seek(to: CMTime(seconds: 10, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        // Sooner than the regular reading of the playhead
        await eventually("jump noticed", within: 0.2) { (queue.current?.lastReading?.time ?? 0) >= 10 }
        queue.playbackFailed(try #require(queue.current), PlaybackFailure(URLError(.networkConnectionLost)))
        await eventually("plays again") { queue.isPlayingCurrent && queue.current?.player !== first }
        let position = queue.current?.player?.currentTime().seconds ?? 0
        #expect(position > 8.9 && position < 13, "resumed at \(position)")
        let copy = try server.url("ok", "copy.mp4")
        #expect(queue.current?.video?.videoURL == copy)
        queue.endSession()
    }

    @Test
    func manyFailuresInARow_slowTheFeedDown_andItRecovers() async throws {
        let bad = Dictionary(uniqueKeysWithValues: (0..<400).map { ("v\($0)", Library.Entry.fails(.itemIsDark)) })
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), bad)
        let queue = makeQueue(countingSource(), library)
        queue.start()
        await eventually("notices") { if case .recovering = queue.health { return true } else { return false } }
        let before = await library.lookups.count
        try await Task.sleep(for: .seconds(1))
        let rate = await library.lookups.count - before
        #expect(rate < 90, "\(rate) lookups in a second")
        for index in 0..<400 { await library.set("v\(index)", .plays([library.good])) }
        await eventually("recovers") { queue.isPlayingCurrent && queue.health == .ok }
        queue.endSession()
    }

    @Test
    func offline_nothingIsGivenUp_andEverythingResumesWhenTheNetworkReturns() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let library = Library(good: good, Dictionary(uniqueKeysWithValues: (0..<60).map { ("v\($0)", .fails(.offline)) }))
        var configuration = PlaybackQueue.Configuration.quick
        configuration.backoff = [30]
        let queue = makeQueue(countingSource(), library, configuration,
                              connectivity: AsyncStream { $0.yield(NetworkConditions(isSatisfied: false)) })
        await eventually("knows") { queue.health == .offline }
        queue.start()
        await eventually("waiting") { queue.health == .offline && queue.ahead.filter { $0.state == .waiting }.count >= 2 }
        #expect(queue.health == .offline && queue.unplayable.isEmpty)
        let slots = queue.ahead
        for index in 0..<60 { await library.set("v\(index)", .plays([good])) }
        queue.networkDidChange(NetworkConditions())
        await eventually("plays at once, not after the 30 s wait", within: 8) { queue.isPlayingCurrent && queue.readyAhead(2) }
        #expect(queue.health == .ok && slots.contains { $0 === queue.current })
        queue.endSession()
    }

    @Test
    func brokenAndRemovedVideos_getAnotherChanceAfterTheAppReturns() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["b": .fails(.itemIsDark)])
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "c"]) }), library)
        queue.start()
        await eventually("gone") { queue.next?.isUnavailable == true }
        await library.set("b", .plays([library.good]))
        queue.revalidate()
        await eventually("back") { queue.next?.isReady == true }
        #expect(queue.next?.identifier == "b")
        queue.endSession()
    }
}
}

extension WaitingSuites {
/// It takes a while until a missing picture is certain.
@MainActor
struct PlaybackQueueFaultWaitTests {
    /// AVPlayer calls such a video ready and runs its clock over a black screen.
    @Test(arguments: [true, false])
    func videoWithoutAPicture_isNeverReady_andItsFileIsOpenedOnce(hasUnknownPicture: Bool) async throws {
        let bad = hasUnknownPicture ? try await QueueTestClips.shared.clipWithUnknownPicture(seconds: 30)
            : try await QueueTestClips.shared.soundOnly(seconds: 30)
        let server = try await TestVideoServer.start(serving: bad)
        defer { server.stop() }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              ["black": .direct(try server.url("ok"), fallback: try server.url("other"))])
        // With other ways switched on, the metadata is asked for once more, because it may know a film for one of them
        var configuration = PlaybackQueue.Configuration.quick
        configuration.methods = [.direct]
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "black"] + (0..<20).map { "b\($0)" }) }), library, configuration)
        queue.start()
        await eventually("noticed") { queue.next?.isUnavailable == true }
        #expect(queue.next?.isSetAside == true)
        #expect(server.behavioursSeen == ["ok"], "the same file from another address is no better")
        #expect(await library.lookupCount("black") == 1)
        queue.endSession()
    }
}
}
