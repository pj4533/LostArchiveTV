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
    private var meter: Any?
    private var finder: Any?
    private var observer: NSObjectProtocol?

    /// - Parameter isHeard: whether to listen. It takes a tap, with which AVPlayer behaves a little differently.
    init(_ asset: AVURLAsset, isHeard: Bool = true) throws {
        item = AVPlayerItem(asset: asset)
        flashFinder = FlashFinder(item)
        StoredFilmPlayback.configure(item)
        player.volume = 0
        if isHeard, #available(iOS 27.0, macOS 27.0, *) {
            meter = try SoundMeter(item)
            // Works for films in fragments only
            if asset.url.pathExtension == "m3u8" { finder = ToneFinder(item) }
            player.volume = SoundMeter.volume
        }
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
    /// In decibels below full scale. Nil where a player cannot be listened to.
    var level: Double? {
        guard #available(iOS 27.0, macOS 27.0, *) else { return nil }
        return (meter as? SoundMeter)?.level
    }
    /// When a tone began, in the time of the player. The player decodes ahead, so they can lie in the future.
    var tones: [Double]? {
        guard #available(iOS 27.0, macOS 27.0, *) else { return nil }
        return (finder as? ToneFinder)?.tones
    }

    func seek(to seconds: Double) async -> Bool {
        await item.seek(to: CMTime(seconds: seconds, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func end() {
        flashFinder.end()
        finder = nil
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
