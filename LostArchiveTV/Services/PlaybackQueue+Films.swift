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
                self.build(slot, session)
            case .failure(let error):
                slot.opening = nil
                self.filmFailed(slot, error)
            }
            self.publish()
            self.scheduleUpdate()
        }
    }

    /// Makes the film from where the player starts until it can start. A player asks only for as much as it wants to have ahead,
    /// and that can be a single piece, with which no film counts as ready. What is asked for here is awaited, so the slot is
    /// starved meanwhile and not stuck.
    private func build(_ slot: QueueSlot, _ session: FilmSession) {
        guard slot.player != nil else { return }
        let place = slot.startTime
        slot.opening = Task { [weak self, weak slot, number = slot.loadNumber] in
            let failure: Error?
            // The asset that comes with it is for nobody: the player has its own
            do { _ = try await session.reopened(at: place); failure = nil } catch { failure = error }
            guard let self, let slot, slot.loadNumber == number, slot.session === session, !Task.isCancelled else { return }
            slot.opening = nil
            if let failure {
                self.filmFailed(slot, failure)
                self.publish()
                self.scheduleUpdate()
            } else {
                slot.observer?.report()
            }
        }
    }

    private func priority(of slot: QueueSlot) -> StorePriority {
        slot === current ? .current : liveIDs.contains(slot.id) ? .neighbour : .stock
    }

    /// What a player of a film needs, and a player of a file does not.
    func configureFilm(_ slot: QueueSlot, _ item: AVPlayerItem, _ player: AVPlayer) {
        // In place of the forward buffer of a neighbour: without it the player wants 50 seconds of film before it is ready
        FilmSession.configure(item, rate: 1)
        slot.forwardBuffer = item.preferredForwardBufferDuration
        // An Apple TV cannot reach a server inside this app. The picture stays here, and the sound goes to the route.
        player.allowsExternalPlayback = false
        // A list of pieces carries no title, so the lock screen would show none
        if let title = slot.video?.title {
            let name = AVMutableMetadataItem()
            name.identifier = .commonIdentifierTitle
            name.value = title as NSString
            name.extendedLanguageTag = "und"
            item.externalMetadata = [name]
        }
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
        Logger.videoPlayback.notice("\(slot.identifier): its film did not open, \(String(describing: found), privacy: .public)")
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

    /// An item of a starved film has ended. Such an item never goes on, so the film gets a new one at the same place, and no
    /// attempt is counted.
    ///
    /// - Returns: false when the film is not starved, and the failure is one.
    func reopenStarvedFilm(_ slot: QueueSlot) -> Bool {
        guard isStarved(slot) else { return false }
        rememberPosition(slot)
        SwipeMetrics.event("slot_starved", ["feed": configuration.feedName, "id": slot.identifier, "method": slot.methodName])
        // Keeps the time since the load began: a starved film is slow, and in Home ready ones go ahead of it
        let began = slot.loadStarted
        openFilm(slot)
        if slot.state == .buffering { slot.loadStarted = began }
        publish()
        return true
    }

    /// From `checkDeadlines`, while a film is starved: it is late, not broken, and its time begins when the bytes are there.
    func waitForFilm(_ slot: QueueSlot) {
        slot.lastProgress = now
        slot.pictureDue = nil
    }

    /// From `checkDeadlines`, for a film that is not starved and still has not moved on within its deadline. No error ever comes
    /// for a piece with nonsense in it: the film has everything, and its player says nothing.
    func checkFilm(_ slot: QueueSlot) {
        // Neither waiting for bytes nor open
        guard slot.player != nil else { return filmFailed(slot, FilmFailure.unknown("opening")) }
        let isEnough = slot.session?.stretch(from: filmPlace(slot)).isEnough ?? false
        playbackFailed(slot, isEnough ? .wrongMethod : .timedOut)
    }
}
