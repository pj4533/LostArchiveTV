//
//  FeedSource.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// A place in a list feed. Lists change while they are on screen, so the identifier finds the place again
/// when the index has moved.
struct FeedPosition: Hashable, Sendable {
    let index: Int
    let identifier: String
    /// How many times the feed has wrapped around the end of the list to get here.
    var lap = 0
}

/// One entry of a feed, before anything about it has been loaded.
struct FeedDescriptor: Equatable, Sendable {
    let identifier: ArchiveIdentifier
    /// Nil in a random feed, where entries have no order.
    var position: FeedPosition?

    // Set by the queue just before resolving:

    /// Files of this item that are already in the feed.
    var avoidedFiles: Set<String> = []
    /// The file to stay with, once one was chosen.
    var chosenFile: String?
    /// An earlier attempt failed, so addresses must be looked up again.
    var isRetry = false
}

/// What a source needs to know about the queue when it chooses an entry.
struct FeedContext {
    /// Identifiers that were in the queue, oldest first.
    var recent: [String] = []
    /// Identifiers that will not play. An unordered feed does not offer them.
    var failed: Set<String> = []
}

/// Supplies the queue with entries. A nil answer means "nothing now"; `onChange` says when to ask again.
@MainActor
protocol FeedSource: AnyObject {
    /// True when entries have no order, so the queue may play whichever is ready first.
    var isUnordered: Bool { get }
    /// True while more entries are on their way.
    var isLoading: Bool { get }
    var onChange: (() -> Void)? { get set }

    /// The entry at a place in a list, or nil when it is no longer there.
    func descriptor(at position: FeedPosition) -> FeedDescriptor?
    func descriptor(after position: FeedPosition?, context: FeedContext) -> FeedDescriptor?
    func descriptor(before position: FeedPosition) -> FeedDescriptor?
    /// The queue could not load this one so far and needs its place. It should come again later.
    func putBack(_ identifier: ArchiveIdentifier)
    /// Drops everything prepared in advance, because the pool of videos changed.
    func reset()
}

extension FeedSource {
    /// Entries of a list keep their places.
    func putBack(_ identifier: ArchiveIdentifier) {}
}

// MARK: - Random (home)

/// An endless random feed. Picking reads the database, so a few picks are kept in stock.
@MainActor
final class RandomFeedSource: FeedSource {
    typealias Picker = @Sendable (_ count: Int, _ recent: [String], _ failed: Set<String>) async throws -> [ArchiveIdentifier]

    let isUnordered = true
    private(set) var isLoading = false
    var onChange: (() -> Void)?

    private let pick: Picker
    private let stockSize: Int
    private let retryDelay: Double
    /// Seconds until a video that was put back is offered again. Longer from the second time on.
    private let returnDelays: (first: Double, later: Double)
    private var putBack: [(identifier: ArchiveIdentifier, due: Double)] = []
    private var timesPutBack: [String: Int] = [:]
    private var stock: [ArchiveIdentifier] = []
    private var refill: Task<Void, Never>?
    private var generation = 0

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(stockSize: Int = 12, retryDelay: Double = 2, returnDelays: (first: Double, later: Double) = (60, 300), pick: @escaping Picker) {
        self.returnDelays = returnDelays
        self.stockSize = stockSize
        self.retryDelay = retryDelay
        self.pick = pick
    }

    convenience init(archiveService: ArchiveService) {
        self.init { try await archiveService.pickHomeIdentifiers(count: $0, recent: $1, failed: $2) }
    }

