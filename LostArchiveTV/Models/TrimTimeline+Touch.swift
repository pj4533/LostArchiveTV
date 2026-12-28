//
//  TrimTimeline+Touch.swift
//  LostArchiveTV
//

import CoreGraphics
import Foundation

// MARK: - Fingers
/// One finger moves a handle or the playhead. Two fingers move the view, see `TrimTimeline+TwoFingers`.
extension TrimTimeline {
    /// The finger that is down. At first it only waits: it may be the first of two.
    struct Touch: Equatable, Sendable {
        let target: TrimLayout.Target
        let isPinned: Bool
        let firstX: CGFloat
        let began: TimeInterval
        /// How everything was, for a touch that is taken back
        let before: Before
        var x: CGFloat
        /// From what is dragged to the finger
        var offset: CGFloat = 0
        var beganDragging: TimeInterval?
        /// How far the finger had gone when the drag began. What is dragged catches up with it.
        var lead: CGFloat = 0
        var isAtLimit = false

        var restX: CGFloat
        var restSince: TimeInterval
        /// After each zoom the finger has to move before it can zoom again.
        var mayZoom = true
        var hasLeftPlace = false
        /// It has rested long enough to zoom, even if the view was as close as it gets already.
        var hasRested = false
        /// The finger has clearly moved, or corrected something after a rest. A second finger comes too late then.
        var isMeant = false
        /// Another finger is down, and this one waits for what they do together.
        var isShared = false
        var wasShared = false

        /// Whether the finger may scroll the strip by being at its edge. A handle that already stands there must not run off when
        /// it is touched. After a rest only the way from there counts, see `scrollDepth`.
        var scrollsLeft = false
        var scrollsRight = false
        /// Where the finger came down, first rested or last zoomed
        var scrollFrom: CGFloat
        var lastScroll: TimeInterval?

        var grip: Grip {
            switch target {
            case .start: .start
            case .end: .end
            case .playhead, .film: .playhead
            }
        }
        var isHandle: Bool { grip != .playhead }
        var slop: CGFloat { isHandle ? Numbers.handleSlop : Numbers.scrubSlop }

        /// Where the finger is, less what is still to be caught up
        func followedX(at now: TimeInterval) -> CGFloat {
            guard lead != 0, let beganDragging else { return x }
            return x - lead * min(1, max(0, 1 - (now - beganDragging) / Numbers.catchUp))
        }
    }

    struct Before: Equatable, Sendable {
        let start, end, playhead: Double
        let resting: TimelineViewport
        let isPlaying: Bool
    }

    // MARK: - One finger

    mutating func touchBegan(x: CGFloat, at now: TimeInterval, isPlaying: Bool = false) {
        guard touch == nil, pinch == nil, x.isFinite else { return }
        let layout = layout
        let target = layout.target(at: x)
        touch = Touch(target: target, isPinned: target == .start && layout.isStartPinned || target == .end && layout.isEndPinned,
                      firstX: x, began: now,
                      before: Before(start: start, end: end, playhead: playhead, resting: resting, isPlaying: isPlaying),
                      x: x, restX: x, restSince: now, scrollFrom: x)
    }

    mutating func touchMoved(x: CGFloat, at now: TimeInterval) -> [Effect] {
        guard var touch, x.isFinite, x != touch.x else { return [] }
        touch.x = x
        if abs(x - touch.restX) > Numbers.restRadius {
            (touch.restX, touch.restSince, touch.mayZoom) = (x, now, true)
            if touch.hasRested { touch.isMeant = true }
        }
        if abs(x - touch.firstX) > touch.slop { touch.hasLeftPlace = true }
        if abs(x - touch.firstX) > Numbers.handleSlop { touch.isMeant = true }
        // The strip scrolls at an edge once the finger came from elsewhere or clearly goes out there
        if x > Numbers.edgeZone || x < min(0, touch.scrollFrom - Numbers.handleSlop) { touch.scrollsLeft = true }
        if x < width - Numbers.edgeZone || x > max(width, touch.scrollFrom + Numbers.handleSlop) { touch.scrollsRight = true }
        self.touch = touch

        guard !touch.isShared else { return [] }
        if touch.beganDragging != nil { return follow(at: now) }
        return touch.hasLeftPlace ? beginDragging(at: now, byMoving: true) : []
    }

