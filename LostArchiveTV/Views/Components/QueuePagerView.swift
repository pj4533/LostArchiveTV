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
///
/// While the strip moves, the main thread has only that to do: the strip is one layer, only `StripMover` observes its
/// position, and pages and controls that take several frames to build wait until it is at rest, see `PagerPages`.
struct QueuePagerView<Page: View, Fixed: View>: View {
    @ObservedObject var queue: PlaybackQueue
    /// Called just before a swipe moves the queue.
    var willMove: () -> Void = {}
    /// Only on the pages: a finger that rests on what is fixed is not on the video.
    let doubleSpeed: DoubleSpeedGesture
    /// `mayBuild` is false for a page that is not needed soon, while the pages move.
    @ViewBuilder let page: (_ slot: QueueSlot, _ isCurrent: Bool, _ controls: PageControls, _ mayBuild: Bool) -> Page
    /// Lies on top and stays in place. Swipes can begin on it too. It gets the video on screen, a new one only once the
    /// pages are at rest: a landing has to be quick.
    @ViewBuilder let fixed: (_ slot: QueueSlot?) -> Fixed

    /// Kept but not observed here. Otherwise every move of the finger would go through all pages.
    @State private var strip = StripPosition()
    /// What was there when the strip began to move. Nil at rest.
    @State private var heldPages: [PlaybackQueue.Deck.Page]?
    @State private var heldControls: ControlsHolder?
    @State private var drag: PagerDrag?
    @State private var settling = 0
    @GestureState private var isTouching = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        GeometryReader { geometry in
            // From one page to the next: the whole screen, so that nothing of a neighbour shows behind the tab bar
            let insets = geometry.safeAreaInsets
            let stride = geometry.size.height + insets.top + insets.bottom
            // On its side, the video has the whole screen, whichever bars are there. So nothing moves when they go.
            let isWide = PlayerLayout.isWide(verticalSizeClass)
            let page = isWide ? CGSize(width: geometry.size.width + insets.leading + insets.trailing, height: stride) : geometry.size
            let origin = isWide ? CGSize(width: -insets.leading, height: -insets.top) : .zero
            ZStack(alignment: .topLeading) {
                ZStack {
                    ForEach(pages) { item in
                        // No page is current until the feed has started
                        let isCurrent = item.slot === queue.current
                        self.page(item.slot, isCurrent, controls(of: item.slot), heldPages == nil || abs(item.place - queue.deck.place) <= 1)
                            .accessibilityElement(children: isCurrent ? .contain : .ignore)
                            .accessibilityHidden(!isCurrent)
                            .frame(width: page.width, height: page.height)
                            .offset(y: CGFloat(item.place) * stride)
                            .allowsHitTesting(isCurrent)
                            .transition(.identity)
                    }
                }
                // Only the strip moves. A page that changes its place does so off screen.
                .transaction { $0.animation = nil }
                .environment(\.pagesAreStill, heldPages == nil)
                .modifier(StripMover(strip: strip, stride: stride))
                .frame(width: page.width, height: page.height)
                // While the phone turns, the screen is still higher than the new pages. The next one would show below.
                .clipShape(Rectangle().inset(by: isWide ? 0 : -stride))
                .contentShape(Rectangle())
                .modifier(doubleSpeed)
                .offset(origin)
                .accessibilityScrollAction { edge in
                    if edge == .bottom { move(.forward, speed: 0) } else if edge == .top { move(.backward, speed: 0) }
                }

                fixed(heldControls.map(\.slot) ?? queue.current)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .simultaneousGesture(dragGesture(stride: stride))
            .onChange(of: isTouching) { _, isTouching in
                // The system can take the touch away, and then the gesture never ends
                if !isTouching { DispatchQueue.main.async { cancelDrag() } }
            }
            // The phone turned under the finger: its way is no longer the same part of a page
            .onChange(of: stride) { cancelDrag() }
        }
        .onAppear { jump(to: queue.deck.place) }
        .onChange(of: queue.deck.place) { _, place in
            if drag == nil, strip.position != CGFloat(place) { settle(speed: 0) }
        }
    }

