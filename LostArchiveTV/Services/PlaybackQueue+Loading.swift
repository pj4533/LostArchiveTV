//
//  PlaybackQueue+Loading.swift
//  LostArchiveTV
//
//  How one slot gets from a planned entry to a player that is ready, and what happens when that fails.
//
//  A failed or stalled video is tried again from the next source: a freshly looked up address, the permanent
//  address, then other copies of the same video. When all have failed it waits a little and starts over, for as long as
//  the slot exists. What ends that is in `PlaybackQueue+Verdicts`.
//

import AVFoundation
import Foundation
import OSLog

extension PlaybackQueue {
    // MARK: - Starting

    func startLoading(_ slot: QueueSlot, mayCreatePlayer: Bool = true) {
        guard !isTriedElsewhere(slot) else { return }
        switch slot.state {
        case .idle where slot.video == nil:
            lookUp(slot)
            // It was prepared, and there was nothing to wait for
            if slot.state == .idle, mayCreatePlayer { load(slot) }
        case .idle where mayCreatePlayer: load(slot)
        case .waiting where now >= slot.retryAt: lookUp(slot)
        default: break
        }
    }

    /// A film further away gets its first seconds without a player, see `prepareFilm`. Everything else gets one.
    private func load(_ slot: QueueSlot) {
        if primesWithoutPlayer(slot) { prepareFilm(slot) } else { createPlayer(slot) }
    }

    /// Stops loading but keeps the slot's place, its video and its position.
    func park(_ slot: QueueSlot) {
        if slot === current { noticeUserPause() }
        rememberPosition(slot)
        // Less than a video is primed with, but loading it again would take longer than the little it may have to wait
        if slot.isReady, let reading = slot.lastReading, holdsEnough(slot, reading) {
            markPrimed(slot, at: reading.time)
        }
        // The asset still holds it, and the buffer display says so
        let buffered = slot.holdsData ? slot.lastReading?.bufferedAhead : nil
        slot.releasePlayer()
        if let buffered, buffered > 0 { slot.bufferedAhead = buffered }
        if slot.state != .waiting, !slot.isUnavailable { slot.state = .idle }
        // The user left before the film with the sound could take over. The next visit has it from the start.
        if slot.state == .idle, let film = filmWithSound(for: slot), setSource(slot, film) { slot.forgetData() }
    }

    func markPrimed(_ slot: QueueSlot, at time: Double) {
        slot.primedTime = time
        slot.isPrimed = true
        slot.hadPieces = slot.isStored && holdsPieces(slot, from: time)
        noteBeginning(slot, time)
    }

    private func noteBeginning(_ slot: QueueSlot, _ time: Double) {
        if slot.loadedFrom == nil, slot.resumeTime == nil { slot.loadedFrom = time }
    }

    /// Before the start position is reached, the playhead says nothing about where the user was.
    func rememberPosition(_ slot: QueueSlot) {
        guard slot.isVisited, slot.isPositioned, slot.hadPicture, let reading = slot.lastReading else { return }
        slot.resumeTime = reading.time
        // The one on screen has moved on from its first picture
        if slot === current { slot.picture = nil }
    }

    func discard(_ slot: QueueSlot) {
        slot.releasePlayer()
        // No film outlives its slots
        if slot.isStored { slot.releaseData() }
        if !slot.isUnavailable { slot.state = .idle }
    }

    func clearFailures(_ slot: QueueSlot) {
        slot.attempts = 0
        slot.round = 0
        slot.failures = [:]
        slot.unfit = [:]
        slot.tried = [:]
        slot.reasons = [:]
        slot.waits = 0
        slot.isSlow = false
        slot.shortages = 0
        slot.startsOver = false
        slot.doubts = []
        slot.skips = 0
    }

    // MARK: - Lookup

    private func lookUp(_ slot: QueueSlot) {
        slot.releasePlayer()
        slot.state = .resolving
        slot.loadStarted = now
        slot.loadBegan = slot.loadBegan ?? now
        slot.lastProgress = now
        slot.descriptor.isRetry = slot.attempts > 0
        slot.descriptor.avoidedFiles = Set(allSlots.compactMap {
            $0 !== slot && $0.identifier == slot.identifier ? $0.descriptor.chosenFile : nil
        } + (endedVideos[slot.identifier] ?? [:]).keys)
        if let ready = prepared?(slot.descriptor) { return lookupSucceeded(slot, ready) }
        slot.resolveTask = Task { [weak self, weak slot, resolve, inspector = configuration.inspector, descriptor = slot.descriptor, number = slot.loadNumber] in
            let result: Result<ResolvedVideo, Error>
            do { result = .success(try await resolve(descriptor)) } catch { result = .failure(error) }
            var isBlocked = false
            if case .failure(PlaybackFailure.itemMissing) = result { isBlocked = await inspector.isBlocked }
            guard let self, let slot, slot.loadNumber == number else {
                // A film that a list row had prepared came with an owner, and nobody takes it now
                if case .success(let resolved) = result { resolved.session?.release() }
                return
            }
            slot.resolveTask = nil
            switch result {
            case .success(let resolved): self.lookupSucceeded(slot, resolved)
            case .failure(let error): self.lookupFailed(slot, PlaybackFailure(error), isBlocked: isBlocked)
            }
            self.update()
        }
    }

