//
//  PlaybackQueue+Planning.swift
//  LostArchiveTV
//
//  Which videos are in the queue, in which order, and which of them hold a player.
//

import Foundation

extension PlaybackQueue {
    static let streakLimit = 5
    private static let recentLimit = 1000

    var context: FeedContext { FeedContext(recent: recent, failed: unplayable) }

    /// Runs `update` once, after the current work on the main thread. Keeps a swipe itself free of loading work.
    func scheduleUpdate() {
        guard !isUpdateScheduled else { return }
        isUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isUpdateScheduled else { return }
                self.update()
            }
        }
    }

    /// Brings everything in line with the current state. Safe to call at any time, as often as needed.
    func update() {
        isUpdateScheduled = false
        guard isRunning else { return publish() }
        if !isInteracting { settle() }
        plan()
        startFeedIfPossible()
        publish()
        if !isPaused { load() }
    }

    // MARK: - Order

    /// Changes that move videos around. They must not happen under the user's finger.
    private func settle() {
        if !evicted.isEmpty {
            (behind + ahead).filter { evicted.contains($0.identifier) }.forEach(discard)
            behind.removeAll { evicted.contains($0.identifier) }
            ahead.removeAll { evicted.contains($0.identifier) }
            evicted = []
        }
        if needsReplan { needsReplan = !replan() }
        guard source.isUnordered else { return }

        for slot in behind + ahead where slot.isUnavailable { discard(slot) }
        behind.removeAll(where: \.isUnavailable)
        ahead.removeAll(where: \.isUnavailable)
        sortReadyFirst()
        // Only a ready video may take over by itself. The ones still loading stay next in line.
        if let current, current.isUnavailable, let index = ahead.firstIndex(where: \.isReady) {
            discard(current)
            land(on: ahead.remove(at: index), how: "replace")
        }
    }

    /// Lets ready videos go ahead of the ones still loading. Among the ready ones the oldest goes first, so a slow
    /// video is shown as soon as it has loaded, right after the one already waiting to be next. Videos the user has
    /// seen keep their places.
    private func sortReadyFirst() {
        let upcoming = Array(ahead.drop(while: \.isVisited))
        let next = upcoming.first.flatMap { $0.isReady ? $0 : nil }
        let ready = upcoming.filter { $0.isReady && $0 !== next }.sorted { $0.number < $1.number }
        let before = ahead.count > upcoming.count ? ahead[ahead.count - upcoming.count - 1] : current
        let sorted = separatingRepeats((next.map { [$0] } ?? []) + ready + upcoming.filter { !$0.isReady }, after: before)
        if !zip(upcoming, sorted).allSatisfy({ $0 === $1 }) { ahead = ahead.prefix(while: \.isVisited) + sorted }
    }

    /// A small preset has the same video in the queue more than once. Sorting must not put the two next to each other
    /// while there is another one to go between them.
    private func separatingRepeats(_ slots: [QueueSlot], after before: QueueSlot?) -> [QueueSlot] {
        var rest = slots, result: [QueueSlot] = []
        while !rest.isEmpty {
            let last = (result.last ?? before)?.identifier
            result.append(rest.remove(at: rest.firstIndex { $0.identifier != last } ?? 0))
        }
        return result
    }

    /// A list starts at once with its entry. An unordered feed starts with the first video that is ready.
    private func startFeedIfPossible() {
        guard current == nil, let first = ahead.first, !source.isUnordered || first.isReady else { return }
        ahead.removeFirst()
        land(on: first, how: "start")
    }

    // MARK: - Planning

    /// Adds entries until there are enough on both sides.
    func plan() {
        // Entries from a changed pool must not end up behind the old ones
        guard isRunning, !needsReplan || ahead.isEmpty || !source.isUnordered else { return }
        let wanted = configuration.lookahead + configuration.extraPlanned
        let isEnough: ([QueueSlot]) -> Bool = { slots in
            slots.count >= wanted * 2 || slots.filter { !$0.isSlow && !$0.isUnavailable }.count >= wanted
        }
        while planHold == nil || ahead.isEmpty, !isEnough(ahead),
              let descriptor = source.descriptor(after: (ahead.last ?? current)?.descriptor.position, context: context) {
            ahead.append(QueueSlot(descriptor: descriptor))
            if source.isUnordered { remember(descriptor.identifier.identifier) }
        }
        while !isEnough(behind), let first = (behind.first ?? current)?.descriptor.position,
              let descriptor = source.descriptor(before: first) {
            behind.insert(QueueSlot(descriptor: descriptor), at: 0)
        }
        while behind.count > configuration.historyLimit { discard(behind.removeFirst()) }
        while ahead.count > configuration.historyLimit + wanted * 2 { discard(ahead.removeLast()) }
    }

    private func remember(_ identifier: String) {
        recent.removeAll { $0 == identifier }
        recent.append(identifier)
        if recent.count > Self.recentLimit { recent.removeFirst(recent.count - Self.recentLimit) }
    }

    /// The list or the pool changed. A list is rebuilt on both sides in the new order, reusing every slot that is
    /// still in it. In an unordered feed everything coming up is replaced.
    /// - Returns: false when the feed has no new entry yet, and everything stays as it is.
    private func replan() -> Bool {
        guard let current, let old = current.descriptor.position else {
            guard source.isUnordered, self.current != nil else {
                ahead.forEach(discard)
                ahead = []
                return true
            }
            guard let first = source.descriptor(after: nil, context: context) else { return false }
            ahead.forEach(discard)
            ahead = [QueueSlot(descriptor: first)]
            remember(first.identifier.identifier)
            return true
        }
        let anchor = source.descriptor(at: old)?.position ?? old
        current.descriptor.position = anchor
        var pool = ahead + behind.reversed()

        func take(_ descriptor: FeedDescriptor) -> QueueSlot {
            guard let index = pool.firstIndex(where: { $0.identifier == descriptor.identifier.identifier }) else {
                return QueueSlot(descriptor: descriptor)
            }
            let slot = pool.remove(at: index)
            slot.descriptor.position = descriptor.position
            return slot
        }

        let aheadCount = ahead.count, behindCount = behind.count
        ahead = []
        while ahead.count < aheadCount,
              let descriptor = source.descriptor(after: ahead.last?.descriptor.position ?? anchor, context: context) {
            ahead.append(take(descriptor))
        }
        pool.reverse()
        behind = []
        while behind.count < behindCount,
              let descriptor = source.descriptor(before: behind.first?.descriptor.position ?? anchor) {
            behind.insert(take(descriptor), at: 0)
        }
        pool.forEach(discard)
        return true
    }

    // MARK: - Loading order

    /// Decides which videos hold a player now, and starts what is missing, the most urgent first.
    private func load() {
        let lookahead = min(network.lookahead(maximum: configuration.lookahead), memory == .tight ? 2 : .max)
        let trailing = configuration.trailing
        let isForward = direction == .forward
        // The side the user is moving to gets more. The other side never gets less than what a turn needs.
        let next = window(ahead, count: isForward ? lookahead : min(lookahead, trailing))
        let previous = window(behind.reversed(), count: isForward ? trailing : max(lookahead, trailing))
        let (leading, following) = isForward ? (next, previous) : (previous, next)

        let kept = Set((next.keep + previous.keep + next.load + previous.load).map(\.id))
        let upcoming = isForward ? ahead : behind.reversed()
        let lookups = upcoming.prefix(leading.load.count + configuration.extraResolved)
        let lookedUp = Set(lookups.map(\.id))
        for slot in behind + ahead where !kept.contains(slot.id) {
            if slot.player != nil || (slot.state == .resolving && !lookedUp.contains(slot.id)) { park(slot) }
        }

        let extra = memory != .normal ? 0 : network.extraOpened(maximum: configuration.extraResolved)
        let opened = Set(upcoming.prefix(leading.load.count + extra).map(\.id))
        let withData = memory != .normal ? 0 : configuration.keepData
        for slot in behind.dropLast(withData) + ahead.dropFirst(withData) where !opened.contains(slot.id) { slot.releaseData() }

        if let current { startLoading(current) }
        guard flickHold == nil else { return }
        let neighbours = interleave(leading.load, following.load)
        // A current video that has trouble loading gets most of the connection. On a metered one it always does.
        let isWaiting = current?.state == .buffering && (current?.isSlow == true || !network.isGenerous)
        let limit = isWaiting ? 1 : network.isGenerous ? configuration.parallelLoads : min(2, configuration.parallelLoads)
        for slot in neighbours {
            let active = neighbours.filter { $0.state == .buffering && !$0.isSlow }.count
            startLoading(slot, mayCreatePlayer: active < limit || slot === leading.load.first)
        }
        for slot in lookups { startLoading(slot, mayCreatePlayer: false) }
        for slot in neighbours + lookups.filter({ opened.contains($0.id) }) { openAhead(slot) }
    }

    /// - Parameter slots: one side of the queue, nearest first.
    /// - Returns: the slots to load, and the ones that may keep what they have. Slow videos do not use up the
    ///   count: others load beyond them, and a few of them keep loading next to those.
    private func window(_ slots: [QueueSlot], count: Int) -> (load: [QueueSlot], keep: [QueueSlot]) {
        let playable = slots.filter { !$0.isUnavailable }
        let healthy = playable.filter { !$0.isSlow }
        let kept = healthy.prefix(memory == .tight ? count : max(count, configuration.keep))
        // The ones that are loading go on. Free places go to the ones that have waited longest, so all get a turn.
        let places = min(configuration.slowPlayers, network.lookahead(maximum: configuration.slowPlayers))
        let slow = playable.prefix(configuration.lookahead + configuration.extraPlanned).filter(\.isSlow)
        let chosen = slow.sorted { ($0.isLoading ? 0 : $0.retryAt) < ($1.isLoading ? 0 : $1.retryAt) }
            .prefix(places)
        let load = Set((healthy.prefix(count) + chosen).map(\.id))
        return (playable.filter { load.contains($0.id) }, Array(kept.dropFirst(count)))
    }

    private func interleave(_ first: [QueueSlot], _ second: [QueueSlot]) -> [QueueSlot] {
        (0..<max(first.count, second.count)).flatMap { index in
            [first, second].compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
    }
}
