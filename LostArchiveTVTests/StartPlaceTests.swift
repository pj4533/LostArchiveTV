//
//  StartPlaceTests.swift
//  LostArchiveTVTests
//
//  A small preset or a short list shows the same video again and again. Each time it starts somewhere else.
//

import AVFoundation
import Foundation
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
                       configure: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> Scene {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        let long = method == .direct ? nil : try await RepeatedFilm.long()
        let films = if let long { try await FilmScene(content: long.data) } else { FilmScene?.none }
        let mirror = try films?.web.url(), seconds = long?.seconds ?? 120, starts = Starts()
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
            let place = if let start { start } else { await starts.next(seconds) }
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
    @Test func onlyVideoOfAPreset_staysWithinTheMemory_overManySwipes() async throws {
        let most: Int64 = 60_000_000, scene = try await scene(Self.preset(["only"])) { $0.mostBytes = most }, queue = scene.queue
        defer { scene.end() }
        queue.start()
        var largest: Int64 = 0
        for _ in 0..<50 {
            await eventually("next") { queue.current?.isReady == true && queue.ahead.first?.isReady == true }
            largest = max(largest, queue.heldBytes)
            #expect(queue.playerCount <= queue.configuration.mostPlayers)
            queue.advance()
        }
        // A quarter more is allowed, and loads that are on their way when the plan changes come on top. Without a limit, all 50 together
        // would hold five times as much.
        #expect(largest > most / 2 && largest <= most / 2 * 3, "\(largest)")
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
            #expect(Set(queue.ahead.prefix(8).compactMap { $0.video.map { ObjectIdentifier($0.asset) } }).count <= 2)
            queue.advance()
        }
    }
}
}