    private func lookupSucceeded(_ slot: QueueSlot, _ resolved: ResolvedVideo) {
        slot.sources = resolved.sources
        slot.state = .idle
        configuration.inspector.record.noteAddresses(of: slot.identifier, resolved.sources)
        if resolved.isListed { itemIsListed(slot) }
        if slot.video == nil {
            slot.video = resolved.video
            let isPlayable = resolved.sources.first.map { setSource(slot, $0, video: resolved.video, session: resolved.session) } ?? true
            slot.descriptor.chosenFile = resolved.video.mp4File.name
            // The same video somewhere else in the feed, or earlier
            if let verdict = endedVideos[slot.identifier]?[resolved.video.mp4File.name] { return end(slot, verdict) }
            if !resolved.stillFrames.isEmpty { slot.stillFrames = resolved.stillFrames }
            slot.rowLoad = resolved.rowLoad
            if let primed = resolved.primed {
                slot.holdsData = true
                slot.heldBytes = primed.bytes
                slot.knownBytes = primed.bytes
                markPrimed(slot, at: primed.time)
                slot.picture = primed.picture
            }
            if !isPlayable { useNextSource(slot) }
            noteProbe(slot)
            // The answer can be from before
            if slot.loadStarted < routeChanged { followRoute([slot]) }
        } else {
            resolved.session?.release()
            resolved.rowLoad?.stop()
            useNextSource(slot)
        }
    }

    private func lookupFailed(_ slot: QueueSlot, _ failure: PlaybackFailure, isBlocked: Bool = false) {
        slot.releasePlayer()
        slot.attempts += 1
        if network.isSatisfied { slot.isSlow = true }
        logRetry(slot, failure, step: "lookup")
        guard network.isSatisfied else { return wait(slot, failure) }
        if failure.subject == .item, let verdict = weigh(failure, about: slot, isBlocked: isBlocked) { return end(slot, verdict) }
        // The service that answers lookups may be in trouble, but the known sources may still work
        if nextSource(of: slot) != nil { return useNextSource(slot) }
        wait(slot, failure, notBefore: earliestProof(slot, failure))
    }

    // MARK: - Sources

    func nextSource(of slot: QueueSlot) -> PlaybackSource? {
        slot.sources.first { slot.failures[$0.id] == nil && !isOver($0, for: slot) }
    }

    /// The file did not play in this way although everything was here, or this build does not have the way.
    private func isOver(_ source: PlaybackSource, for slot: QueueSlot) -> Bool {
        slot.unfit[source.file.name] != nil || slot.tried[source.file.name]?.contains(source.method) == true
            || slot.failures[source.id]?.subject == .item
    }

    /// The only place where a slot gets a source, besides `QueueSlot.share`. A stored film gets its session with it.
    ///
    /// - Parameters:
    ///   - video: when it is set up for this source already.
    ///   - session: when somebody has prepared the film. It comes with one owner, which is the slot from now on.
    /// - Returns: false when this build cannot play a source of this kind. That is noted, and the slot needs the next source.
    @discardableResult
    func setSource(_ slot: QueueSlot, _ source: PlaybackSource, video: CachedVideo? = nil, session: FilmSession? = nil) -> Bool {
        let old = slot.session
        slot.source = source
        slot.video = video ?? slot.video?.playing(from: source)
        slot.session = session
        if source.isStored, session == nil { takeSession(slot) }
        // Last, because it can be the same one
        old?.release()
        guard source.isStored, slot.session == nil else { return true }
        slot.failures[source.id] = .needs(.method([source.method]))
        Logger.videoPlayback.error("No \(source.method.rawValue) films in this build")
        return false
    }

    /// The film of a stored source, with the slot as an owner. A slot whose data was let go gets it back with this.
    @discardableResult
    func takeSession(_ slot: QueueSlot) -> FilmSession? {
        if let session = slot.session { return session }
        guard let source = slot.source, source.isStored else { return nil }
        slot.session = configuration.films.session(for: source.film, identifier: slot.identifier,
                                                   start: slot.resumeTime ?? (slot.startsOver ? 0 : slot.video?.startPosition ?? 0),
                                                   statedSeconds: source.file.duration)
        slot.session?.retain()
        return slot.session
    }

    func useNextSource(_ slot: QueueSlot) {
        guard let source = nextSource(of: slot) else { return endRound(slot) }
        // Its requests go on for a minute otherwise, also without a player
        if let old = slot.video?.asset, !allSlots.contains(where: { $0 !== slot && $0.video?.asset === old }) { old.cancelLoading() }
        guard setSource(slot, source) else { return useNextSource(slot) }
        slot.forgetData()
        slot.state = .idle
    }

