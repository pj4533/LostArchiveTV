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

    var context: FeedContext { FeedContext(recent: recent, failed: Set(unplayable.keys)) }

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
        tellPriorities()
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
        putBackOldest()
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
        while planHold == nil, !isEnough(ahead),
              let descriptor = source.descriptor(after: (ahead.last ?? current)?.descriptor.position, context: context) {
            ahead.append(QueueSlot(descriptor: descriptor, shapes: configuration.shapes))
            if source.isUnordered { remember(descriptor.identifier.identifier) }
        }
        // During a hold only one, so that there is always a page to swipe to. It is not looked up before the hold ends or the user
        // lands on it: when everything is gone, that would be one lookup after the other without a pause.
        if let planHold, ahead.isEmpty, current != nil,
           let descriptor = source.descriptor(after: current?.descriptor.position, context: context) {
            let slot = QueueSlot(descriptor: descriptor, shapes: configuration.shapes)
            slot.state = .waiting
            slot.retryAt = planHold
            ahead.append(slot)
            if source.isUnordered { remember(descriptor.identifier.identifier) }
        }
        while !isEnough(behind), let first = (behind.first ?? current)?.descriptor.position,
              let descriptor = source.descriptor(before: first) {
            behind.insert(QueueSlot(descriptor: descriptor, shapes: configuration.shapes), at: 0)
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
            ahead = [QueueSlot(descriptor: first, shapes: configuration.shapes)]
            remember(first.identifier.identifier)
            return true
        }
        let anchor = source.descriptor(at: old)?.position ?? old
        current.descriptor.position = anchor
        var pool = ahead + behind
        let seen = Set(behind.filter(\.isVisited).map(\.id))

        func take(_ descriptor: FeedDescriptor, isAhead: Bool) -> QueueSlot {
            // One that the user has seen goes on where it was left, and only the way back leads there. Ahead the video starts anew.
            guard let index = pool.firstIndex(where: {
                $0.identifier == descriptor.identifier.identifier && !(isAhead && seen.contains($0.id))
            }) else {
                return QueueSlot(descriptor: descriptor, shapes: configuration.shapes)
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
            behind.insert(take(descriptor, isAhead: false), at: 0)
        }
        pool.reverse()
        ahead = []
        while ahead.count < aheadCount,
              let descriptor = source.descriptor(after: ahead.last?.descriptor.position ?? anchor, context: context) {
            ahead.append(take(descriptor, isAhead: true))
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
        var next = window(ahead, count: isForward ? lookahead : min(lookahead, trailing))
        if current == nil, source.isUnordered, memory == .normal { next.load = racers(instead: next.load) }
        let previous = window(behind.reversed(), count: isForward ? trailing : max(lookahead, trailing))
        let (leading, following) = isForward ? (next, previous) : (previous, next)
        // Those that may only keep a player belong to the stock when they have none
        let kept = (next.keep + previous.keep).filter { $0.player != nil }
        liveIDs = Set((kept + next.load + previous.load + allSlots.filter { $0 === current }).map(\.id))

        let upcoming = isForward ? ahead : behind.reversed(), passed = isForward ? behind.reversed() : ahead
        let depth = primeDepth
        countStore()
        forgetEmptyMarks()
        shareData()
        let widest = depth.travel > 0 ? network.primed(maximum: configuration.primeDepth) + configuration.flickExtra + configuration.roomyExtra : 0
        let wanted = shortageBegan != nil ? [] : interleave(stockWindow(upcoming, depth.travel, finishing: widest),
                                                            stockWindow(passed, depth.other, finishing: widest), isEven: false)
            .filter { !liveIDs.contains($0.id) }
        let (stock, keptData) = affordable(wanted, others: interleave(upcoming, passed, isEven: false))

        let lookups = upcoming.prefix(max(leading.load.count, depth.travel) + configuration.extraResolved)
        let lookedUp = Set((lookups + stock).map(\.id))
        for slot in behind + ahead where !liveIDs.contains(slot.id) {
            let mayFinish = shortageBegan == nil && depth.travel > 0 && keptData.contains(slot.id)
            let isPriming = mayFinish && slot.state == .buffering && !slot.isPrimed
            // A film that is still opening has no player yet, and loads like one that has
            if (slot.player != nil || slot.opening != nil) && !isPriming || slot.state == .resolving && !lookedUp.contains(slot.id) { park(slot) }
        }

        for slot in behind + ahead where !keptData.contains(slot.id) && !liveIDs.contains(slot.id) { slot.releaseData() }

        if let current { startLoading(current) }
        guard flickHold == nil else { return }
        let neighbours = interleave(leading.load, following.load)
        // A current video that has trouble loading gets most of the connection. On a metered one it always does.
        let isWaiting = current?.state == .buffering && (current?.isSlow == true || !network.isGenerous) || current?.stalledSince != nil
        let limit = isWaiting ? 1 : network.parallel(maximum: configuration.parallelLoads)
        makePlace(for: neighbours, from: stock)
        for slot in neighbours where !rests(slot) && !isLoadingElsewhere(slot, neighbours) {
            let active = neighbours.filter { $0.state == .buffering && !$0.isSlow && !$0.isPrimed }.count
            // One that is primed needs no connection
            startLoading(slot, mayCreatePlayer: active < limit || slot === leading.load.first || slot.isPrimed)
        }
        for slot in lookups.prefix(leading.load.count + configuration.extraResolved) { startLoading(slot, mayCreatePlayer: false) }
        if !isFirstLoading { prime(stock, neighbours: neighbours, limit: limit) }
        for slot in lookups where allSlots.filter({ $0.state == .resolving }).count < configuration.parallelLookups {
            startLoading(slot, mayCreatePlayer: false)
        }
    }

    var isFlicking: Bool { now - lastMove < 2 && lastInterval < 1 }

    /// At launch the first video that is ready is shown, so all that are looked up take part, up to this many. Waiting for the
    /// lookups of the first three cost up to a second.
    var raceLength: Int { max(configuration.lookahead, network.parallel(maximum: configuration.parallelLoads)) }

    private func racers(instead usual: [QueueSlot]) -> [QueueSlot] {
        // In a small preset a video can be planned twice. The later one would only put the two next to each other.
        var names = Set<String>()
        let found = ahead.prefix(raceLength).filter { names.insert($0.identifier).inserted && $0.video != nil && !$0.isUnavailable && !$0.isSlow }
        let others = usual.filter { slot in !found.contains { $0 === slot } }
        return Array((found + others).prefix(max(usual.count, network.parallel(maximum: configuration.parallelLoads))))
    }

    /// How far to prime, counted from the current video.
    private var primeDepth: (travel: Int, other: Int) {
        guard memory == .normal else { return (0, 0) }
        var travel = network.primed(maximum: configuration.primeDepth), other = network.primed(maximum: configuration.primeOther)
        if network.isExpensive {
            // A player that has a fast connection takes much more than the first seconds, up to 33 MB of one video. So what counts is what
            // is there already, and not only how many.
            let waiting = heldBytes(of: direction == .forward ? ahead : behind)
            if waiting > configuration.meteredBytes { travel = min(travel, Self.fewPrimed) }
            other = min(other, Self.fewPrimed)
        }
        // More only where the data costs nothing
        let isSaving = network.isExpensive && travel <= Self.fewPrimed
        let extra = travel == 0 || isSaving ? 0 : (isFlicking ? configuration.flickExtra : 0) + (network.isGenerous && isRoomy ? configuration.roomyExtra : 0)
        return (travel + extra, other)
    }

    /// Where data costs money: how many are always worth it.
    private static let fewPrimed = 4

    /// Decides which videos without a player keep their data, or may load it. Memory is limited, so the nearest go first.
    /// - Parameters:
    ///   - wanted: the ones to prime.
    ///   - others: all of them. What is downloaded costs nothing more, and after a long run of flicks the way back is as long.
    private func affordable(_ wanted: [QueueSlot], others: [QueueSlot]) -> (stock: [QueueSlot], kept: Set<UUID>) {
        guard memory == .normal else { return ([], []) }
        let liveSlots = allSlots.filter { liveIDs.contains($0.id) && $0.holdsData }
        // Shared with one that counts already
        var counted = Set(liveSlots.compactMap(holding))
        let most = mostBytes
        plannedBytes = most
        let limit = max(most / 4, most - heldBytes(of: liveSlots))
        var bytes: Int64 = 0
        /// A little more to stay than to come in. Otherwise one that turns out larger than expected is loaded for nothing.
        func fits(_ size: Int64, isLoaded: Bool) -> Bool {
            guard bytes + size <= (isLoaded ? limit / 4 * 5 : limit) else { return false }
            bytes += size
            return true
        }
        var kept = Set<UUID>()
        let stock = wanted.filter { slot in
            if slot.isPrimed, let data = holding(slot), !counted.insert(data).inserted { return true }
            let held = heldBytes(of: slot)
            let known = slot.isPrimed && held > 0 ? held : slot.knownBytes
            return fits(known ?? expectedBytes(of: slot), isLoaded: slot.isPrimed || slot.state == .buffering)
        }
        kept.formUnion(stock.map(\.id))
        let tried = Set(wanted.map(\.id)).union(liveIDs)
        let reach = network.isGenerous ? others.count : configuration.keepData * 2
        // For those without a known size, only the distance is left to go by
        let near = Set((ahead.prefix(configuration.primeDepth) + behind.suffix(configuration.primeDepth)).map(\.id))
        for slot in others.prefix(reach) where slot.holdsData && !tried.contains(slot.id) {
            let held = heldBytes(of: slot)
            guard let data = holding(slot), held > 0 || near.contains(slot.id) else { continue }
            if !counted.insert(data).inserted || fits(held, isLoaded: true) { kept.insert(slot.id) }
        }
        return (stock, kept)
    }

    // MARK: - What is held

    /// From how many bits a second a film from the byte store is heavy, and how much of it the first two pieces can be: two groups of
    /// pictures, which are up to 8 seconds each in most films of the Archive, and no more than 24 MB.
    private static let heavyBitrate = 4_000_000.0
    private static let heavySeconds = 16.0
    private static let mostHeavyBytes: Int64 = 24_000_000

    /// What a video is expected to hold once its first seconds are loaded, as long as nobody has seen it. A heavy film counts by its
    /// bit rate until then. There used to be only two of them in the stock, whatever the memory: in a feed with many such films the
    /// others waited without loading, the ready videos went ahead of them, and a run of flicks ended on a row of films that had
    /// nothing. They are prepared like all others now, and it is the memory that sets the limit.
    func expectedBytes(of slot: QueueSlot) -> Int64 {
        guard slot.isStored, let bitrate = slot.source?.file.averageBitrate, bitrate >= Self.heavyBitrate else { return typicalBytes }
        return max(typicalBytes, min(Self.mostHeavyBytes, Int64(bitrate / 8 * Self.heavySeconds)))
    }

    /// What holds the data of a slot. Several slots can have it in common: a film from the byte store is in its session,
    /// and everything else in the asset.
    private func holding(_ slot: QueueSlot) -> ObjectIdentifier? {
        slot.isStored ? slot.session.map(ObjectIdentifier.init) : slot.video.map { ObjectIdentifier($0.asset) }
    }

    /// A film grows and shrinks without its slot, which has no player to tell it. An asset grows with every slot that uses it.
    private func heldBytes(of slot: QueueSlot) -> Int64 {
        if slot.isStored { return slot.session?.heldBytes ?? 0 }
        guard slot.holdsData, let asset = slot.video?.asset else { return slot.heldBytes }
        return allSlots.reduce(slot.heldBytes) { $1.video?.asset === asset ? max($0, $1.heldBytes) : $0 }
    }

    func sharesAsset(_ slot: QueueSlot) -> Bool {
        guard !slot.isStored, let asset = slot.video?.asset else { return false }
        return allSlots.contains { $0 !== slot && $0.video?.asset === asset }
    }

    /// What these videos hold together. What two of them share counts once.
    func heldBytes(of slots: [QueueSlot]) -> Int64 {
        Dictionary(slots.compactMap { slot in holding(slot).map { ($0, heldBytes(of: slot)) } }, uniquingKeysWith: max).values.reduce(0, +)
    }

    /// The blocks of the byte store are part of what all videos may hold, and it gets its share of that. Only once a film needs
    /// it: most feeds have none.
    private func countStore() {
        guard configuration.mostBytes == nil, allSlots.contains(where: { $0.session != nil }) else { return }
        ledger.count(configuration.films)
    }

    /// After a memory warning the pieces of a film without a player are gone, see `FilmSessions.memoryIsTight()`. It is primed in
    /// name only, and has to load again, mostly from disk.
    private func forgetEmptyMarks() {
        for slot in behind + ahead where isPrimedInNameOnly(slot) { slot.isPrimed = false }
    }

    private func isPrimedInNameOnly(_ slot: QueueSlot) -> Bool {
        memory != .normal && slot.isStored && slot.isPrimed && slot.state == .idle && slot.session?.heldBytes ?? 0 == 0
    }

    /// All players, also those of second attempts from another server.
    /// A film that is opening is about to have one, unless it only gets its first seconds.
    var playerCount: Int {
        allSlots.reduce(0) { $0 + ($1.player == nil && ($1.opening == nil || $1.isPreparing) ? 0 : 1) + ($1.rival == nil ? 0 : 1) } + (slimming == nil ? 0 : 1)
    }

    /// Neighbours that are primed get their players at once. Loads further away wait for that, the furthest first. They go on
    /// later from what they have.
    private func makePlace(for neighbours: [QueueSlot], from stock: [QueueSlot]) {
        let missing = neighbours.filter { $0.isPrimed && $0.player == nil && !rests($0) }.count
        let surplus = playerCount + missing - configuration.mostPlayers
        guard surplus > 0 else { return }
        stock.filter { $0.player != nil }.suffix(surplus).forEach(park)
    }

    /// Nobody has swiped or touched the video for a while. Where data costs money, it is enough that the feed is not on screen.
    var isDwelling: Bool {
        !isInteracting && (isPaused && !network.isGenerous || now - lastActivity >= network.dwell(configuration.dwellAfter, onWifi: configuration.settledAfter))
    }

    /// Whether a neighbour has loaded enough and does without a player for now. It would download for minutes, up to 33 MB.
    /// Its picture stays, and a touch brings the players of the next and previous videos back.
    func rests(_ slot: QueueSlot) -> Bool {
        // Until a video is on screen they are not neighbours. The first one that is ready is about to be shown, and without
        // its player it never would be. The same when the one on screen cannot be played: in Home, only a ready one takes its
        // place.
        guard slot.isPrimed || slot.isReady, slot !== current, let current, !current.isUnavailable else { return false }
        let isEnough = !network.isGenerous || slot.isSlim || heldBytes(of: slot) > configuration.fullBytes
        // With memory to spare they keep their players on wifi. Getting one back takes a few tenths of a second, which is
        // what the swipe after a minute on one video waited for.
        // Not behind another screen, such as the trim screen, which needs the memory itself.
        if slot === ahead.first || slot === behind.last { return isEnough && isDwelling && !(network.isGenerous && isRoomy && !isPaused) }
        // While the user flicks, a new player would have half a second for its download. It takes the connection from the stock,
        // and the memory: a video that passed held twice what its first seconds take. Within a second it can be next, so one
        // that has a player keeps it.
        return isFlicking ? slot.player == nil : isEnough
    }

    /// Called with every tick. Takes the players away from the neighbours that have loaded enough. Loads again what a memory warning took from films.
    func restNeighbours() {
        // Not while the pages move
        guard !isInteracting, isPaused || now - lastMove > 0.3 else { return }
        var isChanged = false
        for slot in behind + ahead where slot.isReady && slot.player != nil && rests(slot) {
            guard let reading = slot.lastReading, isEnoughToPrime(slot, reading) else { continue }
            if slot.isVisited, slot.picture == nil, !slot.isPictured {
                slot.isPictured = true
                // The one of a primed video had nobody to tell, because the first picture was there already
                slot.observer?.onPicture = pictureHandler(for: slot)
                slot.observer?.takePicture()
                continue
            }
            // Mostly there with the next tick. On a busy device it takes longer, and without the player it never comes.
            guard slot.observer?.isTakingPicture != true else { continue }
            park(slot)
            isChanged = true
        }
        if isChanged { publish() }
        // Paused, nothing would load again
        if !isPaused, (behind + ahead).contains(where: isPrimedInNameOnly) { update() }
    }

    /// A finger is on the video. By the time it lets go, the next and previous videos are about ready.
    func wakeNeighbours() {
        guard isRunning, !isPaused, shortageBegan == nil else { return }
        for slot in [ahead.first, behind.last].compactMap({ $0 }) where slot.isPrimed && slot.state == .idle { startLoading(slot) }
        refreshPreroll(olderThan: min(5, configuration.prerollAge))
        publish()
    }

    /// A small preset, and a list that is shorter than the stock, come round again, so the same video is in the queue more than once.
    /// Each time it starts where its own lookup says, which is somewhere else every time. Only those that start at the same place, such
    /// as a favorite or a short video, load once, and all of them use that.
    private func shareData() {
        for slot in behind + ahead where slot.state == .idle && slot.player == nil && !slot.holdsData && slot.video != nil {
            let others = allSlots.filter { $0 !== slot && $0 !== current && $0.holdsData && $0.isSameVideo(as: slot) && hasLoaded($0) }
            for other in others {
                guard let place = commonPlace(slot, other) else { continue }
                slot.share(other, from: place)
                break
            }
            guard !slot.holdsData, let other = others.first(where: { lendsIndex($0, to: slot) }) else { continue }
            slot.share(other, from: nil)
        }
    }

    private func hasLoaded(_ slot: QueueSlot) -> Bool {
        slot.isPrimed || slot.isReady && slot.lastReading.map { isEnoughToPrime(slot, $0) } == true
    }

    /// Where a slot can begin with what another one has loaded. Never where the user left that one, unless this one was left there too.
    private func commonPlace(_ slot: QueueSlot, _ other: QueueSlot) -> Double? {
        if let resume = slot.resumeTime {
            guard let place = other.isPrimed ? other.primedTime : other.lastReading?.time, abs(place - resume) <= 1 else { return nil }
            return place
        }
        guard slot.firstStart == other.firstStart, let place = other.loadedFrom else { return nil }
        guard other.isVisited else { return place }
        // A film may have let go of its first pieces since. And an asset that somebody has watched is large, and could not be
        // replaced by a small copy as long as others begin somewhere else in it.
        let isGood = other.isStored ? other.session?.stretch(from: place).isEnough == true : heldBytes(of: other) <= configuration.fullBytes
        return isGood ? place : nil
    }

    /// About how much the index of a file takes for each second. See `openingTime`.
    private static let indexBytesPerSecond = 800.0
    /// From this size on, an index is not loaded again for every place in the feed.
    private static let largeIndex = 8_000_000.0

    private func largeIndexBytes(_ slot: QueueSlot) -> Double? {
        guard !slot.isStored, let duration = slot.video?.mp4File.duration else { return nil }
        let bytes = duration * Self.indexBytesPerSecond
        return bytes >= Self.largeIndex ? bytes : nil
    }

    /// The index of a recording of many hours is larger than everything else that is loaded of it. An asset never forgets anything, so
    /// after a few places in it the next slot gets a new one.
    private func lendsIndex(_ other: QueueSlot, to slot: QueueSlot) -> Bool {
        guard let index = largeIndexBytes(slot), !other.isStored else { return false }
        return Double(heldBytes(of: other)) < index * 2 + Double(configuration.fullBytes)
    }

    /// Whether a slot is better off when it waits for what another one is loading.
    private func waits(_ slot: QueueSlot, for other: QueueSlot) -> Bool {
        guard other !== slot, other.isSameVideo(as: slot) else { return false }
        if slot.resumeTime == nil, slot.firstStart == other.firstStart, other === current || !hasLoaded(other) { return true }
        // A film does one thing at a time. With all of them in line, the video that the user comes to next would wait for all.
        if slot.isStored { return other.opening != nil }
        return largeIndexBytes(slot) != nil && other !== current && !hasLoaded(other)
    }

    /// What this slot needs is on its way for a nearer one.
    private func isLoadingElsewhere(_ slot: QueueSlot, _ neighbours: [QueueSlot]) -> Bool {
        guard !slot.holdsData, slot !== ahead.first, slot !== behind.last else { return false }
        return neighbours.contains { $0.state == .buffering && !$0.isSlow && waits(slot, for: $0) }
    }

    /// Slow videos do not use up the count, wherever they are by now: in Home the others go ahead of them.
    ///
    /// - Parameter widest: the most that `depth` can be. It is larger while the user flicks and while there is memory to spare, and
    ///   both end from one moment to the next. A film whose first seconds were on their way then lost its place, and all that had
    ///   arrived for it went with its session: four in ten were begun twice. So one that is being prepared within the widest stock
    ///   finishes. It takes no player, and whether it may keep what it loads is still decided by the memory.
    private func stockWindow(_ slots: [QueueSlot], _ depth: Int, finishing widest: Int) -> [QueueSlot] {
        var count = 0
        return slots.prefix(max(depth, widest) * 2).enumerated().filter { place, slot in
            if slot.isUnavailable { return false }
            if slot.isSlow, place < depth * 2 { return true }
            if !slot.isSlow { count += 1 }
            return count <= depth && place < depth * 2 || slot.isPreparing && count <= widest
        }.map(\.element)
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
        let most = limit < configuration.parallelLoads ? limit + configuration.slowPlayers : .max
        // The places are for films that arrive. Otherwise a few silent servers would keep all others from being prepared
        let waiting = allSlots.filter(isSilent).count
        var players = playerCount, preparing = allSlots.filter(\.isPreparing).count - min(waiting, configuration.mostSilent)
        var lookups = allSlots.filter { $0.state == .resolving }.count
        var nearer = (current.map { [$0] } ?? []) + neighbours
        for slot in stock where !slot.isPrimed {
            defer { nearer.append(slot) }
            if slot.state == .idle, slot.video != nil {
                // A film can load without a player. It takes its part of the connection like any other.
                guard active < limit, total < most,
                      primesWithoutPlayer(slot) ? preparing < configuration.mostPreparing
                          : players < configuration.mostPlayers || (total > active && freePlace()),
                      slot.holdsData || !nearer.contains(where: { waits(slot, for: $0) }) else { continue }
                startLoading(slot)
                active += 1
                total += 1
                players = playerCount
                if slot.isPreparing { preparing += 1 }
            } else if slot.state == .idle || slot.state == .waiting, lookups < configuration.parallelLookups {
                startLoading(slot, mayCreatePlayer: false)
                lookups += slot.state == .resolving ? 1 : 0
            }
        }
    }

    private func isSilent(_ slot: QueueSlot) -> Bool { silence(of: slot) >= configuration.silentAfter }

    /// Seconds since a film that is being prepared last got something.
    func silence(of slot: QueueSlot) -> Double {
        guard slot.isPreparing, let session = slot.session else { return 0 }
        return now - max(session.arrivedAt, slot.loadStarted)
    }

    /// While the user flicks and servers are slow, every place counts. The videos beyond next and previous have loaded what they
    /// need, so their players go before a load has to wait: first on the side the user comes from, the furthest first.
    private func freePlace() -> Bool {
        guard isFlicking else { return false }
        let passed = direction == .forward ? Array(behind) : ahead.reversed(), upcoming = direction == .forward ? ahead.reversed() : Array(behind)
        guard let slot = (passed.dropLast() + upcoming.dropLast()).first(where: {
            slot in slot.isReady && slot.player != nil && slot.lastReading.map { self.isEnoughToPrime(slot, $0) } == true
        }) else { return false }
        park(slot)
        return true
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

    /// - Parameter isEven: false when the first side gets two for each one of the other, beyond the nearest two of both. The memory for
    ///   the stock does not reach for all. After a turn the videos on the other side are still there, and the ones ahead run out sooner.
    private func interleave(_ first: [QueueSlot], _ second: [QueueSlot], isEven: Bool = true) -> [QueueSlot] {
        var first = first[...], second = second[...], result: [QueueSlot] = []
        while !first.isEmpty || !second.isEmpty {
            let share = isEven || result.count < 4 ? 1 : 2
            result += first.prefix(share) + second.prefix(1)
            first = first.dropFirst(share)
            second = second.dropFirst()
        }
        return result
    }
}
