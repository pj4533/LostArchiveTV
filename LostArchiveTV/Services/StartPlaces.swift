//
//  StartPlaces.swift
//  LostArchiveTV
//

import Foundation
import os

/// Chooses at random where a video starts, but not close to where it started the last few times.
///
/// Playing begins at a keyframe near the chosen place, and archive films have one every 3 to 10 seconds. In a video of a minute, every
/// fifth start was the one from just before.
final class StartPlaces: Sendable {
    static let shared = StartPlaces()

    /// How far from each of the last starts, the latest first, as a part of all possible places. Together less than half: what they
    /// forbid lies on both sides of them, and something has to be left. The second counts nearly as much as the first, because Home shows
    /// what has loaded first, so not always in the order in which it was looked up.
    private static let distances = [0.25, 0.2, 0.03]
    /// More seconds than this make no difference, however long the video is.
    private static let mostSeconds = 15.0
    private static let mostVideos = 1000

    /// The last starts of each video, as shares of the possible places, the latest first.
    private let recent = OSAllocatedUnfairLock(initialState: [String: [Double]]())

    /// - Parameters:
    ///   - video: what tells it apart from all others.
    ///   - seconds: how much of it a start can be in, see `StartPositionPolicy.latestStart`.
    /// - Returns: 0 for the first possible place, up to 1 for the last.
    func share(for video: String, seconds: Double) -> Double {
        recent.withLock { recent in
            let last = recent[video] ?? []
            let share = Self.share(apartFrom: last, seconds: seconds, chance: .random(in: 0..<1))
            if recent.count >= Self.mostVideos, recent[video] == nil { recent = [:] }
            recent[video] = Array(([share] + last).prefix(Self.distances.count))
            return share
        }
    }

    /// All places that are left are equally likely.
    static func share(apartFrom last: [Double], seconds: Double, chance: Double) -> Double {
        guard seconds > 0 else { return chance }
        var free = [0.0..<1.0]
        for (share, distance) in zip(last, distances) {
            let distance = min(distance, mostSeconds / seconds), taken = share - distance..<share + distance
            free = free.flatMap { [$0.lowerBound..<max($0.lowerBound, min($0.upperBound, taken.lowerBound)),
                                   min($0.upperBound, max($0.lowerBound, taken.upperBound))..<$0.upperBound] }.filter { !$0.isEmpty }
        }
        var rest = chance * free.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        for part in free {
            let length = part.upperBound - part.lowerBound
            if rest < length { return part.lowerBound + rest }
            rest -= length
        }
        return free.last?.lowerBound ?? chance
    }
}