    func descriptor(after position: FeedPosition?, context: FeedContext) -> FeedDescriptor? {
        putBack.removeAll { context.failed.contains($0.identifier.identifier) }
        if let index = putBack.firstIndex(where: { $0.due <= now }) {
            let identifier = putBack.remove(at: index).identifier
            SwipeMetrics.event("redrawn", ["id": identifier.identifier])
            return FeedDescriptor(identifier: identifier)
        }
        let recent = Set(context.recent), hidden = context.failed.union(putBack.map(\.identifier.identifier))
        // Offering what will not play would only make the queue ask for it again and again
        stock.removeAll { hidden.contains($0.identifier) }
        // Stock was picked a while ago: prefer entries that are still new, then anything but the latest video.
        let index = stock.firstIndex { !recent.contains($0.identifier) }
            ?? stock.firstIndex { $0.identifier != context.recent.last }
            ?? stock.indices.first
        let choice = index.map { stock.remove(at: $0) }
        if stock.count < stockSize / 2 {
            refillStock(recent: context.recent + (choice.map { [$0.identifier] } ?? []), failed: hidden)
        }
        return choice.map { FeedDescriptor(identifier: $0) }
    }

    func descriptor(at position: FeedPosition) -> FeedDescriptor? { nil }
    func descriptor(before position: FeedPosition) -> FeedDescriptor? { nil }

    func reset() {
        generation += 1
        refill?.cancel()
        refill = nil
        isLoading = false
        stock = []
        putBack = []
    }

    func putBack(_ identifier: ArchiveIdentifier) {
        let times = timesPutBack[identifier.identifier, default: 0]
        timesPutBack[identifier.identifier] = times + 1
        putBack.append((identifier, now + (times == 0 ? returnDelays.first : returnDelays.later)))
    }

    private func refillStock(recent: [String], failed: Set<String>) {
        guard refill == nil else { return }
        isLoading = true
        let pick = pick
        let count = stockSize - stock.count
        let known = recent + stock.map(\.identifier)
        refill = Task { [weak self, generation, retryDelay] in
            var picked: [ArchiveIdentifier] = []
            do {
                picked = try await pick(count, known, failed)
            } catch {
                Logger.metadata.error("Could not pick videos for the home feed: \(error.localizedDescription)")
            }
            picked.removeAll { failed.contains($0.identifier) }
            // The queue asks again as soon as this ends, so an empty answer must not return at once
            if picked.isEmpty { try? await Task.sleep(for: .seconds(retryDelay)) }
            guard let self, self.generation == generation else { return }
            self.refill = nil
            self.isLoading = false
            self.stock += picked
            self.onChange?()
        }
    }

    deinit { refill?.cancel() }
}

// MARK: - Lists (search, similar, favorites)

/// A fixed-order feed over a list that belongs to someone else. Entries are never left out: one that cannot be
/// played keeps its place. The feed continues at the top after the last entry, and stops before the first one.
@MainActor
final class ListFeedSource: FeedSource {
    let isUnordered = false
    private(set) var isLoading = false
    var onChange: (() -> Void)?

    private let list: () -> [ArchiveIdentifier]
    /// The list when it was last looked at
    private var known: [ArchiveIdentifier] = []
    /// What came after an entry when it was taken off the list. Nil at the end.
    private var followers: [String: String?] = [:]
    private let hasMore: () -> Bool
    private let loadMore: (() async -> Void)?
    /// Length of the list when a request for more brought nothing. Prevents asking again and again.
    private var exhaustedCount: Int?
    private let retryDelay: Double
    private static let loadMoreDistance = 3

    init(items: @escaping () -> [ArchiveIdentifier], hasMore: @escaping () -> Bool = { false },
         retryDelay: Double = 5, loadMore: (() async -> Void)? = nil) {
        self.retryDelay = retryDelay
        list = items
        self.hasMore = hasMore
        self.loadMore = loadMore
    }

    /// Call when the list changed for a reason other than `loadMore`.
    func itemsDidChange() {
        exhaustedCount = nil
        _ = items()
        onChange?()
    }

    private func items() -> [ArchiveIdentifier] {
        let items = list()
        guard items != known else { return items }
        let present = Set(items.map(\.identifier))
        for (entry, next) in zip(known, known.dropFirst().map(\.identifier) + [nil]) where !present.contains(entry.identifier) {
            followers.updateValue(next, forKey: entry.identifier)
        }
        known = items
        return items
    }

