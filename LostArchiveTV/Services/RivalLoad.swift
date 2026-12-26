//
//  RivalLoad.swift
//  LostArchiveTV
//

import AVFoundation

/// A second attempt to load a video, from another server, while the first one goes on.
///
/// Leaving a slow server for another one throws away what has arrived, and the other may be no faster. Here the first
/// one that can play is used, and the other is let go. See `PlaybackQueue+Race`.
@MainActor
final class RivalLoad {
    let source: PlaybackSource
    let asset: AVURLAsset
    let player: AVPlayer
    let observer: PlayerItemObserver
    let began: Double
    /// Where it was told to start. The keyframe that it takes can be another place.
    let start: Double
    private(set) var isPositioned: Bool
    private(set) var isReady = false
    private(set) var bytes: Int64 = 0
    private var isStopped = false

    /// - Parameter onChange: called once when it can play, and with a reason when it cannot.
    init(source: PlaybackSource, start: Double, onChange: @escaping @MainActor (RivalLoad, PlaybackFailure?) -> Void) {
        self.source = source
        self.start = start
        began = ProcessInfo.processInfo.systemUptime
        asset = ArchiveAddress.asset(url: source.playURL)
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        isPositioned = start == 0
        observer = PlayerItemObserver(item: item, start: start) { _ in }
        listen(onChange)
    }

    /// Goes on with what a list row has begun.
    init(_ primer: AssetPrimer, source: PlaybackSource, onChange: @escaping @MainActor (RivalLoad, PlaybackFailure?) -> Void) {
        self.source = source
        start = primer.start
        began = primer.began
        asset = primer.asset
        player = primer.player
        isPositioned = primer.isPositioned
        observer = primer.observer
        bytes = primer.bytes
        listen(onChange)
        primer.handOver { [weak self] finished in self?.seekEnded(finished) }
        observer.report()
    }

    private func listen(_ onChange: @escaping @MainActor (RivalLoad, PlaybackFailure?) -> Void) {
        observer.handler = { [weak self] event in
            guard let self, !self.isStopped else { return }
            switch event {
            case .failed(let failure): onChange(self, failure)
            case .changed(let snapshot):
                self.bytes = snapshot.bytes
                guard self.isPositioned, !self.isReady, SlotReadiness.isReady(snapshot) else { return }
                self.isReady = true
                onChange(self, nil)
            }
        }
    }

    func seek(toleranceBefore: CMTime, toleranceAfter: CMTime) {
        guard start > 0 else { return }
        observer.seek(to: start, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter) { [weak self] in self?.seekEnded($0) }
    }

    private func seekEnded(_ finished: Bool) {
        guard finished, !isStopped else { return }
        isPositioned = true
        observer.playheadMoved(start: start)
    }

    /// - Parameter keepsPlayer: when a slot takes the player over.
    func stop(keepsPlayer: Bool = false) {
        isStopped = true
        guard !keepsPlayer else { return }
        observer.invalidate()
        player.replaceCurrentItem(with: nil)
    }
}
