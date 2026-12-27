//
//  FrameSeeker.swift
//  LostArchiveTV
//

import AVFoundation

/// Lets the picture follow a finger.
///
/// A finger asks for sixty times a second, and a new seek cancels the one before it, so that hardly any picture would be shown.
/// Here one seek runs at a time and then goes on to the newest time. When a point of the strip is long, any picture near the
/// time will do while the finger moves, which is many times quicker. The exact picture comes as soon as it rests.
@MainActor
final class FrameSeeker {
    /// Seeks with this tolerance on both sides, and calls back when it is done or was given up.
    typealias Seek = @MainActor (_ time: CMTime, _ tolerance: CMTime, _ done: @escaping @Sendable (Bool) -> Void) -> Void

    private struct Request: Equatable {
        let time: Double
        let isRough: Bool
    }

    private static let longestExactPoint = 0.5
    private static let rest = Duration.milliseconds(100)

    private let seek: Seek
    private let giveUp: @MainActor () -> Void
    private var wanted: Request?
    private var running: Request?
    /// Which seek is running. One that was given up may still call back.
    private var turn = 0
    private var settling: Task<Void, Never>?

    init(seek: @escaping Seek, giveUp: @escaping @MainActor () -> Void) {
        self.seek = seek
        self.giveUp = giveUp
    }

    convenience init(player: AVPlayer) {
        self.init(seek: { [weak player] time, tolerance, done in
            guard let player, player.currentItem != nil else { return done(false) }
            player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance, completionHandler: done)
        }, giveUp: { [weak player] in player?.currentItem?.cancelPendingSeeks() })
    }

    /// - Parameter moving: whether more times follow. The last one is always shown exactly.
    func show(_ time: Double, moving: Bool, secondsPerPoint: Double) {
        settling?.cancel()
        let request = Request(time: time, isRough: moving && secondsPerPoint > Self.longestExactPoint)
        wanted = request
        if running == nil {
            next()
        } else if request.isRough, running?.isRough == false {
            giveUp() // An exact seek can take a second, and this one is out of date
        }
    }

    /// Before the player is used for something else
    func stop() {
        settling?.cancel()
        wanted = nil
        running = nil
        turn += 1
    }

    private func next() {
        guard let request = wanted else { return }
        wanted = nil
        running = request
        turn += 1
        let turn = turn
        seek(CMTime(seconds: request.time, preferredTimescale: 600), request.isRough ? .positiveInfinity : .zero) { [weak self] _ in
            Task { @MainActor in self?.finished(request, turn: turn) }
        }
    }

    private func finished(_ request: Request, turn: Int) {
        guard turn == self.turn else { return }
        running = nil
        if wanted != nil { return next() }
        guard request.isRough else { return }
        settling = Task { [weak self] in
            try? await Task.sleep(for: Self.rest)
            guard !Task.isCancelled else { return }
            self?.show(request.time, moving: false, secondsPerPoint: 0)
        }
    }
}
