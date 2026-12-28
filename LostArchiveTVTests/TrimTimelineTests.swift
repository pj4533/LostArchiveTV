//
//  TrimTimelineTests.swift
//  LostArchiveTVTests
//

import CoreGraphics
import Foundation
import Testing
@testable import LATV

/// Issue #211: what fingers do on the strip of the trim screen. The strip is 334 points wide, as on an iPhone 18 Pro.
struct TrimTimelineTests {
    private typealias Effect = TrimTimeline.Effect
    private static let hours = 10_800.0

    /// Three hours, with a minute selected after one hour
    private func long(whole: Bool = false) -> TrimTimeline {
        var timeline = TrimTimeline(duration: Self.hours, selection: 3600...3660)
        if whole { _ = timeline.toggleZoom() }
        return timeline
    }

    /// A finger that goes from place to place, with the clock running as in the app
    private struct Finger {
        var now = 100.0
        var x: CGFloat
        var effects: [TrimTimeline.Effect] = []

        init(on x: CGFloat, _ timeline: inout TrimTimeline, isPlaying: Bool = false) {
            self.x = x
            timeline.touchBegan(x: x, at: now, isPlaying: isPlaying)
        }

        mutating func move(to target: CGFloat, for seconds: Double = 0.2, _ timeline: inout TrimTimeline) {
            let steps = max(1, Int((seconds * 60).rounded())), from = x
            for step in 1...steps {
                now += seconds / Double(steps)
                x = from + (target - from) * CGFloat(step) / CGFloat(steps)
                effects += timeline.touchMoved(x: x, at: now)
                effects += timeline.tick(at: now)
            }
        }

        mutating func rest(_ seconds: Double, _ timeline: inout TrimTimeline) {
            for _ in 0..<Int((seconds * 60).rounded()) {
                now += 1.0 / 60
                effects += timeline.tick(at: now)
            }
        }

        mutating func lift(_ timeline: inout TrimTimeline) { effects += timeline.touchEnded(at: now) }
    }

    /// The middle of the end handle as drawn
    private func endHandle(_ timeline: TrimTimeline) -> CGFloat { timeline.layout.end + 9 }
    private func startHandle(_ timeline: TrimTimeline) -> CGFloat { timeline.layout.start - 9 }

    // MARK: - Where things are

    @Test
    func handles_neverLieOnEachOther() {
        for (start, end, lower, upper) in [(3600.0, 3601.0, 0.0, 10_800.0), (0, 1, 0, 10_800), (10_799, 10_800, 0, 10_800),
                                           (3600, 3660, 5000, 5100), (3600, 3660, 100, 200)] {
            let layout = TrimLayout(viewport: TimelineViewport(lower: lower, upper: upper), start: start, end: end, playhead: start, width: 334)
            #expect(layout.end - layout.start >= 3 && layout.start >= 0 && layout.end <= 334)
        }
    }

    @Test
    func handlesOutOfView_waitAtTheEdge() {
        func layout(_ lower: Double, _ upper: Double) -> TrimLayout {
            TrimLayout(viewport: TimelineViewport(lower: lower, upper: upper), start: 100, end: 200, playhead: 100, width: 334)
        }
        #expect(layout(110, 190).isStartPinned && layout(110, 190).isEndPinned && layout(110, 190).start == 0 && layout(110, 190).end == 334)
        #expect(layout(300, 400).start == 0 && layout(300, 400).end == 3 && layout(300, 400).playhead == nil)
        #expect(layout(0, 50).start == 331 && layout(0, 50).end == 334)
        #expect(!layout(100, 200).isStartPinned && !layout(100, 200).isEndPinned)
    }

    @Test
    func finger_takesWhatIsUnderIt() {
        let apart = TrimLayout(viewport: .whole(334), start: 100, end: 200, playhead: 150, width: 334)
        for (x, target) in [(65.0, TrimLayout.Target.film), (67, .start), (100, .start), (109, .start), (120, .film), (140, .playhead),
                            (164, .playhead), (180, .film), (191, .end), (233, .end), (240, .film)] {
            #expect(apart.target(at: x) == target, "at \(x)")
        }
        // The playhead stands on the cut after a handle was moved
        #expect(TrimLayout(viewport: .whole(334), start: 100, end: 200, playhead: 100, width: 334).target(at: 101) == .start)
        // A sliver of a selection: both handles can be reached
        let together = long(whole: true)
        #expect(together.layout.target(at: startHandle(together)) == .start && together.layout.target(at: endHandle(together)) == .end)
    }

