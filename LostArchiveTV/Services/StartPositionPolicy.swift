//
//  StartPositionPolicy.swift
//  LostArchiveTV
//

import Foundation

/// Where a video starts: at a random point, unless it is short or the user chose to start at the beginning.
enum StartPositionPolicy {
    /// The last point a random start may use: at least 40 s and up to 60 s (or 20%) before the end.
    static func latestStart(duration: Double) -> Double {
        max(0, min(duration - min(duration * 0.2, 60), duration - 40))
    }

    /// - Parameter duration: length from the metadata. Without one the video starts at 0, since a guess
    ///   could land past the end.
    /// - Parameter share: 0 for the first possible place, up to 1 for the last.
    static func startPosition(duration: Double?, startsAtBeginning: Bool, share: Double = .random(in: 0..<1)) -> Double {
        guard !startsAtBeginning, let duration, duration.isFinite else { return 0 }
        let latest = latestStart(duration: duration)
        return latest > 10 ? latest * share : 0
    }

    /// Metadata lengths can be wrong. Once the player knows the real length, a start at the very end becomes 0.
    static func corrected(start: Double, actualDuration: Double) -> Double {
        guard actualDuration.isFinite, actualDuration > 0 else { return start }
        return start >= actualDuration - 1 ? 0 : start
    }
}