    /// Called about sixty times a second while a finger is down.
    mutating func tick(at now: TimeInterval) -> [Effect] {
        guard let touch, !touch.isShared else { return [] }
        guard let began = touch.beganDragging else {
            // A pinned handle has no place yet that could be looked at closely
            let isDue = touch.isHandle ? !touch.isPinned && now - touch.restSince >= Numbers.holdDelay
                : now - touch.began >= Numbers.scrubDelay
            return isDue ? beginDragging(at: now, byMoving: false) + zoomIfResting(at: now) : []
        }
        if touch.lead != 0 {
            if now - began >= Numbers.catchUp { self.touch?.lead = 0 }
            return follow(at: now)
        }
        return scrollAtEdge(at: now) ?? zoomIfResting(at: now)
    }

    mutating func touchEnded(at now: TimeInterval) -> [Effect] {
        guard let touch else { return [] }
        // Two fingers that did nothing together are no tap. But a cut that has moved, however little, stays where it is seen.
        if touch.wasShared, !touch.isMeant, start == touch.before.start, end == touch.before.end { return touchCancelled() }
        let before = viewport
        defer { self.touch = nil }

        guard touch.beganDragging != nil else { return now - touch.began >= Numbers.shortestTap ? tapped(touch) : [] }
        self.touch?.lead = 0
        if touch.lead != 0 { _ = follow(at: now) }
        if touch.isHandle, let held { lastHoldSpan[touch.grip] = held.span }
        held = nil
        reveal(touch.grip)
        lastMoved = touch.grip
        return [.show(playhead, moving: false)] + (viewport == before ? [] : [.animate(0.3)])
    }

    /// Everything goes back to where it was: the system took the finger away, or it was the first of two.
    mutating func touchCancelled() -> [Effect] {
        guard let touch else { return [] }
        let before = viewport
        self.touch = nil
        guard touch.beganDragging != nil else { return [] }
        (start, end, playhead, resting) = (touch.before.start, touch.before.end, touch.before.playhead, touch.before.resting)
        held = nil
        return [.show(playhead, moving: false)] + (viewport == before ? [] : [.animate(0.3)]) + (touch.before.isPlaying ? [.resume] : [])
    }

    /// Fingers are not followed any more, wherever they are. What they have chosen stays.
    mutating func letGo(at now: TimeInterval) -> [Effect] {
        pinch = nil
        guard touch?.beganDragging != nil else {
            touch = nil
            return []
        }
        return touchEnded(at: now)
    }

    private mutating func tapped(_ touch: Touch) -> [Effect] {
        if !touch.isHandle {
            set(.playhead, to: timeOnStrip(at: touch.x))
            lastMoved = .playhead
            return [.pause, .show(playhead, moving: false)]
        }
        guard touch.isPinned else { return [] }
        resting = resting.revealing(time(of: touch.grip), margin: resting.span / 4, duration: duration)
        return [.animate(0.3)]
    }

    private mutating func beginDragging(at now: TimeInterval, byMoving: Bool) -> [Effect] {
        guard var touch else { return [] }
        touch.beganDragging = now
        // What is dragged keeps the place under the finger that it had first. A finger that only rests moves nothing.
        let x = byMoving ? touch.firstX : touch.x
        switch touch.target {
        case .start: touch.offset = x - layout.start
        case .end: touch.offset = x - layout.end
        case .playhead: touch.offset = x - (layout.playhead ?? x)
        case .film: touch.offset = 0
        }
        if touch.target != .film { touch.lead = touch.x - x }
        let limits = limits(of: touch.grip)
        touch.isAtLimit = time(of: touch.grip) == limits.lowerBound || time(of: touch.grip) == limits.upperBound
        self.touch = touch
        // A handle and the playhead start from where they are. A pinned handle comes to the edge where it is drawn,
        // and the playhead to a finger on the film.
        if touch.isPinned || touch.target == .film { return [.pause, .tick] + follow(at: now) }
        playhead = time(of: touch.grip)
        return [.pause, .tick, .show(playhead, moving: true)]
    }

    /// Brings what is dragged to the finger.
    private mutating func follow(at now: TimeInterval) -> [Effect] {
        guard var touch else { return [] }
        var x = touch.followedX(at: now) - touch.offset
        if let held {
            // In the closer view the edge of the strip is no end: the view comes along with the finger, point by point
            let shift = limited((x - min(max(0, x), width)) * secondsPerPoint, for: touch.grip)
            if shift != 0 {
                touch.offset += shift / secondsPerPoint
                x -= shift / secondsPerPoint
                self.held = held.shifted(by: shift)
            }
        }
        var time = timeOnStrip(at: x)
        if touch.isHandle {
            // The clip begins where the label says. The end of the video is hardly ever a round number.
            time = duration - time < step / 2 ? duration : (time / step).rounded() * step
        }
        let isAtLimit = set(touch.grip, to: time)
        let hasArrived = isAtLimit && !touch.isAtLimit
        touch.isAtLimit = isAtLimit
        self.touch = touch
        return [.show(playhead, moving: true)] + (hasArrived ? [.bump] : [])
    }

