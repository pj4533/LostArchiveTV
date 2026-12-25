//
//  QueuePagerView.swift
//  LostArchiveTV
//

import Mixpanel
import OSLog
import SwiftUI

/// Shows the videos of a queue as full-height pages, one swipe per video, like TikTok.
///
/// The page follows the finger. Letting go moves the queue at once, so the new video starts and the old one goes
/// silent while the pages are still settling. Every page has a fixed place on an endless strip, and only the strip
/// moves. A new swipe can therefore start in the middle of the animation, from wherever the strip is.
struct QueuePagerView<Page: View>: View {
    @ObservedObject var queue: PlaybackQueue
    /// Called just before a swipe moves the queue.
    var willMove: () -> Void = {}
    @ViewBuilder let page: (_ slot: QueueSlot, _ isCurrent: Bool) -> Page

    /// The place at the top of the screen, or the one it is moving to.
    @State private var position: CGFloat = 0
    /// Where the strip really is, also in the middle of an animation.
    @State private var shown = ShownPosition()
    @State private var drag: PagerDrag?
    @State private var settling = 0
    @GestureState private var isTouching = false

    var body: some View {
        GeometryReader { geometry in
            // From one page to the next: the whole screen, so that nothing of a neighbour shows behind the tab bar
            let stride = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
            ZStack {
                ForEach(queue.deck.pages) { item in
                    // No page is current until the feed has started
                    let isCurrent = item.slot === queue.current
                    page(item.slot, isCurrent)
                        .accessibilityElement(children: isCurrent ? .contain : .ignore)
                        .accessibilityHidden(!isCurrent)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .offset(y: CGFloat(item.place) * stride)
                        .allowsHitTesting(isCurrent)
                        .transition(.identity)
                }
            }
            // Only the strip moves. A page that changes its place does so off screen.
            .transaction { $0.animation = nil }
            .modifier(StripOffset(position: position, stride: stride, shown: shown))
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(stride: stride))
            .accessibilityScrollAction { edge in
                if edge == .bottom { move(.forward, speed: 0) } else if edge == .top { move(.backward, speed: 0) }
            }
            .onChange(of: isTouching) { _, isTouching in
                // The system can take the touch away, and then the gesture never ends
                if !isTouching { DispatchQueue.main.async { cancelDrag() } }
            }
        }
        .onAppear { jump(to: queue.deck.place) }
        .onChange(of: queue.deck.place) { _, place in
            if drag == nil, position != CGFloat(place) { settle(speed: 0) }
        }
    }

    // MARK: - Finger

    private func dragGesture(stride: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { value in
                if drag == nil { drag = begin(value) }
                guard case .moving(let start, let origin) = drag else { return }
                jump(to: limited(start - (value.translation.height - origin) / stride, from: start))
            }
            .onEnded { value in
                let drag = drag ?? begin(value)
                self.drag = nil
                guard case .moving(_, let origin) = drag else { return }
                let target = PagerPhysics.direction(distance: value.translation.height - origin,
                                                    speed: value.velocity.height, height: stride)
                if let target {
                    move(target, speed: abs(value.velocity.height) / stride)
                } else {
                    settleBack()
                }
            }
    }

    private func begin(_ value: DragGesture.Value) -> PagerDrag {
        guard abs(value.translation.height) > abs(value.translation.width) else { return .ignored }
        queue.setInteracting(true)
        // Beginning at the current distance avoids a jump by the distance it takes to recognise a drag
        let origin = value.translation.height > 0 ? min(value.translation.height, 8) : max(value.translation.height, -8)
        return .moving(start: shown.position, origin: origin)
    }

    private func cancelDrag() {
        guard drag != nil else { return }
        drag = nil
        settleBack()
    }

    private func limited(_ position: CGFloat, from start: CGFloat) -> CGFloat {
        let place = CGFloat(queue.deck.place)
        let lowest = min(start, queue.canGoBack ? place - 1 : place)
        let highest = max(start, queue.canAdvance ? place + 1 : place)
        return PagerPhysics.limited(position, lowest: lowest, highest: highest)
    }

    // MARK: - Moving

    private func move(_ direction: PlaybackQueue.Direction, speed: CGFloat) {
        SwipeMetrics.event("swipe", [
            "dir": direction.rawValue, "feed": queue.configuration.feedName, "transitioning": "false",
            "nextReady": "\(queue.next?.isReady == true)", "prevReady": "\(queue.previous?.isReady == true)",
        ])
        if direction == .forward ? queue.canAdvance : queue.canGoBack { willMove() }
        let landed = direction == .forward ? queue.advance() : queue.goBack()
        if landed == nil {
            SwipeMetrics.event("refused", ["dir": direction.rawValue, "reason": "end"])
            settleBack()
            return
        }
        // The page that comes after the new one is off screen, so it may change now
        queue.setInteracting(false)
        settle(speed: speed)
        if !AppRuntime.isRunningTests {
            Mixpanel.mainInstance().track(event: direction == .forward ? "Swipe Next" : "Swipe Back")
        }
    }

    /// Returns to the current page. Its neighbours stay what they are until they are off screen.
    private func settleBack() { settle(speed: 0) }

    /// - Parameter speed: of the finger, in pages a second.
    private func settle(speed: CGFloat) {
        let target = CGFloat(queue.deck.place)
        settling += 1
        let number = settling
        withAnimation(PagerPhysics.animation(distance: target - shown.position, speed: speed)) {
            position = target
        } completion: {
            // The page is at rest, and the queue may change its neighbours, unless a finger moves it again
            if number == settling, !PagerDrag.holdsPage(drag) { queue.setInteracting(false) }
        }
    }

    private func jump(to position: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { self.position = position }
    }

    private func jump(to place: Int) { jump(to: CGFloat(place)) }
}

