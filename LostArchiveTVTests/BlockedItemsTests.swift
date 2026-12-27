//
//  BlockedItemsTests.swift
//  LostArchiveTVTests
//

import Foundation
import SQLite3
import Testing
@testable import LATV

struct BlockedItemsTests {
    private static let blocked = BlockedItems.all.sorted()

    /// A misspelled name would block nothing.
    @Test func everyBlockedItem_isInTheDatabase() throws {
        #expect(Self.blocked.count == 29)
        // A connection of its own, because other tests close the shared one
        let path = try #require(Bundle.main.path(forResource: "identifiers", ofType: "sqlite"))
        var database: OpaquePointer?, rows: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        let query = ["primetimers", "adultvhs", "dopetapes", "television"].map { "SELECT identifier FROM \"\($0)\"" }.joined(separator: " UNION ")
        defer { sqlite3_finalize(rows) }
        try #require(sqlite3_prepare_v2(database, query, -1, &rows, nil) == SQLITE_OK)
        var known: Set<String> = []
        while sqlite3_step(rows) == SQLITE_ROW { if let text = sqlite3_column_text(rows, 0) { known.insert(String(cString: text)) } }
        #expect(BlockedItems.all.isSubset(of: known), "\(BlockedItems.all.subtracting(known).count) are unknown")
    }

    // MARK: - Where a video is made

    private static let resolver = VideoResolver(archiveService: ArchiveService())

    fileprivate static func metadata(_ identifier: String) -> ArchiveMetadata {
        ArchiveMetadata(files: [ArchiveFile(name: "film.mp4", format: "MPEG4", size: "1000000", length: "60")],
                        metadata: ItemMetadata(identifier: identifier, title: nil, description: nil))
    }

    /// Also with a file that plays: the Archive can add one at any time.
    @Test(arguments: blocked) func blockedItem_isNeverResolved(identifier: String) async throws {
        let descriptor = FeedDescriptor(identifier: ArchiveIdentifier(identifier: identifier, collection: "test"))
        await #expect(throws: PlaybackFailure.needs(.method([]))) { _ = try await Self.resolver.resolve(descriptor) }
        await #expect(throws: PlaybackFailure.needs(.method([]))) { _ = try await Self.resolver.resolve(descriptor, in: Self.metadata(identifier)) }

        let url = try #require(ArchiveAddress.download(identifier: identifier, file: "film.mp4")), metadata = Self.metadata(identifier)
        let favorite = CachedVideo(identifier: identifier, collection: "test", metadata: metadata, mp4File: try #require(metadata.files.first), videoURL: url,
                                   asset: ArchiveAddress.placeholderAsset, startPosition: 0, addedToFavoritesAt: Date(), totalFiles: 1)
        for isRetry in [false, true] {
            await #expect(throws: PlaybackFailure.needs(.method([]))) { _ = try await Self.resolver.resolve(favorite: favorite, isRetry: isRetry) }
        }
    }

    @Test func otherItem_isResolved() async throws {
        let descriptor = FeedDescriptor(identifier: ArchiveIdentifier(identifier: "fine", collection: "test"))
        #expect(try await Self.resolver.resolve(descriptor, in: Self.metadata("fine")).video.mp4File.name == "film.mp4")
    }

    // MARK: - Home and presets

    private func picks(_ count: Int, collections: [String], identifiers: [String]) async throws -> [String] {
        let preferences = HomeFeedPreferences(defaults: try TestDefaults.scratch())
        preferences.addPreset(.test("preset", collections: collections, identifiers: identifiers.map { .test($0) }, selected: true))
        preferences.setUseDefaultCollections(false)
        preferences.selectPreset(withId: "preset")
        let selection = IdentifierSelectionService(defaults: try TestDefaults.scratch(), preferences: preferences, database: .shared)
        return try await ArchiveService(selection: selection).pickHomeIdentifiers(count: count, recent: [], failed: []).map(\.identifier)
    }

