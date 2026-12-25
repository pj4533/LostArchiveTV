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

    /// Lets loaded videos go ahead of the ones still loading, with a ready one next, if there is any. Among the others
    /// the oldest goes first, so a slow video is shown as soon as it has loaded, right after the one already waiting to
    /// be next. Videos the user has seen keep their places.
    private func sortReadyFirst() {
        let upcoming = Array(ahead.drop(while: \.isVisited))
        let loaded = upcoming.filter(\.isSwipeReady).sorted { $0.number < $1.number }
        let next = upcoming.first.flatMap { $0.isReady ? $0 : nil } ?? loaded.first(where: \.isReady)
        let before = ahead.count > upcoming.count ? ahead[ahead.count - upcoming.count - 1] : current
        let sorted = separatingRepeats((next.map { [$0] } ?? []) + loaded.filter { $0 !== next }
                                       + upcoming.filter { !$0.isSwipeReady }, after: before)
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
        let wanted = max(configuration.lookahead + configuration.extraPlanned, primeDepth.travel + configuration.extraResolved + 1)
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
        var pool = ahead + behind

        func take(_ descriptor: FeedDescriptor) -> QueueSlot {
            guard let index = pool.firstIndex(where: { $0.identifier == descriptor.identifier.identifier }) else {
                return QueueSlot(descriptor: descriptor)
            }
            let slot = pool.remove(at: index)
            slot.descriptor.position = descriptor.position
            return slot
        }

        // The nearest slots of each side first, because they hold the players. A short list has every entry several
        // times on its way ahead, and those must not take the ones the user just came from.
        let aheadCount = ahead.count, behindCount = behind.count
        pool.reverse()
        behind = []
        while behind.count < behindCount,
              let descriptor = source.descriptor(before: behind.first?.descriptor.position ?? anchor) {
            behind.insert(take(descriptor), at: 0)
        }
        pool.reverse()
        ahead = []
        while ahead.count < aheadCount,
              let descriptor = source.descriptor(after: ahead.last?.descriptor.position ?? anchor, context: context) {
            ahead.append(take(descriptor))
        }
        pool.forEach(discard)
        return true
    }

    // MARK: - Loading order

    /// Decides which videos hold a player now, and starts what is missing, the most urgent first.
    private func load() {
        // Only until the shortage is over
        let most = memory == .tight ? 2 : .max, few = shortageBegan == nil ? Int.max : 1
        let lookahead = min(network.lookahead(maximum: configuration.lookahead), most, few)
        let trailing = min(configuration.trailing, few)
        let isForward = direction == .forward
        // The side the user is moving to gets more. The other side never gets less than what a turn needs.
        let next = window(ahead, count: isForward ? lookahead : min(lookahead, trailing))
        let previous = window(behind.reversed(), count: isForward ? trailing : max(lookahead, trailing))
        let (leading, following) = isForward ? (next, previous) : (previous, next)
        liveIDs = Set((next.keep + previous.keep + next.load + previous.load + allSlots.filter { $0 === current }).map(\.id))

        let upcoming = isForward ? ahead : behind.reversed(), passed = isForward ? behind.reversed() : ahead
        let depth = primeDepth
        let stock = shortageBegan != nil ? [] : interleave(stockWindow(upcoming, depth.travel), stockWindow(passed, depth.other))
            .filter { !liveIDs.contains($0.id) }
        // Further than new data is loaded for, because what is downloaded costs nothing more
        let spare = configuration.primeDepth + configuration.flickExtra
        let withData = memory != .normal ? 0 : max(configuration.keepData, network.primed(maximum: spare))
        let other = memory != .normal ? 0 : max(configuration.keepData, network.primed(maximum: configuration.primeDepth))
        let beyond = interleave(Array(upcoming.dropFirst(withData)), Array(passed.dropFirst(other)))
        let keptData = Set((upcoming.prefix(withData) + passed.prefix(other) + stock + withinSpareData(beyond)).map(\.id))

        let lookups = upcoming.prefix(max(leading.load.count, depth.travel) + configuration.extraResolved)
        let lookedUp = Set((lookups + stock).map(\.id))
        for slot in behind + ahead where !liveIDs.contains(slot.id) {
            let mayFinish = shortageBegan == nil && network.isGenerous && keptData.contains(slot.id)
            let isPriming = mayFinish && slot.state == .buffering && !slot.isPrimed
            if slot.player != nil && !isPriming || slot.state == .resolving && !lookedUp.contains(slot.id) { park(slot) }
        }

        let extra = memory != .normal ? 0 : network.extraOpened(maximum: configuration.extraResolved)
        let opened = Set(upcoming.prefix(leading.load.count + extra).map(\.id))
        for slot in behind + ahead where !keptData.contains(slot.id) && !opened.contains(slot.id) { slot.releaseData() }

        if let current { startLoading(current) }
        guard flickHold == nil else { return }
        let neighbours = interleave(leading.load, following.load)
        // A current video that has trouble loading gets most of the connection. On a metered one it always does.
        let isWaiting = current?.state == .buffering && (current?.isSlow == true || !network.isGenerous)
        let limit = isWaiting ? 1 : network.parallel(maximum: configuration.parallelLoads)
        for slot in neighbours {
            let active = neighbours.filter { $0.state == .buffering && !$0.isSlow && !$0.isPrimed }.count
            // One that is primed needs no connection
            startLoading(slot, mayCreatePlayer: active < limit || slot === leading.load.first || slot.isPrimed)
        }
        for slot in lookups.prefix(leading.load.count + configuration.extraResolved) { startLoading(slot, mayCreatePlayer: false) }
        if !isFirstLoading { prime(stock, neighbours: neighbours, limit: limit) }
        for slot in lookups where allSlots.filter({ $0.state == .resolving }).count < configuration.parallelLookups {
            startLoading(slot, mayCreatePlayer: false)
        }
        // Where nothing is primed, reading the index in advance is the cheap half of it
        guard !network.isGenerous else { return }
        for slot in neighbours + lookups.filter({ opened.contains($0.id) }) { openAhead(slot) }
    }

    /// How far to prime, counted from the current video.
    private var primeDepth: (travel: Int, other: Int) {
        guard memory == .normal else { return (0, 0) }
        let travel = network.primed(maximum: configuration.primeDepth)
        let isFlicking = now - lastMove < 2 && lastInterval < 1
        return (travel + (isFlicking && travel > 0 ? configuration.flickExtra : 0), network.primed(maximum: configuration.primeOther))
    }

    /// The nearest of the videos far away whose data is small enough to keep. After a long run of flicks the way back is
    /// as long, and loading all of it again takes longer than the user does.
    private func withinSpareData(_ slots: [QueueSlot]) -> [QueueSlot] {
        guard memory == .normal, network.isGenerous else { return [] }
        var bytes: Int64 = 0
        return slots.filter { slot in
            // Large ones make way for several small ones
            guard slot.heldBytes > 0, bytes + slot.heldBytes <= configuration.spareBytes else { return false }
            bytes += slot.heldBytes
            return true
        }
    }

    /// Slow videos do not use up the count, wherever they are by now: in Home the others go ahead of them.
    private func stockWindow(_ slots: [QueueSlot], _ depth: Int) -> [QueueSlot] {
        var count = 0
        return slots.prefix(depth * 2).filter { slot in
            if slot.isUnavailable { return false }
            if slot.isSlow { return true }
            count += 1
            return count <= depth
        }
    }

    /// The very first video has the connection to itself and its neighbours. Somebody is looking at a loading screen.
    private var isFirstLoading: Bool {
        guard let current else { return true }
        return lastMove == 0 && current.isLoading && !current.isSlow
    }

    /// Loads the first seconds of videos beyond the ones with players, the nearest first.
    private func prime(_ stock: [QueueSlot], neighbours: [QueueSlot], limit: Int) {
        let loading = (neighbours + stock).filter { $0.state == .buffering && !$0.isPrimed }
        // One that takes long goes on, and others load next to it. But not without end, when every server is slow.
        var active = loading.filter { now - $0.loadStarted < configuration.makesRoomAfter }.count, total = loading.count
        let most = limit < configuration.parallelLoads ? limit + configuration.slowPlayers : configuration.mostLoads
        var lookups = allSlots.filter { $0.state == .resolving }.count
        for slot in stock where !slot.isPrimed {
            if slot.state == .idle, slot.video != nil {
                guard active < limit, total < most else { continue }
                startLoading(slot)
                active += 1
                total += 1
            } else if slot.state == .idle || slot.state == .waiting, lookups < configuration.parallelLookups {
                startLoading(slot, mayCreatePlayer: false)
                lookups += slot.state == .resolving ? 1 : 0
            }
        }
    }

    /// - Parameter slots: one side of the queue, nearest first.
    /// - Returns: the slots to load, and the ones that may keep what they have. Slow videos do not use up the
    ///   count: others load beyond them, and a few of them keep loading next to those.
    private func window(_ slots: [QueueSlot], count: Int) -> (load: [QueueSlot], keep: [QueueSlot]) {
        let playable = slots.filter { !$0.isUnavailable }
        let healthy = playable.filter { !$0.isSlow }
        let kept = healthy.prefix(memory == .tight || shortageBegan != nil ? count : max(count, configuration.keep))
        // The ones that are loading go on. Free places go to the ones that have waited longest, so all get a turn.
        let places = min(configuration.slowPlayers, network.lookahead(maximum: configuration.slowPlayers), shortageBegan == nil ? .max : 1)
        // Where videos are primed, only a slow one that is next in line loads here. Further away it has time to load
        // enough. Taken in early, it counted as ready with a second of video, and its picture came late.
        let reach = primeDepth.travel > 0 ? count : configuration.lookahead + configuration.extraPlanned
        let slow = playable.prefix(reach).filter(\.isSlow)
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
