//
//  PlayerItemObserver.swift
//  LostArchiveTV
//

import AVFoundation

/// Reports every buffering or status change of one player item on the main actor, until `invalidate()`.
///
/// The item is read on a background queue. Reading `loadedTimeRanges` or `currentTime()` waits for the player's
/// own work, which takes about 40 ms just after `play()` and much longer when the player is in trouble. On the main
/// thread that would hold up a swipe.
@MainActor
final class PlayerItemObserver {
    enum Event {
        case changed(SlotReadiness.Snapshot)
        case failed(PlaybackFailure)
    }

    private let item: AVPlayerItem
    /// Changes hands when a slot takes over a player that somebody else loaded.
    var handler: @MainActor (Event) -> Void
    /// Gets the first picture of the place where loading began, a moment after it was found.
    var onPicture: (@MainActor (Data) -> Void)?
    private let readQueue = DispatchQueue(label: "com.saygoodnight.LostArchiveTV.playerItem", qos: .userInitiated)
    private var observations: [NSKeyValueObservation] = []
    private var tokens: [NSObjectProtocol] = []
    private var isValid = true
    /// Where loading began, see `SlotReadiness`.
    private var start: Double
    private var isReading = false
    private var needsAnotherRead = false
    /// A picture was decoded at the place where the playhead is. After that, nobody has to look again.
    private var hasPicture = false
    /// `takePicture` has not ended yet. It needs the player for that long, at most 0.4 s.
    private(set) var isTakingPicture = false
    private var isLooking = false
    /// Gets the decoded pictures. With it a paused player decodes, with or without a page. It has to be there before the
    /// first seek: a player that shows its pictures to nobody goes to the exact place, and not to a keyframe nearby. Its
    /// first picture then has to be decoded from the last keyframe, which can be far away.
    ///
    /// It is taken off again once there is a picture: with it the player counts two seconds less as loaded, and copying
    /// pictures costs processor time. But never during a seek, because then the seek does not call back.
    ///
    /// Also not while playback starts: the player then begins again, which costs up to 0.3 s.
    private var output: AVPlayerItemVideoOutput?
    /// What follows when a seek has ended. Not kept by the player: one that never gets an answer from its server does not call back, and
    /// would keep itself and everything it has loaded.
    private var seeking: [UUID: @MainActor (Bool) -> Void] = [:]
    private var seeks: Int { seeking.count }
    private var isStarting = false
    private var openSince: Double?
    private var openBytes: Int64?
    /// Snapshots from before the last jump of the playhead say nothing about where it is now.
    private var generation = 0
    /// The item plays a film from the byte store, see `SlotReadiness.Snapshot.init(item:start:opened:isStored:)`.
    private let isStored: Bool
    /// What the item said when it last failed, for whoever has to tell a film without bytes from a broken one.
    private(set) var lastError: Error?
    /// Whether the playhead may be put to its place once more, see `loadGap`. Not while the video plays.
    var mayLoadGap: @MainActor () -> Bool = { true }
    /// When the loaded seconds last grew, and what had arrived by then.
    private var grown: (ahead: Double, bytes: Int64, at: Double)?
    private var hasLoadedGap = false

