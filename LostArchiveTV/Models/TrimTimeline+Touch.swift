//
//  TrimTimeline+Touch.swift
//  LostArchiveTV
//

import CoreGraphics
import Foundation

// MARK: - Fingers
/// One finger moves a handle or the playhead. Two fingers move the view, and nothing else.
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
        var isAtLimit = false

        var restX: CGFloat
        var restSince: TimeInterval
        /// After each zoom the finger has to move before it can zoom again.
        var mayZoom = true
        var hasLeftPlace = false
        var hasZoomed = false

        /// Whether the finger may scroll the strip by being at its edge. A handle that already stands there must not run off when
        /// it is touched, or when it is moved a little after a zoom.
        var scrollsLeft = false
        var scrollsRight = false
        /// Where the finger was when it was touched or zoomed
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
    }

    struct Before: Equatable, Sendable {
        let start, end, playhead: Double
        let resting: TimelineViewport
        let isPlaying: Bool
    }

    struct Pinch: Equatable, Sendable {
        /// The time that stays between the fingers
        var anchor: Double
        var span: Double
        var scale: CGFloat
        var isAtLimit = true
        /// One finger has left. What is between the fingers has no meaning until there are two again.
        var isWaiting = false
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
        if abs(x - touch.restX) > Numbers.restRadius { (touch.restX, touch.restSince, touch.mayZoom) = (x, now, true) }
        if abs(x - touch.firstX) > touch.slop { touch.hasLeftPlace = true }
        // The strip scrolls at an edge once the finger came from elsewhere or clearly goes out there
        if x > Numbers.edgeZone || x < min(0, touch.scrollFrom - Numbers.handleSlop) { touch.scrollsLeft = true }
        if x < width - Numbers.edgeZone || x > max(width, touch.scrollFrom + Numbers.handleSlop) { touch.scrollsRight = true }
        self.touch = touch

        if touch.beganDragging != nil { return follow() }
        return touch.hasLeftPlace ? beginDragging(at: now) : []
    }

    /// Called about sixty times a second while a finger is down.
    mutating func tick(at now: TimeInterval) -> [Effect] {
        guard let touch else { return [] }
        if touch.beganDragging == nil {
            // A pinned handle has no place yet that could be looked at closely
            let isDue = touch.isHandle ? !touch.isPinned && now - touch.restSince >= Numbers.holdDelay
                : now - touch.began >= Numbers.scrubDelay
            return isDue ? beginDragging(at: now) + zoomIfResting(at: now) : []
        }
        return scrollAtEdge(at: now) ?? zoomIfResting(at: now)
    }

    mutating func touchEnded(at now: TimeInterval) -> [Effect] {
        guard let touch else { return [] }
        let before = viewport
        defer { self.touch = nil }

        guard touch.beganDragging != nil else { return now - touch.began >= Numbers.shortestTap ? tapped(touch) : [] }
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

    private mutating func beginDragging(at now: TimeInterval) -> [Effect] {
        guard var touch else { return [] }
        touch.beganDragging = now
        switch touch.target {
        case .start: touch.offset = touch.x - layout.start
        case .end: touch.offset = touch.x - layout.end
        case .playhead: touch.offset = touch.x - (layout.playhead ?? touch.x)
        case .film: touch.offset = 0
        }
        let limits = limits(of: touch.grip)
        touch.isAtLimit = time(of: touch.grip) == limits.lowerBound || time(of: touch.grip) == limits.upperBound
        self.touch = touch
        // A handle and the playhead start from where they are. A pinned handle comes to the edge where it is drawn,
        // and the playhead to a finger on the film.
        if touch.isPinned || touch.target == .film { return [.pause, .tick] + follow() }
        playhead = time(of: touch.grip)
        return [.pause, .tick, .show(playhead, moving: true)]
    }

    /// Brings what is dragged to the finger.
    private mutating func follow() -> [Effect] {
        guard var touch else { return [] }
        var time = timeOnStrip(at: touch.x - touch.offset)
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

    /// The nearest time that can be seen
    private func timeOnStrip(at x: CGFloat) -> Double {
        viewport.time(at: min(max(0, x), width), width: width)
    }

    /// Zooms in around what is dragged when the finger has rested.
    private mutating func zoomIfResting(at now: TimeInterval) -> [Effect] {
        guard var touch, touch.mayZoom, now - touch.restSince >= Numbers.holdDelay else { return [] }
        touch.mayZoom = false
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
        touch.hasZoomed = true
        (touch.scrollFrom, touch.scrollsLeft, touch.scrollsRight) = (touch.x, false, false)
        self.touch = touch
        return [.tick, .animate(0.2)]
    }

    /// Moves the strip while the finger is at one of its ends. Nil when it did not move.
    private mutating func scrollAtEdge(at now: TimeInterval) -> [Effect]? {
        guard var touch else { return nil }
        let left = touch.scrollsLeft ? min(1, max(0, (Numbers.edgeZone - touch.x) / Numbers.edgeZone)) : 0
        let right = touch.scrollsRight ? min(1, max(0, (touch.x - width + Numbers.edgeZone) / Numbers.edgeZone)) : 0
        let depth = right - left
        guard depth != 0 else {
            if touch.lastScroll != nil { self.touch?.lastScroll = nil }
            return nil
        }
        let elapsed = min(0.05, now - (touch.lastScroll ?? now - 1.0 / 60))
        let distance = depth * Numbers.edgeSpeed * elapsed * secondsPerPoint
        // Not further out of the video than it already is
        let shift = distance < 0 ? max(distance, min(0, -viewport.lower)) : min(distance, max(0, duration - viewport.upper))
        guard shift != 0 else { return comeCloser(by: distance / secondsPerPoint, at: now) }

        touch.lastScroll = now
        touch.restSince = now
        self.touch = touch
        if held != nil { held = viewport.shifted(by: shift) } else { resting = viewport.shifted(by: shift) }
        return follow()
    }

    /// At the end of the video the strip cannot scroll. What is dragged comes to a finger that is beside the strip instead, because
    /// there may be no room left on the screen to pull it all the way.
    private mutating func comeCloser(by points: CGFloat, at now: TimeInterval) -> [Effect]? {
        guard let touch, touch.x < -TrimLayout.handleWidth || touch.x > width + TrimLayout.handleWidth else { return nil }
        let x = touch.x - touch.offset
        guard points < 0 ? x > 0 : x < width else { return nil }
        self.touch?.offset -= points
        self.touch?.restSince = now
        return follow()
    }

    // MARK: - Two fingers

    /// Whether a second finger may take over. Not from a drag that is clearly meant: that would undo it.
    func canBeginTwoFingers(at now: TimeInterval) -> Bool {
        guard let touch, let began = touch.beganDragging else { return true }
        return !touch.hasZoomed && now - began <= Numbers.commitDelay
    }

    mutating func twoFingersBegan(centre: CGFloat) -> [Effect] {
        guard pinch == nil else { return [] }
        let effects = touchCancelled()
        pinch = Pinch(anchor: resting.time(at: centre, width: width), span: resting.span, scale: 1)
        return effects
    }

    /// - Parameter scale: since the beginning
    mutating func twoFingersChanged(scale: CGFloat, centre: CGFloat, touches: Int) -> [Effect] {
        guard var pinch, scale > 0, scale.isFinite, centre.isFinite else { return [] }
        guard touches >= 2 else {
            self.pinch?.isWaiting = true
            return []
        }
        if pinch.isWaiting {
            pinch = Pinch(anchor: resting.time(at: centre, width: width), span: resting.span, scale: scale)
        }
        let wanted = pinch.span * pinch.scale / scale
        let span = min(max(shortestSpan, wanted), duration)
        resting = resting.zoomed(toSpan: span, keeping: pinch.anchor, at: centre, width: width).fitted(to: duration, shortest: shortestSpan)

        let isAtLimit = scale != pinch.scale && wanted != span
        let hasArrived = isAtLimit && !pinch.isAtLimit
        pinch.isAtLimit = isAtLimit
        self.pinch = pinch
        return hasArrived ? [.bump] : []
    }

    mutating func twoFingersEnded() { pinch = nil }
}
