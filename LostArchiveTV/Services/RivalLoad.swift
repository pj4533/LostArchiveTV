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
    let began = ProcessInfo.processInfo.systemUptime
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
        asset = ArchiveAddress.asset(url: source.playURL)
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        isPositioned = start == 0
        observer = PlayerItemObserver(item: item, start: start) { _ in }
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
        guard let item = player.currentItem, start > 0 else { return }
        item.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter
        ) { [weak self] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, finished, !self.isStopped else { return }
                    self.isPositioned = true
                    self.observer.playheadMoved(start: self.start)
                }
            }
        }
    }

    /// - Parameter keepsPlayer: when a slot takes the player over.
    func stop(keepsPlayer: Bool = false) {
        isStopped = true
        guard !keepsPlayer else { return }
        observer.invalidate()
        player.replaceCurrentItem(with: nil)
    }
}
