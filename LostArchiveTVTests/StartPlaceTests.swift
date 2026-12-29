//
//  StartPlaceTests.swift
//  LostArchiveTVTests
//
//  A small preset or a short list shows the same video again and again. Each time it starts somewhere else.
//

import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct StartPlaceTests {
    /// Gives every lookup a start of its own, like the random one of the app, but the same in every run: one after the other they are at
    /// least a third of the possible places apart.
    private actor Starts {
        private var count = 0
        func next(_ seconds: Double) -> Double {
            count += 1
            return StartPositionPolicy.startPosition(duration: seconds, startsAtBeginning: false, share: (Double(count) * 0.618).truncatingRemainder(dividingBy: 1))
        }
    }

    @MainActor private struct Scene {
        let queue: PlaybackQueue
        let server: TestVideoServer
        let films: FilmScene?
        func end() {
            queue.endSession()
            server.stop()
        }
    }

    /// Home with a preset that holds nothing but these videos.
    private static func preset(_ names: [String]) -> RandomFeedSource {
        let counter = Counter((0..<400).map { names[$0 % names.count] })
        return RandomFeedSource(retryDelay: 0.05) { count, _, _ in await counter.take(count) }
    }

    private static func list(_ names: [String]) -> ListFeedSource { ListFeedSource(items: { identifiers(names) }) }

    /// - Parameters:
    ///   - start: the same for every lookup, as for a favorite. Nil is a new one for each.
    ///   - stated: the length by the metadata, when it is not that of the film.
    private func scene(_ source: FeedSource, method: PlaybackMethod = .direct, start: Double? = nil, behaviour: String = "ok", stated: Double? = nil,
                       seconds clip: Double = 120, picks: StartPlaces? = nil,
                       configure: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> Scene {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: clip))
        let long = method == .direct ? nil : try await RepeatedFilm.long()
        let films = if let long { try await FilmScene(content: long.data) } else { FilmScene?.none }
        let mirror = try films?.web.url(), seconds = long?.seconds ?? clip, starts = Starts()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: "\(stated ?? seconds)")
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        if let films {
            configuration.films = films.films
            configuration.methods = [.direct, method]
        }
        configure(&configuration)
        let queue = PlaybackQueue(source: source, configuration: configuration, connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier, url = try server.url(behaviour, "\(name).mp4")
            let way = mirror.map { PlaybackSource.stored(file: file, method: method, mirrors: [$0], download: $0) } ?? .direct(file: file, url: url, download: url)
            let place = if let start { start } else if let picks {
                StartPositionPolicy.startPosition(duration: seconds, startsAtBeginning: false,
                                                  share: picks.share(for: name, seconds: StartPositionPolicy.latestStart(duration: seconds)))
            } else { await starts.next(seconds) }
            let video = CachedVideo(identifier: name, collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: way.downloadURL, asset: way.asset, startPosition: place, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: [way])
        }
        return Scene(queue: queue, server: server, films: films)
    }

    /// Where the video on screen began to play.
    private func landing(_ queue: PlaybackQueue) async throws -> (slot: QueueSlot, start: Double) {
        await eventually("plays") { queue.isPlayingCurrent && queue.current?.isReady == true && queue.current?.lastReading != nil }
        let slot = try #require(queue.current), player = try #require(slot.player)
        let time = player.currentTime().seconds
        #expect(time > slot.startTime - 1.1 && time < slot.startTime + 6, "The player is at \(time) and not at \(slot.startTime)")
        return (slot, slot.startTime)
    }

    /// Swipes on, and checks that every video starts where its own lookup said, or at the keyframe next to that.
    private func swipe(_ queue: PlaybackQueue, times: Int) async throws {
        var last: [String: Double] = [:]
        for step in 0..<times {
            let (slot, start) = try await landing(queue), own = try #require(slot.video?.startPosition)
            #expect(start > own - 2.1 && start < own + 2.1, "\(slot.identifier) at step \(step): \(start) instead of \(own)")
            if let before = last[slot.identifier] { #expect(abs(start - before) > 1, "\(slot.identifier) at step \(step): \(start) again") }
            last[slot.identifier] = start
            await eventually("the next one is there before the swipe") { queue.ahead.first?.isReady == true && queue.ahead.prefix(5).allSatisfy(\.isSwipeReady) }
            #expect(queue.playerCount <= queue.configuration.mostPlayers)
            queue.advance()
        }
    }

    // MARK: - Somewhere else every time

    /// The report of the owner: from the third time on, the only video of a preset always started at the same place.
    @Test func onlyVideoOfAPreset_startsSomewhereElseEveryTime() async throws {
        let scene = try await scene(Self.preset(["only"]))
        defer { scene.end() }
        scene.queue.start()
        try await swipe(scene.queue, times: 12)
    }

    @Test func fiveVideosOfAPreset_startSomewhereElseInEveryRound() async throws {
        let scene = try await scene(Self.preset((0..<5).map { "v\($0)" }))
        defer { scene.end() }
        scene.queue.start()
        try await swipe(scene.queue, times: 20)
    }

    /// Search and Similar begin again at the top.
    @Test func shortList_startsSomewhereElseInEveryRound() async throws {
        let scene = try await scene(Self.list(["a", "b", "c"]))
        defer { scene.end() }
        scene.queue.start()
        try await swipe(scene.queue, times: 12)
    }

    /// All of them are one film with one session.
    @Test(arguments: [PlaybackMethod.indexed, .packagedCopy]) func storedFilm_startsSomewhereElseEveryTime(method: PlaybackMethod) async throws {
        #if !canImport(Packager)
        if method == .packagedCopy { return }
        #endif
        let scene = try await scene(Self.preset(["only"]), method: method)
        defer { scene.end() }
        scene.queue.start()
        try await swipe(scene.queue, times: 10)
        #expect(scene.films?.films.count == 1)
        #expect(scene.queue.allSlots.allSatisfy { $0.attempts == 0 && ($0.isStored || $0.source == nil) })
    }

    // MARK: - The way back

    @Test func goingBack_leadsToWhereTheVideoWasLeft_andForwardAgainToo() async throws {
        let scene = try await scene(Self.preset(["only"])), queue = scene.queue
        defer { scene.end() }
        queue.start()
        var left: [(slot: QueueSlot, place: Double)] = []
        for _ in 0..<5 {
            let (slot, start) = try await landing(queue)
            await eventually("watched") { (slot.lastReading?.time ?? 0) > start + 1 && queue.ahead.first?.isReady == true }
            queue.advance()
            left.append((slot, slot.player?.currentTime().seconds ?? -1))
        }
        for visit in left.reversed() {
            #expect(queue.goBack() === visit.slot)
            let start = try await landing(queue).slot.player?.currentTime().seconds ?? -1
            #expect(start > visit.place - 1.1 && start < visit.place + 2, "\(start) instead of \(visit.place)")
        }
        for visit in left.dropFirst() {
            #expect(queue.advance() === visit.slot)
            let start = try await landing(queue).slot.player?.currentTime().seconds ?? -1
            #expect(start > visit.place - 1.1 && start < visit.place + 4, "\(start) instead of \(visit.place)")
        }
    }

    /// The list changed while it was on screen. A video that comes up in the new order starts anew, although the user has seen it before.
    @Test func changedList_doesNotPutAVisitedVideoAhead() async throws {
        // Longer than what is planned, so that the only places for `a`, `b` and `c` are the ones that were visited
        let others = (0..<60).map { "e\($0)" }
        var names = ["a", "b", "c", "d"] + others
        let source = ListFeedSource(items: { identifiers(names) }), scene = try await scene(source), queue = scene.queue
        defer { scene.end() }
        queue.start()
        for _ in 0..<3 {
            _ = try await landing(queue)
            await eventually("next") { queue.ahead.first?.isReady == true }
            queue.advance()
        }
        _ = try await landing(queue)
        let seen = queue.behind
        #expect(queue.current?.identifier == "d" && seen.count == 3)
        names = ["d", "a", "b", "c"] + others
        source.itemsDidChange()
        await eventually("in the new order") { queue.behind.isEmpty && queue.ahead.first?.identifier == "a" }
        #expect(!queue.ahead.contains { slot in slot.isVisited || seen.contains { $0 === slot } })
        await eventually("next") { queue.ahead.first?.isReady == true }
        queue.advance()
        let (slot, start) = try await landing(queue), own = try #require(slot.video?.startPosition)
        #expect(abs(start - own) < 2.1, "\(start) instead of \(own)")
    }

    // MARK: - The same place every time

    /// In the second round a favorite started where it was left in the first. All rounds still load it once.
    @Test(arguments: [40.0, 0]) func videoWithAFixedStart_startsThereInEveryRound_andLoadsOnce(start: Double) async throws {
        // A small stock, so that the later rounds are not looked up before the first one was watched
        let scene = try await scene(Self.list(["a", "b"]), start: start) {
            $0.primeDepth = 4; $0.primeOther = 2; $0.flickExtra = 0; $0.roomyExtra = 0; $0.extraResolved = 0
        }, queue = scene.queue
        defer { scene.end() }
        queue.start()
        var assets = Set<ObjectIdentifier>(), kept: [AVURLAsset] = []
        for step in 0..<10 {
            let (slot, place) = try await landing(queue)
            #expect(abs(place - start) < 1.1, "\(place) at step \(step)")
            await eventually("watched") { (slot.lastReading?.time ?? 0) > place + 1.5 && queue.ahead.prefix(4).allSatisfy(\.isSwipeReady) }
            for asset in queue.allSlots.filter(\.holdsData).compactMap({ $0.video?.asset }) where assets.insert(ObjectIdentifier(asset)).inserted { kept.append(asset) }
            queue.advance()
        }
        // The one on screen shares nothing, so the first round can load a video twice
        #expect(assets.count <= 4, "\(assets.count) loads of two videos")
    }

    /// The list of pieces says where a player begins, and that is the place that the film was last prepared for.
    @Test func packagedFilm_thatStartsAtTheBeginning_doesSoAlsoAfterTheWayBack() async throws {
        #if canImport(Packager)
        let scene = try await scene(Self.preset(["only"]), method: .packagedCopy, start: 0), queue = scene.queue
        defer { scene.end() }
        queue.start()
        for step in 0..<4 {
            let (slot, place) = try await landing(queue)
            #expect(place < 0.1, "\(place) at step \(step)")
            await eventually("watched") { (slot.lastReading?.time ?? 0) > 2 && queue.ahead.prefix(4).allSatisfy(\.isSwipeReady) }
            queue.advance()
        }
        _ = try await landing(queue)
        let session = try #require(queue.current?.session), slot = try #require(queue.ahead.first)
        // Another place in the feed is being made for the middle of the film, and this one has to wait for its turn
        queue.park(slot)
        let other = Task { for place in stride(from: 1000.0, to: 5000, by: 500) { _ = try await session.reopened(at: place) } }
        try await Task.sleep(for: .milliseconds(20))
        queue.createPlayer(slot)
        await eventually("ready") { slot.isReady }
        try await other.value
        #expect((slot.player?.currentTime().seconds ?? -1) < 0.5, "\(slot.player?.currentTime().seconds ?? -1)")
        queue.advance()
        #expect(try await landing(queue).start < 0.1)
        #endif
    }

    // MARK: - What it costs

    /// Each place has its own data now, so the limits have to hold as in a feed of many videos.
    @Test(arguments: [1, 60]) func smallPreset_staysWithinTheMemory_likeALargeOne_overManySwipes(videos: Int) async throws {
        let most: Int64 = 60_000_000, scene = try await scene(Self.preset((0..<videos).map { "v\($0)" })) { $0.mostBytes = most }, queue = scene.queue
        defer { scene.end() }
        queue.start()
        var largest: Int64 = 0
        for _ in 0..<50 {
            await eventually("next") { queue.current?.isReady == true && queue.ahead.first?.isReady == true }
            largest = max(largest, queue.heldBytes)
            #expect(queue.playerCount <= queue.configuration.mostPlayers)
            queue.advance()
        }
        // A quarter more is allowed. On top come the loads that are on their way when the plan changes: this server sends each of the ten
        // players the whole clip at once, about 7 MB. Without a limit, all 50 together would hold six times as much.
        #expect(largest > most / 2 && largest < most * 2, "\(largest)")
        #expect(queue.behind.count == 50)
    }

    /// An index of 96 MB must not be loaded for each place. A few places have one asset, and then it is large enough.
    @Test func recordingOfManyHours_sharesItsIndex() async throws {
        let scene = try await scene(Self.preset(["only"]), stated: 40_000), queue = scene.queue
        defer { scene.end() }
        queue.start()
        for step in 0..<8 {
            let (slot, start) = try await landing(queue), own = try #require(slot.video?.startPosition)
            #expect(abs(start - own) < 2.1, "\(start) instead of \(own) at step \(step)")
            await eventually("stocked") { queue.ahead.prefix(8).allSatisfy(\.isSwipeReady) }
            #expect(Set(queue.ahead.prefix(8).compactMap { $0.video.map { ObjectIdentifier($0.asset) } }).count <= 4)
            queue.advance()
        }
    }

    /// The videos that come next need the index, and not those that the user saw long ago. Slots that are gone take no place.
    @Test func indexOfALongRecording_goesToTheNearestOnTheWay() async throws {
        let scene = try await scene(Self.preset(["only"]), stated: 40_000), queue = scene.queue
        defer { scene.end() }
        queue.start()
        for _ in 0..<5 {
            _ = try await landing(queue)
            await eventually("stocked") { queue.ahead.prefix(8).allSatisfy(\.isSwipeReady) }
            queue.advance()
        }
        _ = try await landing(queue)
        await eventually("next") { queue.ahead.first?.isReady == true }
        let next = try #require(queue.ahead.first), asset = try #require(next.video?.asset)
        for slot in queue.behind + queue.ahead.dropFirst() {
            queue.park(slot)
            slot.releaseData()
        }
        queue.shareData()
        #expect(queue.ahead.dropFirst().prefix(2).allSatisfy { $0.video?.asset === asset })
        #expect(!queue.behind.contains { $0.video?.asset === asset })
        #expect(queue.allSlots.filter { $0.video?.asset === asset }.count == 4)
    }

    /// Every place brings bytes into the asset that all of them use, and they stay there when the slot that brought them is gone.
    @Test func bytesOfASharedAsset_areThoseOfAllItsPlaces() async throws {
        let scene = try await scene(Self.preset(["only"]), behaviour: "paced-2000000", stated: 40_000, seconds: 600), queue = scene.queue
        defer { scene.end() }
        queue.start()
        _ = try await landing(queue)
        await eventually("stocked") { queue.ahead.prefix(8).allSatisfy(\.isSwipeReady) }
        var groups: [ObjectIdentifier: [QueueSlot]] = [:]
        for slot in queue.allSlots where slot.holdsData { if let asset = slot.video?.asset { groups[ObjectIdentifier(asset), default: []].append(slot) } }
        #expect(groups.values.contains { $0.count > 1 } && groups.values.allSatisfy { $0.count <= 4 }, "\(groups.values.map(\.count))")
        let sent = Double(scene.server.sentBytes(path: "/paced-2000000/only.mp4")), held = Double(queue.heldBytes)
        #expect(held > sent * 0.7 && held < sent * 1.1, "\(held) of \(sent)")

        let shared = try #require(groups.values.max { $0.count < $1.count }), before = queue.heldBytes(of: shared)
        let most = try #require(shared.filter { $0 !== queue.current }.max { $0.heldBytes < $1.heldBytes })
        queue.park(most)
        most.releaseData()
        #expect(queue.heldBytes(of: shared.filter { $0 !== most }) >= before)
    }

    // MARK: - Faster than loading

    /// Loads the first few and then nothing more, for a user who does not wait for that.
    private func stuck(_ source: FeedSource, borrowsWithin: Double = 3) async throws -> Scene {
        let scene = try await scene(source, behaviour: "flaky-3000000") {
            $0.primeDepth = 5; $0.primeOther = 8; $0.flickExtra = 0; $0.roomyExtra = 0; $0.stallDeadline = 30; $0.directStallDeadline = 30
            $0.borrowsWithin = borrowsWithin
        }
        scene.queue.start()
        _ = try await landing(scene.queue)
        await eventually("stocked") { scene.queue.ahead.prefix(5).allSatisfy(\.isSwipeReady) }
        scene.server.isCutOff = true
        return scene
    }

    @Test func quickFlicks_borrowTheOldestPlace_andOwnPlacesComeBack() async throws {
        let scene = try await stuck(Self.preset(["only"])), queue = scene.queue
        defer { scene.end() }
        var shown: [Double] = [queue.current?.firstStart ?? -1], borrowed = 0
        for step in 0..<20 {
            let own = queue.ahead.first?.video?.startPosition
            queue.advance()
            let slot = try #require(queue.current), start = slot.firstStart
            #expect(slot.isSwipeReady, "Nothing to show at step \(step)")
            if start != own {
                borrowed += 1
                // Longest ago: none of the others was shown before the last time of this one
                let last = Dictionary(shown.enumerated().map { ($1, $0) }, uniquingKeysWith: max)
                #expect(start == last.min { $0.value < $1.value }?.key, "\(start) at step \(step) after \(shown)")
            }
            shown.append(start)
            // Where one was left is a little later each time
            let place = try await landing(queue).start
            #expect(place > start - 2.1 && place < start + 8, "\(place) instead of \(start) at step \(step)")
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(borrowed >= 8, "\(borrowed) borrowed")

        scene.server.isCutOff = false
        await eventually("loading keeps up again", within: 30) { queue.ahead.prefix(3).allSatisfy(\.isSwipeReady) }
        for _ in 0..<3 {
            let own = try #require(queue.ahead.first?.video?.startPosition)
            queue.advance()
            let start = try await landing(queue).start
            #expect(abs(start - own) < 2.1 && !shown.contains(own))
        }
    }

    /// Whoever watches gets a new place, although it has to load.
    @Test func slowerSwipe_neverBorrows() async throws {
        let scene = try await stuck(Self.preset(["only"]), borrowsWithin: 0.5), queue = scene.queue
        defer { scene.end() }
        for _ in 0..<9 {
            try await Task.sleep(for: .milliseconds(600))
            let own = queue.ahead.first?.video?.startPosition
            queue.advance()
            #expect(own == nil || queue.current?.video?.startPosition == own)
        }
        #expect(queue.current?.isSwipeReady == false, "The stock was too large for this test")
        #expect(PlaybackQueue.Configuration().borrowsWithin < 4)
    }

    /// Other videos have nothing to lend.
    @Test func quickFlicks_borrowOnlyFromTheSameVideo_andNeverForAFixedStart() async throws {
        let scene = try await stuck(Self.preset((0..<40).map { "v\($0)" })), queue = scene.queue
        defer { scene.end() }
        for _ in 0..<9 {
            let own = queue.ahead.first?.video?.startPosition
            queue.advance()
            #expect(own == nil || queue.current?.video?.startPosition == own)
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// A favorite, or a video that begins at 0, comes round again before it has loaded. It borrows as well, but never the place where
    /// the user left it.
    @Test(arguments: [40.0, 0]) func quickFlicks_startAFavoriteAtItsPlace_andNotWhereItWasLeft(start: Double) async throws {
        // The stock is so small that the second round is not loaded in time, and the first one is too large to be shared. The list is so
        // long that the first one has lost its player by then.
        let names = ["a", "b", "c", "d", "e", "f"], scene = try await scene(Self.list(names), start: start, behaviour: "flaky-3000000") {
            $0.primeDepth = 2; $0.primeOther = 2; $0.flickExtra = 0; $0.roomyExtra = 0; $0.stallDeadline = 30; $0.directStallDeadline = 30
            $0.fullBytes = 500_000; $0.slimsAfter = 60; $0.settledAfter = 60
        }, queue = scene.queue
        defer { scene.end() }
        queue.start()
        let (first, began) = try await landing(queue)
        await eventually("watched") { (first.lastReading?.time ?? 0) > began + 4 && queue.ahead.prefix(3).allSatisfy(\.isSwipeReady) }
        #expect(!(queue.behind + queue.ahead).contains { $0.isSameVideo(as: first) && $0.holdsData }, "Another round could lend its place")
        scene.server.isCutOff = true
        for _ in names {
            queue.advance()
            try await Task.sleep(for: .milliseconds(300))
        }
        let slot = try #require(queue.current)
        #expect(first.player == nil && first.isPrimed)
        #expect(slot.isSameVideo(as: first) && slot !== first && (first.resumeTime ?? 0) > began + 3)
        #expect(slot.isPrimed || slot.isReady, "It had nothing to start from")
        #expect(abs(slot.startTime - start) < 1.1, "\(slot.startTime)")
        #expect(abs(try await landing(queue).start - start) < 1.1)
    }

    /// Nobody can use what the video on screen has loaded once that is too much. Its next round must not wait for the end of it.
    @Test func videoWithAFixedStart_loadsForTheNextRound_whileItIsOnScreen() async throws {
        let scene = try await scene(Self.list(["a", "b", "c", "d"]), start: 40) { $0.fullBytes = 500_000; $0.slimsAfter = 60; $0.settledAfter = 60 }
        defer { scene.end() }
        scene.queue.start()
        let (slot, _) = try await landing(scene.queue)
        await eventually("the next round is loaded") { scene.queue.ahead.count > 3 && scene.queue.ahead[3].isSwipeReady }
        #expect(scene.queue.current === slot && scene.queue.ahead[3].isSameVideo(as: slot))
    }

    // MARK: - Short videos

    /// With the places that the app chooses, not evenly spaced ones.
    @Test func shortVideo_startsApartFromTheTimeBefore_withTheChoiceOfTheApp() async throws {
        let scene = try await scene(Self.preset(["only"]), seconds: 60, picks: StartPlaces()), queue = scene.queue
        defer { scene.end() }
        queue.start()
        var before: (number: Int, start: Double)?, pairs = 0
        for step in 0..<10 {
            let (slot, start) = try await landing(queue)
            // At the start of the feed those that load first are shown first
            if let before, slot.number == before.number + 1 {
                pairs += 1
                #expect(abs(start - before.start) > 2.5, "\(start) after \(before) at step \(step)")
            }
            before = (slot.number, start)
            await eventually("next") { queue.ahead.prefix(3).allSatisfy(\.isSwipeReady) }
            queue.advance()
        }
        #expect(pairs >= 3)
    }

    // MARK: - Where the data begins

    /// The user is there before it has loaded. It begins at a keyframe, which can be after the place that was asked for.
    @Test func placeWhereTheDataBegins_isTheKeyframe_alsoWhenTheUserIsThereFirst() async throws {
        let scene = try await scene(Self.list(["a", "b"]), start: 40.6, behaviour: "slow-0.5"), queue = scene.queue
        defer { scene.end() }
        queue.start()
        let from = try #require(try await landing(queue).slot.loadedFrom)
        // The other one is the same film, and had the time to get ready
        await eventually("next") { queue.ahead.first?.isReady == true }
        let keyframe = try #require(queue.ahead.first).startTime
        #expect(abs(from - keyframe) < 0.05 && abs(keyframe - 40.6) > 0.05, "\(from) and \(keyframe)")
    }

    // MARK: - One film for all

    /// The stock waits while the film makes pieces for a player. When that ended without a change for the player, nobody said so.
    @Test func stockGoesOn_afterAPlayerHadToWaitForNothing() async throws {
        let scene = try await scene(Self.preset(["only"]), method: .indexed), queue = scene.queue
        defer { scene.end() }
        queue.start()
        _ = try await landing(queue)
        await eventually("stocked") { queue.ahead.prefix(10).allSatisfy(\.isSwipeReady) && !queue.allSlots.contains(where: \.isLoading) }
        let session = try #require(queue.current?.session), next = try #require(queue.ahead.first), far = queue.ahead[7]
        // Somebody else has the turn, so the next one is ready long before it is its turn
        let place = OSAllocatedUnfairLock(initialState: 5000.0), isOver = OSAllocatedUnfairLock(initialState: false)
        let other = Task { while !isOver.withLock({ $0 }) { _ = try await session.reopened(at: place.withLock { $0 -= 10; return $0 }) } }
        // Nothing moves in front of it
        queue.setInteracting(true)
        queue.park(next)
        next.releaseData()
        far.releaseData()
        far.isPrimed = false
        queue.update()
        await eventually("ready") { next.isReady }
        isOver.withLock { $0 = true }
        try await other.value
        await eventually("the stock goes on", within: 5) { far.isPrimed }
    }
}
}
