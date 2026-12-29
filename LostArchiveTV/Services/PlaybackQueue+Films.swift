//
//  PlaybackQueue+Films.swift
//  LostArchiveTV
//
//  Everything that a slot does differently when its video is played from the byte store, see `FilmSession`. The other files
//  of the queue call into this one at a few named places, and otherwise treat such a slot like any other.
//
//  The two differences that matter:
//  - A film must be open before it gets a player, because a player gives up on a film that does not answer within 20
//    seconds. So between `openFilm` and the player, the slot loads without a player.
//  - The store knows what has arrived and what was asked for. A film that waits for bytes is late, not broken, and nothing
//    that its player does or says meanwhile counts against it.
//

import AVFoundation
import AVKit
import Foundation
import OSLog

extension PlaybackQueue {
    // MARK: - Readiness

    /// A direct video is ready by what its player says. A film is ready by what the store holds: its player expects to keep
    /// up after one piece, which says nothing.
    func isReady(_ slot: QueueSlot, _ snapshot: SlotReadiness.Snapshot) -> Bool {
        guard slot.isStored else { return SlotReadiness.isReady(snapshot) }
        return slot.session?.isReady(snapshot, at: snapshot.time) ?? false
    }

    /// Whether the player has done its work, and the next one can start from what is there.
    func isEnoughToPrime(_ slot: QueueSlot, _ snapshot: SlotReadiness.Snapshot) -> Bool {
        slot.isStored ? isReady(slot, snapshot) : SlotReadiness.isEnoughToPrime(snapshot)
    }

    /// Everything is there but the picture.
    func lacksOnlyPicture(_ slot: QueueSlot, _ snapshot: SlotReadiness.Snapshot) -> Bool {
        guard slot.isStored else { return SlotReadiness.lacksOnlyPicture(snapshot) }
        var complete = snapshot
        complete.lacksPicture = false
        return snapshot.lacksPicture && isReady(slot, complete)
    }

    /// Whether a slot that gives up its player now can get another one that starts from what is there.
    func holdsEnough(_ slot: QueueSlot, _ reading: SlotReadiness.Snapshot) -> Bool {
        guard slot.isStored else { return reading.isBufferFull || SlotReadiness.isBuffered(reading) }
        return slot.session?.stretch(from: reading.time).isEnough ?? false
    }

    /// The film is late and not broken: bytes are missing that somebody has asked for. Always false for a direct video.
    func isStarved(_ slot: QueueSlot) -> Bool {
        guard slot.isStored, let session = slot.session else { return false }
        return session.isStarved(at: filmPlace(slot))
    }

    /// Where the film is, or will be once it has a player. Before the playhead is there, it says nothing.
    private func filmPlace(_ slot: QueueSlot) -> Double {
        guard slot.player != nil else { return startPlace(of: slot) }
        return slot.isPositioned ? slot.lastReading?.time ?? slot.startTime : slot.startTime
    }

    /// Where the next player of a slot begins.
    func startPlace(of slot: QueueSlot) -> Double {
        (slot.isPrimed ? slot.primedTime : nil) ?? slot.resumeTime ?? (slot.startsOver ? 0 : slot.video?.startPosition ?? 0)
    }

    // MARK: - Opening

    /// The only way to a player for a stored slot. Until the film is open, the slot loads without one.
    func openFilm(_ slot: QueueSlot) {
        guard slot.video != nil, let source = slot.source, source.isStored else { return }
        slot.releasePlayer()
        guard let session = takeSession(slot) else {
            // As in `setSource`: this build has no such films
            slot.failures[source.id] = .needs(.method([source.method]))
            return useNextSource(slot)
        }
        slot.state = .buffering
        slot.loadStarted = now
        slot.loadBegan = slot.loadBegan ?? now
        slot.lastProgress = now
        slot.toldPriority = priority(of: slot)
        session.use(priority(of: slot))
        open(slot, session)
    }