    // MARK: - Pages

    private var pages: [PlaybackQueue.Deck.Page] { PagerPages.pages(of: queue.deck, held: heldPages) }

    private func controls(of slot: QueueSlot) -> PageControls {
        guard let heldControls else { return slot === queue.current ? .active : .none }
        return slot === heldControls.slot ? .moving : .none
    }

    private func hold() {
        heldPages = pages
        if heldControls == nil { heldControls = ControlsHolder(slot: queue.current) }
    }

    /// Catches up with what had to wait. In two steps, so that a finger that comes down meanwhile is not held up by both.
    private func rest() {
        // SwiftUI calls an animation complete when it still has about 20 points to go
        whenStill(after: 0.15) {
            heldControls = nil
            whenStill(after: 0.05) { heldPages = nil }
        }
    }

    private func whenStill(after seconds: Double, _ body: @escaping () -> Void) {
        let number = settling
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if number == settling, !PagerDrag.holdsPage(drag) { body() }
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
        hold()
        queue.setInteracting(true)
        // Beginning at the current distance avoids a jump by the distance it takes to recognise a drag
        let origin = value.translation.height > 0 ? min(value.translation.height, 8) : max(value.translation.height, -8)
        return .moving(start: strip.shown, origin: origin)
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
        hold()
        settling += 1
        let number = settling
        withAnimation(PagerPhysics.animation(distance: target - strip.shown, speed: speed)) {
            strip.position = target
        } completion: {
            // The page is at rest, and the queue may change its neighbours, unless a finger moves it again
            guard number == settling, !PagerDrag.holdsPage(drag) else { return }
            queue.setInteracting(false)
            rest()
        }
    }

    private func jump(to position: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { strip.position = position }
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

/// The system's controls of a page. Building them takes several frames, so they change hands only at rest.
enum PageControls {
    case none
    /// They stay with the page that had them while the pages move, but do no work.
    case moving
    case active
}

/// Which pages exist. A new one takes several frames to build, and so does taking one down.
enum PagerPages {
    /// Pages this close to the current one are there in any case, for a series of quick flicks.
    static let near = 2

    /// - Parameter held: the pages from before the strip began to move. Nil at rest.
    /// - Returns: at rest, the pages of the queue. While moving, new ones further away wait, and old ones stay.
    static func pages(of deck: PlaybackQueue.Deck, held: [PlaybackQueue.Deck.Page]?) -> [PlaybackQueue.Deck.Page] {
        guard let held else { return deck.pages }
        let known = Set(held.map(\.id))
        let pages = deck.pages.filter { abs($0.place - deck.place) <= near || known.contains($0.id) }
        let ids = Set(deck.pages.map(\.id)), places = Set(deck.pages.map(\.place))
        let old = held.filter { !ids.contains($0.id) && !places.contains($0.place) && abs($0.place - deck.place) <= near * 3 }
        return (old + pages).sorted { $0.place < $1.place }
    }
}

/// The page that has the controls while the strip moves, if there is one.
private struct ControlsHolder {
    let slot: QueueSlot?
}

/// Where the strip is.
@MainActor
private final class StripPosition: ObservableObject {
    /// The place at the top of the screen, or the one it is moving to.
    @Published var position: CGFloat = 0
    /// Where the strip really is, also in the middle of an animation.
    var shown: CGFloat = 0
}

/// The only view that observes the position.
private struct StripMover: ViewModifier {
    @ObservedObject var strip: StripPosition
    let stride: CGFloat

    func body(content: Content) -> some View {
        content.modifier(StripOffset(position: strip.position, stride: stride, strip: strip))
    }
}

/// Moves the strip. SwiftUI calls it for every frame of an animation, without touching the pages themselves.
private struct StripOffset: ViewModifier, Animatable {
    var position: CGFloat
    let stride: CGFloat
    let strip: StripPosition

    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func body(content: Content) -> some View {
        strip.shown = position
        // A transform moves the strip as one layer. `offset` gives every text and every button a new place instead, and
        // the texts are drawn again.
        return content.transformEffect(CGAffineTransform(translationX: 0, y: -position * stride))
    }
}
