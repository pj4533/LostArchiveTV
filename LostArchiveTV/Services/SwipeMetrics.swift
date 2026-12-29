//
//  SwipeMetrics.swift
//  LostArchiveTV
//
//  Log-only instrumentation for scripts/swipetest.py. Nothing here changes app state.
//

import AVFoundation
import Foundation
import OSLog
import Synchronization

/// Emits one-line `EVT <name> key=value ...` records in the `metrics` log category.
/// The swipe test harness parses these, so keep names and keys stable.
enum SwipeMetrics {
    #if DEBUG
    /// Tests hear every line as well.
    static let listener = Mutex<(@Sendable (_ name: String, _ fields: [String: String]) -> Void)?>(nil)
    #endif

    static func event(_ name: String, _ fields: KeyValuePairs<String, String> = [:]) {
        let body = fields.map { "\($0.key)=\($0.value.isEmpty ? "-" : $0.value.replacingOccurrences(of: " ", with: "_"))" }
            .joined(separator: " ")
        Logger.metrics.notice("EVT \(name, privacy: .public) \(body, privacy: .public)")
        #if DEBUG
        listener.withLock { $0 }?(name, Dictionary(fields.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 }))
        #endif
    }

    /// Counts the landings, because the end of one is logged after the next has begun.
    @MainActor private static var landings = 0

    /// Records that `slot` became the one on screen, then when its playhead first advances. That can be much later
    /// for a slot that is not ready. Then counts how often it stops again, see `LandingWatch`. Ends when the user moves on.
    /// - Parameters:
    ///   - films: whose sessions and ports are counted.
    ///   - isWanted: whether it should be playing now.
    @MainActor
    static func landed(_ slot: QueueSlot, how: String, feed: String, films: FilmSessions = .shared,
                       isOnScreen: @escaping @MainActor () -> Bool, isWanted: @escaping @MainActor () -> Bool) {
        let start = ProcessInfo.processInfo.systemUptime
        landings += 1
        let landing = "\(landings)"
        event("landed", ["id": slot.identifier, "slot": "\(slot.number)", "dir": how, "feed": feed, "ready": "\(slot.isReady)",
                         "state": slot.landingState,
                         "age_ms": slot.loadBegan.map { "\(Int((start - $0) * 1000))" } ?? "",
                         "host": slot.source?.host ?? "",
                         "buffered": String(format: "%.1f", slot.bufferedAhead),
                         "itemStatus": "\(slot.lastReading?.status.rawValue ?? -1)",
                         "landing": landing, "kind": slot.kindName, "method": slot.methodName, "prepared": "\(slot.isSwipeReady)",
                         // One that is prepared without a player gets it only now, which is the slower case
                         "player": "\(slot.player != nil)", "starved": "\(isStarved(slot))",
                         "sessions": "\(films.count)", "ports": "\(films.ports)"])
        let id = slot.identifier
        Task { @MainActor [weak slot] in
            var watch = LandingWatch()
            if let slot { await waitUntilMoving(slot, since: start, &watch, isOnScreen: isOnScreen) }
            while watch.movingAfter != nil, let current = slot, isOnScreen() {
                // The player may be a new one, from another source
                let item = current.isPositioned ? current.player?.currentItem : nil
                var reading = LandingWatch.Reading(at: 0, isFrozen: isFrozen(current))
                if let item { reading.playhead = await playhead(of: item) }
                reading.at = ProcessInfo.processInfo.systemUptime - start
                // One that has just been paused, or is at its end
                reading.isHeld = !isWanted() || (current.isReady && current.player?.rate == 0)
                guard isOnScreen(), !watch.isOver(at: reading.at) else { break }
                watch.note(reading)
                try? await Task.sleep(for: .milliseconds(100))
            }
            let end = ProcessInfo.processInfo.systemUptime - start
            watch.ends(at: end)
            // The file and the method can have changed since the landing
            event("watched", ["id": id, "slot": slot.map { "\($0.number)" } ?? "", "feed": feed, "landing": landing,
                              "kind": slot?.kindName ?? "", "method": slot?.methodName ?? "",
                              "moving_ms": watch.movingAfter.map { "\(Int($0 * 1000))" } ?? "",
                              "stalls": "\(watch.stalls)", "stalled_ms": "\(Int(watch.stalledFor * 1000))",
                              "watched_ms": "\(Int(end * 1000))"])
        }
    }

    @MainActor
    private static func waitUntilMoving(_ slot: QueueSlot, since start: Double, _ watch: inout LandingWatch,
                                        isOnScreen: @MainActor () -> Bool) async {
        var watched: (item: AVPlayerItem, time: Double)?
        var elapsed: Double { ProcessInfo.processInfo.systemUptime - start }
        while elapsed < 60 {
            guard isOnScreen() else { return }
            if let item = slot.player?.currentItem, slot.isPositioned {
                let time = await playhead(of: item)
                if let before = watched, before.item === item {
                    // Seeking to the start position moves the playhead as well, before the player runs
                    let isRunning = (slot.player?.rate ?? 0) > 0
                    if !isRunning {
                        watched = (item, time)
                    } else if time > before.time + 0.03, time < before.time + 5, !isFrozen(slot) {
                        let now = elapsed
                        event("playing", ["id": slot.identifier, "slot": "\(slot.number)", "muted": "\(slot.player?.isMuted == true)",
                                          "start": String(format: "%.2f", slot.startTime),
                                          "ms": "\(Int(now * 1000))"])
                        return watch.begins(at: now, playhead: time)
                    }
                } else {
                    watched = (item, time)
                }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        event("never_played", ["id": slot.identifier, "state": "\(slot.state)"])
    }

    /// A stored film that lacks bytes at the place where it starts or is. Always false for a direct video.
    @MainActor
    private static func isStarved(_ slot: QueueSlot) -> Bool {
        guard slot.isStored, let session = slot.session else { return false }
        let playhead = slot.isPositioned ? slot.lastReading?.time : nil
        let start = slot.player != nil ? slot.startTime : slot.primedTime ?? slot.resumeTime ?? slot.video?.startPosition ?? 0
        return session.isStarved(at: playhead ?? start)
    }

    /// A silent video without data moves its playhead over a frozen picture.
    @MainActor
    private static func isFrozen(_ slot: QueueSlot) -> Bool {
        slot.lastReading?.isDoubtful == true && slot.bufferedAhead < 0.25
    }

    /// Read in the background: just after `play()` this waits for the player, which would hold up the animation.
    nonisolated private static func playhead(of item: AVPlayerItem) async -> Double {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: item.currentTime().seconds) }
        }
    }
}