    /// - Parameter isRepeated: the last try was interrupted, which happens when the app is not on screen.
    private func open(_ slot: QueueSlot, _ session: FilmSession, isRepeated: Bool = false) {
        slot.opening = Task { [weak self, weak slot, films = configuration.films, number = slot.loadNumber] in
            if isRepeated {
                await films.whenResumed()
                // Whatever interrupted it without the app leaving must not become a loop without a pause
                try? await Task.sleep(for: .milliseconds(500))
            }
            let result: Result<AVURLAsset, Error>
            do { result = .success(try await session.asset()) } catch { result = .failure(error) }
            guard let self, let slot, slot.loadNumber == number, slot.session === session, !Task.isCancelled else { return }
            switch result {
            case .success(let asset):
                self.createPlayer(slot, asset: asset)
                self.build(slot, session, from: slot.startTime)
            case .failure(let error):
                slot.opening = nil
                self.filmFailed(slot, error)
            }
            self.publish()
            self.scheduleUpdate()
        }
    }

    // MARK: - First seconds without a player

    /// Whether this slot gets its first seconds from `prepareFilm`. Next to the screen a film needs its player anyway, and one
    /// whose picture only a player can decode gets its first seconds like a file.
    func primesWithoutPlayer(_ slot: QueueSlot) -> Bool {
        // A packaged film whose first picture leans on earlier ones says so when asked, and then gets a player as well
        guard let method = slot.source?.method, [.indexed, .packagedCopy, .packagedConvert].contains(method),
              !slot.isPrimed, !slot.primesWithPlayer else { return false }
        return slot !== current && !liveIDs.contains(slot.id)
    }

    /// Loads the first seconds of a film and decodes its first picture, without a player: the film makes its pieces from the bytes
    /// in the store, and they stay there. So a film in the stock takes no decoder, and a swipe to it finds the very picture that
    /// its player starts with. Until it is done, the slot loads without a player, as in `openFilm`.
    func prepareFilm(_ slot: QueueSlot) {
        guard slot.video != nil, let source = slot.source, source.isStored else { return }
        slot.releasePlayer()
        guard let session = takeSession(slot) else {
            slot.failures[source.id] = .needs(.method([source.method]))
            return useNextSource(slot)
        }
        slot.state = .buffering
        slot.loadStarted = now
        slot.loadBegan = slot.loadBegan ?? now
        slot.lastProgress = now
        slot.isPreparing = true
        slot.toldPriority = priority(of: slot)
        session.use(priority(of: slot))
        let start = startPlace(of: slot)
        slot.opening = Task { [weak self, weak slot, number = slot.loadNumber] in
            let result: Result<PrimedStart, Error>
            do { result = .success(try await session.prepare(from: start)) } catch { result = .failure(error) }
            guard let self, let slot, slot.loadNumber == number, slot.session === session, !Task.isCancelled else { return }
            slot.opening = nil
            slot.isPreparing = false
            switch result {
            case .success(let primed): self.filmPrepared(slot, primed)
            case .failure(let error) where [.needsPlayer, .decodeFailed].contains(FilmFailure(error)):
                // Everything is loaded, and only a player has the decoder. Or the picture could not be decoded here, which a
                // player has to confirm before it counts against the video. The next plan gives it one, when there is a place.
                slot.primesWithPlayer = true
                slot.state = .idle
            case .failure(let error): self.filmFailed(slot, error)
            }
            self.publish()
            self.scheduleUpdate()
        }
    }

    private func filmPrepared(_ slot: QueueSlot, _ primed: PrimedStart) {
        slot.holdsData = true
        slot.heldBytes = slot.session?.heldBytes ?? primed.bytes
        if slot.heldBytes > 0 { slot.knownBytes = slot.heldBytes }
        if let resume = slot.resumeTime, abs(primed.time - resume) > 1 {
            // Where the user left, the film goes on at that very moment, and not at the keyframe before it. The pieces around it
            // are the same ones, but the picture is not.
            markPrimed(slot, at: resume)
        } else {
            markPrimed(slot, at: primed.time)
            if let picture = primed.picture { slot.picture = picture }
        }
        slot.state = .idle
        SwipeMetrics.event("slot_primed", ["feed": configuration.feedName, "id": slot.identifier, "slot": "\(slot.number)",
                                           "ms": "\(Int((now - slot.loadStarted) * 1000))", "attempts": "\(slot.attempts)",
                                           "mb": String(format: "%.1f", Double(slot.heldBytes) / 1_000_000),
                                           "why": "stored", "method": slot.methodName, "host": slot.source?.host ?? ""])
        loadSucceeded(slot)
    }

