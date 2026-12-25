//
//  SlotReadiness.swift
//  LostArchiveTV
//

import AVFoundation

/// The one rule for whether a preloaded video can be swiped to.
enum SlotReadiness {
    /// Seconds of video that must be loaded, or less when less than that is left to play.
    static let neededSeconds = 3.0

    struct Snapshot: Equatable {
        var status: AVPlayerItem.Status
        var isLikelyToKeepUp = false
        var isBufferFull = false
        /// Loaded seconds ahead of the playhead.
        var bufferedAhead = 0.0
        /// Seconds between the playhead and the end, or nil while the length is unknown.
        var remaining: Double?
        /// The playhead, in seconds.
        var time = 0.0
        /// Playing without sound and without a promise that data keeps up: the picture may be frozen, see
        /// `streamedSeconds(ofSilent:)`.
        var isDoubtful = false
        /// Opened, but it is not certain yet that there will be a picture.
        var lacksPicture = false
        /// All loaded seconds, wherever they are. Growth means that data is still arriving.
        var totalLoaded = 0.0
        /// Everything downloaded into the asset so far, also by players before this one.
        var bytes: Int64 = 0
    }

    static func isReady(_ snapshot: Snapshot) -> Bool {
        guard snapshot.status == .readyToPlay, !snapshot.lacksPicture else { return false }
        return snapshot.isLikelyToKeepUp || snapshot.isBufferFull || isBuffered(snapshot)
    }

    /// Seconds of video to load before a player is released, so that the next one on the same asset can start from them.
    /// It decodes the first pictures at once, for which 3 seconds were often too little: half of the new players then
    /// waited for the server, up to a second.
    static let primedSeconds = 5.0

    /// The promise that data keeps up is worth nothing here, because it ends with this player. New players that found
    /// one second of video took up to three seconds to get ready.
    static func isEnoughToPrime(_ snapshot: Snapshot) -> Bool {
        isReady(snapshot) && (snapshot.isBufferFull || isBuffered(snapshot, seconds: primedSeconds))
    }

    /// Enough is loaded, whatever the player says about it.
    static func isBuffered(_ snapshot: Snapshot, seconds: Double = neededSeconds) -> Bool {
        // The last fraction of a second is often not reported as loaded, hence the half-second slack.
        let needed = snapshot.remaining.map { min(seconds, $0 - 0.5) } ?? seconds
        return snapshot.bufferedAhead >= needed
    }
}

extension SlotReadiness {
    /// Seconds of video that `bytes` of a file can hold, less the index at its start (about 300 bytes a second).
    static func seconds(inBytes bytes: Int64, bitrate: Double, duration: Double) -> Double {
        guard bitrate > 0 else { return 0 }
        return max(0, (Double(bytes) - duration * 300) * 8 / bitrate)
    }

    static func downloadedBytes(of item: AVPlayerItem) -> Int64 {
        (item.accessLog()?.events ?? []).reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) }
    }

    /// For a video without sound, AVPlayer claims that everything is loaded as soon as it knows the length, and
    /// plays on with a frozen picture when no data comes. Only its byte count can be trusted. Many archive films
    /// are silent. Nil when the item has sound, or is not streamed.
    static func streamedSeconds(ofSilent item: AVPlayerItem) -> Double? {
        guard item.status == .readyToPlay, (item.asset as? AVURLAsset)?.url.isFileURL == false else { return nil }
        let tracks = item.tracks.compactMap(\.assetTrack)
        guard !tracks.isEmpty, !tracks.contains(where: { $0.mediaType == .audio }) else { return nil }
        let bytes = downloadedBytes(of: item)
        let bitrate = tracks.reduce(0.0) { $0 + Double($1.estimatedDataRate) }
        return seconds(inBytes: bytes, bitrate: bitrate, duration: item.duration.seconds)
    }
}

extension SlotReadiness {
    enum Picture { case shown, missing, doubtful, unknown }

    /// Whether an opened item can show a picture. AVPlayer reports no error when it cannot: the item becomes ready
    /// and its clock runs, over a black screen.
    ///
    /// `isDecodable` alone is not proof. It is false for MPEG-4 Part 2, which many older items use and which plays
    /// (`passenger_train_edit.mp4`). A video that plays has a picture size as well, though maybe a moment later, so
    /// the answer is `doubtful` until that had time to appear.
    static func picture(of item: AVPlayerItem, openFor seconds: Double) -> Picture {
        guard item.status == .readyToPlay else { return .unknown }
        let tracks = item.tracks.compactMap(\.assetTrack)
        guard !tracks.isEmpty else { return .unknown }
        if item.presentationSize != .zero || tracks.contains(where: { $0.mediaType == .video && $0.isDecodable }) { return .shown }
        return seconds < pictureDeadline ? .doubtful : .missing
    }

    static let pictureDeadline = 2.0
}

extension SlotReadiness.Snapshot {
    /// For the log: what readiness was based on.
    var summary: String {
        String(format: "keepUp:%d,full:%d,silent:%d,ahead:%.1f,left:%.1f,at:%.1f", isLikelyToKeepUp ? 1 : 0,
               isBufferFull ? 1 : 0, isDoubtful ? 1 : 0, bufferedAhead, remaining ?? -1, time)
    }

    /// - Parameter start: where loading began. Needed only for videos without sound.
    init(item: AVPlayerItem, start: Double = 0) {
        let now = item.currentTime().seconds
        let duration = item.duration.seconds
        var ahead = 0.0
        var total = 0.0
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            guard range.start.seconds.isFinite, range.duration.seconds.isFinite else { continue }
            total += range.duration.seconds
            if now.isFinite, range.start.seconds <= now + 0.5, range.end.seconds >= now {
                ahead = max(ahead, range.end.seconds - now)
            }
        }
        let isLikelyToKeepUp = item.isPlaybackLikelyToKeepUp
        let streamed = isLikelyToKeepUp ? nil : SlotReadiness.streamedSeconds(ofSilent: item)
        if let streamed {
            ahead = min(ahead, max(0, streamed - max(0, now - start)))
            total = min(total, streamed)
        }
        self.init(status: item.status,
                  isLikelyToKeepUp: isLikelyToKeepUp,
                  isBufferFull: item.isPlaybackBufferFull,
                  bufferedAhead: ahead,
                  remaining: duration.isFinite && now.isFinite ? max(0, duration - now) : nil,
                  time: now.isFinite ? now : 0,
                  isDoubtful: streamed != nil,
                  totalLoaded: total,
                  bytes: SlotReadiness.downloadedBytes(of: item))
    }
}