    func index(of identifier: String) -> Int? { items().firstIndex { $0.identifier == identifier } }

    /// The next entries of the list, without beginning again at its end.
    func entries(after identifier: String, count: Int) -> [ArchiveIdentifier] {
        let items = items()
        guard let index = items.firstIndex(where: { $0.identifier == identifier }) else { return [] }
        return Array(items[(index + 1)...].prefix(count))
    }

    func position(at index: Int) -> FeedPosition? {
        let items = items()
        return items.indices.contains(index) ? FeedPosition(index: index, identifier: items[index].identifier) : nil
    }

    func descriptor(at position: FeedPosition) -> FeedDescriptor? {
        let items = items()
        let place = locate(position, in: items)
        return place.isPresent ? Self.descriptor(items, place.index, lap: position.lap) : nil
    }

    func descriptor(after position: FeedPosition?, context: FeedContext) -> FeedDescriptor? {
        let items = items()
        guard !items.isEmpty else {
            requestMore(count: 0)
            return nil
        }
        guard let position else { return Self.descriptor(items, 0, lap: 0) }
        let place = locate(position, in: items)
        let next = place.isPresent ? place.index + 1 : place.index
        if next >= items.count - Self.loadMoreDistance { requestMore(count: items.count) }
        if next < items.count { return Self.descriptor(items, next, lap: position.lap) }
        // At the end of what is loaded, wait for the next page instead of starting over too early.
        // A list with one entry has nothing to swipe to.
        if isLoading || (place.isPresent && items.count == 1) { return nil }
        return Self.descriptor(items, 0, lap: position.lap + 1)
    }

    func descriptor(before position: FeedPosition) -> FeedDescriptor? {
        let items = items()
        let previous = locate(position, in: items).index - 1
        if items.indices.contains(previous) { return Self.descriptor(items, previous, lap: position.lap) }
        guard position.lap > 0, items.count > 1 else { return nil }
        return Self.descriptor(items, items.count - 1, lap: position.lap - 1)
    }

    func reset() { exhaustedCount = nil }

    /// Where a position is now. If its entry was removed, this is the place of the entry that came after it. The old index
    /// does not say that: another device can add entries at the top at the same moment.
    private func locate(_ position: FeedPosition, in items: [ArchiveIdentifier]) -> (index: Int, isPresent: Bool) {
        if items.indices.contains(position.index), items[position.index].identifier == position.identifier {
            return (position.index, true)
        }
        let matches = items.indices.filter { items[$0].identifier == position.identifier }
        if let nearest = matches.min(by: { abs($0 - position.index) < abs($1 - position.index) }) { return (nearest, true) }
        var entry = position.identifier
        while let follower = followers[entry] {
            guard let follower else { return (items.count, false) }
            if let index = items.firstIndex(where: { $0.identifier == follower }) { return (index, false) }
            entry = follower
        }
        return (min(position.index, items.count), false)
    }

    private static func descriptor(_ items: [ArchiveIdentifier], _ index: Int, lap: Int) -> FeedDescriptor {
        FeedDescriptor(identifier: items[index],
                       position: FeedPosition(index: index, identifier: items[index].identifier, lap: lap))
    }

    private func requestMore(count: Int) {
        guard !isLoading, let loadMore, hasMore(), exhaustedCount != count else { return }
        isLoading = true
        Task { [weak self] in
            await loadMore()
            guard let self else { return }
            self.isLoading = false
            let newCount = self.items().count
            self.exhaustedCount = newCount > count ? nil : newCount
            self.onChange?()
            // There is more, but it did not come. Without another attempt, the rest of the list would be left out.
            guard newCount <= count, self.hasMore() else { return }
            try? await Task.sleep(for: .seconds(self.retryDelay))
            if self.exhaustedCount == newCount { self.itemsDidChange() }
        }
    }
}