    /// The source works, and the player still cannot use what it sends.
    private func wayFailed(_ slot: QueueSlot, _ failure: PlaybackFailure) {
        guard let source = slot.source else { return }
        slot.failures[source.id] = failure
        let name = source.file.name
        // With an open file it is the file, wherever it comes from. Otherwise the copy on this server may be damaged, so the
        // others that hold it are asked too. The permanent address leads to one of them. A stored film has asked them all.
        let others = source.isStored ? [] : slot.sources.filter { $0.file.name == name && $0.isDirect && slot.failures[$0.id]?.subject != .method }
        guard failure == .noPicture || others.isEmpty else { return }
        slot.tried[name, default: []].insert(source.method)
        slot.reasons[source.way] = failure
        if couldBeDevice(failure, slot, name) { slot.doubts.insert(source.way) } else { slot.doubts.remove(source.way) }
        // It can still play in another way
        guard slot.sources.allSatisfy({ $0.file.name != name || isOver($0, for: slot) }) else { return }
        slot.unfit[name] = failure
        Logger.videoPlayback.warning("\(slot.identifier)/\(name) does not play: \(failure.logName)")
    }

    /// Every source has failed once.
    private func endRound(_ slot: QueueSlot) {
        if !slot.sources.isEmpty, slot.sources.allSatisfy({ isOver($0, for: slot) }) {
            // A file whose last way is missing in this build has failed in the ways that were tried
            for source in slot.sources where slot.unfit[source.file.name] == nil {
                if let failure = slot.failures[source.id], failure.subject == .method { slot.unfit[source.file.name] = failure }
            }
            return everyWayFailed(slot)
        }
        let failures = Array(slot.failures.values.filter { !$0.isAboutTheWay })
        slot.round += 1
        // The copy that has played is damaged here, and the others are not there. Waiting for them could take for ever.
        if slot.round >= 2 || failures.allSatisfy({ $0.subject == .absence }), slot.sources.contains(where: {
            slot.shown.contains($0.way) && slot.failures[$0.id]?.subject == .method
        }) { return passDamage(slot) }
        // Unless the servers are in trouble, something is wrong at this place. The beginning is the part of a file that is
        // most likely to be there.
        if !slot.hadPicture, failures.contains(where: { !$0.isServerTrouble && $0.subject != .absence }) { slot.startsOver = true }
        // What failed with everything it needed would fail again
        slot.failures = slot.failures.filter { $0.value.isAboutTheWay }
        if !failures.isEmpty, failures.allSatisfy({ $0.subject == .absence }) { return askServers(about: slot) }
        wait(slot, failures.first ?? .unknown("none"))
    }

    /// Another round follows, for as long as the slot exists.
    /// - Parameter time: not before this, because asking sooner cannot show anything.
    func wait(_ slot: QueueSlot, _ failure: PlaybackFailure, notBefore time: Double = 0) {
        slot.waits += 1
        let backoff = configuration.backoff
        let delay = backoff.isEmpty ? 1 : backoff[min(slot.waits, backoff.count) - 1]
        slot.state = .waiting
        // The user is looking at the current one, so never make them wait long for the next attempt. But only where the
        // next one can end differently.
        slot.retryAt = max(time, now + (slot === current && failure.subject == .trouble ? min(delay, 4) : delay))
    }

    func logRetry(_ slot: QueueSlot, _ failure: PlaybackFailure, step: String) {
        SwipeMetrics.event("slot_retry", ["feed": configuration.feedName, "id": slot.identifier,
                                          "reason": failure.logName, "attempt": "\(slot.attempts)", "step": step,
                                          "host": slot.source?.host ?? ""])
    }

    // MARK: - Player

    /// - Parameter asset: of a film that is open, from `openFilm`. A stored slot gets its player only there.
    func createPlayer(_ slot: QueueSlot, asset: AVURLAsset? = nil) {
        guard let video = slot.video else { return }
        if slot.isStored, asset == nil { return openFilm(slot) }
        if let load = slot.rowLoad {
            slot.rowLoad = nil
            slot.releasePlayer()
            if takeOver(load, for: slot) { return }
        }
        // For a film, the task that waited for it is the one that calls, and letting go of the player would cancel it. The
        // time it took to open belongs to the load.
        let began = asset == nil ? nil : slot.loadStarted
        slot.opening = nil
        slot.releasePlayer()
        slot.state = .buffering
        slot.loadStarted = began ?? now
        slot.loadBegan = slot.loadBegan ?? now
        slot.lastProgress = now

        let item = AVPlayerItem(asset: asset ?? video.asset)
        let player = AVPlayer(playerItem: item)
        setTitle(of: item, for: slot)
        if slot.isStored {
            configureFilm(slot, item, player)
        } else {
            slot.forwardBuffer = slot === current ? 0 : configuration.neighbourBuffer
            item.preferredForwardBufferDuration = slot.forwardBuffer
        }
        player.isMuted = true
        slot.player = player
        slot.holdsData = true
        slot.isSlim = false
        slot.startTime = startPlace(of: slot)
        slot.observer = PlayerItemObserver(item: item, start: slot.startTime, isStored: slot.isStored, handler: handler(for: slot, item))
        slot.observer?.mayLoadGap = gapCheck(for: slot)
        if slot.lacksOwnPicture { slot.observer?.onPicture = pictureHandler(for: slot) }
        // Seek before anything is loaded, so that no data is wasted on the beginning of the file
        if mustSeek(slot) { seek(slot) }
        guard slot === current else { return }
        announceCurrentPlayer()
        // Somebody has just tapped on it. It takes a moment, and even less without five others beside it.
        if lastMove == 0, slot.isPrimed { flickHold = now + 0.5 }
    }

