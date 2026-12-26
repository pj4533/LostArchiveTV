//
//  PlaybackQueue+Race.swift
//  LostArchiveTV
//
//  A load that takes much longer than usual gets a rival: the same video from the other server that holds it. The first
//  that can play is used, and the other is let go. Nothing that has arrived is thrown away before that.
//

import AVFoundation
import Foundation

extension PlaybackQueue {
    /// Called while a slot loads.
    func startRivalIfLate(_ slot: QueueSlot) {
        guard slot.rival == nil, !slot.hadRival, !slot.isPrimed, slot.state == .buffering, network.isSatisfied,
              memory == .normal, shortageBegan == nil, let first = slot.source,
              let source = slot.sources.first(where: {
                  $0.isDirect && $0.file.name == first.file.name && $0.playURL != first.playURL && slot.failures[$0.playURL] == nil
              }) else { return }
        let elapsed = now - slot.loadStarted
        if network.isGenerous {
            guard elapsed > lateAfter(slot) else { return }
            if slot !== current {
                guard allSlots.filter({ $0.rival != nil }).count < configuration.rivals, playerCount < configuration.mostPlayers,
                      lostBytes < configuration.rivalBytes + usedBytes / 4 else { return }
            }
        } else {
            // Data costs money here. Only for the video on screen, and only when it would otherwise start over, which
            // costs as much.
            guard slot === current, elapsed > configuration.stallDeadline else { return }
        }
        slot.hadRival = true
        let rival = RivalLoad(source: source, start: slot.startTime, onChange: rivalHandler(for: slot, source))
        // One that has started has found its keyframe, so the rival goes to the same place
        rival.seek(toleranceBefore: slot.isPositioned ? .zero : Self.firstTolerance.before,
                   toleranceAfter: slot.isPositioned ? .zero : Self.firstTolerance.after)
        slot.rival = rival
        SwipeMetrics.event("rival_start", ["feed": configuration.feedName, "id": slot.identifier, "ms": "\(Int(elapsed * 1000))",
                                           "first": first.playURL.host ?? "", "second": source.playURL.host ?? "",
                                           "servers": configuration.servers.summary])
    }

    /// What follows when the rival can play, or cannot.
    func rivalHandler(for slot: QueueSlot, _ source: PlaybackSource) -> @MainActor (RivalLoad, PlaybackFailure?) -> Void {
        { [weak self, weak slot] rival, failure in
            guard let self, let slot, slot.rival === rival else { return }
            if let failure {
                if failure != .noResources { slot.failures[source.playURL] = failure }
                self.endRace(slot)
            } else {
                self.lostBytes += slot.heldBytes
                self.noteTime(of: slot)
                self.use(rival, for: slot)
            }
        }
    }

    /// Much longer than usual for a video of this length.
    private func lateAfter(_ slot: QueueSlot) -> Double {
        let duration = slot.video?.mp4File.duration
        let usual = configuration.servers.usualSeconds(duration: duration) ?? 0
        return max(configuration.rivalAfter, usual * 2) / (slot === current ? 2 : 1)
    }

    /// The first source has what it takes. Remembers how long that took, for the choice of the next ones.
    func firstDataArrived(_ slot: QueueSlot) {
        lastPicture = now
        slot.hadPicture = true
        slot.picturedAt = now
        if let name = slot.source?.file.name { slot.shown.insert(name) }
        deviceDecodes(slot)
        if !slot.isPrimed, slot.heldBytes > 0, let host = slot.source?.playURL.host {
            configuration.inspector.record.noteFile(of: slot.identifier, host: host)
        }
        if !slot.isTimed, !slot.isPrimed { usedBytes += slot.heldBytes }
        noteTime(of: slot)
        if slot.rival != nil { endRace(slot) }
    }

    /// Notes how long the first source took, or has taken until now.
    func noteTime(of slot: QueueSlot, atLeast least: Double = 0) {
        guard !slot.isTimed, !slot.isPrimed, let source = slot.source else { return }
        slot.isTimed = true
        configuration.servers.note(source.playURL, seconds: max(least, now - slot.loadStarted), duration: slot.video?.mp4File.duration)
    }

    /// Lets the rival go.
    func endRace(_ slot: QueueSlot) {
        guard let rival = slot.rival else { return }
        slot.rival = nil
        // Before it has opened, the player does not tell how much of the index has arrived
        lostBytes += max(rival.bytes, Int64((slot.video?.mp4File.duration ?? 600) * 800))
        rival.stop()
        logEnd(slot, rival, winner: "first")
    }

    /// The slot goes on with the player of the rival, and with everything that has loaded.
    func use(_ rival: RivalLoad, for slot: QueueSlot) {
        guard let item = rival.player.currentItem else { return }
        if slot === current { noticeUserPause() }
        slot.rival = nil
        logEnd(slot, rival, winner: "second")
        slot.releasePlayer()
        slot.forgetData()
        slot.source = rival.source
        slot.video = slot.video?.playing(from: rival.source, asset: rival.asset)
        slot.state = .buffering
        slot.holdsData = true
        slot.hadRival = true
        slot.player = rival.player
        slot.startTime = rival.start
        slot.isPositioned = rival.isPositioned
        slot.loadStarted = rival.began
        slot.lastProgress = now
        slot.observer = rival.observer
        rival.observer.handler = handler(for: slot, item)
        rival.observer.mayLoadGap = gapCheck(for: slot)
        rival.observer.onPicture = pictureHandler(for: slot)
        rival.stop(keepsPlayer: true)
        if slot === current { announceCurrentPlayer() }
        publish()
        scheduleUpdate()
        slot.observer?.report()
    }

    private func logEnd(_ slot: QueueSlot, _ rival: RivalLoad, winner: String) {
        SwipeMetrics.event("rival_end", ["feed": configuration.feedName, "id": slot.identifier, "winner": winner,
                                         "ms": "\(Int((now - rival.began) * 1000))",
                                         "first_ms": "\(Int((now - slot.loadStarted) * 1000))",
                                         "lost_mb": String(format: "%.1f", Double(winner == "first" ? rival.bytes : slot.heldBytes) / 1_000_000)])
    }
}
