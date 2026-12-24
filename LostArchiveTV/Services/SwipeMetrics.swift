//
//  SwipeMetrics.swift
//  LostArchiveTV
//
//  Log-only instrumentation for scripts/swipetest.py. Nothing here changes app state.
//

import AVFoundation
import Foundation
import OSLog

/// Emits one-line `EVT <name> key=value ...` records in the `metrics` log category.
/// The swipe test harness parses these, so keep names and keys stable.
enum SwipeMetrics {
    static func event(_ name: String, _ fields: KeyValuePairs<String, String> = [:]) {
        let body = fields.map { "\($0.key)=\($0.value.isEmpty ? "-" : $0.value.replacingOccurrences(of: " ", with: "_"))" }
            .joined(separator: " ")
        Logger.metrics.notice("EVT \(name, privacy: .public) \(body, privacy: .public)")
    }

    /// Archive.org identifier taken from a video address: `/download/<identifier>/<file>`, or
    /// `/<disk>/items/<identifier>/<file>` on the server that holds the item.
    static func identifier(of player: AVPlayer?) -> String {
        guard let url = (player?.currentItem?.asset as? AVURLAsset)?.url else { return "" }
        let parts = url.pathComponents
        guard let index = parts.firstIndex(where: { $0 == "download" || $0 == "items" }), index + 1 < parts.count else { return url.lastPathComponent }
        return parts[index + 1]
    }

    /// Name of the feed's view model class, such as `VideoPlayerViewModel` for home.
    static func feed(_ provider: AnyObject?) -> String {
        provider.map { "\(type(of: $0))" } ?? ""
    }

    static func bufferedSeconds(of player: AVPlayer?) -> Double {
        guard let item = player?.currentItem else { return 0 }
        let now = item.currentTime().seconds
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            if range.start.seconds <= now + 0.5 && range.end.seconds >= now { return range.end.seconds - now }
        }
        return 0
    }

    /// Records that `player` became the on-screen player, then when its playhead first advances.
    static func landed(_ player: AVPlayer) {
        let id = identifier(of: player)
        let start = Date()
        let startTime = player.currentTime().seconds
        event("landed", ["id": id, "buffered": String(format: "%.1f", bufferedSeconds(of: player)),
                         "itemStatus": "\(player.currentItem?.status.rawValue ?? -1)"])
        Task { @MainActor [weak player] in
            while Date().timeIntervalSince(start) < 60 {
                guard let current = player, current.currentItem != nil else { return }
                if current.currentTime().seconds > startTime + 0.03 {
                    event("playing", ["id": id, "ms": "\(Int(Date().timeIntervalSince(start) * 1000))"])
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            event("never_played", ["id": id, "itemStatus": "\(player?.currentItem?.status.rawValue ?? -1)"])
        }
    }

    /// Records that `slot` became the one on screen, then when its playhead first advances. That can be much later
    /// for a slot that is not ready. Stops when the user moves on.
    @MainActor
    static func landed(_ slot: QueueSlot, how: String, feed: String, isOnScreen: @escaping @MainActor () -> Bool) {
        let start = Date()
        event("landed", ["id": slot.identifier, "slot": "\(slot.number)", "dir": how, "feed": feed, "ready": "\(slot.isReady)",
                         "buffered": String(format: "%.1f", slot.bufferedAhead),
                         "itemStatus": "\(slot.lastReading?.status.rawValue ?? -1)"])
        let id = slot.identifier
        Task { @MainActor [weak slot] in
            var watched: (item: AVPlayerItem, time: Double)?
            while Date().timeIntervalSince(start) < 60 {
                guard let current = slot, isOnScreen() else { return }
                if let item = current.player?.currentItem, current.isPositioned {
                    let time = await playhead(of: item)
                    if let before = watched, before.item === item {
                        // A silent video without data moves its playhead over a frozen picture
                        let isFrozen = current.lastReading?.isDoubtful == true && current.bufferedAhead < 0.25
                        // Seeking to the start position moves the playhead as well, before the player runs
                        let isRunning = (current.player?.rate ?? 0) > 0 && current.player?.isMuted == false
                        if !isRunning {
                            watched = (item, time)
                        } else if time > before.time + 0.03, time < before.time + 5, !isFrozen {
                            event("playing", ["id": id, "slot": "\(current.number)", "muted": "\(current.player?.isMuted == true)", "ms": "\(Int(Date().timeIntervalSince(start) * 1000))"])
                            return
                        }
                    } else {
                        watched = (item, time)
                    }
                }
                try? await Task.sleep(for: .milliseconds(15))
            }
            event("never_played", ["id": id, "state": "\(slot.map { "\($0.state)" } ?? "")"])
        }
    }

    /// Read in the background: just after `play()` this waits for the player, which would hold up the animation.
    nonisolated private static func playhead(of item: AVPlayerItem) async -> Double {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: item.currentTime().seconds) }
        }
    }
}