    /// How far the view may go. Not away from what is dragged when that has reached its limit, and not further out of the video.
    private func limited(_ shift: Double, for grip: Grip) -> Double {
        let limits = limits(of: grip)
        return shift < 0 ? max(shift, min(0, limits.lowerBound - viewport.lower)) : min(shift, max(0, limits.upperBound - viewport.upper))
    }

    /// The nearest time that can be seen
    private func timeOnStrip(at x: CGFloat) -> Double {
        viewport.time(at: min(max(0, x), width), width: width)
    }

    /// Zooms in around what is dragged when the finger has rested.
    private mutating func zoomIfResting(at now: TimeInterval) -> [Effect] {
        guard var touch, touch.mayZoom, now - touch.restSince >= Numbers.holdDelay else { return [] }
        touch.mayZoom = false
        // From here on small movements are corrections, whether there is a closer view or not. Only the first rest counts for that:
        // near the edge of a phone, the next ones would leave no room to scroll.
        if !touch.hasRested { (touch.hasRested, touch.scrollFrom) = (true, touch.x) }
        self.touch = touch

        let span = viewport.span
        var closer = span / Numbers.zoomFactor
        // Back on a handle to correct it: as close as it was before, not step by step again
        if !touch.hasLeftPlace, let last = lastHoldSpan[touch.grip] { closer = min(closer, last) }
        closer = max(shortestSpan, closer)
        guard closer <= span * 0.8 else { return [] }

        // The place stays under the finger, even if that shows a piece of nothing beside the video
        let time = time(of: touch.grip)
        let x = min(max(0, viewport.x(of: time, width: width)), width)
        held = viewport.zoomed(toSpan: closer, keeping: time, at: x, width: width)
        touch.offset = touch.x - x
        touch.scrollFrom = touch.x
        self.touch = touch
        return [.tick, .animate(0.2)]
    }

    /// Moves the strip while the finger is at one of its ends. Nil when it did not move.
    private mutating func scrollAtEdge(at now: TimeInterval) -> [Effect]? {
        guard var touch else { return nil }
        let depth = scrollDepth(of: touch)
        guard depth != 0 else {
            if touch.lastScroll != nil { self.touch?.lastScroll = nil }
            return nil
        }
        let elapsed = min(0.05, now - (touch.lastScroll ?? now - 1.0 / 60))
        let distance = depth * Numbers.edgeSpeed * elapsed * secondsPerPoint
        let shift = limited(distance, for: touch.grip)
        guard shift != 0 else { return comeCloser(by: distance / secondsPerPoint, at: now) }

        touch.lastScroll = now
        touch.restSince = now
        self.touch = touch
        if held != nil { held = viewport.shifted(by: shift) } else { resting = viewport.shifted(by: shift) }
        return follow(at: now)
    }

    /// How fast the strip scrolls, from -1 to 1.
    private func scrollDepth(of touch: Touch) -> Double {
        var left = (Numbers.edgeZone - touch.x) / Numbers.edgeZone, right = (touch.x - width + Numbers.edgeZone) / Numbers.edgeZone
        if touch.hasRested {
            // A small movement after a rest is a correction, wherever on the strip that is
            let way = touch.x - touch.scrollFrom
            left = min(left, (-way - Numbers.correction) / Numbers.correctionRamp)
            right = min(right, (way - Numbers.correction) / Numbers.correctionRamp)
        } else {
            if !touch.scrollsLeft { left = 0 }
            if !touch.scrollsRight { right = 0 }
        }
        return min(1, max(0, right)) - min(1, max(0, left))
    }

    /// At the end of the video the strip cannot scroll. A handle that was taken far beside it comes to the finger instead, because
    /// there may be no room left on the screen to pull it all the way.
    private mutating func comeCloser(by points: CGFloat, at now: TimeInterval) -> [Effect]? {
        let handle = TrimLayout.handleWidth
        guard let touch, held == nil, points < 0 ? touch.x < -handle && touch.offset < -handle : touch.x > width + handle && touch.offset > handle
        else { return nil }
        let x = touch.x - touch.offset
        guard points < 0 ? x > 0 : x < width else { return nil }
        self.touch?.offset -= points
        self.touch?.restSince = now
        return follow(at: now)
    }
}