    /// For the lock screen, which finds none in most files and in no list of pieces.
    func setTitle(of item: AVPlayerItem, for slot: QueueSlot) {
        guard let title = slot.video?.title else { return }
        let name = AVMutableMetadataItem()
        name.identifier = .commonIdentifierTitle
        name.value = title as NSString
        name.extendedLanguageTag = "und"
        item.externalMetadata = [name]
    }

    /// A video that plays asks for what is missing by itself, and one that is ready may be started at any moment.
    func gapCheck(for slot: QueueSlot) -> @MainActor () -> Bool {
        { [weak self, weak slot] in slot.map { $0.state == .buffering && $0 !== self?.current } ?? false }
    }

    /// The one on screen moves on, so its picture would be the wrong one later.
    func pictureHandler(for slot: QueueSlot) -> @MainActor (Data) -> Void {
        // It comes a moment after it was taken. By then the slot can have gone on to another copy, which can have other bars.
        { [weak self, weak slot, file = slot.video?.mp4File.name] picture in
            guard let self, let slot, slot.video?.mp4File.name == file else { return }
            if slot === self.current { slot.measure(picture) } else { slot.picture = picture }
        }
    }

    func handler(for slot: QueueSlot, _ item: AVPlayerItem) -> @MainActor (PlayerItemObserver.Event) -> Void {
        { [weak self, weak slot, number = slot.loadNumber] event in
            guard let self, let slot, slot.loadNumber == number else { return }
            self.handle(event, for: slot, item)
        }
    }

    /// The first start is a random place, so it may as well be a keyframe: less to load and to decode before the first
    /// picture. The one before may be far away, in some files at the very beginning. Without a limit the player still
    /// takes the nearest one. With a limit of 10 seconds, videos with rare keyframes counted as loaded long before
    /// they had a picture.
    static let firstTolerance = (before: CMTime.positiveInfinity, after: CMTime(seconds: 2, preferredTimescale: 600))

    /// A film is made from the piece that holds its start. The keyframe after it begins the next one, and then the first piece would
    /// be for nothing, and one more missing.
    static func toleranceAfter(isStored: Bool) -> CMTime { isStored ? .zero : firstTolerance.after }

    /// A player begins at 0 by itself. Only that of a packaged film begins where the film was last prepared for, and that can have been
    /// for another place in the feed.
    private func mustSeek(_ slot: QueueSlot) -> Bool { slot.startTime > 0 || slot.session.map { $0.owners > 1 } ?? false }

    private func seek(_ slot: QueueSlot) {
        slot.isSeeking = true
        slot.seekAttempts += 1
        // A picture can only be decoded from the keyframe before it, and archive films have one every 3 to 8 seconds.
        // When returning to a video, repeating up to a second is better than skipping one. A primed one has its data at
        // one exact place, and so does one that the user has paused: nobody expects its picture to change.
        let isExact = slot.isPrimed && slot.startTime == slot.primedTime || slot === current && !wantsPlayback
        let isFirst = slot.resumeTime == nil && !isExact
        slot.observer?.seek(to: slot.startTime,
                            toleranceBefore: isFirst ? Self.firstTolerance.before : CMTime(seconds: isExact ? 0 : 1, preferredTimescale: 600),
                            toleranceAfter: isFirst ? Self.toleranceAfter(isStored: slot.isStored) : .zero
        ) { [weak slot, number = slot.loadNumber] finished in
            guard let slot, slot.loadNumber == number else { return }
            slot.isSeeking = false
            if finished { slot.isPositioned = true }
            slot.lastReading = nil
            slot.observer?.playheadMoved(start: slot.startTime)
        }
    }

