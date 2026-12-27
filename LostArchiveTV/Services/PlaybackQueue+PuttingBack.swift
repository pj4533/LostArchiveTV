//
//  PlaybackQueue+PuttingBack.swift
//  LostArchiveTV
//
//  Home never gives up a video that has trouble. But one that waits for ever takes a place, and a long evening would fill the
//  queue with them. So the oldest goes back to the feed, which offers it again later.
//

import Foundation

extension PlaybackQueue {
    /// Not when everything has trouble: then others would fare no better, and the queue would go through the whole feed.
    func putBackOldest() {
        guard network.isSatisfied else { return }
        // A film from the byte store never fails for want of bytes. Without any it waits like the others, for as long as nobody sends some.
        let waiting = ahead.filter { !$0.isVisited && ($0.state == .waiting && $0.attempts > 0 || $0.state == .buffering && $0.isSlow && isStarved($0)) }
        guard waiting.count > configuration.mostWaiting,
              let oldest = waiting.filter({ $0.loadBegan.map { now - $0 > configuration.putsBackAfter && lastPicture > $0 } ?? false })
                .min(by: { $0.number < $1.number }) else { return }
        ahead.removeAll { $0 === oldest }
        discard(oldest)
        source.putBack(oldest.descriptor.identifier)
        SwipeMetrics.event("deferred", ["feed": configuration.feedName, "id": oldest.identifier, "attempts": "\(oldest.attempts)"])
    }
}
