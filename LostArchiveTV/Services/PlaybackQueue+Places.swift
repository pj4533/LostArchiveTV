//
//  PlaybackQueue+Places.swift
//  LostArchiveTV
//
//  A small preset, or a short list, shows the same video again and again. This is about which place in it each slot starts from, and
//  what the slots with the same video have in common.
//

import Foundation

extension PlaybackQueue {
    // MARK: - Sharing

    /// A small preset, and a list that is shorter than the stock, come round again, so the same video is in the queue more than once.
    /// Each time it starts where its own lookup says, which is somewhere else every time. Only those that start at the same place, such
    /// as a favorite or a short video, load once, and all of them use that.
    func shareData() {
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

    /// So many places use one asset at most.
    private static let mostPlaces = 4

    /// The index of a recording of many hours is larger than everything else that is loaded of it. An asset never forgets anything, so
    /// after a few places in it the next slot gets a new one. They are counted, because all of them can come before any has loaded.
    private func lendsIndex(_ other: QueueSlot, to slot: QueueSlot) -> Bool {
        guard let index = largeIndexBytes(slot), !other.isStored, other.assetShare?.places ?? 1 < Self.mostPlaces else { return false }
        return Double(heldBytes(of: other)) < index * 2 + Double(configuration.fullBytes)
    }

    /// Whether a slot is better off when it waits for what another one is loading.
    func waits(_ slot: QueueSlot, for other: QueueSlot) -> Bool {
        guard other !== slot, other.isSameVideo(as: slot) else { return false }
        if slot.resumeTime == nil, slot.firstStart == other.firstStart, other === current || !hasLoaded(other) { return true }
        // A film does one thing at a time. With all of them in line, the video that the user comes to next would wait for all.
        if slot.isStored { return other.opening != nil }
        return largeIndexBytes(slot) != nil && other !== current && !hasLoaded(other)
    }

    /// What this slot needs is on its way for a nearer one.
    func isLoadingElsewhere(_ slot: QueueSlot, _ neighbours: [QueueSlot]) -> Bool {
        guard !slot.holdsData, slot !== ahead.first, slot !== behind.last else { return false }
        return neighbours.contains { $0.state == .buffering && !$0.isSlow && waits(slot, for: $0) }
    }

    // MARK: - Borrowing a place

    /// The user swipes faster than this video loads, and the next one has nothing yet. Then it starts from a place of the same video
    /// that is loaded: the one that was shown longest ago. As soon as loading keeps up, every slot has its own place again.
    /// - Parameter left: the slot that was on screen until now.
    func borrowPlace(for slot: QueueSlot, after left: QueueSlot?) {
        guard lastInterval < configuration.borrowsWithin, !slot.isVisited, slot.video != nil, !slot.isSwipeReady, !slot.isUnavailable,
              // It is there, and only its first picture is being decoded
              slot.lastReading.map({ isReady(slot, $0) }) != true else { return }
        let same = allSlots.filter { $0 !== slot && $0.isSameVideo(as: slot) }
        /// Smaller is better. The place just shown is the last resort, and one that is still to come is only better than that.
        func rank(_ start: Double) -> (Int, Double) {
            if let left, left.isSameVideo(as: slot), left.firstStart == start { return (2, 0) }
            let shown = same.filter { $0.isVisited && $0.firstStart == start }.map(\.leftAt).max()
            return shown.map { (0, $0) } ?? (1, 0)
        }
        // A video that starts at 0 does so for a reason, see `StartPositionPolicy`
        let lenders = same.compactMap { other in loadedPlace(other).map { (slot: other, place: $0, rank: rank(other.firstStart)) } }
            .filter { $0.slot.firstStart == slot.firstStart || $0.slot.firstStart > 0 && slot.firstStart > 0 }
        guard let lender = lenders.min(by: { $0.rank < $1.rank }) else { return }
        slot.releasePlayer()
        slot.state = .idle
        slot.isSlow = false
        // Whoever asks later where this one began gets the true answer
        slot.video = slot.video?.starting(at: lender.slot.firstStart)
        slot.share(lender.slot, from: lender.place)
        SwipeMetrics.event("place_borrowed", ["feed": configuration.feedName, "id": slot.identifier, "slot": "\(slot.number)",
                                              "from": "\(lender.slot.number)", "at": String(format: "%.1f", lender.place)])
    }

    /// Where another slot can start from what this one has loaded: where it was left, because there is a picture of that, else where it began.
    private func loadedPlace(_ slot: QueueSlot) -> Double? {
        guard slot.holdsData, hasLoaded(slot), let place = slot.isPrimed ? slot.primedTime : slot.loadedFrom ?? slot.lastReading?.time else { return nil }
        return !slot.isStored || holdsPieces(slot, from: place) ? place : nil
    }

    // MARK: - Places in one film

    /// Whether a film has in memory what a player needs to start there.
    func holdsPieces(_ slot: QueueSlot, from place: Double) -> Bool {
        guard let stretch = slot.session?.stretch(from: place) else { return false }
        return stretch.reachesEnd || stretch.pieces >= PieceLedger.Stretch.neededPieces
    }

    /// All places in a film share the memory for its pieces, see `KeptPlaces`. Those beyond what fits would only push out the nearer ones.
    func fittingInFilms(_ stock: [QueueSlot], after nearest: [QueueSlot]) -> [QueueSlot] {
        var counts: [ObjectIdentifier: Int] = [:]
        for slot in (current.map { [$0] } ?? []) + nearest { if let session = slot.session { counts[ObjectIdentifier(session), default: 0] += 1 } }
        return stock.filter { slot in
            guard let session = slot.session else { return true }
            let count = counts[ObjectIdentifier(session), default: 0]
            guard count < session.fittingPlaces ?? .max else { return false }
            counts[ObjectIdentifier(session)] = count + 1
            return true
        }
    }

    /// - Parameter slots: all that wait, the most urgent first.
    func tellPlaces(_ slots: [QueueSlot]) {
        let slots = (current.map { [$0] } ?? []) + slots, films = slots.compactMap(\.session)
        // One place is what a film keeps anyway
        for (id, places) in Dictionary(grouping: slots.filter { $0.session != nil }, by: { $0.session.map(ObjectIdentifier.init) }) where allSlots.filter({ $0.session.map(ObjectIdentifier.init) == id }).count > 1 {
            films.first { ObjectIdentifier($0) == id }?.keep(places: places.map { slot in
                guard slot.player != nil else { return startPlace(of: slot) }
                return slot.isPositioned ? slot.lastReading?.time ?? slot.startTime : slot.startTime
            })
        }
    }
}
