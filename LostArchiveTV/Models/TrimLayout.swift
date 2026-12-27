//
//  TrimLayout.swift
//  LostArchiveTV
//

import CoreGraphics

/// Where the handles and the playhead are drawn on the strip, in points from its left end.
///
/// The handles stand outside the selection, so that they never lie on each other. One whose time is out of view waits at the edge.
struct TrimLayout: Equatable {
    static let handleWidth: CGFloat = 18
    /// How far a finger may be from a handle, on its outer side
    private static let handleReach: CGFloat = 34
    private static let playheadReach: CGFloat = 14
    private static let smallestGap: CGFloat = 3

    enum Target: Sendable { case start, end, playhead, film }

    /// The cuts: the right edge of the start handle and the left edge of the end handle
    private(set) var start: CGFloat
    private(set) var end: CGFloat
    private(set) var isStartPinned: Bool
    private(set) var isEndPinned: Bool
    /// Nil when it is out of view
    private(set) var playhead: CGFloat?

    init(viewport: TimelineViewport, start: Double, end: Double, playhead: Double, width: CGFloat) {
        let (startX, endX) = (viewport.x(of: start, width: width), viewport.x(of: end, width: width))
        let playheadX = viewport.x(of: playhead, width: width)
        // Half a point, because the ends of the video are not always exactly at the ends of the strip
        let visible = -0.5...max(0, width) + 0.5
        isStartPinned = !visible.contains(startX)
        isEndPinned = !visible.contains(endX)
        self.playhead = visible.contains(playheadX) ? playheadX : nil

        self.start = min(max(0, startX), max(0, width))
        self.end = min(max(0, endX), max(0, width))
        if self.end - self.start < Self.smallestGap {
            let left = min(max(0, (self.start + self.end - Self.smallestGap) / 2), max(0, width - Self.smallestGap))
            self.start = left
            self.end = left + Self.smallestGap
        }
    }

    /// What a finger takes that comes down at `x`. The handles reach outwards and win over the playhead.
    func target(at x: CGFloat) -> Target {
        let inner = min(10, (end - start) / 3)
        if (start - Self.handleReach...start + inner).contains(x) { return .start }
        if (end - inner...end + Self.handleReach).contains(x) { return .end }
        if let playhead, abs(playhead - x) <= Self.playheadReach { return .playhead }
        return .film
    }
}
