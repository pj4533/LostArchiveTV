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
        let names = ["a", "b", "c", "d", "e", "f"]
        rows.place = { names.firstIndex(of: $0) }
        identifiers(names.reversed()).forEach(rows.rowAppeared)
        await eventually("all prepared") { rows.preparedRows.count == 6 }
        #expect(Set(await library.lookups.prefix(3).map(\.identifier.identifier)) == ["a", "b", "c"])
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
        let wasFromStart = PlaybackPreferences.alwaysStartAtBeginning
        defer { PlaybackPreferences.alwaysStartAtBeginning = wasFromStart }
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

        PlaybackPreferences.alwaysStartAtBeginning = !wasFromStart
        _ = try await rows.resolve(descriptor("setting"))
        #expect(await library.lookupCount("setting") == 2, "it would start at the wrong place")
        PlaybackPreferences.alwaysStartAtBeginning = wasFromStart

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
        let library = try await library(["gone": .fails(.itemUnavailable), "hangs": .never, "hangs too": .never])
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
        let defaults = try #require(UserDefaults(suiteName: "RowPreparerTests"))
        defaults.removePersistentDomain(forName: "RowPreparerTests")
        let model = SearchViewModel(favoritesManager: FavoritesManager(defaults: defaults), configuration: .quick,
                                    connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { try await library.resolve($0) }
        let names = identifiers(["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"])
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
}
}
