//
//  PlaybackQueue+Damage.swift
//  LostArchiveTV
//
//  What happens when no copy of a video can be decoded at one place. A film with damage in it goes on behind the damage. And as
//  long as no other video shows a picture either, it may be the device, which says nothing about the video.
//

import Foundation

/// One video of an item.
struct VideoKey: Hashable {
    let item: String
    let file: String
}

extension PlaybackQueue {
    // MARK: - Damage in a film that plays

    /// Every server and every copy was asked for this place, and none could show it. The film goes on a little later. While
    /// it still does not play, each step is longer than the one before.
    func passDamage(_ slot: QueueSlot) {
        let place = slot.resumeTime ?? slot.startTime
        // A way that never gave a picture gives none further on either. The others go on behind the damage.
        let blank = Set(slot.reasons.filter { $0.value == .noPicture }.keys)
        slot.reasons = slot.reasons.filter { blank.contains($0.key) }
        slot.tried = Dictionary(grouping: blank, by: \.file).mapValues { Set($0.map(\.method)) }
        slot.unfit = slot.unfit.filter { name, _ in
            let ways = Set(slot.sources.filter { $0.file.name == name }.map(\.way))
            return !ways.isEmpty && ways.isSubset(of: blank)
        }
        slot.failures = [:]
        slot.doubts = slot.doubts.intersection(blank)
        slot.round = 0
        // Nobody has seen any of it, so it may as well begin at its beginning
        let isUnseen = !slot.isVisited && !slot.startsOver && place > 1
        let next = place + Self.firstStep * pow(3, Double(slot.skips))
        guard !isUnseen, next < (slot.length ?? slot.video?.mp4File.duration ?? .infinity) - 2, nextSource(of: slot) != nil else {
            // Nothing is left behind the damage. Every video starts again after its end, and so does this one.
            slot.startsOver = true
            slot.resumeTime = nil
            slot.skips = 0
            return wait(slot, .undecodable)
        }
        slot.skips += 1
        slot.resumeTime = next
        SwipeMetrics.event("damage_passed", ["feed": configuration.feedName, "id": slot.identifier,
                                             "from": String(format: "%.1f", place), "to": String(format: "%.1f", next)])
        useNextSource(slot)
    }

    private static let firstStep = 5.0

    // MARK: - Trouble of the device

    /// Whether the picture may have failed because the device decodes nothing at the moment. Not when another video has shown its
    /// picture since this load began, or since this video last failed in this way.
    func couldBeDevice(_ failure: PlaybackFailure, _ slot: QueueSlot, _ name: String) -> Bool {
        guard failure == .decodeFailed || failure == .noPicture else { return false }
        let since = doubtedAt[VideoKey(item: slot.identifier, file: name)] ?? slot.loadStarted
        return !allSlots.contains { $0.identifier != slot.identifier && $0.picturedAt > since }
    }

    func noteDoubts(_ slot: QueueSlot) {
        for way in slot.doubts { doubtedAt[VideoKey(item: slot.identifier, file: way.file)] = now }
    }

    /// The decoder failed, for this video and maybe for all. Tries again later, at the same place.
    func waitForDecoder(_ slot: QueueSlot) {
        noteDoubts(slot)
        // Only the ways that are in doubt. What another way of the same file did stays as it is.
        for source in slot.sources where slot.doubts.contains(source.way) { slot.failures[source.id] = nil }
        for way in slot.doubts {
            slot.tried[way.file]?.remove(way.method)
            if slot.tried[way.file]?.isEmpty == true { slot.tried[way.file] = nil }
            slot.reasons[way] = nil
            slot.unfit[way.file] = nil
        }
        slot.doubts = []
        wait(slot, .decodeFailed)
    }

    /// A video shows its picture. So whatever had none while nobody had one gets another try. If that ends the same, it is the video.
    func deviceDecodes(_ slot: QueueSlot) {
        for way in slot.shown { doubtedAt[VideoKey(item: slot.identifier, file: way.file)] = nil }
        guard doubtful.contains(where: { $0.item != slot.identifier }) else { return }
        examineDoubtful()
        scheduleUpdate()
    }

    func isDoubtful(_ slot: QueueSlot) -> Bool {
        doubtful.contains { $0.item == slot.identifier && (slot.descriptor.chosenFile ?? $0.file) == $0.file }
    }

    func examineDoubtful() {
        guard !doubtful.isEmpty else { return }
        let slots = allSlots.filter { $0.isUnavailable && isDoubtful($0) }
        for key in doubtful {
            endedVideos[key.item]?[key.file] = nil
            if unplayable[key.item] != nil { unplayable[key.item] = nil }
        }
        doubtful = []
        slots.forEach(examineAgain)
    }
}
