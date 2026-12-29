//
//  PlaybackQueue+RowLoad.swift
//  LostArchiveTV
//
//  A row that was tapped while its video was loading. The queue takes the players over as they are. Letting them go and
//  beginning again on the same asset cost a new connection, the seek and the first picture once more: about a second.
//

import AVFoundation
import Foundation

extension PlaybackQueue {
    /// Goes on with what a list row has begun.
    /// - Returns: false when nothing is left of it.
    func takeOver(_ load: RowLoad, for slot: QueueSlot) -> Bool {
        guard let (lead, other) = load.handOver(), let item = lead.primer.player.currentItem else { return false }
        let primer = lead.primer
        if let source = load.video.sources.first, source != slot.source {
            slot.sources = load.video.sources
            setSource(slot, source, video: load.video.video)
        }
        setTitle(of: item, for: slot)
        slot.state = .buffering
        // It is late as soon as it would have been for the row
        slot.loadStarted = primer.began
        slot.loadBegan = slot.loadBegan ?? now
        slot.lastProgress = now
        slot.holdsData = true
        slot.isSlim = false
        slot.heldBytes = primer.bytes
        slot.picture = lead.picture.picture
        slot.player = primer.player
        slot.startTime = primer.start
        slot.isPositioned = primer.isPositioned
        slot.isSeeking = !primer.isPositioned
        slot.seekAttempts = 1
        slot.observer = primer.observer
        primer.handOver { [weak slot, number = slot.loadNumber] finished in
            guard let slot, slot.loadNumber == number else { return }
            slot.isSeeking = false
            if finished { slot.isPositioned = true }
            slot.lastReading = nil
            slot.observer?.playheadMoved(start: slot.startTime)
        }
        primer.observer.handler = handler(for: slot, item)
        primer.observer.mayLoadGap = gapCheck(for: slot)
        primer.observer.onPicture = pictureHandler(for: slot)
        if lead.picture.picture == nil { lead.picture.taker = pictureHandler(for: slot) }
        if let other {
            slot.hadRival = true
            slot.rival = RivalLoad(other.player.primer, source: other.source, picture: other.player.picture, onChange: rivalHandler(for: slot, other.source))
        }
        if slot === current {
            announceCurrentPlayer()
            // The connection belongs to it for a moment
            if lastMove == 0 { flickHold = now + 0.5 }
        }
        primer.observer.report()
        return true
    }
}
