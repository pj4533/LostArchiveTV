//
//  TimelineViewport.swift
//  LostArchiveTV
//

import CoreGraphics

/// The part of the video that the strip of the trim screen shows. Zooming and scrolling change only this, never the selection.
struct TimelineViewport: Equatable, Sendable {
    /// The time at the left end of the strip. Before 0 only while a handle near the start of the video is held.
    var lower: Double
    /// The time at the right end
    var upper: Double

    var span: Double { upper - lower }

    static func whole(_ duration: Double) -> TimelineViewport { TimelineViewport(lower: 0, upper: duration) }

    /// How the screen opens: three times the selection, with the selection in the middle.
    static func around(_ selection: ClosedRange<Double>, duration: Double, shortest: Double) -> TimelineViewport {
        centred(on: selection.middle, span: 3 * selection.length).fitted(to: duration, shortest: shortest)
    }

    /// Closer than the whole video in any case. A selection that is too long for that gives way to the place around `time`.
    static func closeUp(of selection: ClosedRange<Double>, or time: Double, duration: Double, shortest: Double) -> TimelineViewport {
        let isShort = 3 * selection.length <= duration
        return centred(on: isShort ? selection.middle : time, span: min(3 * selection.length, duration / 3))
            .fitted(to: duration, shortest: shortest)
    }

    private static func centred(on time: Double, span: Double) -> TimelineViewport {
        TimelineViewport(lower: time - span / 2, upper: time + span / 2)
    }

    // MARK: - Times and places

    /// May lie outside the strip.
    func x(of time: Double, width: CGFloat) -> CGFloat {
        let x = (time - lower) / span * width
        return span > 0 && x.isFinite ? x : 0
    }

    /// May lie outside the video.
    func time(at x: CGFloat, width: CGFloat) -> Double {
        let time = lower + x / width * span
        return width > 0 && time.isFinite ? time : lower
    }

    func secondsPerPoint(width: CGFloat) -> Double { width > 0 && span.isFinite ? span / width : 0 }

    func contains(_ time: Double) -> Bool { time >= lower && time <= upper }

    // MARK: - Other ranges

    /// Another span, with `time` at the place `x`.
    func zoomed(toSpan span: Double, keeping time: Double, at x: CGFloat, width: CGFloat) -> TimelineViewport {
        guard width > 0, span > 0, span.isFinite, time.isFinite, x.isFinite else { return self }
        let lower = time - x / width * span
        return TimelineViewport(lower: lower, upper: lower + span)
    }

    func shifted(by seconds: Double) -> TimelineViewport {
        seconds.isFinite ? TimelineViewport(lower: lower + seconds, upper: upper + seconds) : self
    }

    /// Not shorter than `shortest`, not longer than the video, and inside it.
    func fitted(to duration: Double, shortest: Double) -> TimelineViewport {
        let span = max(min(shortest, duration), min(self.span, duration))
        guard span.isFinite, span < duration else { return .whole(duration) }
        let lower = min(max(0, (self.lower + upper - span) / 2), duration - span)
        guard lower.isFinite else { return .whole(duration) }
        return TimelineViewport(lower: lower, upper: lower + span)
    }

    /// Moved as little as possible so that `time` is `margin` seconds inside. Unchanged when it can be seen already.
    func revealing(_ time: Double, margin: Double, duration: Double) -> TimelineViewport {
        guard !contains(time), time.isFinite else { return self }
        let margin = min(margin, span / 2)
        let moved = shifted(by: time < lower ? time - margin - lower : time + margin - upper)
        return moved.fitted(to: duration, shortest: span)
    }
}

private extension ClosedRange<Double> {
    var length: Double { upperBound - lowerBound }
    var middle: Double { (lowerBound + upperBound) / 2 }
}