    private func handle(_ event: PlayerItemObserver.Event, for slot: QueueSlot, _ item: AVPlayerItem) {
        switch event {
        case .failed(let failure):
            if slot.isStored, !filmMayFail(slot, failure) { return }
            playbackFailed(slot, failure)
        case .changed(let snapshot):
            if snapshot.totalLoaded > slot.totalLoaded + 0.01 || isArriving(snapshot, slot) {
                slot.lastProgress = now
                slot.progressBytes = snapshot.bytes
            }
            // Opening the video is progress too: long ones begin with a large index
            if snapshot.status == .readyToPlay, !slot.isOpened {
                slot.isOpened = true
                slot.openedBytes = snapshot.bytes
                slot.lastProgress = now
                leaveMislabelledFile(slot, item)
            }
            slot.totalLoaded = snapshot.totalLoaded
            // What a film holds is in its session. Its player only counts the pieces that were passed on to it.
            slot.assetShare?.note(snapshot.bytes)
            slot.heldBytes = slot.isStored ? slot.session?.heldBytes ?? 0 : slot.assetShare?.bytes ?? max(slot.heldBytes, snapshot.bytes)
            slot.lastReading = snapshot
            if let remaining = snapshot.remaining { slot.length = snapshot.time + remaining }
            if abs(slot.bufferedAhead - snapshot.bufferedAhead) >= 0.25 || (snapshot.bufferedAhead == 0) != (slot.bufferedAhead == 0) { slot.bufferedAhead = snapshot.bufferedAhead }
            guard slot.state == .buffering, snapshot.status == .readyToPlay, position(slot, item) else { return }
            // The keyframe that it begins with, which can be up to two seconds after the place that was asked for
            noteBeginning(slot, slot.startTime > 0 ? snapshot.time : 0)
            if slot === current { playUnlessUserPaused() }
            slot.pictureDue = lacksOnlyPicture(slot, snapshot) ? slot.pictureDue ?? now : nil
            guard isReady(slot, snapshot) else { return buildWhereItIs(slot, snapshot) }
            // The keyframe where it starts is known only now, because the seek "ends" before the file is open. A film that was
            // prepared starts where its pieces begin.
            if !slot.isVisited, !(slot.isStored && slot.isPrimed) { slot.startTime = snapshot.time }
            firstDataArrived(slot)
            if slot === current || liveIDs.contains(slot.id) {
                preroll(slot)
            } else if isEnoughToPrime(slot, snapshot) || now - slot.lastProgress > Self.primingPatience {
                finishPriming(slot, snapshot)
            }
        }
    }

    /// Loading goes on to report after the user has paused with the player's own controls.
    private func playUnlessUserPaused() {
        noticeUserPause()
        playCurrentIfPossible()
    }

    /// Data that is no use yet. A file can hold its sound far from its pictures, and the player reports nothing as loaded
    /// until it has both. Less than the video plays in the meantime does not count: some servers send next to nothing.
    private func isArriving(_ snapshot: SlotReadiness.Snapshot, _ slot: QueueSlot) -> Bool {
        let perSecond = slot.video?.mp4File.averageBitrate.map { $0 / 8 } ?? 2000
        return Double(snapshot.bytes - slot.progressBytes) > perSecond * max(0.5, now - slot.lastProgress)
    }

    /// The first seconds are in the asset, so the player has done its work. Without one, the video takes no decoder and
    /// downloads nothing more. A paused player goes on downloading for minutes, whatever its forward buffer is set to.
    private func finishPriming(_ slot: QueueSlot, _ snapshot: SlotReadiness.Snapshot) {
        SwipeMetrics.event("slot_primed", ["feed": configuration.feedName, "id": slot.identifier, "slot": "\(slot.number)",
                                           "ms": "\(Int((now - slot.loadStarted) * 1000))", "attempts": "\(slot.attempts)",
                                           "mb": String(format: "%.1f", Double(slot.heldBytes) / 1_000_000),
                                           "why": snapshot.summary,
                                           "host": slot.source?.host ?? ""])
        if slot.heldBytes > 0 {
            // With an asset that others have filled too, that is not what one video takes
            if slot.assetShare == nil {
                typicalBytes = (typicalBytes * 7 + slot.heldBytes) / 8
                slot.knownBytes = slot.heldBytes
            }
        }
        park(slot)
        markPrimed(slot, at: snapshot.time)
        loadSucceeded(slot)
    }

    func loadSucceeded(_ slot: QueueSlot) {
        slot.isSlow = false
        slot.shortages = 0
        slot.loadBegan = nil
        // One that has only its first picture has given its player away, and takes the film with the sound on the next visit
        if slot.player == nil || !isGettingSound(slot) { endRace(slot) }
        failureStreak = 0
        planHold = nil
        if slot === current { playUnlessUserPaused() }
        publish()
        scheduleUpdate()
    }

    /// Makes sure that the playhead is at the start position. False while it is still on its way.
    private func position(_ slot: QueueSlot, _ item: AVPlayerItem) -> Bool {
        let start = StartPositionPolicy.corrected(start: slot.startTime, actualDuration: item.duration.seconds)
        if start != slot.startTime {
            slot.startTime = start
            slot.observer?.playheadMoved(start: start)
            slot.isPositioned = false
            seek(slot)
            return false
        }
        if slot.isPositioned { return true }
        if slot.isSeeking { return false }
        if mustSeek(slot), slot.seekAttempts < 4 {
            seek(slot)
            return false
        }
        slot.isPositioned = true
        return true
    }

