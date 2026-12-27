//
//  FilmStripTiles.swift
//  LostArchiveTV
//

import CoreGraphics
import Foundation

/// Which pictures the strip needs. They stand at fixed times, whatever is visible, so that most of them can be used again after
/// zooming and scrolling.
enum FilmStripTiles {
    /// A picture for 2^level seconds of the video
    struct Key: Hashable, Sendable {
        let level: Int
        let index: Int

        var seconds: Double { exp2(Double(level)) }
        var start: Double { Double(index) * seconds }
    }

    private static let narrowest = 48.0
    private static let mostInBase = 48.0
    private static let highestLevel = 30

    /// The level whose pictures are 48 to 96 points wide. They are narrower only when a second is: there is nothing below level 0.
    static func level(secondsPerPoint: Double) -> Int {
        (0..<highestLevel).first { exp2(Double($0)) >= narrowest * secondsPerPoint } ?? highestLevel
    }

    /// The level that is loaded for the whole video and always there
    static func baseLevel(duration: Double) -> Int {
        (0..<highestLevel).first { (duration / exp2(Double($0))).rounded(.up) <= mostInBase } ?? highestLevel
    }

    static func base(duration: Double) -> [Key] {
        keys(level: baseLevel(duration: duration), from: 0, to: duration, duration: duration)
    }

    /// The pictures of the visible part and of `margin` seconds on either side, those in the middle first.
    static func visible(in viewport: TimelineViewport, width: CGFloat, duration: Double, margin: Double = 0) -> [Key] {
        guard width > 0, viewport.span > 0 else { return [] }
        let middle = (viewport.lower + viewport.upper) / 2
        return keys(level: level(secondsPerPoint: viewport.secondsPerPoint(width: width)),
                    from: viewport.lower - margin, to: viewport.upper + margin, duration: duration)
            .sorted { abs($0.start + $0.seconds / 2 - middle) < abs($1.start + $1.seconds / 2 - middle) }
    }

    private static func keys(level: Int, from lower: Double, to upper: Double, duration: Double) -> [Key] {
        let seconds = exp2(Double(level))
        let (lower, upper) = (max(0, lower), min(duration, upper))
        guard lower < upper, upper.isFinite else { return [] }
        return (Int(lower / seconds)..<Int((upper / seconds).rounded(.up))).map { Key(level: level, index: $0) }
    }

    /// Where in the video the picture is from
    static func time(of key: Key, duration: Double) -> Double {
        max(0, min(key.start + key.seconds / 2, duration - 0.1))
    }

    /// What to show until the picture has come: a coarser one of the same place, the nearest level first.
    static func fallbacks(for key: Key, duration: Double) -> [Key] {
        let baseLevel = baseLevel(duration: duration)
        guard key.level != baseLevel else { return [] }
        guard key.level < baseLevel else {
            return [Key(level: baseLevel, index: Int(time(of: key, duration: duration) / exp2(Double(baseLevel))))]
        }
        return (key.level + 1...baseLevel).map { Key(level: $0, index: key.index >> ($0 - key.level)) }
    }
}
