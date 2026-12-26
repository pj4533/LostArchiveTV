//
//  RowLoadTests.swift
//  LostArchiveTVTests
//
//  What a tap on a list row finds, when it comes before the row is ready.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct RowLoadTests {
    private func row(_ name: String) -> ArchiveIdentifier { ArchiveIdentifier(identifier: name, collection: "test") }

    private func makeRows(_ library: Library) -> RowPreparer {
        let rows = RowPreparer { try await library.resolve($0) }
        rows.delay = 0.05
        rows.isThrottled = { false }
        return rows
    }

    private func list(_ library: Library, _ names: String, rivalAfter: Double = 60) throws -> SearchViewModel {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        configuration.rivalAfter = rivalAfter
        let model = SearchViewModel(favoritesManager: try .isolated(), configuration: configuration,
                                    connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { try await library.resolve($0) }
        model.rows.delay = 0.05
        model.rows.isThrottled = { false }
        model.searchResults = identifiers(names.map { String($0) }).map { SearchResult(identifier: $0, score: 1, metadata: [:]) }
        return model
    }

    // MARK: - A tap while it loads

    /// The player of the row plays on. A new one would ask the server again, and wait for every answer once more.
    @Test
    func tapWhileARowLoads_goesOnWithTheSamePlayer() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let library = Library(good: clip, ["b": .plays([try server.url("paced-60000", "b.mp4")])], startPosition: 12)
        let model = try list(library, "abcdefghijklmnop")
        model.rows.rowAppeared(row("b"))
        await eventually("on its way") { server.sentBytes(path: "/paced-60000/b.mp4") > 60_000 && model.rows.primingRows == ["b"] }
        let player = try #require(model.rows.player(of: "b"))
        model.play(at: 1)
        #expect(model.feedQueue.current?.player === player, "no wait for anything")
        await eventually("plays") { model.feedQueue.current?.isReady == true && model.feedQueue.isPlayingCurrent }
        #expect(model.feedQueue.current?.player === player)
        #expect(model.feedQueue.current?.attempts == 0 && (model.feedQueue.current?.startTime ?? 0) > 1.9)
        #expect(player.isMuted == false)
        #expect(await library.lookupCount("b") == 1)
        model.close()
        await eventually("let go of") { player.currentItem == nil }
    }

    /// Before the file is open, the seek is still on its way too.
    @Test
    func tapBeforeTheServerHasAnswered_doesNotAskAgain() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let library = Library(good: clip, ["b": .plays([try server.url("slow-0.8", "b.mp4")])], startPosition: 12)
        let model = try list(library, "abcdefghijklmnop")
        model.rows.rowAppeared(row("b"))
        await eventually("asked") { server.requestCount("slow-0.8") == 1 }
        model.play(at: 1)
        await always("no second request", for: 0.6) { server.requestCount("slow-0.8") == 1 }
        await eventually("plays") { model.feedQueue.current?.isReady == true && model.feedQueue.isPlayingCurrent }
        #expect((model.feedQueue.current?.startTime ?? 0) > 1.9, "at its place, and not at the beginning")
        model.close()
    }

    @Test
    func tap_endsTheLoadsOfTheOtherRows() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for name in ["a", "b", "c"] { entries[name] = .plays([try server.url("paced-60000", "\(name).mp4")]) }
        let model = try list(Library(good: clip, entries), "abcdefghijklmnop")
        ["a", "b", "c"].map(row).forEach(model.rows.rowAppeared)
        await eventually("all load") { model.rows.primingRows == ["a", "b", "c"] }
        model.play(at: 1)
        #expect(model.feedQueue.allSlots.filter { $0.player != nil }.map(\.identifier) == ["b"], "the line is for the one that was tapped")
        await eventually("no player of a row is left", within: 0.5) { model.rows.primingRows.isEmpty }
        model.close()
    }

    /// The look-up is a wait as well, and it goes on.
    @Test
    func tapWhileTheMetadataIsLate_waitsForThatAnswer() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let rows = RowPreparer {
            try await Task.sleep(for: .seconds(1))
            return try await library.resolve($0)
        }
        rows.delay = 0
        rows.rowAppeared(row("a"))
        await eventually("begun") { !rows.isIdle }
        try await Task.sleep(for: .milliseconds(600))
        let tapped = Date()
        rows.open("a")
        #expect(rows.take(FeedDescriptor(identifier: row("a"))) == nil)
        _ = try await rows.resolve(FeedDescriptor(identifier: row("a")))
        #expect(Date().timeIntervalSince(tapped) < 0.8)
        #expect(await library.lookupCount("a") == 1)
    }

    /// Each video holds megabytes. One that nobody could reach any more would hold them until the app ends.
    @Test
    func whatRowsLoaded_isLetGo() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        weak var primed: AVURLAsset?, stopped: AVPlayer?, tapped: AVPlayer?, first: AVPlayer?
        let library = Library(good: clip, ["b": .plays([try server.url("paced-60000", "b.mp4")]), "c": .plays([try server.url("paced-60000", "c.mp4")]),
                                           "d": .mirrored([try server.url("silent", "d.mp4"), try server.url("ok", "d.mp4")],
                                                          fallback: try server.url("permanent", "d.mp4"))], startPosition: 12)
        let model = try list(library, "abcdefghijklmnop")
        model.rows.secondAfter = 0.4
        ["a", "b", "c", "d"].map(row).forEach(model.rows.rowAppeared)
        await eventually("silent one has begun") { model.rows.player(of: "d") != nil }
        first = model.rows.player(of: "d")
        await eventually("some primed") { model.rows.primedRows == ["a", "d"] && model.rows.primingRows == ["b", "c"] }
        stopped = model.rows.player(of: "c")
        tapped = model.rows.player(of: "b")
        primed = model.rows.take(FeedDescriptor(identifier: row("a")))?.video.asset
        #expect(stopped != nil && tapped != nil)
        model.play(at: 1)
        await eventually("plays") { model.feedQueue.isPlayingCurrent && model.feedQueue.current?.isReady == true }
        model.rows.clear()
        model.close()
        model.rows.isSuspended = true
        model.rows.clear()
        await eventually("nothing is left") { primed == nil && stopped == nil && tapped == nil && first == nil }
        #expect(primed == nil && stopped == nil && tapped == nil && first == nil,
                "\(primed == nil) \(stopped == nil) \(tapped == nil) \(first == nil)")
    }

    /// Creating the players of the neighbours takes the main thread for a moment, which the first pictures need.
    @Test
    func neighboursOfATappedRow_waitUntilItMoves() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), startPosition: 12)
        let model = try list(library, "abcdefghijklmnop")
        ["a", "b", "c"].map(row).forEach(model.rows.rowAppeared)
        await eventually("primed") { model.rows.primedRows == ["a", "b", "c"] }
        model.play(at: 1)
        let tapped = try #require(model.feedQueue.current)
        await eventually("ready") { tapped.isReady }
        let ready = Date()
        await eventually("the neighbours follow") { model.feedQueue.allSlots.contains { $0 !== tapped && $0.player != nil } }
        #expect(Date().timeIntervalSince(ready) > 0.1)
        #expect((tapped.player?.currentTime().seconds ?? 0) > tapped.startTime, "it moves")
        model.close()
    }

    /// Back in the list, the rows on screen are ready at once.
    @Test
    func rowsBesideAVideoThatWasWatched_doNotLoadAgain() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for name in "abcdefghijklmnop" { entries["\(name)"] = .plays([try server.url("slow-0.2", "\(name).mp4")]) }
        let library = Library(good: clip, entries, startPosition: 12)
        let model = try list(library, "abcdefghijklmnop")
        ["a", "b", "c", "d", "e"].map(row).forEach(model.rows.rowAppeared)
        await eventually("primed") { model.rows.primedRows == ["a", "b", "c", "d", "e"] }
        model.play(at: 1)
        await eventually("plays, with neighbours") { model.feedQueue.isPlayingCurrent && model.feedQueue.readyAhead(2) && model.feedQueue.readyBehind(1) }
        model.close()
        #expect(model.rows.primedRows.isSuperset(of: ["a", "c", "d"]))
        server.isCutOff = true
        model.play(at: 2)
        await eventually("plays at once", within: 0.7) { model.feedQueue.isPlayingCurrent && model.feedQueue.current?.isReady == true }
        #expect(await library.lookupCount("c") == 1)
        #expect((model.feedQueue.current?.startTime ?? 0) > 1.9)
        model.close()
    }

    // MARK: - A slow server

    @Test(arguments: ["silent", "paced-2000", "status-503"])
    func rowWithASlowServer_isPrimedFromTheOther(first: String) async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let library = Library(good: clip, ["a": .mirrored([try server.url(first, "a.mp4"), try server.url("ok", "a.mp4")],
                                                          fallback: try server.url("permanent", "a.mp4"))], startPosition: 12)
        let rows = makeRows(library)
        rows.secondAfter = 0.5
        rows.rowAppeared(row("a"))
        await eventually("primed", within: 4) { rows.primedRows == ["a"] }
        #expect(rows.primingRows.isEmpty && server.requestCount("permanent") == 0)
        let video = try #require(rows.take(FeedDescriptor(identifier: row("a"))))
        #expect(video.sources.map { $0.directURL?.path } == ["/ok/a.mp4", "/\(first)/a.mp4", "/permanent/a.mp4"], "and it stays with that")
        #expect(video.video.asset.url.path == "/ok/a.mp4" && video.primed != nil)
    }

    @Test
    func rowWithAFastServer_asksNoOther() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let rows = makeRows(Library(good: clip, ["a": .mirrored([try server.url("ok", "a.mp4"), try server.url("other", "a.mp4")],
                                                                fallback: try server.url("permanent", "a.mp4"))]))
        rows.secondAfter = 1
        rows.rowAppeared(row("a"))
        await eventually("primed") { rows.primedRows == ["a"] }
        await always("no other", for: 1.2) { server.requestCount("other") == 0 }
    }

    /// Both go on after the tap, and the first that can play does.
    @Test
    func tapWhileTwoServersAreAsked_keepsBoth() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let library = Library(good: clip, ["b": .mirrored([try server.url("silent", "b.mp4"), try server.url("slow-1", "b.mp4")],
                                                          fallback: try server.url("permanent", "b.mp4"))])
        let model = try list(library, "abcdefghijklmnop")
        model.rows.secondAfter = 0.3
        model.rows.rowAppeared(row("b"))
        await eventually("both asked") { server.requestCount("slow-1") == 1 }
        model.play(at: 1)
        #expect(model.feedQueue.current?.rival != nil)
        await eventually("plays", within: 5) { model.feedQueue.current?.isReady == true && model.feedQueue.isPlayingCurrent }
        #expect(model.feedQueue.current?.source?.directURL?.path == "/slow-1/b.mp4")
        #expect(model.feedQueue.current?.attempts == 0 && server.requestCount("silent") == 1)
        model.close()
    }

    // MARK: - Which rows, and when

    /// Servers give each connection a set speed, so rows that wait for each other take many times longer.
    @Test
    func rowsOfAScreen_loadAtTheSameTime() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let names = ["a", "b", "c", "d", "e", "f"]
        var entries: [String: Library.Entry] = [:]
        for name in names { entries[name] = .plays([try server.url("slow-0.7", "\(name).mp4")]) }
        let rows = makeRows(Library(good: clip, entries))
        names.map(row).forEach(rows.rowAppeared)
        await eventually("all asked for before the first has answered", within: 0.6) { server.requestCount("slow-0.7") == 6 }
        await eventually("primed") { rows.primedRows == Set(names) }
    }

    /// New rows came all the time, and every one of them put the work off.
    @Test
    func rowsLoadWhileTheListIsScrolled() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let rows = makeRows(library)
        rows.delay = 0.2
        let names = (0..<12).map { "r\($0)" }
        rows.place = { names.firstIndex(of: $0) }
        for (index, name) in names.enumerated() {
            rows.rowAppeared(row(name))
            if index >= 5 { rows.rowDisappeared(row(names[index - 5])) }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await library.lookups.count >= 4)
        #expect(!rows.primedRows.isDisjoint(with: names.suffix(5)))
    }

    /// Each holds megabytes, which the videos of the queue could have.
    @Test
    func longScroll_keepsOnlyAScreenfulOfVideoData() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let rows = makeRows(library)
        let names = (0..<15).map { "r\($0)" }
        rows.place = { names.firstIndex(of: $0) }
        for start in stride(from: 0, to: 15, by: 5) {
            let shown = Array(names[start..<(start + 5)])
            shown.map(row).forEach(rows.rowAppeared)
            await eventually("primed") { rows.primedRows.isSuperset(of: shown) }
            #expect(rows.primedRows.count <= 8)
            if start < 10 { shown.map(row).forEach(rows.rowDisappeared) }
        }
    }

    /// Rows that are gone wait for their servers, and the ones on screen do not wait with them.
    @Test
    func rowsThatLeft_keepNobodyWaiting() async throws {
        let old = ["a", "b", "c", "d", "e", "f"]
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              Dictionary(uniqueKeysWithValues: old.map { ($0, .never) }))
        let rows = makeRows(library)
        old.map(row).forEach(rows.rowAppeared)
        await eventually("all hang") { !rows.isIdle }
        try await Task.sleep(for: .milliseconds(200))
        old.map(row).forEach(rows.rowDisappeared)
        ["x", "y"].map(row).forEach(rows.rowAppeared)
        await eventually("the new ones", within: 2) { rows.primedRows == ["x", "y"] }
    }

    @Test
    func rowsBelowTheScreen_areLookedUpAndNoMore() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for name in "abcdefghijklmnop" { entries["\(name)"] = .plays([try server.url("ok", "\(name).mp4")]) }
        let library = Library(good: clip, entries)
        let model = try list(library, "abcdefghijklmnop")
        ["a", "b", "c"].map(row).forEach(model.rows.rowAppeared)
        await eventually("primed") { model.rows.primedRows == ["a", "b", "c"] && model.rows.isIdle }
        #expect(Set(await library.lookups.map(\.identifier.identifier)) == Set("abcdefghi".map { "\($0)" }))
        #expect(server.requestLogNames.isSubset(of: ["a.mp4", "b.mp4", "c.mp4"]))
        model.rows.rowAppeared(row("d"))
        await eventually("primed too") { model.rows.primedRows.contains("d") }
        #expect(await library.lookupCount("d") == 1)
    }

    /// The Archive has asked for fewer requests.
    @Test
    func throttledRows_goTwoAtATime_andAskNoOtherServer() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for name in "abcd" {
            entries["\(name)"] = .mirrored([try server.url("silent", "\(name).mp4"), try server.url("ok", "\(name).mp4")],
                                           fallback: try server.url("permanent", "\(name).mp4"))
        }
        let library = Library(good: clip, entries)
        let rows = makeRows(library)
        rows.isThrottled = { true }
        rows.secondAfter = 0.2
        rows.following = { _, _ in [ArchiveIdentifier(identifier: "z", collection: "test")] }
        rows.place = { ["a", "b", "c", "d"].firstIndex(of: $0) }
        ["a", "b", "c", "d"].map(row).forEach(rows.rowAppeared)
        await eventually("two") { rows.primingRows == ["a", "b"] }
        await always("no more", for: 1) { rows.primingRows == ["a", "b"] && server.requestCount("ok") == 0 }
        #expect(await library.lookups.count == 2)
    }
}
}
