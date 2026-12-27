//
//  ListFeedTests.swift
//  LostArchiveTVTests
//
//  Favorites, Search and Similar on top of their queues.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// Favorites in a place of their own, so that no other test sees them.
@MainActor
private func makeFavorites(_ names: [String] = []) throws -> FavoritesManager {
    let manager = try FavoritesManager.isolated()
    // The newest comes first
    for name in names.reversed() { manager.addFavorite(try video(name)) }
    return manager
}

private func video(_ name: String, file: String? = nil, start: Double = 0) throws -> CachedVideo {
    let file = file ?? "\(name).mp4"
    let url = try #require(ArchiveAddress.download(identifier: name, file: file))
    return CachedVideo(identifier: name, collection: "test",
                       metadata: ArchiveMetadata(files: [], metadata: ItemMetadata(identifier: name, title: "Title of \(name)", description: "About \(name)")),
                       mp4File: ArchiveFile(name: file, format: "h.264", size: nil, length: nil), videoURL: url,
                       asset: AVURLAsset(url: url), startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
}

private func results(_ names: [String]) -> [SearchResult] {
    names.map {
        SearchResult(identifier: ArchiveIdentifier(identifier: $0, collection: "test"), score: 1,
                     metadata: ["title": "Title of \($0)", "description": "About \($0)"])
    }
}

private func online() -> AsyncStream<NetworkConditions> { AsyncStream { $0.yield(NetworkConditions()) } }

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct ListFeedTests {
    private func library(_ entries: [String: Library.Entry] = [:], start: Double = 0) async throws -> Library {
        Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries, startPosition: start)
    }

    private func favorites(_ manager: FavoritesManager, _ library: Library) -> FavoritesViewModel {
        FavoritesViewModel(favoritesManager: manager, configuration: .quick, connectivity: online()) { try await library.resolve($0) }
    }

    private func search(_ names: [String], _ library: Library, _ manager: FavoritesManager? = nil) throws -> SearchViewModel {
        let model = SearchViewModel(favoritesManager: try manager ?? makeFavorites(), configuration: .quick, connectivity: online()) {
            try await library.resolve($0)
        }
        model.searchResults = results(names)
        return model
    }

    // MARK: - #159

    @Test
    func shorterResults_whileVideosLoad_doNotCrash() async throws {
        let model = try search((0..<12).map { "i\($0)" }, await library())
        model.play(at: 10)
        await eventually("playing") { model.feedQueue.isPlayingCurrent }
        model.searchResults = results(["x", "y"])
        #expect(model.currentIdentifier == "i10" && model.feedQueue.isPlayingCurrent, "the video on screen plays on")
        for _ in 0..<4 { model.feedQueue.advance() }
        #expect(["x", "y"].contains(model.currentIdentifier))
        model.searchResults = []
        model.feedQueue.advance()
        model.feedQueue.goBack()
        model.play(at: 10)
        model.close()
    }

    @Test
    func fewerFavorites_whileVideosLoad_doNotCrash() async throws {
        let manager = try makeFavorites((0..<6).map { "i\($0)" })
        let model = favorites(manager, try await library())
        model.play(at: 5)
        for name in ["i0", "i1", "i2", "i3"] { manager.removeFavorite(try video(name)) }
        await eventually("the list was followed") { model.feedQueue.previous?.identifier == "i4" && model.feedQueue.behind.count == 1 }
        #expect(model.currentIdentifier == "i5")
        model.close()
    }

    // MARK: - #145

    @Test
    func quickSwipes_neverShowTheDetailsOfAnotherVideo() async throws {
        let names = (0..<8).map { "i\($0)" }
        let manager = try makeFavorites(names)
        // Lookups that never answer: the details must not depend on them
        let model = favorites(manager, try await library(["i1": .never, "i2": .never]))
        model.play(at: 0)
        func check(_ name: String) {
            #expect(model.currentIdentifier == name && model.currentTitle == "Title of \(name)")
            #expect(model.currentDescription == "About \(name)" && model.isFavorite)
        }
        check("i0")
        for name in names.dropFirst() {
            model.feedQueue.advance()
            check(name)
        }
        for name in names.reversed().dropFirst() {
            model.feedQueue.goBack()
            check(name)
        }
        // Late answers change nothing
        await always("still the first", for: 0.5) { model.currentIdentifier == "i0" }
        model.close()
    }

    // MARK: - #154

    @Test
    func leavingBeforeTheVideoLoads_startsNothingLater() async throws {
        let model = try search(["a", "b"], await library())
        model.play(at: 0)
        #expect(model.feedQueue.current != nil && model.player == nil, "still loading")
        model.leave()
        model.close()
        await always("nothing plays", for: 1) { model.player == nil && model.feedQueue.current == nil && model.feedQueue.livePlayers == 0 }
    }

    @Test
    func leavingAPlayingVideo_silencesItAtOnce_andTheNextOneCanPlay() async throws {
        let model = try search(["a", "b", "c"], await library())
        model.play(at: 0)
        await playsSteadily(model.feedQueue)
        let player = try #require(model.player)
        model.leave()
        #expect(player.rate == 0)
        model.close()
        await always("silent", for: 0.3) { player.rate == 0 && model.player == nil }
        model.play(at: 1)
        await eventually("the other one plays") { model.feedQueue.isPlayingCurrent && model.currentIdentifier == "b" }
        model.close()
    }

    @Test
    func twoQuickTaps_playOnlyTheSecond_underItsOwnTitle() async throws {
        let model = try search(["a", "b", "c"], await library())
        model.play(at: 0)
        model.play(at: 2)
        await eventually("playing") { model.feedQueue.isPlayingCurrent }
        #expect(model.currentIdentifier == "c" && model.currentTitle == "Title of c")
        #expect(model.player === model.feedQueue.current?.player)
        #expect(model.feedQueue.allSlots.filter { ($0.player?.rate ?? 0) > 0 }.count == 1)
        model.close()
    }

    @Test
    func homeFeed_hiddenDuringLaunch_staysSilent() async throws {
        let library = try await library()
        let model = VideoPlayerViewModel(favoritesManager: try makeFavorites(), queue: makeQueue(countingSource(), library))
        model.setHidden(true)
        await always("silent behind another tab", for: 1) { !model.feedQueue.isPlayingCurrent }
        model.setHidden(false)
        await eventually("plays when it is back") { model.feedQueue.isPlayingCurrent }
        model.feedQueue.endSession()
    }

    /// Both feeds together would take twice the memory and twice the decoders.
    @Test
    func homeFeed_makesRoomForAnotherPlayer_andFillsUpAgain() async throws {
        let library = try await library()
        let model = VideoPlayerViewModel(favoritesManager: try makeFavorites(), queue: makeQueue(countingSource(), library))
        let queue = model.feedQueue
        func isFull() -> Bool { queue.readyAhead(3) && queue.ahead.prefix(12).allSatisfy(\.isSwipeReady) && queue.readyBehind(1) }
        await eventually("ready") { queue.current != nil && queue.readyAhead(3) }
        queue.advance()
        await eventually("ready again") { isFull() }
        let current = queue.current, next = queue.next
        model.makeRoom()
        await always("quiet, with one player", for: 0.5) { queue.livePlayers == 1 && !queue.isPlayingCurrent }
        #expect(queue.next?.isSwipeReady == true && queue.previous?.isSwipeReady == true)
        #expect((queue.behind + queue.ahead).filter(\.holdsData).count == 2)
        model.setHidden(false)
        #expect(queue.current === current && queue.next === next && queue.isPlayingCurrent)
        await eventually("the neighbours come first", within: 1) { queue.next?.isReady == true && queue.previous?.isReady == true }
        await eventually("full again") { isFull() }
        queue.endSession()
    }

    /// Watched for a while, next and previous alone took 66 MB.
    @Test
    func homeFeed_dropsLargeNeighbours_andLoadsThemBeforeItIsShownAgain() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.fullBytes = 2
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for index in 0..<60 { entries["v\(index)"] = .plays([try server.url("ok", "v\(index).mp4")]) }
        let model = VideoPlayerViewModel(favoritesManager: try makeFavorites(), queue: makeQueue(countingSource(), Library(good: clip, entries), configuration))
        let queue = model.feedQueue
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        queue.advance()
        await eventually("ready again") { queue.next?.isReady == true && queue.previous?.isReady == true && (queue.next?.heldBytes ?? 0) > 1 && (queue.previous?.heldBytes ?? 0) > 1 }
        model.makeRoom()
        #expect(queue.livePlayers == 1 && (queue.behind + queue.ahead).allSatisfy { !$0.holdsData })
        model.takeRoomBack()
        await eventually("loaded while hidden") { queue.next?.isReady == true && queue.previous?.isReady == true }
        #expect(queue.livePlayers == 3 && !queue.isPlayingCurrent)
        model.setHidden(false)
        #expect(queue.next?.isReady == true && queue.previous?.isReady == true && queue.isPlayingCurrent)
        queue.endSession()
    }

    // MARK: - #143

    @Test
    func favorite_isTheFileAndStartOnScreen() async throws {
        let manager = try makeFavorites()
        let model = try search(["a", "b"], await library(start: 12), manager)
        model.play(at: 0)
        await eventually("playing") { model.feedQueue.isPlayingCurrent }
        let shown = try #require(model.feedQueue.current?.video)
        model.toggleFavorite()
        let saved = try #require(manager.favorites.first)
        #expect(saved.videoURL == shown.videoURL && saved.startPosition == 12 && saved.mp4File.name == shown.mp4File.name)
        #expect(saved.title == "Title of a" && saved.description == "About a")
        #expect(model.isFavorite)
        model.toggleFavorite()
        #expect(manager.favorites.isEmpty && !model.isFavorite)
        model.close()
    }

    @Test
    func favoriteThatDoesNotLoad_canStillBeRemoved() async throws {
        let manager = try makeFavorites(["gone", "b"])
        let model = favorites(manager, try await library(["gone": .fails(.itemIsDark)]))
        model.play(at: 0)
        await eventually("reported") { model.feedQueue.current?.isUnavailable == true }
        #expect(model.currentIdentifier == "gone", "an unavailable favorite keeps its place")
        model.toggleFavorite()
        #expect(manager.favorites.map(\.identifier) == ["b"])
        #expect(model.currentIdentifier == "b")
        model.close()
    }

    /// The heart used to look usable and then do nothing.
    @Test
    func heart_waitsForTheVideo_unlessItIsAFavorite() async throws {
        let manager = try makeFavorites(["saved"])
        let model = try search(["new", "saved", "good"], await library(["new": .never, "saved": .never]), manager)
        model.play(at: 0)
        let new = try #require(model.feedQueue.current)
        #expect(!model.canToggleFavorite(new))
        model.toggleFavorite()
        #expect(manager.favorites.map(\.identifier) == ["saved"], "nothing to save yet")
        model.feedQueue.advance()
        #expect(model.canToggleFavorite(try #require(model.feedQueue.current)))
        model.feedQueue.advance()
        await eventually("playing") { model.feedQueue.isPlayingCurrent }
        #expect(model.canToggleFavorite(try #require(model.feedQueue.current)))
        model.close()
    }

    // MARK: - Hearts in Favorites

    @Test
    func removingTheCurrentFavorite_movesToTheOneInItsPlace() async throws {
        let manager = try makeFavorites(["a", "b", "c", "d"])
        let model = favorites(manager, try await library())
        model.play(at: 1)
        model.toggleFavorite()
        #expect(model.currentIdentifier == "c" && model.feedQueue.previous?.identifier == "a")
        model.feedQueue.advance()
        model.toggleFavorite()
        #expect(model.currentIdentifier == "c", "after the end of the list, the one before")
        model.feedQueue.goBack()
        model.toggleFavorite()
        #expect(model.currentIdentifier == "c")
        await eventually("playing") { model.feedQueue.isPlayingCurrent }
        model.toggleFavorite()
        #expect(manager.favorites.isEmpty && model.currentIdentifier == "c" && !model.isFavorite)
        model.toggleFavorite()
        #expect(manager.favorites.map(\.identifier) == ["c"], "the last one can be added again")
        model.close()
    }

    // MARK: - #82

    @Test
    func unavailableResult_saysSo_andTheOthersPlay() async throws {
        let model = try search(["gone", "b"], await library(["gone": .fails(.itemIsDark)]))
        model.play(at: 0)
        #expect(model.currentTitle == "Title of gone")
        await eventually("reported") { model.feedQueue.current?.proven == .takenDown }
        await eventually("the next one is ready") { model.feedQueue.next?.isReady == true }
        model.feedQueue.advance()
        #expect(model.feedQueue.isPlayingCurrent && model.currentIdentifier == "b")
        model.close()
    }

    // MARK: - #134

    @Test
    func similarScreen_leavesTheSearchAlone() async throws {
        let manager = try makeFavorites()
        let searching = SearchFeedViewModel(searchManager: SearchManager(), searchViewModel: try search(["a", "b", "c"], await library(), manager))
        searching.items = searching.searchViewModel.searchResults.map { SearchFeedItem(searchResult: $0) }
        let similar = SimilarView.makeViewModel("a", manager)
        #expect(similar.searchViewModel !== searching.searchViewModel)
        similar.searchViewModel.searchResults = results(["x", "y"])

        searching.selectItem(try #require(searching.items.last))
        #expect(searching.showingPlayer && searching.searchViewModel.currentIdentifier == "c")
        searching.searchViewModel.close()
    }

    @Test
    func closedPlayer_isReleased() async throws {
        weak var released: SearchViewModel?
        do {
            let model = try search(["a", "b"], await library())
            released = model
            model.play(at: 0)
            await eventually("playing") { model.feedQueue.isPlayingCurrent }
            model.close()
        }
        await eventually("released") { released == nil }
    }

    /// Issue #163
    @Test
    func closedFavoritesPlayer_isReleased() async throws {
        weak var released: FavoritesViewModel?
        do {
            let manager = try makeFavorites()
            for name in ["a", "b"] { manager.addFavorite(.test(name)) }
            let model = favorites(manager, try await library())
            released = model
            model.play(at: 0)
            await eventually("playing") { model.feedQueue.isPlayingCurrent }
            model.close()
        }
        await eventually("released") { released == nil }
    }

    // MARK: - #115

    /// The trim view plays the download by itself. The feed gets its player back exactly as it was.
    @Test
    func trimming_hasTheVideoOnScreen() async throws {
        let model = try search(["a", "b"], await library())
        model.play(at: 0)
        await eventually("playing") { model.feedQueue.isPlayingCurrent }
        model.feedQueue.setPaused(true, reason: .trim)
        #expect(model.currentVideoURL == model.feedQueue.current?.video?.videoURL)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("trim-\(UUID().uuidString).mp4")
        try FileManager.default.copyItem(at: try await QueueTestClips.shared.clip(seconds: 30), to: file)
        let trim = VideoTrimViewModel(assetURL: file, currentPlaybackTime: CMTime(seconds: 1, preferredTimescale: 600),
                                      duration: CMTime(seconds: 30, preferredTimescale: 600))
        let feedPlayer = try #require(model.feedQueue.current?.player)
        let settings = (feedPlayer.automaticallyWaitsToMinimizeStalling, feedPlayer.actionAtItemEnd, feedPlayer.currentTime())
        await trim.prepareForTrimming()
        #expect(trim.failure == nil && trim.player !== feedPlayer && trim.player.currentItem != nil)
        trim.togglePlayback()
        await eventually("thumbnails") { trim.thumbnails.contains { $0 != nil } }
        #expect(!model.feedQueue.isPlayingCurrent && feedPlayer.currentTime() == settings.2)
        trim.prepareForDismissal()
        #expect(feedPlayer.automaticallyWaitsToMinimizeStalling == settings.0 && feedPlayer.actionAtItemEnd == settings.1)
        model.feedQueue.setPaused(false, reason: .trim)
        #expect(model.feedQueue.isPlayingCurrent)
        model.close()
    }

    // MARK: - Long lists

    @Test
    func pageThatFailedToLoad_isRequestedAgain() async throws {
        var items = identifiers(["a", "b"]), requests = 0
        let source = ListFeedSource(items: { items }, hasMore: { items.count < 3 }, retryDelay: 0.05) {
            requests += 1
            if requests == 2 { items += identifiers(["c"]) }
        }
        let queue = makeQueue(source, try await library())
        queue.start(at: source.position(at: 0))
        await eventually("the page came") { queue.ahead.prefix(2).map(\.identifier) == ["b", "c"] }
        #expect(requests == 2)
        queue.endSession()
    }
}
}