    /// Makes the film from where the player starts until it can start. A player asks only for as much as it wants to have ahead,
    /// and that can be a single piece, with which no film counts as ready. What is asked for here is awaited, so the slot is
    /// starved meanwhile and not stuck.
    private func build(_ slot: QueueSlot, _ session: FilmSession, from place: Double) {
        guard slot.player != nil else { return }
        slot.opening = Task { [weak self, weak slot, number = slot.loadNumber] in
            let failure: Error?
            // The asset that comes with it is for nobody: the player has its own
            do { _ = try await session.reopened(at: place); failure = nil } catch { failure = error }
            guard let self, let slot, slot.loadNumber == number, slot.session === session, !Task.isCancelled else { return }
            slot.opening = nil
            if let failure {
                self.filmFailed(slot, failure)
                self.publish()
            } else {
                slot.observer?.report()
            }
            // Also when nothing changes for this one: others with the same film wait for the end of it, see `waits`
            self.scheduleUpdate()
        }
    }

    /// While a film loads: its player is not always in the piece that `build` began with, for example when it prefers a keyframe
    /// nearby. It has what it wants then, so nobody asks for the rest, and the film would look stuck with half of what it needs.
    func buildWhereItIs(_ slot: QueueSlot, _ snapshot: SlotReadiness.Snapshot) {
        guard slot.isStored, slot.opening == nil, let session = slot.session else { return }
        let stretch = session.stretch(from: snapshot.time)
        guard !stretch.isEnough, !stretch.isAwaited else { return }
        build(slot, session, from: snapshot.time)
    }

    func priority(of slot: QueueSlot) -> StorePriority {
        slot === current ? .current : liveIDs.contains(slot.id) ? .neighbour : .stock
    }

    /// After every plan and from `checkDeadlines`: a swipe brings a film nearer or takes it away, whatever state it is in. A film that was
    /// left and still counted as the one on screen would take the converter and the connections from the one that is there now.
    func tellPriorities() {
        current?.distance = 0
        for (index, slot) in (ahead + behind.reversed()).enumerated() { slot.distance = index + 1 }
        let told = allSlots.filter { $0.session != nil }
        // Two slots with the same video share its film, and the more urgent one decides
        let highest = Dictionary(told.compactMap { slot in slot.session.map { (ObjectIdentifier($0), priority(of: slot)) } }, uniquingKeysWith: max)
        for slot in told {
            guard let session = slot.session, let priority = highest[ObjectIdentifier(session)], slot.toldPriority != priority else { continue }
            slot.toldPriority = priority
            session.use(priority)
        }
        for slot in allSlots { slot.rival?.use(priority(of: slot)) }
    }

    /// What a player of a film needs, and a player of a file does not.
    func configureFilm(_ slot: QueueSlot, _ item: AVPlayerItem, _ player: AVPlayer) {
        // In place of the forward buffer of a neighbour: without it the player wants 50 seconds of film before it is ready
        FilmSession.configure(item, rate: 1)
        slot.forwardBuffer = item.preferredForwardBufferDuration
        // An Apple TV cannot reach a server inside this app. The picture stays here, and the sound goes to the route.
        player.allowsExternalPlayback = false
        slot.toldPriority = priority(of: slot)
        slot.session?.use(priority(of: slot))
    }

    /// Called by everybody who would limit how far a player loads ahead. A film keeps what `configureFilm` gave it.
    func keepFilmBuffer(_ slot: QueueSlot) {
        guard slot.forwardBuffer == 0, let item = slot.player?.currentItem else { return }
        FilmSession.configure(item, rate: 1)
        slot.forwardBuffer = item.preferredForwardBufferDuration
    }

