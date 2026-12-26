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
        /// No picture has been decoded yet at the place where the playhead is. Loaded data is no proof of one: an upload
        /// that broke off counts as loaded beyond its end, and a picture can depend on one from minutes before.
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

    /// Everything is there but the picture.
    static func lacksOnlyPicture(_ snapshot: Snapshot) -> Bool {
        var complete = snapshot
        complete.lacksPicture = false
        return snapshot.lacksPicture && isReady(complete)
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
    /// Seconds of video that `bytes` of a file can hold, less the index at its start. That is about 300 bytes a second, and
    /// no more than what had arrived when the video opened.
    static func seconds(inBytes bytes: Int64, bitrate: Double, duration: Double, opened: Int64? = nil) -> Double {
        guard bitrate > 0 else { return 0 }
        return max(0, (Double(bytes) - min(duration * 300, opened.map(Double.init) ?? .infinity)) * 8 / bitrate)
    }

    static func downloadedBytes(of item: AVPlayerItem) -> Int64 {
        (item.accessLog()?.events ?? []).reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) }
    }

    /// For a video without sound, AVPlayer claims that everything is loaded as soon as it knows the length, and
    /// plays on with a frozen picture when no data comes. Only its byte count can be trusted. Many archive films
    /// are silent. Nil when the item has sound, or is not streamed.
    static func streamedSeconds(ofSilent item: AVPlayerItem, opened: Int64? = nil) -> Double? {
        guard item.status == .readyToPlay, (item.asset as? AVURLAsset)?.url.isFileURL == false else { return nil }
        let tracks = item.tracks.compactMap(\.assetTrack)
        guard !tracks.isEmpty, !tracks.contains(where: { $0.mediaType == .audio }) else { return nil }
        let bytes = downloadedBytes(of: item)
        let bitrate = tracks.reduce(0.0) { $0 + Double(($1 as LoadedTrack).estimatedDataRate) }
        return seconds(inBytes: bytes, bitrate: bitrate, duration: item.duration.seconds, opened: opened)
    }
}

/// Properties of a track of an item that is ready to play, which are read without waiting. Apple's replacement is
/// asynchronous, and these checks are not, so this reads them in a way that the compiler does not warn about.
private protocol LoadedTrack {
    var estimatedDataRate: Float { get }
    var isDecodable: Bool { get }
}

extension AVAssetTrack: LoadedTrack {}

extension SlotReadiness {
    /// What this many seconds of an opened item take, on average.
    static func bytes(ofSeconds seconds: Double, in item: AVPlayerItem) -> Double {
        item.tracks.compactMap(\.assetTrack).reduce(0.0) { $0 + Double(($1 as LoadedTrack).estimatedDataRate) } / 8 * seconds
    }

    /// Whether an opened item holds no kind of picture that the player knows. AVPlayer reports no error for that: the
    /// item becomes ready and its clock runs, over a black screen.
    ///
    /// `isDecodable` alone is not proof. It is false for MPEG-4 Part 2, which many older items use and which plays
    /// (`passenger_train_edit.mp4`). A video that plays has a picture size as well, though maybe a moment later.
    static func isUnknownKind(_ item: AVPlayerItem, openFor seconds: Double) -> Bool {
        guard item.status == .readyToPlay, seconds >= kindDeadline else { return false }
        let tracks = item.tracks.compactMap(\.assetTrack)
        guard !tracks.isEmpty else { return false }
        return item.presentationSize == .zero && !tracks.contains { $0.mediaType == .video && ($0 as LoadedTrack).isDecodable }
    }

    /// The size of the picture can follow a moment after the item has opened.
    static let kindDeadline = 2.0
    /// Loading starts at a keyframe, so the first picture takes a few hundredths of a second once its data is there.
    static let pictureDeadline = 3.0
}

extension SlotReadiness.Snapshot {
    /// For the log: what readiness was based on.
    var summary: String {
        String(format: "keepUp:%d,full:%d,silent:%d,ahead:%.1f,left:%.1f,at:%.1f", isLikelyToKeepUp ? 1 : 0,
               isBufferFull ? 1 : 0, isDoubtful ? 1 : 0, bufferedAhead, remaining ?? -1, time)
    }

    /// - Parameters:
    ///   - start: where loading began. Needed only for videos without sound, like the next one.
    ///   - opened: the bytes that had arrived when the video opened.
    ///   - isStored: the item plays a film from the byte store. What has arrived is known there, and not from the bytes that the
    ///     server in this app passed on: with those, a film without sound would count as doubtful for ever.
    init(item: AVPlayerItem, start: Double = 0, opened: Int64? = nil, isStored: Bool = false) {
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
        let streamed = isLikelyToKeepUp || isStored ? nil : SlotReadiness.streamedSeconds(ofSilent: item, opened: opened)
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
