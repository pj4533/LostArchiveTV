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
    private let handler: @MainActor (Event) -> Void
    private let readQueue = DispatchQueue(label: "com.saygoodnight.LostArchiveTV.playerItem", qos: .userInitiated)
    private var observations: [NSKeyValueObservation] = []
    private var tokens: [NSObjectProtocol] = []
    private var isValid = true
    /// Where loading began, see `SlotReadiness`.
    private var start: Double
    private var isReading = false
    private var needsAnotherRead = false
    /// Once there is a picture, nobody has to look again.
    private var hasPicture = false
    private var openSince: Double?
    /// Snapshots from before the last jump of the playhead say nothing about where it is now.
    private var generation = 0

    init(item: AVPlayerItem, start: Double, handler: @escaping @MainActor (Event) -> Void) {
        self.item = item
        self.start = start
        self.handler = handler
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
        observations.forEach { $0.invalidate() }
        observations = []
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    /// Call when the playhead has jumped.
    /// - Parameter start: where loading began, when that changed.
    func playheadMoved(start: Double? = nil) {
        if let start { self.start = start }
        generation += 1
        isReading = false
        report()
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
        readQueue.async { [weak self, item, start, generation, hasPicture, openSince] in
            let now = ProcessInfo.processInfo.systemUptime
            // Before the picture: an item that opens in between would count as ready without having been checked
            var snapshot = SlotReadiness.Snapshot(item: item, start: start)
            let picture = hasPicture ? .shown : SlotReadiness.picture(of: item, openFor: now - (openSince ?? now))
            let isOpen = item.status == .readyToPlay
            let event: Event
            if item.status == .failed {
                event = .failed(PlaybackFailure(item.error))
            } else if picture == .missing {
                event = .failed(.noPicture)
            } else {
                snapshot.lacksPicture = picture == .doubtful
                event = .changed(snapshot)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.isReading = false
                    self.hasPicture = picture == .shown
                    if isOpen, self.openSince == nil { self.openSince = now }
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
