//
//  TrimTimeline.swift
//  LostArchiveTV
//

import CoreGraphics
import Foundation

/// The selection, the playhead and the visible part of the video on the trim screen, and what fingers do to them.
///
/// It only calculates. What has to happen outside comes back as effects. Places are points from the left end of the film on the
/// strip, and the caller says what time it is. Fingers are in `TrimTimeline+Touch` and `+TwoFingers`.
struct TrimTimeline: Equatable, Sendable {
    enum Numbers {
        /// How far a finger moves before a handle comes along. Less would let a tap change the selection.
        static let handleSlop: CGFloat = 10
        static let scrubSlop: CGFloat = 4
        static let scrubDelay = 0.3
        /// How long a handle takes to come to a finger that has gone ahead that far
        static let catchUp = 0.1
        /// No tap is this short. When the first finger of a pinch is beside the strip, UIKit reports the second one as a touch that
        /// ends at once.
        static let shortestTap = 0.02
        /// A finger that rests this long on what it drags zooms in,
        static let holdDelay = 0.5
        /// by this much,
        static let zoomFactor = 5.0
        /// and rests as long as it stays within this distance.
        static let restRadius: CGFloat = 4
        /// A drag that is older than this does not give way to a second finger any more.
        static let commitDelay = 0.3
        /// Near the ends of the strip a finger makes it scroll, up to this many points a second.
        static let edgeZone: CGFloat = 32
        static let edgeSpeed = 240.0
        /// After a rest a finger can correct by this much before it makes the strip scroll,
        static let correction: CGFloat = 24
        /// and this much further it scrolls at full speed. That is all the room there is between a handle and the edge of a phone.
        static let correctionRamp: CGFloat = 16
        static let revealMargin: CGFloat = 24
        /// The finest zoom: a point is half a frame then
        static let mostPointsPerSecond = 60.0
    }

    enum Grip: Hashable, Sendable { case start, end, playhead }

    enum Effect: Equatable, Sendable {
        /// A drag began
        case pause
        /// A drag that had paused the video was taken back
        case resume
        /// The picture belongs at this time. More times follow while `moving`.
        case show(Double, moving: Bool)
        /// Haptics: grabbed or zoomed, and a limit was reached
        case tick, bump
        /// The visible part changes over so many seconds
        case animate(Double)
    }

    let duration: Double
    /// What the screen opened with
    private let opened: ClosedRange<Double>

    // Written only here and in the extensions for fingers. `VideoTrimViewModel` lets nobody else change its timeline.
    var start: Double
    var end: Double
    var playhead: Double
    /// The visible part when no finger holds anything
    var resting: TimelineViewport
    /// The closer view while a finger holds something
    var held: TimelineViewport?
    /// How long the film is on the strip, in points
    private(set) var width: CGFloat
    /// What was moved last. Playing begins shortly before a new end, to check it.
    var lastMoved: Grip?
    /// How much of the video the last hold of each handle ended with
    var lastHoldSpan: [Grip: Double] = [:]
    var touch: Touch?
    var pinch: Pinch?

    init(duration: Double, selection: ClosedRange<Double>, width: CGFloat = 334) {
        let duration = duration.isFinite ? max(0, duration) : 0
        let start = min(max(0, selection.lowerBound), duration)
        // Rounded to a 600th of a second, the end of the video would be another place than the end of the clip
        let end = duration - selection.upperBound < 1.0 / 600 ? duration : max(start, selection.upperBound)
        self.duration = duration
        self.width = width
        (self.start, self.end, playhead, opened) = (start, end, start, start...end)
        resting = .around(start...end, duration: duration, shortest: Self.shortestSpan(duration: duration, width: width))
    }

    var viewport: TimelineViewport { held ?? resting }

    var layout: TrimLayout { TrimLayout(viewport: viewport, start: start, end: end, playhead: playhead, width: width) }

    var secondsPerPoint: Double { viewport.secondsPerPoint(width: width) }

    /// Times are shown and chosen in steps of this length.
    var step: Double { TrimTimeFormat.step(secondsPerPoint: secondsPerPoint) }

    var shortestSelection: Double { min(1, duration) }

    var shortestSpan: Double { Self.shortestSpan(duration: duration, width: width) }

    private static func shortestSpan(duration: Double, width: CGFloat) -> Double {
        width > 0 ? min(duration, width / Numbers.mostPointsPerSecond) : duration
    }