struct ListVideoTests {
    /// The Archive renames the copies it makes. The favorite plays another copy of the same video then.
    @Test
    func renamedCopy_isFound_andAnotherVideoIsNot() {
        let files = [archiveFile("Film.mpeg", "MPEG2", original: nil), archiveFile("Film.mp4", "h.264", original: "Film.mpeg"),
                     archiveFile("Other.mp4", "h.264", original: nil)]
        #expect(PlayableFileSelector.copies(ofMissing: ArchiveFile(name: "Film_512kb.mp4", format: "512Kb MPEG4", size: nil, length: nil), in: files).map(\.name) == ["Film.mp4"])
        #expect(PlayableFileSelector.copies(ofMissing: ArchiveFile(name: "none.mp4", format: "MPEG4", size: nil, length: nil), in: files).isEmpty)
    }

    @Test
    func listTitle_replacesTheItemsTitle_butNothingElse() throws {
        let metadata = ArchiveMetadata(files: ArchiveItem.gasolineAge, metadata: ItemMetadata(identifier: "GasolineAge", title: "Own", description: "Own text"))
        let resolved = try VideoResolver.resolved(identifier: ArchiveIdentifier(identifier: "GasolineAge", collection: "avgeeks"),
                                                  metadata: metadata, file: ArchiveItem.gasolineAge[1], totalFiles: 3, startPosition: 7, servers: ServerRecord())
        let described = resolved.described(title: "Listed", description: nil).video
        #expect(described.title == "Listed" && described.description == "Own text")
        #expect(described.videoURL == resolved.video.videoURL && described.startPosition == 7 && described.totalFiles == 3)
        #expect(described.asset === resolved.video.asset)
    }
}