    /// Decodes the first pictures. A player that has only the data starts up to a second late, even though it
    /// claims to play, so a neighbour counts as ready after this and not before.
    private func preroll(_ slot: QueueSlot) {
        guard slot !== current, let player = slot.player, player.status == .readyToPlay, player.rate == 0 else {
            return becomeReady(slot)
        }
        if let started = slot.prerollStarted {
            // Sound and picture can be far apart in the file, so a preroll can need more data than is loaded. Only
            // when that data is there and still nothing happens, the player is not going to tell.
            if now - started > Self.prerollPatience, slot.lastReading.map({ SlotReadiness.isBuffered($0) }) == true { becomeReady(slot) }
            return
        }
        slot.prerollStarted = now
        player.preroll(atRate: 1) { [weak self, weak slot, number = slot.loadNumber] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Unfinished means that the user got here first and it plays already
                    guard let self, let slot, slot.loadNumber == number, slot.state == .buffering else { return }
                    self.becomeReady(slot)
                }
            }
        }
    }

    private static let prerollPatience = 2.0

    /// A player that waits for a minute does not keep its first pictures decoded: next and previous were ready, and still
    /// took 450 to 800 ms to start after a minute on one video, where one that became ready seconds ago takes 150. So the
    /// two that a swipe can reach decode them again from time to time, and when a finger comes down.
    func refreshPreroll(olderThan age: Double) {
        guard isRunning, !isPaused else { return }
        for slot in [ahead.first, behind.last].compactMap({ $0 }) where slot.state == .ready {
            guard let player = slot.player, player.status == .readyToPlay, player.rate == 0,
                  now - (slot.prerollRefreshed ?? slot.prerollStarted ?? slot.loadStarted) > age else { continue }
            let started = now
            slot.prerollRefreshed = started
            player.preroll(atRate: 1) { [identifier = slot.identifier] isFinished in
                let took = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                SwipeMetrics.event("slot_prerolled", ["id": identifier, "ms": "\(took)", "finished": "\(isFinished)"])
            }
        }
    }
    /// A video that can play but gets no more data is as good as it will be.
    private static let primingPatience = 2.0

    private func becomeReady(_ slot: QueueSlot) {
        SwipeMetrics.event("slot_ready", ["feed": configuration.feedName, "id": slot.identifier, "slot": "\(slot.number)",
                                          "ms": "\(Int((now - slot.loadStarted) * 1000))", "attempts": "\(slot.attempts)",
                                          "primed": "\(slot.isPrimed)", "why": slot.lastReading?.summary ?? "",
                                          "host": slot.source?.host ?? ""])
        slot.state = .ready
        slot.isPrimed = false
        // The players of the neighbours can hold up the main thread for half a second, just when this one begins to move
        if slot === current, lastMove == 0, flickHold != nil { flickHold = now + 0.2 }
        loadSucceeded(slot)
    }

    /// The current source of a slot does not work, or has stopped sending data.
    func playbackFailed(_ slot: QueueSlot, _ failure: PlaybackFailure) {
        guard slot.player != nil else { return }
        if slot === current { noticeUserPause() }
        // An item of a film that waits for bytes, or that lost the server in this app, has not failed, whatever it says
        if slot.isStored, renew(slot, after: slot.observer?.lastError, isLate: failure == .timedOut) { return }
        if failure == .noPictureHere { return pictureIsMissing(slot) }
        // As bad as one that never answers, although it may have failed quickly
        if network.isSatisfied, failure == .timedOut || failure.isServerTrouble { noteTime(of: slot, atLeast: configuration.stallDeadline) }
        // The other server is on its way already
        if network.isSatisfied, failure == .timedOut || failure.isServerTrouble || failure.subject == .absence, let rival = slot.rival, let source = slot.source {
            slot.attempts += 1
            logRetry(slot, failure, step: "rival")
            slot.failures[source.id] = failure
            return use(rival, for: slot)
        }
        rememberPosition(slot)
        let place = slot.isOpened ? slot.lastReading?.time ?? slot.startTime : 0
        // Loaded with few other players around
        let hadRoom = shortageBegan.map { slot.loadStarted > $0 } ?? false
        let isShort = failure == .noResources || (failure == .decodeFailed && !hadRoom)
        // One that has played keeps its place, and the other servers and copies are asked for it. At the beginning it would only
        // play up to the same damage again, for ever.
        if !isShort, failure == .decodeFailed || failure == .undecodable, place > 0, !slot.startsOver, !slot.hadPicture {
            return tryBeginning(slot, failure)
        }
        slot.releasePlayer()
        slot.isPrimed = false
        sourceFailed(slot, failure, isShort: isShort, step: "play")
    }

    /// The source that the slot was loading from has failed, and its player is gone. Also for a film that never had one.
    func sourceFailed(_ slot: QueueSlot, _ failure: PlaybackFailure, isShort: Bool, step: String) {
        slot.attempts += 1
        if isShort { return waitForResources(slot, failure) }
        if network.isSatisfied { slot.isSlow = true }
        logRetry(slot, failure, step: step)
        if !network.isSatisfied {
            wait(slot, failure)
        } else if failure.subject == .method {
            wayFailed(slot, failure)
            useNextSource(slot)
        } else {
            let isFirstInRound = slot.failures.values.allSatisfy(\.isAboutTheWay)
            if let source = slot.source { slot.failures[source.id] = failure }
            if failure == .timedOut, nextSource(of: slot)?.isDirect == true {
                // The server hangs, and another one holds the same item. Going there at once saves seconds.
                useNextSource(slot)
            } else if isFirstInRound {
                // Look the addresses up again before moving on: the item may have moved to another server
                slot.state = .waiting
                slot.retryAt = now
            } else {
                useNextSource(slot)
            }
        }
        publish()
        scheduleUpdate()
    }

    /// Nothing can be decoded at one place, which says little about the rest of the file. Goes on with what has loaded.
    private func tryBeginning(_ slot: QueueSlot, _ failure: PlaybackFailure) {
        slot.releasePlayer()
        slot.attempts += 1
        logRetry(slot, failure, step: "beginning")
        slot.isPrimed = false
        slot.resumeTime = nil
        slot.startsOver = true
        slot.loadedFrom = nil
        slot.state = .idle
        publish()
        scheduleUpdate()
    }

    /// The file is loaded, but no picture comes. An upload that broke off promises more than it holds, so the beginning
    /// may still play. When that has no picture either, it is the file. Unless the device has shown no picture at all
    /// since this one began to load: then it may be the device, and the video gets another try with few players around.
    private func pictureIsMissing(_ slot: QueueSlot) {
        // It has shown one elsewhere
        if slot.hadPicture { return playbackFailed(slot, .undecodable) }
        // On screen the clock runs on over the black picture, so where it stands does not say where it started
        if min(slot.startTime, slot.lastReading?.time ?? slot.startTime) > 0 {
            tryBeginning(slot, .noPictureHere)
        } else {
            let couldDecode = lastPicture > slot.loadStarted || shortageBegan.map { slot.loadStarted > $0 } ?? false
            playbackFailed(slot, couldDecode ? .noPicture : .decodeFailed)
        }
    }

    /// The device has no decoder or memory left, or may have none, which says nothing about the video. A phone decodes
    /// only so many at once. The neighbours give up their players, and this video is tried again from the same source.
    private func waitForResources(_ slot: QueueSlot, _ failure: PlaybackFailure) {
        slot.shortages += 1
        // Others may go first when that did not help
        if slot.shortages > 1 { slot.isSlow = true }
        logRetry(slot, failure, step: "resources")
        shortageBegan = now
        slot.state = .waiting
        let delay = configuration.backoff.isEmpty ? 1 : configuration.backoff[min(slot.shortages, configuration.backoff.count) - 1]
        slot.retryAt = now + (slot === current ? min(delay, 1) : delay)
        publish()
        scheduleUpdate()
    }

    // MARK: - Deadlines

    /// How long the player may be silent before it has opened a video. The index at the start of a file grows with its
    /// length, about 0.8 kB for every second, and the player does not report its progress. That of `av-geeks-1000`,
    /// 17 hours long, is 96 MB. Starting over every few seconds, it would never load. A server that is down shows
    /// earlier, by a rival that is ready first.
    static func openingTime(_ duration: Double?, patience: Double = 8) -> Double {
        // At 150 kB a second, which is what the slow servers gave each connection
        patience + max(0, duration ?? 0) * 0.8 / 150
    }

    func checkDeadlines() {
        tellPriorities()
        var isChanged = false
        for slot in allSlots {
            switch slot.state {
            case .resolving:
                if now - slot.loadStarted > configuration.lookupDeadline {
                    lookupFailed(slot, .timedOut)
                    isChanged = true
                }
            case .buffering:
                // Not every kind of progress is announced
                slot.observer?.report()
                // It finds out by the clock that there is no picture, and a short file that has all loaded tells nothing by itself
                slot.rival?.observer?.report()
                let isDirect = slot.source?.isDirect ?? false
                let patience = isDirect && slot.isOpened && slot.round == 0 ? configuration.directStallDeadline
                    : configuration.stallDeadline * Double(min(slot.round + 1, 4))
                // A film is open before it has a player
                let limit = slot.isOpened || slot.isStored ? patience : Self.openingTime(slot.video?.mp4File.duration, patience: patience)
                // One that has shown its picture may take longer to come back to it, unless something is wrong at this place
                if leavesBrokenFilm(slot) {
                    isChanged = true
                } else if isStarved(slot) {
                    waitForFilm(slot)
                } else if !slot.hadPicture || !slot.unfit.isEmpty || !slot.tried.isEmpty || slot.skips > 0, let due = slot.pictureDue {
                    // The server has done its part
                    if now - due > SlotReadiness.pictureDeadline { playbackFailed(slot, .noPictureHere) }
                } else if now - slot.lastProgress > limit {
                    if slot.isStored { checkFilm(slot) } else { playbackFailed(slot, .timedOut) }
                } else {
                    startRivalIfLate(slot)
                    startMethodRivalIfStarved(slot)
                }
            case .waiting:
                if now >= slot.retryAt { isChanged = true }
            case .ready where slot === current:
                checkPlayback(slot)
            default: break
            }
            // Just now, so that the next load starts
            let sinceRoom = now - slot.loadStarted - configuration.makesRoomAfter
            let sinceSilent = silence(of: slot) - configuration.silentAfter
            if slot.state == .buffering, sinceRoom >= 0 && sinceRoom < configuration.tick * 2 || sinceSilent >= 0 && sinceSilent < configuration.tick * 2 { isChanged = true }
            if !slot.isSlow, slot.state == .resolving || slot.state == .buffering,
               now - slot.loadStarted > configuration.slowAfter {
                slot.isSlow = true
                isChanged = true
                SwipeMetrics.event("slot_slow", ["feed": configuration.feedName, "id": slot.identifier,
                                                 "state": "\(slot.state)", "host": slot.source?.host ?? ""])
            }
        }
        probeIfUseful()
        if isChanged { update() }
    }

    /// Watches the video on screen: playback that waits for data which never comes needs another source.
    private func checkPlayback(_ slot: QueueSlot) {
        guard let player = slot.player else { return }
        slot.observer?.report()
        watchBars(slot, player)
        guard let reading = slot.lastReading else { return }
        if leavesBrokenFilm(slot) { return }
        // A film that waits for bytes goes on by itself when they come. No nudge, and nothing to hold against it.
        if isStarved(slot) {
            keepStandingPicture(slot, reading, player)
            stallEnded(slot)
            slot.lastProgress = now
            slot.starvedAt = now
            return
        }
        if let standing = slot.standing, reading.time > standing.time + 0.5 { slot.standing = nil }
        // A silent video "plays" on without data, with a frozen picture
        let isFrozen = player.timeControlStatus == .playing && reading.isDoubtful && reading.bufferedAhead < 0.25
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate || isFrozen {
            let since = slot.stalledSince ?? now
            slot.stalledSince = since
            let quiet = now - max(since, slot.lastProgress)
            if quiet > configuration.stallDeadline {
                playbackFailed(slot, .timedOut)
            } else if quiet > configuration.nudgesAfter, wantsPlayback, now - slot.nudgedAt > configuration.nudgesAfter {
                // After an error of the server the player can wait for ever without asking again. This makes it ask, and costs
                // nothing when the server is only slow. `play()` does not help.
                slot.nudgedAt = now
                SwipeMetrics.event("slot_nudged", ["feed": configuration.feedName, "id": slot.identifier, "host": slot.source?.host ?? ""])
                player.playImmediately(atRate: player.rate > 0 ? player.rate : player.defaultRate)
            }
        } else {
            stallEnded(slot)
            // The source has proven itself
            if slot.attempts > 0, reading.time > slot.startTime + 5 { clearFailures(slot) }
        }
    }

    /// A film whose bars are cut off is looked at while it plays: a text in a bar brings the whole file back.
    private func watchBars(_ slot: QueueSlot, _ player: AVPlayer) {
        guard player.timeControlStatus == .playing, !isInteracting, let item = player.currentItem else { return }
        let watch = slot.watch ?? PictureWatch(item)
        slot.watch = watch
        guard let crop = slot.crop else {
            watch.keepTime()
            return
        }
        watch.look(rate: Double(player.rate), alsoNow: !slot.isCropSeen) { [weak slot, file = slot.video?.mp4File.name] bars, isAll in
            if let slot, slot.video?.mp4File.name == file { slot.measured(bars, confirms: isAll ? crop : nil) }
        }
    }

    /// The other loads made way for the video on screen, see `load`. They go on now, and not only when something else happens.
    /// A player that has just been started looks stalled for a moment as well.
    private func stallEnded(_ slot: QueueSlot) {
        guard slot.stalledSince != nil else { return }
        slot.stalledSince = nil
        scheduleUpdate()
    }

    /// Time in which no data could arrive does not count.
    func shiftDeadlines(by gap: Double, exceptCurrent: Bool = false) {
        for slot in allSlots where !(exceptCurrent && slot === current) {
            slot.loadStarted = min(now, slot.loadStarted + gap)
            slot.lastProgress = min(now, slot.lastProgress + gap)
            slot.stalledSince = slot.stalledSince.map { min(now, $0 + gap) }
            slot.pictureDue = slot.pictureDue.map { min(now, $0 + gap) }
        }
    }
}