    var hasChanges: Bool { start != opened.lowerBound || end != opened.upperBound }

    var isWhole: Bool { viewport.span >= duration * 0.999 }

    var canZoom: Bool { shortestSpan < duration }

    /// What a finger moves at the moment
    var dragged: Grip? { touch?.beganDragging == nil ? nil : touch?.grip }

    // MARK: - Without fingers on the strip

    /// The phone was turned, for example. The same part of the video stays visible. A finger that is down is on another place of the
    /// film now, so it is not followed any more.
    mutating func setWidth(_ width: CGFloat, at now: TimeInterval) -> [Effect] {
        guard width > 0, width != self.width else { return [] }
        let effects = letGo(at: now)
        self.width = width
        resting = resting.fitted(to: duration, shortest: shortestSpan)
        return effects
    }

    /// Between the whole video and a closer view.
    mutating func toggleZoom() -> [Effect] {
        guard touch == nil, pinch == nil else { return [] }
        resting = isWhole ? .closeUp(of: start...end, or: playhead, duration: duration, shortest: shortestSpan) : .whole(duration)
        return [.animate(0.3)]
    }

    /// Where to begin to play: three seconds before an end that was just chosen, else at the playhead if it is in the selection.
    mutating func beginPlaying() -> Double {
        let isInside = playhead >= start && playhead < end - 0.5
        playhead = lastMoved == .end ? max(start, end - 3) : isInside ? playhead : start
        lastMoved = nil
        return playhead
    }

    /// Follows the video. The strip turns a page when the playhead runs out of view, but not while the user looks elsewhere.
    mutating func played(to time: Double) -> [Effect] {
        let wasVisible = resting.contains(playhead)
        playhead = min(max(0, time), duration)
        return wasVisible ? followPlayhead() : []
    }

    mutating func followPlayhead() -> [Effect] {
        guard touch == nil, pinch == nil, !resting.contains(playhead) else { return [] }
        resting = resting.shifted(by: playhead - resting.span / 10 - resting.lower).fitted(to: duration, shortest: shortestSpan)
        return [.animate(0.3)]
    }

    // MARK: - For VoiceOver

    mutating func move(_ grip: Grip, by seconds: Double) -> [Effect] { move(grip, to: time(of: grip) + seconds) }

    /// On the other side of the other handle, that one goes along and the clip keeps its length. Stopping there would lose the place.
    mutating func moveToPlayhead(_ grip: Grip) -> [Effect] {
        guard touch == nil else { return [] }
        let length = end - start, limits = limits(of: grip)
        if grip == .start, playhead > limits.upperBound { end = min(duration, playhead + length) }
        if grip == .end, playhead < limits.lowerBound { start = max(0, playhead - length) }
        return move(grip, to: playhead)
    }

    private mutating func move(_ grip: Grip, to time: Double) -> [Effect] {
        guard touch == nil else { return [] }
        set(grip, to: time)
        lastMoved = grip
        let before = resting
        reveal(grip)
        return [.pause, .show(self.time(of: grip), moving: false)] + (resting == before ? [] : [.animate(0.3)])
    }

    // MARK: - Helpers

    func time(of grip: Grip) -> Double {
        switch grip {
        case .start: start
        case .end: end
        case .playhead: playhead
        }
    }

    /// A handle stops at the other one. The playhead goes where a handle goes, so that the picture is that of the cut.
    /// - Returns: whether it is at one of its limits now.
    @discardableResult
    mutating func set(_ grip: Grip, to time: Double) -> Bool {
        let limits = limits(of: grip)
        let time = min(max(limits.lowerBound, time), limits.upperBound)
        switch grip {
        case .start: start = time
        case .end: end = time
        case .playhead: break
        }
        playhead = time
        return time == limits.lowerBound || time == limits.upperBound
    }

    func limits(of grip: Grip) -> ClosedRange<Double> {
        switch grip {
        case .start: 0...max(0, end - shortestSelection)
        case .end: min(duration, start + shortestSelection)...duration
        case .playhead: 0...duration
        }
    }

    mutating func reveal(_ grip: Grip) {
        let margin = Numbers.revealMargin * resting.secondsPerPoint(width: width)
        resting = resting.revealing(time(of: grip), margin: margin, duration: duration)
    }
}
