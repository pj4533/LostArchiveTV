//
//  EndStateTests.swift
//  LostArchiveTVTests
//
//  When the queue stops trying: with a proof, or with a need for something that this build does not have. Never for any
//  other reason, however often it fails.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct EndStateTests {
    fileprivate func list(_ names: [String]) -> ListFeedSource { ListFeedSource(items: { identifiers(names) }) }

    fileprivate func slot(_ name: String, in queue: PlaybackQueue) -> QueueSlot? { queue.allSlots.first { $0.identifier == name } }

    /// Home with one video that is always there and one in question.
    private func pair(_ name: String) -> RandomFeedSource {
        RandomFeedSource(retryDelay: 0.05) { count, _, _ in await identifiers((0..<count).map { $0 % 2 == 0 ? "fine" : name }) }
    }

    // MARK: - Pending

    /// The player says about such a page that it is a file of no known kind.
    @Test
    func maintenancePage_isRetried() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        let queue = makeQueue(list(["a", "odd", "b", "c"]), Library(good: good, ["odd": .plays([try server.url("page")])]))
        queue.start()
        await eventually("several rounds", within: 40) { (slot("odd", in: queue)?.waits ?? 0) >= 4 || slot("odd", in: queue)?.isUnavailable == true }
        #expect(slot("odd", in: queue)?.isUnavailable == false)
        server.isCutOff = false
        await eventually("plays after all", within: 30) { queue.next?.isReady == true }
        queue.endSession()
    }

    /// It has shown its picture, so this way of playing works. Damage at one place, or trouble of the device.
    @Test
    func videoThatHasPlayed_isNeverSetAside_forFailedDecoding() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.backoff = [0.01]
        let queue = makeQueue(list(["a", "odd", "b", "c"]), Library(good: try await QueueTestClips.shared.clip(seconds: 30)), configuration)
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        let odd = try #require(queue.next)
        for _ in 0..<20 {
            await eventually("has a player") { odd.player != nil }
            queue.playbackFailed(odd, .undecodable)
            #expect(!odd.isUnavailable)
        }
        await eventually("plays") { odd.isReady }
        queue.endSession()
    }

    // MARK: - Set aside

    /// No room to convert it now. There may be some when the user comes back to it.
    @Test
    func videoThatNeedsMemory_isTriedAgainOnLanding() async throws {
        let queue = makeQueue(list(["a", "big", "b"]), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        queue.end(try #require(queue.next), .setAside(.memory))
        #expect(queue.next?.isSetAside == true)
        queue.advance()
        await eventually("plays") { queue.current?.identifier == "big" && queue.isPlayingCurrent }
        queue.endSession()
    }

    // MARK: - Proven

    /// As at the Archive: a server refuses the file, and the permanent address leads to another one that does too. The others have
    /// loaded before the second look, so nothing shows whether the servers refuse this client, unless somebody asks.
    @Test(arguments: [false, true])
    func oneRefusedVideo_isGone_onlyWhileTheServersGiveOutOthers(refusesAll: Bool) async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [
            "odd": .direct(try server.url("status-403", "odd.mp4"), fallback: try server.url("leads/status-403", "odd.mp4")),
        ]
        for name in ["a", "b", "c", "d", "e"] {
            entries[name] = .direct(try server.url("refused", "\(name).mp4"), fallback: try server.url("leads/refused", "\(name).mp4"))
        }
        var configuration = PlaybackQueue.Configuration.quick
        // The others have loaded by then
        configuration.proof.gap = 3
        let queue = makeQueue(list(["a", "odd", "b", "c", "d", "e"]), Library(good: good, entries), configuration)
        queue.start()
        await eventually("the others are there", within: 3) {
            queue.isPlayingCurrent && ["b", "c", "d", "e"].allSatisfy { name in queue.allSlots.contains { $0.identifier == name && $0.isSwipeReady } }
        }
        // From here on they are asked for only one byte
        server.isCutOff = refusesAll
        // What they served so far must not count
        for key in Array(queue.evidence.keys) { queue.evidence[key] = nil }
        if refusesAll {
            await always("open", for: 9) { slot("odd", in: queue)?.isUnavailable == false }
        } else {
            await eventually("proven") { slot("odd", in: queue)?.isUnavailable == true }
            #expect(slot("odd", in: queue)?.proven == .goneEverywhere(statuses: [403]))
            #expect(SlotStatusView.explanation(slot("odd", in: queue)?.state ?? .idle) == "This video is no longer available on Archive.org")
        }
        queue.endSession()
    }

    @Test(arguments: [true, false])
    func itemWithoutAnyAnswer_isGone_onlyWhenTheServiceWorksForAnother(works: Bool) async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.inspector = .isolated { if works { $0.noteMetadata(of: "another") } }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["odd": .fails(.itemMissing)])
        let queue = makeQueue(list(["a", "odd", "b", "c"]), library, configuration)
        let start = Date()
        queue.start()
        if works {
            await eventually("proven") { queue.next?.proven == .takenDown }
            #expect(Date().timeIntervalSince(start) >= 0.5)
        } else {
            await always("open", for: 4) { queue.next?.isUnavailable == false }
        }
        queue.endSession()
    }

    // MARK: - Home

    @Test
    func wrongVerdictInHome_isForgottenOnReturn() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        let queue = makeQueue(pair("odd"), Library(good: good, ["odd": .plays([try server.url("lost")])]))
        queue.start()
        await eventually("proven") { queue.unplayable["odd"] != nil }
        server.isCutOff = false
        await always("not asked for again", for: 1) { !queue.allSlots.contains { $0.identifier == "odd" && !$0.isUnavailable } }
        queue.setInBackground(true)
        queue.setInBackground(false)
        await eventually("offered again, and plays") {
            // Enough others are planned already
            if queue.next?.isReady == true { queue.advance() }
            return queue.allSlots.contains { $0.identifier == "odd" && ($0.isReady || $0.isPrimed) }
        }
        #expect(queue.unplayable.isEmpty)
        queue.endSession()
    }

    /// Nearly everything of a preset was taken down. New ones are asked for slowly, and still there is always a page to swipe to.
    @Test
    func manyGoneVideos_neverRefuseASwipe() async throws {
        let gone = Dictionary(uniqueKeysWithValues: (1..<400).map { ("v\($0)", Library.Entry.fails(.itemIsDark)) })
        var configuration = PlaybackQueue.Configuration.quick
        configuration.backoff = [2]
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), gone)
        let queue = makeQueue(countingSource(), library, configuration)
        queue.start()
        await eventually("held") {
            queue.current?.identifier == "v0" && queue.planHold != nil && queue.ahead.count == 1 && queue.next?.state == .waiting
        }
        let before = await library.lookups.count
        await always("a page ahead", for: 1) { queue.canAdvance && queue.next != nil }
        #expect(await library.lookups.count == before, "nothing is asked for during the hold")
        for _ in 0..<8 {
            #expect(queue.planHold == nil || queue.ahead.count == 1)
            #expect(queue.advance() != nil)
            try await Task.sleep(for: .milliseconds(60))
            #expect(queue.canAdvance)
        }
        // The user landed on it, so it is looked up at once
        await eventually("asked for", within: 1) { queue.current?.state != .waiting && queue.current?.identifier != "v0" }
        queue.endSession()
    }

    /// An item can hold a video of another kind besides good ones.
    @Test
    func oneVideoOfAnItem_doesNotSpeakForTheOthers() async throws {
        let queue = makeQueue(countingSource(), Library(good: try await QueueTestClips.shared.clip(seconds: 30)))
        queue.start()
        await eventually("ready") { queue.readyAhead(3) }
        let slot = queue.ahead[1], video = try #require(slot.video)
        slot.video = CachedVideo(identifier: video.identifier, collection: video.collection, metadata: video.metadata, mp4File: video.mp4File,
                                 videoURL: video.videoURL, asset: video.asset, startPosition: 0, addedToFavoritesAt: nil, totalFiles: 2)
        queue.end(slot, .setAside(.method([.packagedConvert])))
        #expect(queue.unplayable.isEmpty && queue.endedVideos[slot.identifier]?.count == 1)
        queue.endSession()
    }

    /// Videos with trouble do not fill the queue, and are not lost either.
    @Test
    func manyWaitingVideos_makeRoom_andComeAgain() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let stuck = (0..<9).map { "stuck\($0)" }
        let library = Library(good: good, Dictionary(uniqueKeysWithValues: stuck.map { ($0, .fails(.server(503))) }))
        var configuration = PlaybackQueue.Configuration.quick
        configuration.putsBackAfter = 0.5
        let counter = Counter(["v0"] + stuck)
        let source = RandomFeedSource(retryDelay: 0.05, returnDelays: (3, 3)) { count, _, _ in await counter.take(count) }
        let queue = makeQueue(source, library, configuration)
        queue.start()
        func waiting() -> Set<String> { Set(queue.ahead.map(\.identifier).filter(stuck.contains)) }
        await eventually("all have trouble") { waiting().count > 6 }
        var seen = Set<String>()
        for _ in 0..<60 where waiting().count > 6 || seen.isEmpty {
            seen.formUnion(waiting())
            for slot in queue.ahead.filter(\.isReady).prefix(1) where queue.next === slot { queue.advance() }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(waiting().count <= 6)
        let gone = Set(stuck).subtracting(waiting())
        #expect(!gone.isEmpty && queue.unplayable.isEmpty)
        for name in stuck { await library.set(name, .plays([good])) }
        await eventually("offered again") {
            if queue.next?.isReady == true { queue.advance() }
            return !gone.isDisjoint(with: queue.allSlots.filter { $0.isReady || $0.isPrimed }.map(\.identifier))
        }
        queue.endSession()
    }
}
}

