//
//  RowPreparerTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct RowPreparerTests {
    private func makeRows(_ library: Library) -> RowPreparer {
        let rows = RowPreparer { try await library.resolve($0) }
        rows.delay = 0.05
        rows.patience = 1
        return rows
    }

    private func library(_ entries: [String: Library.Entry] = [:]) async throws -> Library {
        Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries)
    }

    private func descriptor(_ name: String) -> FeedDescriptor {
        FeedDescriptor(identifier: ArchiveIdentifier(identifier: name, collection: "test"))
    }

    @Test
    func rowsOnScreen_areOpened_andUsedOnce() async throws {
        let library = try await library()
        let rows = makeRows(library)
        identifiers(["a", "b", "c", "d"]).forEach(rows.rowAppeared)
        await eventually("all prepared") { rows.preparedRows == ["a", "b", "c", "d"] }
        #expect(await library.lookups.count == 4)
        let first = try await rows.resolve(descriptor("b"))
        #expect(first.video.asset.status(of: .tracks) != .notYetLoaded, "the index is there")
        #expect(await library.lookupCount("b") == 1)
        let second = try await rows.resolve(descriptor("b"))
        #expect(second.video.asset !== first.video.asset, "an asset serves one slot")
        #expect(await library.lookupCount("b") == 2)
    }

    /// `List` announces its rows from the bottom up.
    @Test
    func rowsAtTheTop_goFirst() async throws {
        let library = try await library()
        let rows = makeRows(library)
        // More than are prepared at the same time
        let names = ["a", "b", "c", "d", "e", "f", "g", "h", "i"]
        rows.place = { names.firstIndex(of: $0) }
        identifiers(names.reversed()).forEach(rows.rowAppeared)
        await eventually("all prepared") { rows.preparedRows.count == 9 }
        #expect(Set(await library.lookups.prefix(6).map(\.identifier.identifier)) == ["a", "b", "c", "d", "e", "f"])
    }

    @Test
    func rowThatIsStillBeingLookedUp_isNotLookedUpAgain() async throws {
        let library = try await library()
        let rows = RowPreparer {
            try await Task.sleep(for: .milliseconds(500))
            return try await library.resolve($0)
        }
        rows.delay = 0
        rows.rowAppeared(ArchiveIdentifier(identifier: "a", collection: "test"))
        await eventually("begun", within: 2) { !rows.isIdle }
        _ = try await rows.resolve(descriptor("a"))
        #expect(await library.lookupCount("a") == 1)
    }

    @Test
    func preparedVideo_isNotUsedWhenItMayBeWrong() async throws {
        let library = try await library()
        let rows = makeRows(library)
        let preferences = PlaybackPreferences(defaults: try TestDefaults.scratch())
        rows.startsAtBeginning = { preferences.alwaysStartAtBeginning }
        identifiers(["retry", "seen", "setting", "moved"]).forEach(rows.rowAppeared)
        await eventually("prepared") { rows.preparedRows.count == 4 }

        var retry = descriptor("retry")
        retry.isRetry = true
        _ = try await rows.resolve(retry)
        #expect(await library.lookupCount("retry") == 2, "its address did not work")

        var seen = descriptor("seen")
        seen.avoidedFiles = [library.good.path]
        _ = try await rows.resolve(seen)
        #expect(await library.lookupCount("seen") == 2, "that file is in the feed already")

        preferences.alwaysStartAtBeginning = true
        _ = try await rows.resolve(descriptor("setting"))
        #expect(await library.lookupCount("setting") == 2, "it would start at the wrong place")
        preferences.alwaysStartAtBeginning = false

        rows.conditions = { NetworkConditions(isExpensive: true) }
        _ = try await rows.resolve(descriptor("moved"))
        #expect(await library.lookupCount("moved") == 2, "its connection is gone")
    }

    @Test(arguments: [NetworkConditions(isExpensive: true), NetworkConditions(isConstrained: true), NetworkConditions(isSatisfied: false)])
    func meteredNetworks_prepareNothing(conditions: NetworkConditions) async throws {
        let library = try await library()
        let rows = makeRows(library)
        rows.conditions = { conditions }
        identifiers(["a", "b"]).forEach(rows.rowAppeared)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await library.lookups.isEmpty)
    }

    @Test
    func rowsThatFailOrHang_makeRoomForTheOthers() async throws {
        let library = try await library(["gone": .fails(.itemIsDark), "hangs": .never, "hangs too": .never])
        let rows = makeRows(library)
        identifiers(["hangs", "gone", "hangs too", "a", "b"]).forEach(rows.rowAppeared)
        await eventually("others prepared") { rows.preparedRows == ["a", "b"] && rows.isIdle }
        #expect(await library.lookups.count == 5, "one attempt each")
    }

    @Test
    func rowsThatScrollPast_andRowsBehindThePlayer_areLeftAlone() async throws {
        let library = try await library()
        let rows = makeRows(library)
        let names = identifiers(["a", "b"])
        rows.rowAppeared(names[0])
        rows.rowDisappeared(names[0])
        rows.isSuspended = true
        rows.rowAppeared(names[1])
        try await Task.sleep(for: .milliseconds(300))
        #expect(await library.lookups.isEmpty)
        rows.isSuspended = false
        await eventually("goes on") { rows.preparedRows == ["b"] }
    }

    @Test
    func openedList_usesWhatItsRowsPrepared() async throws {
        let library = try await library()
        let model = SearchViewModel(favoritesManager: try .isolated(), configuration: .quick,
                                    connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { try await library.resolve($0) }
        let names = identifiers("abcdefghijklmnopqrst".map { String($0) })
        model.searchResults = names.map { SearchResult(identifier: $0, score: 1, metadata: ["title": "Title of \($0.identifier)"]) }
        names.prefix(3).forEach(model.rows.rowAppeared)
        await eventually("prepared") { model.rows.preparedRows == ["a", "b", "c"] }
        model.play(at: 1)
        await eventually("plays") { model.feedQueue.isPlayingCurrent }
        await eventually("neighbours ready") { model.feedQueue.readyAhead(1) && model.feedQueue.readyBehind(1) }
        for name in ["a", "b", "c"] { #expect(await library.lookupCount(name) == 1) }
        #expect(model.currentTitle == "Title of b")
        model.close()
    }

    // MARK: - First seconds

    private func list(_ library: Library, _ names: String) throws -> SearchViewModel {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        let model = SearchViewModel(favoritesManager: try .isolated(), configuration: configuration,
                                    connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { try await library.resolve($0) }
        model.searchResults = identifiers(names.map { String($0) }).map { SearchResult(identifier: $0, score: 1, metadata: [:]) }
        return model
    }

    /// Whatever the queue does with the first seconds of a video, a row can have done before.
    @Test
    func tappedRow_playsAtOnce_withoutTheServer() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for name in "abcde" { entries["\(name)"] = .plays([try server.url("slow-0.3", "\(name).mp4")]) }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries, startPosition: 12)
        let model = try list(library, "abcdefghijklmnop")
        model.searchResults.prefix(3).map(\.identifier).forEach(model.rows.rowAppeared)
        await eventually("primed") { model.rows.primedRows == ["a", "b", "c"] && model.rows.isIdle }
        server.isCutOff = true
        model.play(at: 1)
        #expect(model.feedQueue.current?.player != nil, "no wait for a lookup")
        await eventually("plays at once", within: 0.5) { model.feedQueue.current?.isReady == true && model.feedQueue.isPlayingCurrent }
        await eventually("so do its neighbours", within: 1) { model.feedQueue.next?.isReady == true && model.feedQueue.previous?.isReady == true }
        #expect(model.feedQueue.allSlots.filter { ["a", "b", "c"].contains($0.identifier) && $0.descriptor.position?.lap == 0 }
            .allSatisfy { $0.attempts == 0 && $0.startTime > 1.9 })
        model.close()
    }

    /// A row has no player once its first seconds are there, so it downloads nothing more.
    @Test
    func primedRow_stopsDownloading() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let size = try Data(contentsOf: clip).count
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let library = try await library(["a": .plays([try server.url("paced-400000", "a.mp4")])])
        let rows = makeRows(library)
        rows.patience = 20
        rows.rowAppeared(ArchiveIdentifier(identifier: "a", collection: "test"))
        await eventually("primed") { rows.primedRows == ["a"] }
        try await Task.sleep(for: .seconds(2))
        let sent = server.sentBytes(path: "/paced-400000/a.mp4")
        #expect(sent > 0 && sent < size / 2, "\(sent) of \(size)")
        await always("quiet", for: 1.5) { server.sentBytes(path: "/paced-400000/a.mp4") == sent }
    }

    @Test
    func rowTappedWhileItLoads_keepsWhatHasArrived() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let library = try await library(["a": .plays([try server.url("paced-60000", "a.mp4")])])
        let model = try list(library, "abcdefghijklmnop")
        model.rows.patience = 20
        model.rows.rowAppeared(ArchiveIdentifier(identifier: "a", collection: "test"))
        await eventually("open") { server.sentBytes(path: "/paced-60000/a.mp4") > 60_000 && model.rows.primedRows.isEmpty }
        model.play(at: 0)
        await eventually("plays") { model.feedQueue.current?.isReady == true && model.feedQueue.isPlayingCurrent }
        #expect(await library.lookupCount("a") == 1)
        #expect(model.feedQueue.current?.attempts == 0 && model.rows.primedRows.isEmpty)
        model.close()
    }

    /// More than a screen of rows keeps its first seconds only as far as somebody can see them.
    @Test
    func manyRows_onlyAScreenfulIsPrimed() async throws {
        let library = try await library()
        let rows = makeRows(library)
        let names = "abcdefghijkl".map { String($0) }
        rows.place = { names.firstIndex(of: $0) }
        identifiers(names).forEach(rows.rowAppeared)
        await eventually("all prepared") { rows.preparedRows.count == 12 }
        #expect(rows.primedRows == Set(names.prefix(8)))
    }

    // MARK: - Rows that do not get ready

    private func row(_ name: String) -> ArchiveIdentifier { ArchiveIdentifier(identifier: name, collection: "test") }

    /// The upload broke off, so there is no picture at the start position, and the player would look for one for ever.
    @Test
    func rowWithoutAPicture_letsItsPlayerGo() async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("cut-off"))
        defer { server.stop() }
        let library = Library(good: try QueueTestClips.file("ordinary"), ["a": .plays([try server.url("ok", "a.mp4")])], startPosition: 30)
        let rows = makeRows(library)
        rows.primerPatience.picture = 1
        rows.rowAppeared(row("a"))
        await eventually("tries") { rows.primingRows == ["a"] }
        await eventually("ends") { rows.primingRows.isEmpty }
        let requests = server.requestCount("ok")
        rows.refresh()
        await always("not again", for: 1) { rows.primingRows.isEmpty && server.requestCount("ok") == requests }
        #expect(rows.preparedRows == ["a"] && rows.primedRows.isEmpty, "the index still helps")
    }

    @Test
    func rowWhoseServerStops_letsItsPlayerGo() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 120)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let rows = makeRows(try await library(["a": .plays([try server.url("stop-100000", "a.mp4")])]))
        rows.primerPatience.stall = 1
        rows.rowAppeared(row("a"))
        await eventually("tries") { rows.primingRows == ["a"] }
        await eventually("ends", within: 5) { rows.primingRows.isEmpty }
        #expect(rows.preparedRows == ["a"] && rows.primedRows.isEmpty)
    }

    /// Its address may be the reason, so neither the queue nor the row goes on with it.
    @Test
    func rowWhoseServerNeverAnswers_isLookedUpAgain() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let library = try await library(["a": .plays([try server.url("slow-20", "a.mp4")])])
        let rows = makeRows(library)
        rows.primerPatience.stall = 1
        rows.rowAppeared(row("a"))
        await eventually("tries") { rows.primingRows == ["a"] }
        await eventually("ends", within: 5) { rows.isIdle && rows.primingRows.isEmpty }
        #expect(rows.take(descriptor("a")) == nil)
        rows.rowDisappeared(row("a"))
        rows.rowAppeared(row("a"))
        await eventually("again") { rows.primingRows == ["a"] }
        #expect(await library.lookupCount("a") == 2)
    }

    /// A slow row is what needs the head start most, so it goes on beyond its place in the queue of rows.
    @Test
    func slowRow_goesOnUntilItIsPrimed_andTheOthersDoNotWait() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for name in ["a", "b", "c"] { entries[name] = .plays([try server.url("paced-100000", "\(name).mp4")]) }
        let rows = makeRows(try await library(entries))
        rows.primerPatience.stall = 1
        identifiers(["a", "b", "c", "d"]).forEach(rows.rowAppeared)
        await eventually("the fast one is there first") { rows.primedRows == ["d"] && rows.primingRows == ["a", "b", "c"] }
        await eventually("all", within: 20) { rows.primedRows == ["a", "b", "c", "d"] }
        #expect(rows.primingRows.isEmpty)
    }

    @Test(arguments: ["metered", "gone"])
    func rowThatNobodyWantsAnyMore_stopsLoading(why: String) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let rows = makeRows(try await library(["a": .plays([try server.url("paced-60000", "a.mp4")])]))
        rows.patience = 20
        var conditions = NetworkConditions()
        rows.conditions = { conditions }
        rows.rowAppeared(row("a"))
        await eventually("loading") { rows.primingRows == ["a"] }
        if why == "metered" { conditions.isExpensive = true } else { rows.rowDisappeared(row("a")) }
        await eventually("stopped", within: 1) { rows.primingRows.isEmpty }
        #expect(rows.primedRows.isEmpty)
        guard why == "gone" else { return }
        rows.rowAppeared(row("a"))
        await eventually("goes on when it is back", within: 20) { rows.primedRows == ["a"] }
    }

    /// Without this, a tap after the player was closed took the slow way.
    @Test
    func rowsCutShortByAPlayer_areFinishedAfterwards() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let library = try await library(["a": .plays([try server.url("paced-60000", "a.mp4")])])
        let rows = makeRows(library)
        rows.patience = 20
        rows.rowAppeared(row("a"))
        await eventually("loading") { rows.primingRows == ["a"] }
        rows.isSuspended = true
        await eventually("stopped", within: 0.2) { rows.primingRows.isEmpty }
        await always("quiet", for: 0.5) { rows.primingRows.isEmpty && rows.primedRows.isEmpty }
        rows.isSuspended = false
        await eventually("finished", within: 20) { rows.primedRows == ["a"] }
        #expect(await library.lookupCount("a") == 1)
    }

    /// Opened when it was far down, and now near the top.
    @Test
    func rowThatComesNear_isPrimed() async throws {
        let rows = makeRows(try await library())
        let names = "abcdefghij".map { String($0) }
        rows.place = { names.firstIndex(of: $0) }
        identifiers(names).forEach(rows.rowAppeared)
        await eventually("prepared") { rows.preparedRows.count == 10 && rows.isIdle }
        #expect(!rows.primedRows.contains("j"))
        identifiers(["a", "b"]).forEach(rows.rowDisappeared)
        rows.rowAppeared(row("k"))
        await eventually("primed") { rows.primedRows.isSuperset(of: ["i", "j"]) }
    }

    // MARK: - Films from the byte store

    /// Rows whose video `odd` is played from the byte store first. Its asset is a placeholder that opens nothing.
    private func filmRows(_ films: FilmScene, start: Double = 9.3) async throws -> (RowPreparer, PlaybackQueue.Resolver) {
        let library = try await library(), url = try films.web.url(), permanent = library.good
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let sources = [PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url),
                       .direct(file: file, url: permanent, download: url)]
        let resolve: PlaybackQueue.Resolver = { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: url, asset: sources[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        let rows = RowPreparer(lookUp: resolve, films: films.films)
        rows.delay = 0.05
        rows.patience = 5
        return (rows, resolve)
    }

    /// The row keeps the film, gets its first seconds and its first picture without a player, and hands all of it to the slot
    /// that plays it.
    @Test
    func storedRow_isPrimed_andItsSessionGoesToTheSlot() async throws {
        let films = try await FilmScene("ordinary.mp4")
        let (rows, resolve) = try await filmRows(films)
        identifiers(["odd", "a"]).forEach(rows.rowAppeared)
        await eventually("primed") { rows.primedRows.contains("odd") && rows.preparedRows.contains("odd") }
        // The other row may have begun by now, with a player
        #expect(films.films.count == 1 && films.films.ports == 1 && rows.primingRows.isSubset(of: ["a"]), "no player was needed")
        let session = try films.session("odd")
        #expect(session.owners == 1 && !session.hasPlayer && session.stretch(from: 8).isEnough)

        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, .indexed]
        // Longer than the stock, or the same video would be in the queue twice
        let names = ["odd", "a"] + (1...30).map { "v\($0)" }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }, resolve: resolve)
        var taken: [ResolvedVideo] = []
        queue.prepared = { descriptor in
            let prepared = rows.take(descriptor)
            if let prepared, descriptor.identifier.identifier == "odd" { taken.append(prepared) }
            return prepared
        }
        defer { queue.endSession() }
        // As the list does when a video is tapped: the connection belongs to the queue now
        rows.isSuspended = true
        queue.start()

        let odd = try #require(queue.current)
        #expect(taken.count == 1 && taken.first?.session === session && taken.first?.primed?.picture != nil)
        #expect(odd.identifier == "odd" && odd.session === session && session.owners == 1, "the slot has the row's place, \(session.owners) owners")
        #expect(abs((odd.primedTime ?? -1) - 8) < 0.002 && odd.picture != nil)
        #expect(!rows.preparedRows.contains("odd"))
        await eventually("plays") { odd.isReady && (odd.player?.currentTime().seconds ?? 0) > 8.3 }
        #expect(odd.startTime == odd.primedTime || !odd.isPrimed)
        #expect(abs(odd.startTime - 8) < 0.002 && odd.attempts == 0 && odd.source?.method == .indexed && films.films.count == 1)
        // The rows have nothing to do with it any more
        rows.clear()
        #expect(!session.isEnded && session.owners == 1)
        queue.endSession()
        #expect(session.isEnded && films.films.count == 0)
    }

    /// The player closes, and the next video was never watched. Its row becomes an owner of the film, which would load again otherwise.
    @Test
    func filmThatNobodyWatched_goesBackToItsRow() async throws {
        let films = try await FilmScene("ordinary.mp4")
        let (rows, resolve) = try await filmRows(films)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, .indexed]
        let names = ["a", "odd"] + (1...30).map { "v\($0)" }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }, resolve: resolve)
        rows.isSuspended = true
        rows.rowAppeared(row("odd"))
        queue.start()
        await eventually("next is ready") { queue.current?.isReady == true && queue.next?.isReady == true }
        let odd = try #require(queue.next), session = try #require(odd.session)
        // As `ListFeedViewModel.close`
        queue.park(odd)
        rows.takeBack(queue.allSlots)
        queue.endSession()
        #expect(rows.primedRows == ["odd"] && session.owners == 1 && !session.isEnded)

        let taken = try #require(rows.take(descriptor("odd")))
        #expect(taken.session === session && taken.primed != nil && session.owners == 1)
        session.release()
        #expect(session.isEnded && films.films.count == 0)
    }

    /// No film outlives its row.
    @Test
    func storedRow_thatIsDropped_letsItsFilmGo() async throws {
        let films = try await FilmScene("ordinary.mp4")
        let (rows, _) = try await filmRows(films)
        rows.rowAppeared(ArchiveIdentifier(identifier: "odd", collection: "test"))
        await eventually("primed") { rows.primedRows.contains("odd") }
        let session = try films.session("odd")
        #expect(session.owners == 1)
        rows.clear()
        #expect(session.isEnded && films.films.count == 0)

        // And one that is looked up again for a slot, because it no longer fits
        rows.rowAppeared(ArchiveIdentifier(identifier: "odd", collection: "test"))
        await eventually("primed again") { rows.primedRows.contains("odd") }
        let second = try films.session("odd")
        var descriptor = descriptor("odd")
        descriptor.isRetry = true
        let fresh = try await rows.resolve(descriptor)
        #expect(fresh.session == nil && second.isEnded && films.films.count == 0)
    }

    /// MPEG-4 Part 2 on a phone: only a player has the decoder for the first picture, so the row gets its first seconds through
    /// `AssetPrimer`, like a file. The film is made first, the player shows its picture, and what counts as loaded is what the
    /// store holds. The simulator has a decoder for every clip, so the primer is used directly here.
    @Test func primerOfAFilm_isReadyByWhatTheStoreHolds() async throws {
        let films = try await FilmScene("carried-mpeg4.mp4"), session = try films.session()
        session.retain()
        defer { session.release() }
        let url = try films.web.url(), file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let video = Self.film(file, url)
        let primer = AssetPrimer(video, film: (session, try await session.reopened(at: 0)))
        var picture: Data?
        let primed = try #require(await primer.run { picture = $0 })
        #expect(primed.bytes == session.heldBytes && primed.bytes > 0 && primed.time < 0.5)
        #expect(!primer.hasFailed && !primer.gaveUp && session.stretch(from: primed.time).isEnough)
        await eventually("its picture") { picture != nil }
    }

    /// A film that waits for bytes is late, and its primer does not give up on it: all its deadlines are a second or two here.
    @Test func primerOfAStarvedFilm_doesNotGiveUp() async throws {
        // 40 seconds in 83 kB, from a server that sends little more each second than the film plays
        let films = try await FilmScene("ordinary.mp4", pace: 2500), session = try films.session()
        session.retain()
        defer { session.release() }
        let url = try films.web.url(), file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let video = Self.film(file, url)
        // The player comes before the film has anything, as it would after a renewal
        let primer = AssetPrimer(video, patience: AssetPrimer.Patience(stall: 1, picture: 1, longest: 1.5), film: (session, try await session.asset()))
        let building = Task { _ = try? await session.reopened(at: 0) }
        defer { building.cancel() }
        let began = ProcessInfo.processInfo.systemUptime
        let primed = try #require(await primer.run())
        #expect(ProcessInfo.processInfo.systemUptime - began > 2.5, "The source was too fast to test anything")
        #expect(!primer.gaveUp && !primer.hasFailed && session.stretch(from: primed.time).isEnough)
    }

    private static func film(_ file: ArchiveFile, _ url: URL) -> CachedVideo {
        CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file, videoURL: url,
                    asset: PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url).asset, startPosition: 0,
                    addedToFavoritesAt: nil, totalFiles: 1)
    }
}
}
