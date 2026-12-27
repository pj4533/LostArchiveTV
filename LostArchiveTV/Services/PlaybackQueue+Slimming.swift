//
//  PlaybackQueue+Slimming.swift
//  LostArchiveTV
//
//  An asset keeps everything it has downloaded, and nothing makes it forget. A video that was watched for half a minute
//  holds 30 MB, of which coming back to it takes 5. The others leave no memory for the stock that flicks live on. So
//  while nothing else has to load, the video is loaded once more from the place where it is, and the new, small asset takes
//  the place of the old one. Until then the old one stays, so the video is ready all the time.
//

import AVFoundation
import Foundation

/// The same video with only the seconds it goes on with.
@MainActor
final class SlimCopy {
    let slot: QueueSlot
    let source: PlaybackSource
    let video: CachedVideo
    /// The place where the user comes back to.
    let place: Double
    let primer: AssetPrimer
    let began: Double
    /// Set once the seconds are loaded, with the time.
    var result: (start: PrimedStart, at: Double)?
    var hasEnded = false
    var picture: Data?

    init(slot: QueueSlot, source: PlaybackSource, video: CachedVideo, place: Double, began: Double) {
        self.slot = slot
        self.source = source
        self.video = video.playing(from: source)
        self.place = place
        self.began = began
        primer = AssetPrimer(self.video, at: place, patience: .init(longest: 20))
    }
}

extension PlaybackQueue {
    /// Before the next attempt, when one did not work.
    private static let slimmingPause = 60.0
    /// The picture comes a moment after the data.
    private static let picturePatience = 0.5

    /// Called with every tick.
    func slim() {
        guard let copy = slimming else { return startSlimming() }
        guard !copy.hasEnded, mayGoOnSlimming(copy) else { return stopSlimming() }
        if isFlicking, copy.result == nil {
            // The stock needs the connection now
            copy.slot.slimmedAt = nil
            return stopSlimming()
        }
        guard let result = copy.result, copy.picture != nil || now - result.at > Self.picturePatience,
              !isInteracting, !isFlicking else { return }
        slimming = nil
        replace(copy, result.start)
    }

    func stopSlimming() {
        slimming?.primer.stop()
        slimming = nil
    }

    private func startSlimming() {
        // On a metered network every byte costs money, and there the neighbours stop early anyway
        guard network.isGenerous, network.isSatisfied, memory == .normal, shortageBegan == nil, pauseReasons.isSubset(of: [.hidden]),
              !isInteracting, now - max(lastActivity, pausedAt ?? 0) >= configuration.slimsAfter, playerCount < configuration.mostPlayers,
              isPaused || current?.isReady == true && current?.stalledSince == nil,
              // Everything else goes first
              allSlots.filter({ $0.isLoading && !$0.isSlow }).count <= configuration.parallelLoads / 2,
              let slot = allSlots.filter({ isTooLarge($0) }).max(by: { $0.heldBytes < $1.heldBytes }),
              let place = place(of: slot), let source = slot.source, let video = slot.video else { return }
        slot.slimmedAt = now
        let copy = SlimCopy(slot: slot, source: source, video: video, place: place, began: now)
        slimming = copy
        Task { [weak self, weak copy] in
            guard let copy else { return }
            let start = await copy.primer.run { [weak copy] in copy?.picture = $0 }
            if let self, let start { copy.result = (start, self.now) } else { copy.hasEnded = true }
        }
    }

    /// Where the video goes on.
    private func place(of slot: QueueSlot) -> Double? {
        if slot.isReady { return slot.lastReading?.time }
        return slot.state == .idle && slot.isPrimed ? slot.primedTime : nil
    }

    private func isTooLarge(_ slot: QueueSlot) -> Bool {
        // The data of a stored film is in its session, which lets go of it by itself
        guard !slot.isStored, slot.holdsData, slot.state == .ready || slot.state == .idle && slot.isPrimed else { return false }
        if let last = slot.slimmedAt, now - last < Self.slimmingPause { return false }
        // The last seconds of a video are small as they are, and playing starts over from there
        if slot === current {
            guard isResting else { return false }
        } else if slot === ahead.first || slot === behind.last {
            // These have their players until somebody has watched for a while, and for good when there is memory to spare
            guard isDwelling, !isRoomy else { return false }
        }
        // One that nobody has watched stops at about that size, and then a copy is not worth its data
        let most = slot === current ? configuration.fullBytes / 2 : slot.isVisited ? configuration.fullBytes : configuration.fullBytes / 2 * 3
        // The index of a long video is large, and a copy needs it too
        guard slot.heldBytes > max(most, (slot.knownBytes ?? 0) * 2), let asset = slot.video?.asset else { return false }
        // In a short list several places share it. All of them have to go on from the same place.
        return allSlots.allSatisfy { $0 === slot || $0.video?.asset !== asset || mayShare(slot, with: $0) }
    }

    private func mayShare(_ slot: QueueSlot, with other: QueueSlot) -> Bool {
        guard other !== current, other.player == nil, other.isPrimed, let place = place(of: slot), let time = other.primedTime else { return false }
        return abs(time - place) < 1
    }

    private func mayGoOnSlimming(_ copy: SlimCopy) -> Bool {
        let slot = copy.slot
        guard network.isGenerous, network.isSatisfied, memory == .normal, shortageBegan == nil, pauseReasons.isSubset(of: [.hidden]),
              slot !== current || isResting, slot.holdsData, slot.source?.id == copy.source.id,
              allSlots.contains(where: { $0 === slot }), let place = place(of: slot) else { return false }
        // The user has been there in the meantime
        return abs(place - copy.place) < 0.05
    }

    private func replace(_ copy: SlimCopy, _ start: PrimedStart) {
        let slot = copy.slot
        guard let old = slot.video?.asset else { return }
        let before = slot.heldBytes
        let sharing = allSlots.filter { $0 !== slot && $0.video?.asset === old }
        guard sharing.allSatisfy({ mayShare(slot, with: $0) }) else { return }
        let picture = copy.picture ?? slot.picture
        park(slot)
        slot.forgetData()
        slot.video = copy.video
        slot.holdsData = true
        slot.heldBytes = start.bytes
        slot.knownBytes = start.bytes
        slot.primedTime = start.time
        slot.isPrimed = true
        slot.isSlim = true
        slot.picture = picture
        slot.isPictured = true
        for other in sharing {
            other.forgetData()
            other.share(slot, from: start.time)
        }
        // Freeing megabytes takes milliseconds
        DispatchQueue.global(qos: .utility).async { withExtendedLifetime(old) {} }
        SwipeMetrics.event("slot_slimmed", ["feed": configuration.feedName, "id": slot.identifier, "slot": "\(slot.number)",
                                            "ms": "\(Int((now - copy.began) * 1000))", "mb": String(format: "%.1f", Double(start.bytes) / 1_000_000),
                                            "before": String(format: "%.1f", Double(before) / 1_000_000)])
        publish()
        scheduleUpdate()
    }
}