    init(item: AVPlayerItem, start: Double, isStored: Bool = false, handler: @escaping @MainActor (Event) -> Void) {
        self.item = item
        self.start = start
        self.isStored = isStored
        self.handler = handler
        addOutput()
        // KVO can fire on any thread and in the middle of an AVFoundation call, so always hop to a later main turn.
        let notify: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.report() } }
        }
        // Without `.new`, which would read the value there and then, often on the main thread.
        observations = [
            item.observe(\.status, options: [.initial]) { _, _ in notify() },
            item.observe(\.isPlaybackLikelyToKeepUp, options: []) { _, _ in notify() },
            item.observe(\.isPlaybackBufferFull, options: []) { _, _ in notify() },
            item.observe(\.presentationSize, options: []) { _, _ in notify() },
            item.observe(\.loadedTimeRanges, options: []) { _, _ in notify() },
        ]
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: nil) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                let failure = PlaybackFailure(error)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.lastError = error
                        self?.send(.failed(failure))
                    }
                }
            },
            // The place to resume from must be the new one, also when playback breaks right after a jump
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: nil) { _ in notify() },
        ]
    }

    func invalidate() {
        isValid = false
        removeOutput()
        seeking = [:]
        observations.forEach { $0.invalidate() }
        observations = []
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    /// Never before the given time. Primed data often begins exactly at a keyframe. Rounded down to a 600th of a second, the
    /// place is just before it, and then the picture needs everything since the keyframe before, which has not loaded.
    static func exact(_ seconds: Double) -> CMTime {
        CMTime(value: Int64((seconds * 90_000).rounded(.up)) + 1, timescale: 90_000)
    }

    /// Every seek while the video loads goes through here, so that the output stays on until it has ended.
    func seek(to seconds: Double, toleranceBefore: CMTime, toleranceAfter: CMTime, completion: @escaping @MainActor (Bool) -> Void) {
        let id = UUID()
        seeking[id] = completion
        item.seek(to: Self.exact(seconds), toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter
        ) { [weak self] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let completion = self.seeking.removeValue(forKey: id) else { return }
                    completion(finished)
                    if self.hasPicture { self.removeOutput() }
                }
            }
        }
    }

    /// Call before somebody else seeks, as the trim screen does. The video is on screen then, so nobody has to look for
    /// its picture any more.
    func handOver() {
        hasPicture = true
        isTakingPicture = false
        isStarting = false
        removeOutput()
    }

    /// Call when the playhead has jumped.
    /// - Parameter start: where loading began, when that changed.
    func playheadMoved(start: Double? = nil) {
        if let start { self.start = start }
        generation += 1
        isReading = false
        // The picture may be the one of the old place
        hasPicture = false
        isTakingPicture = false
        isLooking = false
        grown = nil
        addOutput()
        report()
    }

    /// Fills a gap right behind the playhead that the player leaves open while it is paused.
    ///
    /// The first start is a random place, and the player goes back to the keyframe before it. By then it has asked for the data of
    /// the random place. It gets the keyframe in a second request, only 64 kB, and goes on with the first one. What lies between
    /// the two stays out: less than a second counts as loaded, while everything behind the gap arrives, up to 33 MB. A seek to
    /// the very same place makes the player ask for what is missing there.
    ///
    /// - Parameter needed: bytes that hold enough seconds. When as much has arrived and none of it counts, it lies elsewhere.
    private func loadGap(_ snapshot: SlotReadiness.Snapshot, needed: Double) {
        guard !hasLoadedGap, hasPicture, start > 0, seeks == 0, !snapshot.isDoubtful, needed > 0,
              !SlotReadiness.isBuffered(snapshot, seconds: SlotReadiness.primedSeconds) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let last = grown, snapshot.bufferedAhead <= last.ahead + 0.05 else {
            grown = (snapshot.bufferedAhead, snapshot.bytes, now)
            return
        }
        guard now - last.at > 0.3, Double(snapshot.bytes - last.bytes) > max(needed, 150_000), mayLoadGap() else { return }
        hasLoadedGap = true
        SwipeMetrics.event("gap_loaded", ["at": String(format: "%.1f", snapshot.time), "ahead": String(format: "%.1f", snapshot.bufferedAhead),
                                          "mb": String(format: "%.1f", Double(snapshot.bytes) / 1_000_000)])
        seek(to: snapshot.time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in self?.report() }
    }

    private func addOutput() {
        guard output == nil else { return }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        self.output = output
    }

    /// Call before `play()`. The output stays for the moment that takes.
    func playbackStarts() {
        guard output != nil, !isStarting else { return }
        isStarting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.isStarting = false
            if self.hasPicture { self.removeOutput() }
        }
    }

    private func removeOutput() {
        guard seeks == 0, !isStarting || !isValid else { return }
        output.map(item.remove)
        output = nil
    }

    /// Looks for the first picture until there is one. Nothing announces it.
    private func lookForPicture() {
        guard isValid, !hasPicture, !isLooking, let output else { return }
        isLooking = true
        readQueue.asyncAfter(deadline: .now() + 0.02) { [weak self, item, generation] in
            let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
            let isThere = buffer != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.isLooking = false
                    guard isThere else { return self.lookForPicture() }
                    self.hasPicture = true
                    self.isTakingPicture = false
                    if let buffer, let onPicture = self.onPicture { Self.pass(on: buffer, of: item, to: onPicture) }
                    // Copying pictures costs time and memory
                    self.removeOutput()
                    self.report()
                }
            }
        }
    }

    /// The player may be gone by the time the picture is done, which is when it is needed.
    private static func pass(on buffer: CVPixelBuffer, of item: AVPlayerItem, to handler: @escaping @MainActor (Data) -> Void) {
        // Only read from here on
        nonisolated(unsafe) let buffer = buffer
        // Not later: without a player this picture is all there is to see when the user swipes back
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = VideoPicture.data(from: buffer, shownAs: item.presentationSize) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { handler(data) } }
        }
    }

    /// Takes a picture of a paused video for `onPicture`, wherever the user left it.
    func takePicture() {
        guard isValid, output == nil, seeks == 0 else { return }
        hasPicture = false
        isTakingPicture = true
        addOutput()
        lookForPicture()
        let taken = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.generation == taken, !self.hasPicture else { return }
            // It was ready before, so it still is
            self.hasPicture = true
            self.isTakingPicture = false
            self.removeOutput()
            self.report()
        }
    }

    /// Reads the item now, for changes that KVO does not cover. The answer comes a moment later.
    func report() {
        guard isValid else { return }
        guard !isReading else {
            needsAnotherRead = true
            return
        }
        isReading = true
        needsAnotherRead = false
        readQueue.async { [weak self, item, start, generation, hasPicture, hasLoadedGap, openSince, openBytes, isStored] in
            let now = ProcessInfo.processInfo.systemUptime
            // Before the picture: an item that opens in between would count as ready without having been checked
            var snapshot = SlotReadiness.Snapshot(item: item, start: start, opened: openBytes, isStored: isStored)
            let isUnknownKind = !hasPicture && SlotReadiness.isUnknownKind(item, openFor: now - (openSince ?? now))
            let bytes = snapshot.bytes
            let isOpen = item.status == .readyToPlay
            let needed = isOpen && !hasLoadedGap && !isStored ? SlotReadiness.bytes(ofSeconds: SlotReadiness.neededSeconds, in: item) : 0
            let event: Event
            let error = item.status == .failed ? item.error : nil
            if item.status == .failed {
                event = .failed(PlaybackFailure(error))
            } else if isUnknownKind {
                event = .failed(.noPicture)
            } else {
                snapshot.lacksPicture = !hasPicture
                event = .changed(snapshot)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.isReading = false
                    if let error { self.lastError = error }
                    if isOpen, self.openSince == nil {
                        self.openSince = now
                        self.openBytes = bytes
                    }
                    if isOpen { self.lookForPicture() }
                    self.send(event)
                    if case .changed(let snapshot) = event, self.isValid { self.loadGap(snapshot, needed: needed) }
                    if self.needsAnotherRead { self.report() }
                }
            }
        }
    }

    private func send(_ event: Event) {
        guard isValid else { return }
        handler(event)
    }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }
}