    // MARK: - Failing

    /// The film failed before it had a player. With one, the player reports to `playbackFailed`.
    func filmFailed(_ slot: QueueSlot, _ error: Error) {
        let found = FilmFailure(error)
        Logger.videoPlayback.notice("\(slot.identifier): its film did not open, \(String(describing: found), privacy: .public): \(String(describing: error))")
        if found == .interrupted, let session = slot.session {
            // The app left the screen, and nothing has failed. The film opens when the user is back.
            return open(slot, session, isRepeated: true)
        }
        if found == .replaced, slot.attempts == 0 {
            // What the metadata says is older than the file. With a fresh lookup this very way may work, so nothing is noted
            // against it the first time.
            slot.releasePlayer()
            slot.releaseData()
            slot.attempts += 1
            logRetry(slot, .badAnswer, step: "film")
            slot.state = .waiting
            slot.retryAt = now
            return
        }
        // `.needsPlayer` belongs to priming without a player. Here the player is what was asked for.
        let failure = PlaybackFailure(film: error) ?? .unknown("film")
        slot.releasePlayer()
        slot.isPrimed = false
        sourceFailed(slot, failure, isShort: failure == .noResources, step: "film")
    }

    /// What the observer of a film's player says, before it counts. A list of pieces can look like a file of no known kind
    /// while its first piece is not there.
    func filmMayFail(_ slot: QueueSlot, _ failure: PlaybackFailure) -> Bool {
        guard failure == .noPicture, let session = slot.session else { return true }
        return !isStarved(slot) && session.stretch(from: filmPlace(slot)).isEnough
    }

    /// From `checkDeadlines` and `checkPlayback`: a piece that the player needs next could not be made, and no bytes will change that.
    /// Its player only asks again and again, for up to two minutes, with a picture that stands still. The slot goes on at the same place
    /// in another way.
    ///
    /// - Returns: whether the film has failed.
    func leavesBrokenFilm(_ slot: QueueSlot) -> Bool {
        // `build` reports by itself
        guard slot.isStored, let player = slot.player, slot.opening == nil, let session = slot.session else { return false }
        let stretch = session.stretch(from: filmPlace(slot))
        guard let failure = stretch.failure, !stretch.isEnough || slot.state == .ready else { return false }
        if slot.state == .ready {
            // What is there is played first
            let isWaiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate && stretch.pieces < PieceLedger.Stretch.neededPieces
            guard stretch.seconds < 0.5 || isWaiting else { return false }
        }
        if slot === current { noticeUserPause() }
        rememberPosition(slot)
        filmFailed(slot, failure)
        showStandingPicture(slot)
        publish()
        scheduleUpdate()
        return true
    }

    // MARK: - Going on

    /// The film on screen has run out and stands still. When its item dies of that, the next one takes a while to show anything, so
    /// the picture is taken while there is one.
    func keepStandingPicture(_ slot: QueueSlot, _ reading: SlotReadiness.Snapshot, _ player: AVPlayer) {
        guard slot === current, slot.isPositioned, player.timeControlStatus != .playing, let observer = slot.observer,
              slot.standing.map({ abs($0.time - reading.time) > 0.05 }) ?? true else { return }
        slot.standing = (reading.time, nil, slot.video?.mp4File.name)
        observer.onPicture = { [weak slot] picture in
            guard let slot, slot.standing?.time == reading.time else { return }
            slot.standing?.picture = picture
        }
        observer.takePicture()
    }

    private func showStandingPicture(_ slot: QueueSlot) {
        guard slot === current, let standing = slot.standing, let picture = standing.picture,
              let place = slot.resumeTime, abs(standing.time - place) < 0.2 else { return }
        slot.show(picture, of: standing.file)
    }

    /// How long after a film has waited for bytes its item may stand still before it counts as dead. Such an item says nothing.
    private var deadAfterStarving: Double { configuration.stallDeadline * 4 + 2 }

