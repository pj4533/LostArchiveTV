//
//  AssetPrimer.swift
//  LostArchiveTV
//

import AVFoundation

/// The first seconds of a video, which its asset holds. The next player on that asset is ready in a few tenths of a second,
/// as long as it starts at exactly this place.
struct PrimedStart: Equatable, Sendable {
    let time: Double
    /// Downloaded so far.
    let bytes: Int64
    /// What the video starts with.
    var picture: Data?
}

/// Loads the first seconds of a video for a list row, as `PlaybackQueue` does for the videos further away. The player is
/// gone afterwards, and the asset keeps the data.
///
/// It always ends: a player that waits for ever for a picture or for a server would download, or look for the picture, for ever.
///
/// With a `FilmSession` it does the same for a film from the byte store whose first picture only a player can decode. Such a film
/// is ready by what the store holds. While it waits for bytes it is late and not broken, so nothing ends then but the caller.
@MainActor
final class AssetPrimer {
    struct Patience {
        /// No new data for this long. Until the file is open, longer for long videos, see `PlaybackQueue.openingTime`.
        var stall = 8.0
        /// Everything is there but the picture.
        var picture = SlotReadiness.pictureDeadline
        /// A slow server may go on sending for a while, because the video needs a head start then.
        var longest = 45.0
    }

    let asset: AVURLAsset
    let player: AVPlayer
    let observer: PlayerItemObserver
    let began = ProcessInfo.processInfo.systemUptime
    private let patience: Patience
    private let duration: Double?
    private let session: FilmSession?
    private let isExact: Bool
    let start: Double
    private(set) var isPositioned: Bool
    private var result: CheckedContinuation<PrimedStart?, Never>?
    private var isStopped = false
    /// Somebody else goes on with the player, and wants to know when it is at its place.
    private var onPositioned: (@MainActor (Bool) -> Void)?
    /// Done, stopped or handed over.
    var isOver: Bool { isStopped }
    var bytes: Int64 { progress.bytes }
    /// Asked several times a second. Loading stops when the answer is no.
    var isWanted: () -> Bool = { true }
    /// The asset is of no use any more, either.
    private(set) var hasFailed = false
    /// It ended by itself, without a result. Another attempt would end in the same way.
    private(set) var gaveUp = false

    private var watch: Task<Void, Never>?
    /// The player knows the file.
    private(set) var isOpened = false
    private var lastProgress = 0.0
    private var progress = (bytes: Int64(0), seconds: 0.0)
    private var pictureDue: Double?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// - Parameters:
    ///   - place: where the user left the video. It goes on there and nowhere else. Without one it starts at a keyframe near
    ///     its start position.
    ///   - film: the film of the video and an asset from it, when it is played from the byte store. The caller keeps the film.
    init(_ video: CachedVideo, at place: Double? = nil, patience: Patience = Patience(), film: (session: FilmSession, asset: AVURLAsset)? = nil) {
        asset = film?.asset ?? video.asset
        let item = AVPlayerItem(asset: asset)
        // Or the player wants most of a minute of the film before it is ready
        if film != nil { FilmSession.configure(item, rate: 1) }
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        start = place ?? video.startPosition
        isExact = place != nil
        isPositioned = start <= 0
        duration = video.mp4File.duration
        session = film?.session
        self.patience = patience
        observer = PlayerItemObserver(item: item, start: start, isStored: film != nil) { _ in }
    }

    /// The film is late and not broken: bytes are missing that somebody has asked for.
    private var isStarved: Bool { session?.isStarved(at: isPositioned ? lastTime ?? start : start) ?? false }
    private var lastTime: Double?