    /// Most of this collection is blocked, and somebody can have turned it on.
    @Test func presetWithTheCollection_picksTheOthersOnly() async throws {
        let picks = try await picks(60, collections: ["primetimers"], identifiers: [])
        #expect(!picks.isEmpty)
        #expect(BlockedItems.all.isDisjoint(with: picks))
    }

    @Test func presetWithSavedVideos_picksTheOthersOnly() async throws {
        let picks = try await picks(12, collections: [], identifiers: Array(Self.blocked.prefix(5)) + ["fine"])
        #expect(!picks.isEmpty && Set(picks) == ["fine"])
        #expect(try await self.picks(3, collections: [], identifiers: Array(Self.blocked.prefix(2))).isEmpty)
    }

    // MARK: - Search and Similar

    /// The index stores one collection for each video, so leaving out collections does not keep them out.
    @Test(arguments: [true, false]) func searchAndSimilar_leaveThemOut_withoutGaps(isSimilar: Bool) async throws {
        var ranked = (0..<45).map { "other-\($0)" }
        let others = ranked
        for (index, identifier) in Self.blocked.enumerated() { ranked.insert(identifier, at: min(index * 2, ranked.count)) }
        if isSimilar { ranked.insert("source", at: 0) }
        let backend = try await SearchBackend(results: ranked)
        let context = isSimilar ? SearchQueryContext(similarToIdentifier: "source") : SearchQueryContext(query: "trains")
        var pages: [[String]] = []
        for page in 0..<4 { pages.append(try await backend.searchManager.search(queryContext: context, page: page).map(\.identifier.identifier)) }
        #expect(pages.map(\.count) == [20, 20, 5, 0], "A page that is not full is taken for the last one")
        #expect(pages.flatMap { $0 } == others)
    }

    @Test func searchWithoutBlockedItems_asksOnce() async throws {
        let backend = try await SearchBackend()
        _ = try await backend.searchManager.search(queryContext: SearchQueryContext(query: "trains"))
        #expect(await backend.queries.map(\.topK) == [20])
    }
}

extension QueueSuites {
    @MainActor @Suite(.timeLimit(.minutes(1))) struct BlockedItemsQueueTests {
        /// A favorite keeps its place, shows that it is not available, and is not asked for again.
        @Test func blockedItemInAList_keepsItsPlace_andIsLeftAlone() async throws {
            let blocked = try #require(BlockedItems.all.min()), library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let resolver = VideoResolver(archiveService: ArchiveService())
            let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["a", blocked, "c", "d"]) }), configuration: .quick,
                                      connectivity: AsyncStream { $0.yield(NetworkConditions()) }) {
                $0.identifier.identifier == blocked ? try await resolver.resolve($0, in: BlockedItemsTests.metadata(blocked)) : try await library.resolve($0)
            }
            queue.start()
            defer { queue.endSession() }
            await eventually("set aside, and the one after it ready") {
                queue.isPlayingCurrent && queue.next?.isUnavailable == true && queue.ahead.dropFirst().first?.isReady == true
            }
            #expect(queue.next?.identifier == blocked && queue.next?.attempts == 1)
            #expect(queue.advance()?.identifier == blocked)
            await always("no other attempt", for: 0.5) { queue.current?.isUnavailable == true && queue.current?.attempts == 1 }
            #expect(queue.advance()?.identifier == "c" && queue.isPlayingCurrent)
        }

        @Test func presetOfBlockedItems_saysThatItsVideosAreGone() async throws {
            let blocked = Set(BlockedItems.all.sorted().prefix(2))
            let queue = PlaybackQueue(source: RandomFeedSource { _, _, _ in [] }, configuration: .quick,
                                      connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { _ in throw PlaybackFailure.timedOut }
            let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: queue)
            defer { queue.endSession() }
            // The model reads the stored settings once more after it was made, so keep this preset chosen
            await eventually("explained") {
                model.applySettings(HomeFeedPool(presetID: "test", identifiers: blocked))
                return model.errorMessage?.contains("no longer available") == true
            }
        }
    }
}
