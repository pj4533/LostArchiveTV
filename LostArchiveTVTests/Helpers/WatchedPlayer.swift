//
//  WatchedPlayer.swift
//  LostArchiveTVTests
//

import AVFoundation
import os
import QuartzCore
@testable import LATV

/// A player that looks at its own pictures and listens to its own sound. In the clips made for it, the picture is grey and turns white
/// for a fifth of a second while a tone sounds.
@MainActor
final class WatchedPlayer {
    let player = AVPlayer()
    let item: AVPlayerItem
    /// Dead items report it this way, see docs/media_server.md.
    private(set) var ending: Error?

    private let flashFinder: FlashFinder
    private var listener: Any?
    private var observer: NSObjectProtocol?

    init(_ asset: AVURLAsset) {
        item = AVPlayerItem(asset: asset)
        flashFinder = FlashFinder(item)
        StoredFilmPlayback.configure(item)
        player.volume = 0
        // Works for films in fragments only
        if #available(iOS 27.0, macOS 27.0, *), asset.url.pathExtension == "m3u8" { listener = SoundListener(item) }
        observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated { self?.ending = error ?? CocoaError(.featureUnsupported) }
        }
        player.replaceCurrentItem(with: item)
    }

    /// When the picture turned white, in the time of the player.
    var flashes: [Double] { flashFinder.flashes }
    /// Pictures that were decoded and shown.
    var pictures: Int { flashFinder.pictures }
    var time: Double { item.currentTime().seconds }
    var isDead: Bool { item.status == .failed || ending != nil }
    var error: Error? { ending ?? item.error }
    /// The loudest moment, in decibels below full scale. Nil where a player cannot be listened to.
    var level: Double? {
        guard #available(iOS 27.0, macOS 27.0, *) else { return nil }
        return (listener as? SoundListener)?.level
    }
    /// When tones began, in the time of the player. They can lie in the future.
    var tones: [Double]? {
        guard #available(iOS 27.0, macOS 27.0, *) else { return nil }
        return (listener as? SoundListener)?.tones
    }

    func seek(to seconds: Double) async -> Bool {
        await item.seek(to: CMTime(seconds: seconds, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func end() {
        flashFinder.end()
        listener = nil
        observer.map(NotificationCenter.default.removeObserver)
        player.replaceCurrentItem(with: nil)
    }
}

/// Looks at the pictures of a player on a thread of its own. The main thread stands still for a second when many players start.
private final class FlashFinder: @unchecked Sendable {
    private struct State {
        var flashes: [Double] = []
        var pictures = 0
        var isWhite = true
    }

    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "FlashFinder", qos: .userInitiated))

    var flashes: [Double] { state.withLock { $0.flashes } }
    var pictures: Int { state.withLock { $0.pictures } }

    init(_ item: AVPlayerItem) {
        item.add(output)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8))
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
    }

    deinit { timer.cancel() }

    func end() { timer.cancel() }

    private func look() {
        var shown = CMTime.invalid
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time), let picture = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) else { return }
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture) else { return }
        let middle = CVPixelBufferGetBytesPerRow(picture) * (CVPixelBufferGetHeight(picture) / 2) + CVPixelBufferGetWidth(picture) / 2 * 4
        let isWhite = base.load(fromByteOffset: middle, as: UInt8.self) > 190, seconds = shown.seconds
        state.withLock {
            $0.pictures += 1
            if isWhite, !$0.isWhite { $0.flashes.append(seconds) }
            $0.isWhite = isWhite
        }
    }
}

extension AVPlayerItem {
    /// Jumps exactly there.
    /// - Returns: where it was in the moment in which the jump ended. A film that plays has moved on by the time the test hears of it,
    ///   by more than a moment when other tests keep the main thread busy. Nil when the jump did not end.
    func land(at seconds: Double) async -> Double? {
        await withCheckedContinuation { continuation in
            seek(to: CMTime(seconds: seconds, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] isDone in
                continuation.resume(returning: isDone ? self?.currentTime().seconds : nil)
            }
        }
    }
}
