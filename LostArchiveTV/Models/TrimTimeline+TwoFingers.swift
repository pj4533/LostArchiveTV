//
//  TrimTimeline+TwoFingers.swift
//  LostArchiveTV
//

import CoreGraphics
import Foundation

// MARK: - Two fingers
/// They move the view, and nothing else.
extension TrimTimeline {
    struct Pinch: Equatable, Sendable {
        /// The time that stays between the fingers
        var anchor: Double
        var span: Double
        var scale: CGFloat
        var isAtLimit = true
        /// One finger has left. What is between the fingers has no meaning until there are two again.
        var isWaiting = false
    }

    /// Another finger came down, or left again. UIKit recognises a pinch only when the fingers move, which can be much later. So what
    /// they are is decided here: until they move or one of them leaves, the first one does nothing any more, however long that takes.
    /// But a drag that is clearly meant goes on, whatever the other finger does.
    mutating func secondFinger(isDown: Bool, at now: TimeInterval) {
        guard var touch else { return }
        if isDown {
            guard !touch.isMeant || !touch.hasRested && now - (touch.beganDragging ?? now) <= Numbers.commitDelay else { return }
            (touch.isShared, touch.wasShared) = (true, true)
        } else {
            touch.isShared = false
            touch.restSince = now
        }
        self.touch = touch
    }

    /// Whether two fingers may take over
    var canBeginTwoFingers: Bool { touch?.beganDragging == nil || touch?.isShared == true }

    mutating func twoFingersBegan(centre: CGFloat) -> [Effect] {
        guard pinch == nil else { return [] }
        let closer = held
        var effects = touchCancelled()
        if let closer {
            // The first finger had zoomed in by resting. The two are on what is visible now, so that stays.
            resting = closer.fitted(to: duration, shortest: shortestSpan)
            effects.removeAll { if case .animate = $0 { true } else { false } }
        }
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