/// What a finger on the video is doing.
enum PagerDrag: Equatable {
    case moving(start: CGFloat, origin: CGFloat)
    /// A sideways drag, for example along the player's time line. It does not touch the pages.
    case ignored

    /// Whether the order of the videos has to stay as it is because of this drag.
    static func holdsPage(_ drag: PagerDrag?) -> Bool {
        if case .moving = drag { return true } else { return false }
    }
}

/// When a drag becomes a swipe, and how the page settles.
enum PagerPhysics {
    /// Critically damped: quick, without swinging past the page. 90% of the way takes about 0.18 s.
    private static let frequency: CGFloat = 22

    /// - Parameters:
    ///   - distance: how far the finger moved, in points. Upwards is negative.
    ///   - speed: of the finger as it left the screen, in points a second.
    /// - Returns: the direction to move in, or nil to return to the current page.
    static func direction(distance: CGFloat, speed: CGFloat, height: CGFloat) -> PlaybackQueue.Direction? {
        // A flick counts, however short. It must go the same way as the drag: flicking back cancels.
        if abs(speed) > 250 { return speed * distance > 0 ? (speed < 0 ? .forward : .backward) : nil }
        guard abs(distance) > min(100, height * 0.15) else { return nil }
        return distance < 0 ? .forward : .backward
    }

    /// The finger can pull a little past the end of the feed.
    static func limited(_ position: CGFloat, lowest: CGFloat, highest: CGFloat) -> CGFloat {
        if position < lowest { return lowest - min((lowest - position) * 0.25, 0.08) }
        if position > highest { return highest + min((position - highest) * 0.25, 0.08) }
        return position
    }

    /// - Parameters:
    ///   - distance: still to go, in pages.
    ///   - speed: of the finger, in pages a second.
    static func animation(distance: CGFloat, speed: CGFloat) -> Animation {
        // A faster start than this would carry the page past its place
        let start = abs(distance) > 0.001 ? min(abs(speed / distance), frequency) : 0
        return .interpolatingSpring(mass: 1, stiffness: frequency * frequency, damping: 2 * frequency, initialVelocity: start)
    }
}

/// Where the strip is on screen right now.
private final class ShownPosition {
    var position: CGFloat = 0
}

/// Moves the strip. SwiftUI calls it for every frame of an animation, without touching the pages themselves.
private struct StripOffset: ViewModifier, Animatable {
    var position: CGFloat
    let stride: CGFloat
    let shown: ShownPosition

    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func body(content: Content) -> some View {
        shown.position = position
        return content.offset(y: -position * stride)
    }
}