    // MARK: - One finger on a handle

    @Test
    func touchingAHandle_changesNothing_andDraggingStartsWithoutAJump() {
        var timeline = long()
        let before = timeline
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 9, &timeline)
        finger.lift(&timeline)
        #expect(timeline == before && finger.effects.isEmpty)

        finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 11, for: 0.02, &timeline)
        #expect(timeline.end == 3660 && timeline.dragged == .end && finger.effects.first == .pause)
        finger.move(to: finger.x + 20, &timeline)
        #expect(abs(timeline.end - 3660 - 31 * timeline.secondsPerPoint) < 0.1 && timeline.playhead == timeline.end && timeline.start == 3600)
    }

    /// The first ten points were lost, and more of a quick drag. In the whole view of three hours that was over five minutes.
    @Test(arguments: [0.05, 0.1, 0.8])
    func handle_staysUnderTheFinger(seconds: Double) {
        var timeline = long()
        let x = timeline.layout.end
        var finger = Finger(on: x + 9, &timeline)
        finger.move(to: x + 9 + 60, for: seconds, &timeline)
        if seconds > 0.5 { #expect(abs(timeline.layout.end - x - 60) < 0.3) }
        finger.lift(&timeline)
        #expect(abs(timeline.layout.end - x - 60) < 0.3)

        // It comes to the finger, but not in one jump
        timeline = long()
        finger = Finger(on: x + 9, &timeline)
        finger.move(to: x + 9 + 15, for: 0.02, &timeline)
        var places = [timeline.layout.end]
        for _ in 0..<8 {
            finger.rest(1.0 / 60, &timeline)
            places.append(timeline.layout.end)
        }
        #expect(abs(places[0] - x) < 0.3 && abs((places.last ?? 0) - x - 15) < 0.3)
        #expect(zip(places, places.dropFirst()).allSatisfy { $1 - $0 > -0.3 && $1 - $0 < 4 })
    }

    @Test
    func handle_stopsAtTheOtherOne_andAtTheEnds() {
        var timeline = TrimTimeline(duration: 100, selection: 40...60)
        _ = timeline.toggleZoom()
        var finger = Finger(on: startHandle(timeline), &timeline)
        finger.move(to: 330, &timeline)
        #expect(timeline.start == 59 && timeline.end == 60)
        finger.move(to: 325, &timeline)
        #expect(finger.effects.filter { $0 == .bump }.count == 1)
        finger.move(to: -30, &timeline)
        finger.lift(&timeline)
        #expect(timeline.start == 0 && finger.effects.filter { $0 == .bump }.count == 2)

        finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: 354, &timeline)
        #expect(timeline.end == 100)
    }

    @Test
    func videoUnderASecond_canOnlyBeTakenAsAWhole() {
        var timeline = TrimTimeline(duration: 0.7, selection: 0...0.7)
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: 50, &timeline)
        finger.rest(0.6, &timeline)
        finger.lift(&timeline)
        #expect(timeline.start == 0 && timeline.end == 0.7 && !timeline.canZoom && !timeline.hasChanges)
    }

    @Test
    func chosenTimes_areRound_butTheEndOfTheVideoCanBeReached() {
        var timeline = TrimTimeline(duration: Self.hours + 0.28, selection: 3600.123...3660.123)
        _ = timeline.toggleZoom()
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: 200, &timeline)
        #expect(timeline.end == timeline.end.rounded() && timeline.step == 1)
        finger.move(to: 353, &timeline)
        #expect(timeline.end == Self.hours + 0.28 && timeline.start == 3600.123)
    }

    // MARK: - Holding

    @Test
    func restingOnAHandle_zoomsInAroundIt() {
        var timeline = long()
        let (x, end) = (timeline.layout.end, timeline.end)
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.45, &timeline)
        #expect(timeline.viewport.span == 180 && finger.effects.isEmpty)
        finger.rest(0.1, &timeline)
        #expect(abs(timeline.viewport.span - 36) < 0.001 && timeline.end == end && abs(timeline.layout.end - x) < 0.001)
        #expect(finger.effects.contains(.animate(0.2)) && finger.effects.contains(.tick))
        // Not again without a movement
        finger.rest(3, &timeline)
        #expect(abs(timeline.viewport.span - 36) < 0.001)
        finger.move(to: finger.x + 5, &timeline)
        finger.rest(0.6, &timeline)
        #expect(abs(timeline.viewport.span - 7.2) < 0.001)
        finger.move(to: finger.x + 5, &timeline)
        finger.rest(0.6, &timeline)
        #expect(abs(timeline.viewport.span - timeline.shortestSpan) < 0.001)
    }

    @Test
    func threeHours_canBeChosenToTheFrame() {
        var timeline = long(whole: true)
        var finger = Finger(on: endHandle(timeline), &timeline)
        for step in 0..<5 {
            finger.rest(0.6, &timeline)
            finger.move(to: finger.x + (step % 2 == 0 ? 5 : -5), &timeline)
        }
        #expect(abs(timeline.viewport.span - timeline.shortestSpan) < 0.001 && timeline.secondsPerPoint < 0.02 && timeline.step == 0.01)
    }

    @Test
    func slowDrag_doesNotZoom_butATremblingFingerDoes() {
        var timeline = long()
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 30, for: 3, &timeline)
        #expect(timeline.held == nil)
        for _ in 0..<10 {
            finger.move(to: finger.x + 2, for: 0.05, &timeline)
            finger.move(to: finger.x - 2, for: 0.05, &timeline)
        }
        #expect(timeline.held != nil)
    }

    @Test
    func holdingNearTheStart_keepsTheHandleUnderTheFinger() {
        var timeline = TrimTimeline(duration: 600, selection: 10...70)
        let x = timeline.layout.start
        var finger = Finger(on: startHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        finger.move(to: finger.x + 5, &timeline)
        finger.move(to: finger.x - 5, &timeline)
        #expect(timeline.viewport.span < 40 && abs(timeline.layout.start - x) < 1)
        // Beside the film there is nothing to choose
        timeline = TrimTimeline(duration: 600, selection: 2...62)
        finger = Finger(on: startHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        finger.move(to: -30, &timeline)
        #expect(timeline.start == 0)
    }

    @Test
    func lettingGo_returnsToTheViewFromBefore() {
        var timeline = long(whole: true)
        let before = timeline.viewport
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        finger.lift(&timeline)
        #expect(timeline.viewport == before && timeline.held == nil && timeline.end == 3660 && finger.effects.last == .animate(0.3))

        // A handle that has left this view is shown with a little room, at the same zoom
        timeline = long()
        finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        finger.move(to: 334, &timeline)
        finger.rest(15, &timeline)
        finger.lift(&timeline)
        #expect(timeline.end > 3720 && abs(timeline.viewport.span - 180) < 0.001 && abs(timeline.layout.end - (334 - 24)) < 0.001)
    }

    @Test
    func holdingAHandleAgain_returnsToItsLastZoom() {
        var timeline = long(whole: true)
        var finger = Finger(on: endHandle(timeline), &timeline)
        for _ in 0..<3 {
            finger.rest(0.6, &timeline)
            finger.move(to: finger.x + 5, &timeline)
        }
        let span = timeline.viewport.span
        finger.lift(&timeline)
        #expect(timeline.isWhole && span < 100)

        finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        #expect(abs(timeline.viewport.span - span) < 0.001)
        finger.lift(&timeline)

        // Whoever drags first wants to go further away
        finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 50, &timeline)
        finger.rest(0.6, &timeline)
        #expect(abs(timeline.viewport.span - Self.hours / 5) < 0.001)
    }

    // MARK: - The edge of the strip

    @Test
    func fingerAtTheEdge_makesTheStripScroll() {
        var timeline = long()
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: 334, &timeline)
        let (end, lower) = (timeline.end, timeline.viewport.lower)
        finger.rest(1, &timeline)
        // 240 points in a second
        #expect(abs(timeline.viewport.lower - lower - 240 * 180 / 334) < 5 && abs(timeline.end - end - 240 * 180 / 334) < 5)
        #expect(timeline.held == nil, "it does not zoom while it scrolls")

        finger.move(to: 318, &timeline)
        let slower = timeline.viewport.lower
        finger.rest(1, &timeline)
        #expect(abs(timeline.viewport.lower - slower - 120 * 180 / 334) < 5)
        finger.rest(200, &timeline)
        #expect(abs(timeline.resting.upper - Self.hours) < 0.001)
    }

    /// A finger that took the handle at its outer side has no room left on the screen when the handle still has some way to go.
    @Test
    func handleComesToTheFinger_besideTheStrip() {
        var timeline = TrimTimeline(duration: 600, selection: 300...360)
        _ = timeline.toggleZoom()
        let before = timeline
        var finger = Finger(on: timeline.layout.start - 33, &timeline)
        finger.move(to: -17, &timeline)
        finger.rest(0.4, &timeline)
        #expect(timeline.start > 20, "still on the strip, where it can be looked at closely")
        finger.move(to: -24, &timeline)
        finger.rest(0.4, &timeline)
        #expect(timeline.start == 0 && timeline.isWhole)

        // One that was taken where it is drawn stays under the finger
        timeline = before
        finger = Finger(on: startHandle(timeline), &timeline)
        finger.move(to: 0, &timeline)
        finger.move(to: -19 + 10, &timeline)
        finger.move(to: -5, &timeline)
        finger.rest(0.4, &timeline)
        #expect(abs(timeline.layout.start - 4) < 1)
    }

    @Test
    func handleThatStandsAtTheEdge_doesNotRunOff() {
        var timeline = TrimTimeline(duration: 600, selection: 200...260)
        _ = timeline.twoFingersBegan(centre: 0)
        _ = timeline.twoFingersChanged(scale: 1, centre: 334 - timeline.layout.end - 1, touches: 2)
        timeline.twoFingersEnded()
        #expect(timeline.layout.end > 320)
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(2, &timeline)
        #expect(timeline.end == 260 && timeline.held != nil)
        // Clearly towards the edge
        finger.move(to: finger.x + 14, &timeline)
        finger.rest(1, &timeline)
        #expect(timeline.end > 261)
    }

    /// Seen in the simulator: near an end of the strip, 14 to 20 points outwards after a zoom became minutes while the finger rested.
    @Test(arguments: [6.0, 14, 20], [true, false])
    func finerMovementNearTheEdge_staysFine(points: CGFloat, isEnd: Bool) {
        let (inWhole, inPart) = (Self.hours / 5 / 334, 36.0 / 334)
        // In the whole view, and in the middle of the video with the handle 10 points from the edge
        for (whole, pointLength) in [(true, inWhole), (false, inPart)] {
            var timeline = TrimTimeline(duration: Self.hours, selection: whole ? 330...10_470 : 5000...5060)
            if whole {
                timeline.resting = .whole(Self.hours)
            } else {
                timeline.resting = isEnd ? TimelineViewport(lower: 4885, upper: 5065) : TimelineViewport(lower: 4995, upper: 5175)
            }
            let before = isEnd ? timeline.end : timeline.start, side: CGFloat = isEnd ? 1 : -1
            var finger = Finger(on: isEnd ? endHandle(timeline) : startHandle(timeline), &timeline)
            finger.rest(0.8, &timeline)
            finger.move(to: finger.x + side * points, &timeline)
            finger.rest(0.45, &timeline)
            let place = { isEnd ? timeline.end : timeline.start }
            #expect(abs(place() - before - side * points * pointLength) < 1, "not further, and not less because the strip ends")
            // It rests there and can be looked at even more closely
            finger.rest(2, &timeline)
            #expect(abs(place() - before - side * points * pointLength) < 1 && timeline.viewport.span < (whole ? Self.hours : 180) / 20)
            // The way back begins at once
            finger.move(to: finger.x - side * 10, &timeline)
            #expect(side * (place() - before) < points * pointLength)
        }
    }

    /// In a view that cannot get closer, resting changes nothing, but the movement after it is a correction all the same.
    @Test(arguments: [1.0, 1.2], [true, false])
    func finerMovementNearTheEdge_staysFine_inTheClosestView(zoom: Double, isEnd: Bool) {
        var timeline = TrimTimeline(duration: 600, selection: isEnd ? 100...200 : 200...300)
        let span = timeline.shortestSpan * zoom, atEdge = 14 * span / 334
        timeline.resting = isEnd ? TimelineViewport(lower: 200 + atEdge - span, upper: 200 + atEdge)
            : TimelineViewport(lower: 200 - atEdge, upper: 200 - atEdge + span)
        let side: CGFloat = isEnd ? 1 : -1
        var finger = Finger(on: isEnd ? endHandle(timeline) : startHandle(timeline), &timeline)
        finger.rest(0.8, &timeline)
        #expect(timeline.held == nil)
        finger.move(to: finger.x + side * 11, &timeline)
        finger.rest(2, &timeline)
        let place = isEnd ? timeline.end : timeline.start
        #expect(abs(side * (place - 200) - 11 * span / 334) < 0.02)
        // Further out it still scrolls
        finger.move(to: finger.x + side * 25, &timeline)
        finger.rest(1, &timeline)
        #expect(side * ((isEnd ? timeline.end : timeline.start) - 200) > 2)
    }

    @Test
    func farBesideTheStrip_itScrollsAfterAZoomToo() {
        var timeline = TrimTimeline(duration: Self.hours, selection: 330...10_470)
        timeline.resting = .whole(Self.hours)
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        finger.move(to: finger.x + 34, &timeline)
        finger.rest(1, &timeline)
        #expect(timeline.end == Self.hours)
    }

    /// The strip went on without the handle, up to the end of the video.
    @Test
    func handleAtTheOtherOne_staysInView_whileTheFingerIsAtTheEdge() {
        var timeline = long()
        var finger = Finger(on: startHandle(timeline), &timeline)
        finger.move(to: 330, &timeline)
        finger.rest(0.4, &timeline)
        let count = finger.effects.count
        finger.rest(4, &timeline)
        #expect(timeline.start == 3659 && timeline.viewport.contains(3659) && timeline.viewport.contains(3660))
        #expect(finger.effects.count < count + 5, "nothing more to show")
        // The same after a zoom
        #expect(timeline.held != nil)
        finger.move(to: 367, &timeline)
        finger.rest(3, &timeline)
        #expect(timeline.start == 3659 && timeline.viewport.contains(3659))
    }

    /// The end of a video is hardly ever a whole 600th of a second, and the first selection comes in 600ths.
    @Test
    func endHandleAtItsLimit_isNoChange() {
        var timeline = TrimTimeline(duration: 180.1634, selection: 120...180.1633)
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 20, &timeline)
        finger.lift(&timeline)
        #expect(!timeline.hasChanges && timeline.end == 180.1634)
    }

    // MARK: - The film

    @Test
    func fingerOnTheFilm_movesThePlayhead() {
        var timeline = long()
        var finger = Finger(on: 280, &timeline)
        finger.move(to: 283, for: 0.1, &timeline)
        finger.rest(0.1, &timeline)
        #expect(timeline.playhead == 3600 && finger.effects.isEmpty)
        finger.move(to: 290, &timeline)
        #expect(abs(timeline.playhead - timeline.viewport.time(at: 290, width: 334)) < 0.001 && timeline.dragged == .playhead)
        finger.lift(&timeline)

        // The playhead itself is taken where it is
        let playhead = timeline.playhead
        finger = Finger(on: 285, &timeline)
        finger.rest(0.35, &timeline)
        #expect(timeline.playhead == playhead && timeline.dragged == .playhead)
        finger.lift(&timeline)

        // A tap
        finger = Finger(on: 30, &timeline)
        finger.rest(0.1, &timeline)
        finger.lift(&timeline)
        #expect(abs(timeline.playhead - timeline.viewport.time(at: 30, width: 334)) < 0.001 && finger.effects.first == .pause)
        #expect(timeline.start == 3600 && timeline.end == 3660)

        // What UIKit makes of the second finger of a pinch that began beside the strip
        let before = timeline
        finger = Finger(on: 200, &timeline)
        finger.lift(&timeline)
        #expect(timeline == before && finger.effects.isEmpty)
    }

    @Test
    func pinnedHandle_canBeVisited_andBrought() {
        var timeline = long()
        _ = timeline.twoFingersBegan(centre: 120)
        _ = timeline.twoFingersChanged(scale: 8, centre: 120, touches: 2)
        timeline.twoFingersEnded()
        #expect(timeline.layout.isEndPinned && !timeline.layout.isStartPinned)
        let zoomed = timeline

        // A tap goes there
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(2, &timeline)
        #expect(timeline.end == 3660 && timeline.held == nil)
        finger.lift(&timeline)
        #expect(!timeline.layout.isEndPinned && timeline.end == 3660 && abs(timeline.viewport.span - zoomed.viewport.span) < 0.001)

        // A drag brings it
        timeline = zoomed
        finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x - 11, for: 0.02, &timeline)
        #expect(abs(timeline.end - timeline.viewport.upper) < 0.06)
        finger.move(to: finger.x - 60, &timeline)
        #expect(abs(timeline.layout.end - (334 - 71)) < 1)
    }

    // MARK: - Two fingers

    @Test
    func secondFinger_takesTheTouchBack() {
        for x in [CGFloat(100), 120, 230, 300] {
            var timeline = long()
            let before = timeline
            var finger = Finger(on: x, &timeline, isPlaying: true)
            finger.rest(0.1, &timeline)
            timeline.secondFinger(isDown: true, at: finger.now)
            #expect(timeline.canBeginTwoFingers)
            #expect(timeline.twoFingersBegan(centre: 200).isEmpty, "the video plays on")
            #expect([timeline.start, timeline.end, timeline.playhead] == [before.start, before.end, before.playhead])

            // It has already moved something
            timeline = before
            finger = Finger(on: x, &timeline, isPlaying: true)
            finger.move(to: x + 25, &timeline)
            #expect(timeline != before && !timeline.canBeginTwoFingers)
            timeline.secondFinger(isDown: true, at: finger.now)
            #expect(timeline.canBeginTwoFingers)
            let effects = timeline.twoFingersBegan(centre: 200)
            #expect(effects.first == .show(before.playhead, moving: false) && effects.last == .resume)
            #expect([timeline.start, timeline.end, timeline.playhead] == [before.start, before.end, before.playhead])
            #expect(timeline.viewport == before.viewport)
            // The touch is over, whatever UIKit still says about it
            #expect(timeline.touchMoved(x: 5, at: finger.now).isEmpty && timeline.touchEnded(at: finger.now).isEmpty)
        }
    }

    @Test
    func secondFinger_doesNotDisturbARealDrag() {
        var timeline = long()
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 60, for: 0.8, &timeline)
        timeline.secondFinger(isDown: true, at: finger.now)
        #expect(!timeline.canBeginTwoFingers)
        let end = timeline.end
        finger.move(to: finger.x + 10, &timeline)
        #expect(timeline.end > end)

        // Corrected after a zoom, if only by a little
        timeline = long()
        finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.55, &timeline)
        finger.move(to: finger.x + 6, &timeline)
        timeline.secondFinger(isDown: true, at: finger.now)
        #expect(timeline.held != nil && !timeline.canBeginTwoFingers)
    }

    /// UIKit recognises a pinch only when the fingers move. Until then the first one zoomed in and moved what it was on.
    @Test(arguments: [100.0, 120, 230, 300], [0.05, 0.4, 0.9])
    func fingersThatRestBeforeTheyPinch_changeNothing(x: CGFloat, alone: Double) {
        var timeline = long()
        let before = timeline
        var finger = Finger(on: x, &timeline)
        finger.rest(alone, &timeline)
        let seen = timeline.viewport
        timeline.secondFinger(isDown: true, at: finger.now)
        finger.rest(2, &timeline)
        finger.move(to: x + 8, &timeline)
        #expect(timeline.viewport == seen && timeline.canBeginTwoFingers)
        _ = timeline.twoFingersBegan(centre: 200)
        #expect([timeline.start, timeline.end, timeline.playhead] == [before.start, before.end, before.playhead])
        #expect(abs(timeline.viewport.lower - seen.lower) < 0.001 && abs(timeline.viewport.upper - seen.upper) < 0.001, "the fingers are on what they see")
    }

    @Test
    func secondFingerThatOnlyTouches_leavesTheFirstAlone() {
        var timeline = long()
        let before = timeline
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        timeline.secondFinger(isDown: true, at: finger.now)
        finger.rest(0.3, &timeline)
        timeline.secondFinger(isDown: false, at: finger.now)
        finger.move(to: finger.x + 8, &timeline)
        #expect(timeline.end > 3660 && timeline.held != nil)
        finger.lift(&timeline)
        #expect(timeline.end > 3660)

        // Even the smallest correction stays, whether the other finger came before or after it
        for isBefore in [true, false] {
            timeline = before
            finger = Finger(on: endHandle(timeline), &timeline)
            finger.rest(0.6, &timeline)
            if !isBefore { finger.move(to: finger.x + 3, &timeline) }
            timeline.secondFinger(isDown: true, at: finger.now)
            finger.rest(0.3, &timeline)
            timeline.secondFinger(isDown: false, at: finger.now)
            if isBefore { finger.move(to: finger.x + 3, &timeline) }
            let end = timeline.end
            #expect(end > 3660)
            finger.lift(&timeline)
            #expect(timeline.end == end && timeline.touch == nil)
        }
        // Save, tapped by the other finger, ends the touch too
        timeline = before
        finger = Finger(on: endHandle(timeline), &timeline)
        finger.rest(0.6, &timeline)
        finger.move(to: finger.x + 3, &timeline)
        timeline.secondFinger(isDown: true, at: finger.now)
        let end = timeline.end
        _ = timeline.letGo(at: finger.now)
        #expect(end > 3660 && timeline.end == end)

        // A tap with two fingers is none
        timeline = before
        finger = Finger(on: 280, &timeline)
        timeline.secondFinger(isDown: true, at: finger.now)
        finger.rest(0.1, &timeline)
        timeline.secondFinger(isDown: false, at: finger.now)
        finger.lift(&timeline)
        #expect(timeline == before)
    }

    @Test
    func pinching_neverChangesTheSelection() {
        var random = SeededRandom(seed: 211)
        var timeline = TrimTimeline(duration: Self.hours, selection: 3600.123456789...3660.987654321)
        _ = timeline.moveToPlayhead(.playhead)
        let before = (timeline.start, timeline.end, timeline.playhead)
        for _ in 0..<1000 {
            _ = timeline.twoFingersBegan(centre: .random(in: 0...334, using: &random))
            for _ in 0..<5 {
                _ = timeline.twoFingersChanged(scale: exp(.random(in: -4...4, using: &random)), centre: .random(in: -20...350, using: &random),
                                               touches: .random(in: 1...2, using: &random))
                #expect(timeline.viewport.lower >= 0 && timeline.viewport.upper <= Self.hours + 0.001)
                #expect(timeline.viewport.span >= timeline.shortestSpan - 0.001)
            }
            timeline.twoFingersEnded()
        }
        #expect(before == (timeline.start, timeline.end, timeline.playhead) && !timeline.hasChanges)
    }

    @Test
    func pinch_keepsTheTimeBetweenTheFingers() {
        var timeline = long()
        let anchor = timeline.viewport.time(at: 150, width: 334)
        _ = timeline.twoFingersBegan(centre: 150)
        _ = timeline.twoFingersChanged(scale: 3, centre: 170, touches: 2)
        #expect(abs(timeline.viewport.span - 60) < 0.001 && abs(timeline.viewport.x(of: anchor, width: 334) - 170) < 0.001)
        // One finger left: its place is not the middle of two
        let before = timeline.viewport
        _ = timeline.twoFingersChanged(scale: 3, centre: 300, touches: 1)
        #expect(timeline.viewport == before)
        _ = timeline.twoFingersChanged(scale: 3, centre: 200, touches: 2)
        #expect(timeline.viewport == before, "a new second finger begins from here")
        timeline.touchBegan(x: 100, at: 0)
        #expect(timeline.touch == nil)
        // Both together
        _ = timeline.twoFingersChanged(scale: 3, centre: 100, touches: 2)
        #expect(abs(timeline.viewport.span - 60) < 0.001 && abs(timeline.viewport.lower - before.lower - 100 * 60 / 334) < 0.001)
    }

    @Test
    func pinch_endsAtTheWholeVideo_andAtTheFinestZoom() {
        var timeline = long()
        _ = timeline.twoFingersBegan(centre: 150)
        var effects: [Effect] = []
        for scale in [0.5, 0.1, 0.01, 0.005] { effects += timeline.twoFingersChanged(scale: scale, centre: 150, touches: 2) }
        #expect(timeline.isWhole && effects == [.bump])
        for scale in [1.0, 20, 100, 200] { effects += timeline.twoFingersChanged(scale: scale, centre: 150, touches: 2) }
        #expect(abs(timeline.viewport.span - timeline.shortestSpan) < 0.001 && effects == [.bump, .bump])
    }

    // MARK: - The rest

    @Test
    func zoomButton_goesBetweenTheWholeAndTheSelection() {
        var timeline = long()
        #expect(timeline.toggleZoom() == [.animate(0.3)] && timeline.isWhole)
        _ = timeline.toggleZoom()
        #expect(timeline.viewport == long().viewport)
        #expect(!TrimTimeline(duration: 3, selection: 0...3).canZoom)
    }

    @Test
    func playing_beginsWhereItHelps() {
        var timeline = long()
        #expect(timeline.beginPlaying() == 3600)
        _ = timeline.played(to: 3630)
        #expect(timeline.beginPlaying() == 3630)
        _ = timeline.move(.end, by: 1)
        #expect(timeline.beginPlaying() == 3658 && timeline.beginPlaying() == 3658)
        _ = timeline.move(.playhead, by: 500)
        #expect(timeline.beginPlaying() == 3600)
    }

    @Test
    func strip_followsTheVideo_exceptWhenTheUserLooksElsewhere() {
        var timeline = long()
        _ = timeline.twoFingersBegan(centre: 111)
        _ = timeline.twoFingersChanged(scale: 9, centre: 111, touches: 2)
        #expect(timeline.played(to: timeline.viewport.upper + 0.01).isEmpty, "not while fingers are down")
        _ = timeline.played(to: 3600)
        timeline.twoFingersEnded()
        let span = timeline.viewport.span
        #expect(timeline.played(to: timeline.viewport.upper + 0.01) == [.animate(0.3)])
        #expect(abs((timeline.layout.playhead ?? 0) - 33.4) < 0.1 && abs(timeline.viewport.span - span) < 0.001)

        _ = timeline.twoFingersBegan(centre: 0)
        _ = timeline.twoFingersChanged(scale: 1, centre: -300, touches: 2)
        timeline.twoFingersEnded()
        let elsewhere = timeline.viewport
        #expect(timeline.layout.playhead == nil && timeline.played(to: timeline.playhead + 0.03).isEmpty && timeline.viewport == elsewhere)
    }

    @Test
    func voiceOver_movesEverythingInSteps() {
        var timeline = long()
        #expect(timeline.move(.start, by: -10) == [.pause, .show(3590, moving: false)])
        _ = timeline.move(.start, by: 500)
        #expect(timeline.start == 3659)
        let effects = timeline.move(.playhead, by: 600)
        #expect(timeline.playhead == 4259 && timeline.viewport.contains(4259) && effects.contains(.animate(0.3)))
        _ = timeline.moveToPlayhead(.end)
        #expect(timeline.end == 4259 && timeline.start == 3659)
    }

    /// In both orders. The place was lost when it was on the other side of the other handle.
    @Test
    func voiceOver_bringsAHandleToThePlayhead_whereverThatIs() {
        for (place, start, end) in [(7200.0, 7200.0, 7260.0), (10_790, 10_790, 10_800), (1000, 1000, 3660), (3630, 3630, 3660)] {
            var timeline = long()
            _ = timeline.move(.playhead, by: place - 3600)
            _ = timeline.moveToPlayhead(.start)
            #expect(timeline.start == start && timeline.end == end && timeline.playhead == place)
        }
        for (place, start, end) in [(1000.0, 940.0, 1000.0), (30, 0, 30), (7200, 3600, 7200)] {
            var timeline = long()
            _ = timeline.move(.playhead, by: place - 3600)
            _ = timeline.moveToPlayhead(.end)
            #expect(timeline.start == start && timeline.end == end && timeline.playhead == place)
        }
    }

    @Test
    func turningThePhone_keepsTheVisiblePart() {
        var timeline = long()
        let before = timeline.viewport
        #expect(timeline.setWidth(600, at: 0).isEmpty)
        #expect(timeline.viewport == before && timeline.shortestSpan == 10)
        _ = timeline.setWidth(-36, at: 0)
        #expect(timeline.width == 600)
    }

    /// The finger stays where it is on the glass, and that is another place of the film now.
    @Test
    func turningThePhone_endsTheTouch() {
        var timeline = long()
        var finger = Finger(on: endHandle(timeline), &timeline)
        finger.move(to: finger.x + 20, &timeline)
        finger.rest(0.2, &timeline)
        let end = timeline.end
        #expect(end > 3660)
        let effects = timeline.setWidth(700, at: finger.now)
        #expect(timeline.end == end && effects.contains(.show(end, moving: false)))
        finger.move(to: finger.x + 2, &timeline)
        finger.lift(&timeline)
        #expect(timeline.end == end && timeline.touch == nil && timeline.held == nil)

        // Two fingers do not go on either
        _ = timeline.twoFingersBegan(centre: 100)
        _ = timeline.setWidth(334, at: finger.now)
        let visible = timeline.viewport
        _ = timeline.twoFingersChanged(scale: 2, centre: 300, touches: 2)
        #expect(timeline.viewport == visible)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
