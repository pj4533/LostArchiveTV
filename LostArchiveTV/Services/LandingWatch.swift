//
//  LandingWatch.swift
//  LostArchiveTV
//

import Foundation

/// Follows the playhead of the video on screen: when it begins to move, and how often it stands still again in the first
/// seconds after that. Only for the log, see `SwipeMetrics`.
struct LandingWatch {
    /// How long a video is watched for stalls once it moves. One that starts well and stops after ten seconds is no good either.
    static let period = 15.0
    /// Standing still for less than this is not counted. The playhead is read ten times a second, and nobody would notice.
    static let shortestStall = 0.25

    struct Reading {
        /// Seconds since the landing.
        var at: Double
        /// Nil while there is no player at the right place.
        var playhead: Double?
        /// Nobody wants it to move: the user or another screen has paused it, or it has ended.
        var isHeld = false
        /// The clock runs on over a picture that stands still, as it does in a silent video without data.
        var isFrozen = false
    }

    private(set) var movingAfter: Double?
    private(set) var stalls = 0
    private(set) var stalledFor = 0.0
    private var last: Reading?
    /// Until when the picture is known to have moved.
    private var movedAt = 0.0
    private var isStalled = false

    /// Everything that is to be known is known.
    func isOver(at time: Double) -> Bool { movingAfter.map { time - $0 >= Self.period } ?? false }

    /// The video moves, noticed by somebody who looks more often.
    mutating func begins(at time: Double, playhead: Double) {
        movingAfter = time
        movedAt = time
        last = Reading(at: time, playhead: playhead)
    }

    mutating func note(_ reading: Reading) {
        guard movingAfter != nil, !isOver(at: reading.at) else { return }
        defer { last = reading }
        // A jump is a movement too: somebody has chosen another place
        let hasMoved = reading.playhead != nil && !reading.isFrozen && abs((reading.playhead ?? 0) - (last?.playhead ?? .infinity)) > 0.01
        if reading.isHeld || hasMoved {
            if isStalled { stalledFor += reading.at - movedAt }
            isStalled = false
            movedAt = reading.at
        } else if !isStalled, reading.at - movedAt > Self.shortestStall {
            isStalled = true
            stalls += 1
        }
    }

    /// The user has left, or the time is up. A stall that goes on counts until now.
    mutating func ends(at time: Double) {
        if isStalled { stalledFor += max(0, time - movedAt) }
        isStalled = false
    }
}
