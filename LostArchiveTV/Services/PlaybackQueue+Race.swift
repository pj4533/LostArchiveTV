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
              memory == .normal, shortageBegan == nil, let first = slot.source, first.method == .direct,
              let source = slot.sources.first(where: {
                  $0.isDirect && $0.file.name == first.file.name && $0.directURL != first.directURL && slot.failures[$0.id] == nil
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
        begin(RivalLoad(source: source, start: slot.startTime, onChange: rivalHandler(for: slot, source)), for: slot, first)
    }

    /// Called while a slot loads directly. A file that keeps its sound far from its pictures sends megabytes, and its player has
    /// nothing to show for them: it reads one place after the other over one connection. Made from the index, the same film
    /// needs only the bytes of its first seconds, from wherever they lie. So that way starts beside the first one, and the
    /// first that can play is used.
    ///
    /// The other direction does not exist: a film that is slow is waiting for bytes, and the file itself would be no faster.
    func startMethodRivalIfStarved(_ slot: QueueSlot) {
        guard slot.rival == nil, !slot.hadRival, !slot.isPrimed, slot.state == .buffering, network.isSatisfied,
              memory == .normal, shortageBegan == nil, let first = slot.source, first.method == .direct,
              slot.isOpened, let reading = slot.lastReading, reading.totalLoaded < 0.01, let opened = slot.openedBytes,
              let source = slot.sources.first(where: {
                  $0.method == .indexed && $0.file.name == first.file.name && slot.failures[$0.id] == nil
                      && slot.tried[$0.file.name]?.contains($0.method) != true
              }) else { return }
        // The measure of `isArriving`: bytes come, more than the video plays, and nothing of them counts as loaded
        let perSecond = slot.video?.mp4File.averageBitrate.map { $0 / 8 } ?? 2000
        guard Double(reading.bytes - opened) > perSecond * Self.starvedSeconds else { return }
        if network.isGenerous {
            if slot !== current {
                guard allSlots.filter({ $0.rival != nil }).count < configuration.rivals, playerCount < configuration.mostPlayers,
                      lostBytes < configuration.rivalBytes + usedBytes / 4 else { return }
            }
        } else {
            // Data costs money here. The film needs less of it than the file would, but only the video on screen is worth both.
            guard slot === current else { return }
        }
        guard let session = configuration.films.session(for: source.film, identifier: slot.identifier, start: slot.startTime,
                                                        statedSeconds: source.file.duration) else { return }
        slot.hadRival = true
        begin(RivalLoad(source: source, start: slot.startTime, session: session, onChange: rivalHandler(for: slot, source)), for: slot, first)
    }

    /// The video plays, or could at once, but without its sound. The film that has it starts beside, at the same place, and takes over
    /// when it can play. So the picture goes on, and the few seconds that nobody has heard come once more.
    ///
    /// - Returns: false when there is no room for a second player now.
    func giveSound(_ slot: QueueSlot, _ source: PlaybackSource) -> Bool {
        let playing = slot.isReady ? slot.player?.currentTime().seconds : nil
        let place = playing.flatMap { $0.isFinite ? $0 : nil } ?? slot.lastReading?.time ?? slot.startTime
        guard slot.rival == nil, network.isSatisfied, memory == .normal, let first = slot.source,
              slot === current || playerCount < configuration.mostPlayers,
              let session = configuration.films.session(for: source.film, identifier: slot.identifier, start: place,
                                                        statedSeconds: source.file.duration) else { return false }
        slot.hadRival = true
        begin(RivalLoad(source: source, start: place, session: session, onChange: rivalHandler(for: slot, source)),
              for: slot, first)
        return true
    }

    /// Seconds of video that have arrived as bytes, with none of it loaded, before the other way starts.
    private static let starvedSeconds = 5.0

    /// What follows when the rival can play, or cannot.
    func rivalHandler(for slot: QueueSlot, _ source: PlaybackSource) -> @MainActor (RivalLoad, PlaybackFailure?) -> Void {
        { [weak self, weak slot] rival, failure in
            guard let self, let slot, slot.rival === rival else { return }
            let bringsSound = self.isGettingSound(slot)
            if let failure {
                if failure != .noResources { slot.failures[source.id] = failure }
                self.endRace(slot)
                if bringsSound, failure != .noResources, let next = self.filmWithSound(for: slot), self.giveSound(slot, next) { return }
                // The same file, played the same way: the first one only waits for a picture that will not come either
                if failure == .noPicture, source.way == slot.source?.way, slot.state == .buffering { self.playbackFailed(slot, failure) }
            } else if bringsSound, self.hasMovedAway(slot, from: rival) {
                self.endRace(slot)
                _ = self.giveSound(slot, source)
            } else {
                self.lostBytes += slot.heldBytes
                self.noteTime(of: slot)
                self.use(rival, for: slot)
            }
        }
    }

    /// Whether the user has gone to another place while the film with the sound was loading. It would take them back.
    private func hasMovedAway(_ slot: QueueSlot, from rival: RivalLoad) -> Bool {
        guard slot.isReady, let place = slot.player?.currentTime().seconds, place.isFinite else { return false }
        // Twice, because the video may run at double speed
        return place < rival.start - 2 || place > rival.start + (now - rival.began) * 2 + 2
    }

    private func begin(_ rival: RivalLoad, for slot: QueueSlot, _ first: PlaybackSource) {
        // One that has started has found its keyframe, so the rival goes to the same place
        rival.seek(toleranceBefore: slot.isPositioned ? .zero : Self.firstTolerance.before,
                   toleranceAfter: slot.isPositioned ? .zero : Self.toleranceAfter(isStored: rival.source.isStored))
        slot.rival = rival
        rival.use(priority(of: slot))
        SwipeMetrics.event("rival_start", ["feed": configuration.feedName, "id": slot.identifier,
                                           "ms": "\(Int((now - slot.loadStarted) * 1000))",
                                           "first": first.host, "second": rival.source.host, "method": rival.source.method.rawValue,
                                           "servers": configuration.servers.summary])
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
        if let way = slot.source?.way { slot.shown.insert(way) }
        deviceDecodes(slot)
        if !slot.isPrimed, slot.heldBytes > 0, let host = slot.source?.directURL?.host {
            configuration.inspector.record.noteFile(of: slot.identifier, host: host)
        }
        if !slot.isTimed, !slot.isPrimed { usedBytes += slot.heldBytes }
        noteTime(of: slot)
        // Unless it brings the sound that this one leaves out
        if !isGettingSound(slot) { endRace(slot) }
    }

    /// Notes how long the first source took, or has taken until now.
    func noteTime(of slot: QueueSlot, atLeast least: Double = 0) {
        guard !slot.isTimed, !slot.isPrimed, let url = slot.source?.directURL else { return }
        slot.isTimed = true
        configuration.servers.note(url, seconds: max(least, now - slot.loadStarted), duration: slot.video?.mp4File.duration)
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
        guard let player = rival.player, let observer = rival.observer, let item = player.currentItem else { return takeFilm(of: rival, for: slot) }
        if slot === current { noticeUserPause() }
        slot.rival = nil
        logEnd(slot, rival, winner: "second")
        slot.releasePlayer()
        slot.forgetData()
        // A film comes with the rival's place among its owners. Its asset is the item's, and the video keeps none.
        setSource(slot, rival.source, video: slot.video?.playing(from: rival.source, asset: rival.source.isStored ? nil : rival.asset),
                  session: rival.handOverSession())
        setTitle(of: item, for: slot)
        slot.state = .buffering
        slot.holdsData = true
        slot.hadRival = true
        slot.player = player
        slot.startTime = rival.start
        slot.isPositioned = rival.isPositioned
        slot.loadStarted = rival.began
        slot.lastProgress = now
        slot.observer = observer
        if slot.isStored { configureFilm(slot, item, player) }
        observer.handler = handler(for: slot, item)
        observer.mayLoadGap = gapCheck(for: slot)
        observer.onPicture = pictureHandler(for: slot)
        rival.picture.taker = pictureHandler(for: slot)
        rival.stop(keepsPlayer: true)
        if slot === current { announceCurrentPlayer() }
        publish()
        scheduleUpdate()
        slot.observer?.report()
    }

    /// The first source has failed before the rival had a player: its film is not made as far as a start needs. So the slot waits
    /// for the film like any other that is played this way.
    private func takeFilm(of rival: RivalLoad, for slot: QueueSlot) {
        guard let session = rival.handOverSession() else { return }
        slot.rival = nil
        logEnd(slot, rival, winner: "second")
        rival.stop()
        rememberPosition(slot)
        slot.releasePlayer()
        // Its requests go on for a minute otherwise, also without a player
        if let old = slot.video?.asset, !allSlots.contains(where: { $0 !== slot && $0.video?.asset === old }) { old.cancelLoading() }
        slot.forgetData()
        setSource(slot, rival.source, session: session)
        slot.state = .idle
        publish()
        scheduleUpdate()
    }

    private func logEnd(_ slot: QueueSlot, _ rival: RivalLoad, winner: String) {
        SwipeMetrics.event("rival_end", ["feed": configuration.feedName, "id": slot.identifier, "winner": winner,
                                         "ms": "\(Int((now - rival.began) * 1000))",
                                         "first_ms": "\(Int((now - slot.loadStarted) * 1000))",
                                         "lost_mb": String(format: "%.1f", Double(winner == "first" ? rival.bytes : slot.heldBytes) / 1_000_000)])
    }
}
