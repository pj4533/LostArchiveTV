//
//  TimelineViewportTests.swift
//  LostArchiveTVTests
//

import CoreGraphics
import Testing
@testable import LATV

/// Issue #211: the visible part of the video on the trim screen.
struct TimelineViewportTests {
    private let width: CGFloat = 334

    @Test(arguments: [(0.0, 10_800.0), (3000, 3180), (-2, 3.6), (175, 185)])
    func timesAndPlaces_leadToEachOther(lower: Double, upper: Double) {
        let viewport = TimelineViewport(lower: lower, upper: upper)
        for x in stride(from: -50.0, through: 400, by: 25) {
            #expect(abs(viewport.x(of: viewport.time(at: x, width: width), width: width) - x) < 0.0001)
        }
        #expect(viewport.x(of: lower, width: width) == 0 && abs(viewport.x(of: upper, width: width) - width) < 0.0001)
    }

    @Test
    func zooming_keepsTheTimeAtItsPlace_alsoOnTheWay() {
        let before = TimelineViewport.whole(10_800)
        for span in [5.6, 60, 2160, 10_800] {
            let after = before.zoomed(toSpan: span, keeping: 7000, at: before.x(of: 7000, width: width), width: width)
            #expect(abs(after.span - span) < 0.0001)
            // The animation is a straight line between the two
            for part in stride(from: 0.0, through: 1, by: 0.1) {
                let between = TimelineViewport(lower: before.lower + (after.lower - before.lower) * part,
                                               upper: before.upper + (after.upper - before.upper) * part)
                #expect(abs(between.x(of: 7000, width: width) - before.x(of: 7000, width: width)) < 0.001)
            }
        }
    }

    @Test
    func fitted_staysInTheVideo_andWithinTheZoomLimits() {
        #expect(TimelineViewport(lower: -5, upper: 25).fitted(to: 100, shortest: 5) == TimelineViewport(lower: 0, upper: 30))
        #expect(TimelineViewport(lower: 90, upper: 120).fitted(to: 100, shortest: 5) == TimelineViewport(lower: 70, upper: 100))
        #expect(TimelineViewport(lower: -50, upper: 500).fitted(to: 100, shortest: 5) == .whole(100))
        #expect(TimelineViewport(lower: 50, upper: 51).fitted(to: 100, shortest: 5) == TimelineViewport(lower: 48, upper: 53))
        #expect(TimelineViewport(lower: 1, upper: 2).fitted(to: 3, shortest: 5) == .whole(3))
    }

    @Test
    func revealing_movesNoFurtherThanNeeded() {
        let viewport = TimelineViewport(lower: 40, upper: 60)
        #expect(viewport.revealing(40.1, margin: 2, duration: 100) == viewport)
        #expect(viewport.revealing(30, margin: 2, duration: 100) == TimelineViewport(lower: 28, upper: 48))
        #expect(viewport.revealing(80, margin: 2, duration: 100) == TimelineViewport(lower: 62, upper: 82))
        #expect(viewport.revealing(0, margin: 2, duration: 100) == TimelineViewport(lower: 0, upper: 20))
        #expect(viewport.revealing(100, margin: 2, duration: 100) == TimelineViewport(lower: 80, upper: 100))
    }

    @Test
    func opening_showsTheSelectionAsTheMiddleThird() {
        #expect(TimelineViewport.around(3600...3660, duration: 10_800, shortest: 5) == TimelineViewport(lower: 3540, upper: 3720))
        #expect(TimelineViewport.around(20...80, duration: 120, shortest: 5) == .whole(120))
        #expect(TimelineViewport.around(0...60, duration: 600, shortest: 5) == TimelineViewport(lower: 0, upper: 180))
        #expect(TimelineViewport.around(590...600, duration: 600, shortest: 5) == TimelineViewport(lower: 570, upper: 600))
    }

    @Test
    func closeUp_isAlwaysCloserThanTheWholeVideo() {
        #expect(TimelineViewport.closeUp(of: 3600...3660, or: 0, duration: 10_800, shortest: 5) == TimelineViewport(lower: 3540, upper: 3720))
        // The selection does not fit, so it shows the place where the user was last
        #expect(TimelineViewport.closeUp(of: 0...100, or: 100, duration: 120, shortest: 5) == TimelineViewport(lower: 80, upper: 120))
    }

    @Test
    func impossibleInput_givesFiniteResults() {
        let odd = [Double.nan, .infinity, -.infinity, 0]
        for value in odd {
            let viewports = [TimelineViewport(lower: 0, upper: value), .whole(100).fitted(to: 100, shortest: 5)]
            for viewport in viewports {
                #expect(viewport.x(of: value, width: 0).isFinite && viewport.x(of: 5, width: width).isFinite)
                #expect(viewport.time(at: value, width: 0).isFinite && viewport.secondsPerPoint(width: 0) == 0)
            }
            let same = TimelineViewport(lower: 1, upper: 2)
            #expect(same.zoomed(toSpan: value, keeping: 1, at: 0, width: width) == same)
            let timeline = TrimTimeline(duration: value, selection: 0...0)
            #expect(timeline.viewport == .whole(0) && timeline.layout.start.isFinite && timeline.secondsPerPoint == 0)
        }
    }
}
