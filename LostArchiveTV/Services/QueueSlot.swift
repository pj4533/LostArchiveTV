//
//  QueueSlot.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation

/// One video of a feed, from the moment it is planned until it leaves the queue.
///
/// Only `PlaybackQueue` changes a slot. Views may observe it, for example to show `stillFrames` until `isReady`.
@MainActor
final class QueueSlot: ObservableObject, Identifiable {
    enum State: Equatable {
        /// Planned, or parked: nothing is loading, and there is no player.
        case idle
        /// Looking up the files and addresses.
        case resolving
        /// Has a player that is not ready yet.
        case buffering
        case ready
        /// The last attempt failed. Another one follows by itself.
        case waiting
        /// Proven unplayable.
        case unavailable(PlaybackFailure)
    }

    nonisolated let id = UUID()
    var descriptor: FeedDescriptor
    var identifier: String { descriptor.identifier.identifier }

    @Published var state: State = .idle
    @Published var video: CachedVideo?
    /// Kept from landing to landing, so that going back continues where the user left.
    @Published var player: AVPlayer?
    /// Loaded seconds ahead of the playhead.
    @Published var bufferedAhead = 0.0
    /// Slow to load. It keeps loading, but does not count as one of the videos kept ready.
    @Published var isSlow = false
    /// Pictures of this video to show until it plays, best first.
    @Published var stillFrames: [URL]

    var isReady: Bool { state == .ready }
    var isUnavailable: Bool { if case .unavailable = state { return true } else { return false } }
    var isLoading: Bool { state == .resolving || state == .buffering }

    // MARK: - Bookkeeping, for the queue only

    /// Order of planning, across the whole session.
    let number: Int
    /// The user has seen this slot, so its place in the feed is fixed.
    var isVisited = false
    /// Where the user left the video. Nil until the first landing: play from the video's start position.
    var resumeTime: Double?
    /// Where the current player has to start, and whether its playhead is there.
    var startTime = 0.0
    var isPositioned = false
    var isSeeking = false
    var seekAttempts = 0
    var observer: PlayerItemObserver?
    var resolveTask: Task<Void, Never>?
    /// Changes whenever the slot starts or stops loading. Results that carry an older number are dropped.
    var loadNumber = 0

    // Times are system uptimes in seconds
    var loadStarted = 0.0
    var lastProgress = 0.0
    var totalLoaded = 0.0
    var stalledSince: Double?
    /// The video's asset may hold downloaded data, which outlives the player.
    var holdsData = false
    /// Reads the file's index before there is a player.
    var opening: Task<Void, Never>?
    /// When the player began to decode the first pictures.
    var prerollStarted: Double?
    /// The player knows the video's length and tracks.
    var isOpened = false
    /// The last reading of the player. Asking the player itself could hold up the main thread.
    var lastReading: SlotReadiness.Snapshot?
    var retryAt = 0.0

    /// Failed attempts since the slot was last ready.
    var attempts = 0
    /// Times that every source failed.
    var round = 0
    var sources: [PlaybackSource] = []
    var source: PlaybackSource?
    /// Sources that failed in this round, with their reasons.
    var failures: [URL: PlaybackFailure] = [:]
    /// Lookups in a row that gave a lasting reason not to play.
    var failedLookups = 0

    private static var count = 0

    init(descriptor: FeedDescriptor) {
        Self.count += 1
        number = Self.count
        self.descriptor = descriptor
        stillFrames = [ArchiveAddress.itemPicture(identifier: descriptor.identifier.identifier)].compactMap { $0 }
    }

    /// Lets go of the downloaded data, which only a new asset can do.
    func releaseData() {
        guard holdsData, player == nil, let source else { return }
        opening?.cancel()
        opening = nil
        video = video?.playing(from: source)
        holdsData = false
    }

    /// Stops loading and lets go of the player.
    func releasePlayer() {
        loadNumber += 1
        resolveTask?.cancel()
        resolveTask = nil
        observer?.invalidate()
        observer = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPositioned = false
        isSeeking = false
        seekAttempts = 0
        bufferedAhead = 0
        totalLoaded = 0
        stalledSince = nil
        prerollStarted = nil
        lastReading = nil
        isOpened = false
    }
}
