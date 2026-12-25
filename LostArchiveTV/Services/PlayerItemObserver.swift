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
    private var isLooking = false
    /// Gets the decoded pictures. With it a paused player decodes, with or without a page. It has to be there before the
    /// first seek: a player that shows its pictures to nobody goes to the exact place, and not to a keyframe nearby. Its
    /// first picture then has to be decoded from the last keyframe, which can be far away.
    ///
    /// It is taken off again once there is a picture: with it the player counts two seconds less as loaded, and copying
    /// pictures costs processor time. But never during a seek, because then the seek does not call back.
    private var output: AVPlayerItemVideoOutput?
    private var seeks = 0
    private var openSince: Double?
    private var openBytes: Int64?
    /// Snapshots from before the last jump of the playhead say nothing about where it is now.
    private var generation = 0

    init(item: AVPlayerItem, start: Double, handler: @escaping @MainActor (Event) -> Void) {
        self.item = item
        self.start = start
        self.handler = handler
        addOutput()
        // KVO can fire on any thread and in the middle of an AVFoundation call, so always hop to a later main turn.
        let notify: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.report() } }
        }
        observations = [
            item.observe(\.status, options: [.initial, .new]) { _, _ in notify() },
            item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { _, _ in notify() },
            item.observe(\.isPlaybackBufferFull, options: [.new]) { _, _ in notify() },
            item.observe(\.presentationSize, options: [.new]) { _, _ in notify() },
            item.observe(\.loadedTimeRanges, options: [.new]) { _, _ in notify() },
        ]
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: nil) { [weak self] note in
                let failure = PlaybackFailure(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.send(.failed(failure)) } }
            },
            // The place to resume from must be the new one, also when playback breaks right after a jump
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: nil) { _ in notify() },
        ]
    }

    func invalidate() {
        isValid = false
        removeOutput()
        observations.forEach { $0.invalidate() }
        observations = []
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    /// Every seek while the video loads goes through here, so that the output stays on until it has ended.
    func seek(to seconds: Double, toleranceBefore: CMTime, toleranceAfter: CMTime, completion: @escaping @MainActor (Bool) -> Void) {
        seeks += 1
        item.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter
        ) { finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.seeks -= 1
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
        isLooking = false
        addOutput()
        report()
    }

    private func addOutput() {
        guard output == nil else { return }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        self.output = output
    }

    private func removeOutput() {
        guard seeks == 0 else { return }
        output.map(item.remove)
        output = nil
    }

    /// Looks for the first picture until there is one. Nothing announces it.
    private func lookForPicture() {
        guard isValid, !hasPicture, !isLooking, let output else { return }
        isLooking = true
        readQueue.asyncAfter(deadline: .now() + 0.02) { [weak self, item, generation] in
            let isThere = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.isLooking = false
                    guard isThere else { return self.lookForPicture() }
                    self.hasPicture = true
                    // Copying pictures costs time and memory
                    self.removeOutput()
                    self.report()
                }
            }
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
        readQueue.async { [weak self, item, start, generation, hasPicture, openSince, openBytes] in
            let now = ProcessInfo.processInfo.systemUptime
            // Before the picture: an item that opens in between would count as ready without having been checked
            var snapshot = SlotReadiness.Snapshot(item: item, start: start, opened: openBytes)
            let isUnknownKind = !hasPicture && SlotReadiness.isUnknownKind(item, openFor: now - (openSince ?? now))
            let bytes = snapshot.bytes
            let isOpen = item.status == .readyToPlay
            let event: Event
            if item.status == .failed {
                event = .failed(PlaybackFailure(item.error))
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
                    if isOpen, self.openSince == nil {
                        self.openSince = now
                        self.openBytes = bytes
                    }
                    if isOpen { self.lookForPicture() }
                    self.send(event)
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