extension WaitingSuites {
/// The queue gets time enough for a wrong verdict.
@MainActor
struct EndStateWaitTests {
    private let base = QueueSuites.EndStateTests()

    @Test(arguments: [PlaybackFailure.unknown("AVFoundationErrorDomain_-11800"), .server(500), .fileMissing])
    func lookupErrors_neverMakeAVideoUnavailable(failure: PlaybackFailure) async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["odd": .fails(failure)])
        let queue = makeQueue(base.list(["a", "odd", "b", "c"]), library)
        queue.start()
        await eventually("asked often", within: 25) { (base.slot("odd", in: queue)?.attempts ?? 0) >= 20 || base.slot("odd", in: queue)?.isUnavailable == true }
        #expect(base.slot("odd", in: queue)?.isUnavailable == false)
        await library.set("odd", .plays([library.good]))
        await eventually("plays after all") { queue.next?.identifier == "odd" && queue.next?.isReady == true }
        queue.endSession()
    }

    /// Whatever the player and the servers say, however often: alone it proves nothing.
    @Test(arguments: [PlaybackFailure.timedOut, .server(503), .badAnswer, .unknown("x"), .refused(403), .wrongMethod, .undecodable, .decodeFailed, .noPicture])
    func everyFailure_sixtyRounds_noProof(failure: PlaybackFailure) async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.backoff = [0.01]
        configuration.stallDeadline = 60
        // One byte at a time: the file is there, and the player never gets far enough to say something itself
        let url = try server.url(failure == .refused(403) ? "status-403" : "paced-1")
        let queue = makeQueue(base.list(["a", "odd", "b", "c"]), Library(good: good, ["odd": .plays([url])]), configuration)
        queue.start()
        let odd = try #require(base.slot("odd", in: queue))
        for _ in 0..<60 where !odd.isUnavailable {
            await eventually("tried again") { odd.player != nil || odd.isUnavailable }
            queue.playbackFailed(odd, failure)
        }
        #expect(odd.proven == nil)
        #expect(odd.isSetAside == (failure.subject == .method), "\(odd.state)")
        queue.endSession()
    }

    /// 4:4:4, which needs another way to play. The list is short, so the film is in the queue several times.
    @Test
    func kindWithoutAMethod_isSetAside_notLoadedAgain() async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("h264-444"))
        defer { server.stop() }
        let library = Library(good: try QueueTestClips.file("ordinary"), ["odd": .plays([try server.url("ok", "odd.mp4")])])
        let queue = makeQueue(base.list(["a", "odd", "b"]), library)
        queue.start()
        await eventually("noticed") { queue.next?.isUnavailable == true }
        #expect(queue.next?.isSetAside == true && SlotStatusView.explanation(queue.next?.state ?? .idle) == "This video cannot be played")
        let requests = server.requestCount("ok")
        await always("everywhere", for: 5) { queue.next?.isSetAside == true }
        // The app was away, and the network changed. Neither makes the film another one.
        queue.setInBackground(true)
        queue.setInBackground(false)
        queue.revalidate()
        for _ in 0..<7 {
            queue.advance()
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(server.requestCount("ok") == requests, "loaded once, in \(requests) requests")
        let known = queue.allSlots.filter { $0.identifier == "odd" && $0.video != nil }
        #expect(!known.isEmpty && !known.contains { !$0.isSetAside })
        #expect(known.allSatisfy { !$0.holdsData && $0.heldBytes == 0 }, "what it downloaded takes no memory from the others")

        // Somebody asks for it
        queue.revalidate(everything: true)
        await eventually("examined again") { server.requestCount("ok") > requests }
        queue.endSession()
    }

    /// A client that is blocked gets 403 for everything, sooner or later also between two answers that work.
    @Test
    func everythingRefused_provesNothing() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        server.isCutOff = true
        var entries: [String: Library.Entry] = [:]
        for index in 0..<200 { entries["v\(index)"] = .plays([try server.url(index % 3 == 2 ? "ok" : "refused", "v\(index).mp4")]) }
        let queue = makeQueue(countingSource(), Library(good: good, entries))
        queue.start()
        await eventually("known to be blocked") { server.requestCount("refused") > 20 }
        for _ in 0..<60 {
            #expect(queue.unplayable.isEmpty && !queue.allSlots.contains(where: \.isUnavailable))
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await queue.configuration.inspector.isBlocked)
        let refused = queue.allSlots.filter { $0.attempts > 0 && !$0.isReady }
        #expect(refused.count > 3)
        server.isCutOff = false
        queue.revalidate()
        await eventually("they play", within: 30) { refused.filter { $0.video != nil && ($0.isSwipeReady || $0.isReady) }.count >= 3 }
        queue.endSession()
    }

    /// The metadata of the only video in a preset was asked for 109 times in 90 s.
    @Test(arguments: [PlaybackFailure.itemIsDark, .itemMissing, .server(503)])
    func onlyVideoOfAPreset_isNotAskedForWithoutEnd(failure: PlaybackFailure) async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.backoff = PlaybackQueue.Configuration().backoff
        configuration.proof = Proof.Rules()
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["odd": .fails(failure)])
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in await identifiers(Array(repeating: "odd", count: count)) }
        let queue = makeQueue(source, library, configuration)
        queue.start()
        try await Task.sleep(for: .seconds(8))
        let count = await library.lookupCount("odd")
        #expect(count <= (failure == .itemIsDark ? 1 : 5), "\(count) lookups")
        #expect(queue.unplayable.isEmpty == (failure != .itemIsDark))
        queue.endSession()
    }
}
}