    /// - Parameter picture: gets what the video starts with. It can come a moment after the result.
    /// - Returns: nil when the video cannot play, when nothing more comes, or `stop` came first.
    func run(picture: @escaping @MainActor (Data) -> Void = { _ in }) async -> PrimedStart? {
        guard !isStopped else { return nil }
        return await withCheckedContinuation { continuation in
            result = continuation
            observer.onPicture = picture
            observer.handler = { [weak self] event in self?.handle(event) }
            if !isPositioned {
                // The place that the queue would choose too
                observer.seek(to: start, toleranceBefore: isExact ? .zero : PlaybackQueue.firstTolerance.before,
                              toleranceAfter: isExact ? .zero : PlaybackQueue.toleranceAfter(isStored: session != nil)) { finished in
                    // The observer holds on to this object until then, because whoever took the player over needs the answer
                    if let onPositioned = self.onPositioned { return onPositioned(finished) }
                    guard !self.isStopped else { return }
                    guard finished else {
                        self.gaveUp = true
                        return self.finish(nil)
                    }
                    self.isPositioned = true
                    self.observer.playheadMoved(start: self.start)
                }
            }
            observer.report()
            startWatch()
        }
    }

    /// Lets the player go at once. What has loaded stays in the asset.
    func stop() { finish(nil) }

    /// Leaves the player to somebody else, with everything that is on its way. `run` ends without a result.
    /// - Parameter onPositioned: called when the player gets to its place, unless it is there already.
    func handOver(onPositioned: @escaping @MainActor (Bool) -> Void) {
        guard !isStopped else { return }
        isStopped = true
        self.onPositioned = onPositioned
        watch?.cancel()
        result?.resume(returning: nil)
        result = nil
    }

    private func handle(_ event: PlayerItemObserver.Event) {
        switch event {
        case .failed(let failure):
            if let session {
                // A list of pieces can look like a file of no known kind while its first piece is not there
                if failure == .noPicture, isStarved || !session.stretch(from: start).isEnough { return }
                // An item that ended while the bytes were missing says nothing about the film. The next attempt finds them.
                if isStarved { return finish(nil) }
            }
            hasFailed = !isStopped
            finish(nil)
        case .changed(let snapshot):
            if snapshot.bytes > progress.bytes || snapshot.totalLoaded > progress.seconds + 0.01 || (snapshot.status == .readyToPlay && !isOpened) {
                lastProgress = now
                progress = (max(progress.bytes, snapshot.bytes), snapshot.totalLoaded)
            }
            isOpened = isOpened || snapshot.status == .readyToPlay
            guard isPositioned else { return }
            lastTime = snapshot.time
            if let session {
                var complete = snapshot
                complete.lacksPicture = false
                pictureDue = snapshot.lacksPicture && session.isReady(complete, at: snapshot.time) ? pictureDue ?? now : nil
                guard session.isReady(snapshot, at: snapshot.time) else { return }
                // What the film holds is in its session, not in the bytes that were passed on to this player
                return finish(PrimedStart(time: snapshot.time, bytes: session.heldBytes))
            }
            pictureDue = SlotReadiness.lacksOnlyPicture(snapshot) ? pictureDue ?? now : nil
            guard SlotReadiness.isEnoughToPrime(snapshot) else { return }
            finish(PrimedStart(time: snapshot.time, bytes: snapshot.bytes))
        }
    }

    private func startWatch() {
        lastProgress = now
        watch = Task { [weak self] in
            // Time in which the film waited for bytes does not count: it is late then, and not broken
            var counted = 0.0, last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, !self.isStopped else { return }
                guard self.isWanted() else { return self.stop() }
                // Not every kind of progress is announced
                self.observer.report()
                let step = self.now - last
                last = self.now
                if self.isStarved {
                    self.lastProgress = self.now
                    self.pictureDue = nil
                    continue
                }
                counted += step
                let quiet = self.isOpened ? self.patience.stall : PlaybackQueue.openingTime(self.duration, patience: self.patience.stall)
                let isPictureLate = self.pictureDue.map { self.now - $0 > self.patience.picture } ?? false
                guard isPictureLate || self.now - self.lastProgress > quiet || counted > max(self.patience.longest, quiet) else { continue }
                self.gaveUp = true
                return self.finish(nil)
            }
        }
    }

    private func finish(_ primed: PrimedStart?) {
        guard !isStopped else { return }
        isStopped = true
        watch?.cancel()
        observer.invalidate()
        player.replaceCurrentItem(with: nil)
        result?.resume(returning: primed)
        result = nil
    }
}
