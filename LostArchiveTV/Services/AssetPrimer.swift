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
@MainActor
final class AssetPrimer {
    private let player: AVPlayer
    private let observer: PlayerItemObserver
    private var start: Double
    private var isPositioned: Bool
    private var result: CheckedContinuation<PrimedStart?, Never>?
    private var isStopped = false
    /// The asset is of no use any more, either.
    private(set) var hasFailed = false

    init(_ video: CachedVideo) {
        let item = AVPlayerItem(asset: video.asset)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        start = video.startPosition
        isPositioned = start <= 0
        observer = PlayerItemObserver(item: item, start: start) { _ in }
    }

    /// - Parameter picture: gets what the video starts with. It can come a moment after the result.
    /// - Returns: nil when the video cannot play, or `stop` came first.
    func run(picture: @escaping @MainActor (Data) -> Void = { _ in }) async -> PrimedStart? {
        guard !isStopped else { return nil }
        return await withCheckedContinuation { continuation in
            result = continuation
            observer.onPicture = picture
            observer.handler = { [weak self] event in self?.handle(event) }
            if !isPositioned {
                // The place that the queue would choose too
                observer.seek(to: start, toleranceBefore: PlaybackQueue.firstTolerance.before,
                              toleranceAfter: PlaybackQueue.firstTolerance.after) { [weak self] finished in
                    guard let self, !self.isStopped else { return }
                    guard finished else { return self.finish(nil) }
                    self.isPositioned = true
                    self.observer.playheadMoved(start: self.start)
                }
            }
            observer.report()
        }
    }

    /// Lets the player go at once. What has loaded stays in the asset.
    func stop() { finish(nil) }

    private func handle(_ event: PlayerItemObserver.Event) {
        switch event {
        case .failed:
            hasFailed = !isStopped
            finish(nil)
        case .changed(let snapshot):
            guard isPositioned, SlotReadiness.isEnoughToPrime(snapshot) else { return }
            finish(PrimedStart(time: snapshot.time, bytes: snapshot.bytes))
        }
    }

    private func finish(_ primed: PrimedStart?) {
        guard !isStopped else { return }
        isStopped = true
        observer.invalidate()
        player.replaceCurrentItem(with: nil)
        result?.resume(returning: primed)
        result = nil
    }
}