    /// An item of a film has ended, or stands still. When missing bytes explain that, or the server in this app could not be
    /// reached, the film is not to blame: it gets a new item at the same place as soon as enough bytes are there, which can take
    /// minutes. An item that has ended never goes on by itself. No attempt is counted, nothing is noted against the source, and
    /// the slot does not become slow by this.
    ///
    /// - Parameters:
    ///   - error: what the item said, if anything.
    ///   - isLate: the item says nothing and does not go on, although nothing is missing now.
    /// - Returns: false when nothing of that kind explains it, and the failure is one.
    @discardableResult
    func renew(_ slot: QueueSlot, after error: Error?, isLate: Bool = false) -> Bool {
        guard let session = slot.session, slot.player != nil else { return false }
        // An item that waited too long for its bytes is dead, and its status stays "ready"
        let wasStarved = isLate && slot.starvedAt.map { now - $0 < deadAfterStarving } ?? false
        let isStarving = isStarved(slot) || wasStarved
        guard isStarving || StoredFilmPlayback.isTransport(error) else { return false }
        // Or a paused film would start again by itself
        if slot === current { noticeUserPause() }
        rememberPosition(slot)
        showStandingPicture(slot)
        let place = startPlace(of: slot)
        let isMissing = isStarving || session.isStarved(at: place)
        let since = now
        // A film that had been playing starts to count anew. One that was loading is as slow as it was, and in Home ready
        // ones go ahead of it.
        let began = slot.state == .ready ? now : slot.loadStarted
        slot.releasePlayer()
        slot.state = .buffering
        slot.loadStarted = began
        slot.lastProgress = now
        slot.toldPriority = priority(of: slot)
        session.use(priority(of: slot))
        slot.opening = Task { [weak self, weak slot, number = slot.loadNumber] in
            let result: Result<AVURLAsset?, Error>
            do {
                // Missing bytes are no verdict on the film, however often they are missing. The bytes may arrive between the
                // question and the answer, so the question is not asked again. For a server that could not be reached, the
                // film counts how often that helped at this place.
                let asset = isMissing ? try await session.reopened(at: place) : try await session.renewal(after: error, at: place)
                result = .success(asset)
            } catch { result = .failure(error) }
            guard let self, let slot, slot.loadNumber == number, slot.session === session, !Task.isCancelled else { return }
            switch result {
            case .success(let asset?):
                SwipeMetrics.event("slot_starved", ["feed": self.configuration.feedName, "id": slot.identifier, "method": slot.methodName,
                                                    "s": String(format: "%.1f", self.now - since), "at": String(format: "%.1f", place)])
                self.createPlayer(slot, asset: asset)
            case .success(nil):
                // Nothing was missing: this way has failed with everything it needs
                slot.opening = nil
                slot.isPrimed = false
                self.sourceFailed(slot, .wrongMethod, isShort: false, step: "renew")
            case .failure(let error):
                slot.opening = nil
                self.filmFailed(slot, error)
            }
            self.publish()
            self.scheduleUpdate()
        }
        publish()
        return true
    }

    /// From `checkDeadlines`, while a film is starved: it is late, not broken, and its time begins when the bytes are there.
    func waitForFilm(_ slot: QueueSlot) {
        slot.lastProgress = now
        slot.pictureDue = nil
        if slot.player != nil { slot.starvedAt = now }
    }

    /// From `checkDeadlines`, for a film that is not starved and still has not moved on within its deadline. No error ever comes
    /// for a piece with nonsense in it: the film has everything, and its player says nothing.
    func checkFilm(_ slot: QueueSlot) {
        // Neither waiting for bytes nor open
        guard slot.player != nil else { return filmFailed(slot, FilmFailure.unknown("opening")) }
        // Its item died while the bytes were missing. They are there now, and a new item finds them.
        if renew(slot, after: slot.observer?.lastError, isLate: true) { return }
        let isEnough = slot.session?.stretch(from: filmPlace(slot)).isEnough ?? false
        playbackFailed(slot, isEnough ? .wrongMethod : .timedOut)
    }
}
