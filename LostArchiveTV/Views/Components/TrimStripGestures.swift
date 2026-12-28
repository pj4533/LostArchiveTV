//
//  TrimStripGestures.swift
//  LostArchiveTV
//

import SwiftUI

extension View {
    /// For the whole trim screen, although only the strip is meant: two fingers are seldom level, and one of them is often
    /// above or below it. All three have to be on the same view, or a touch on the strip keeps the others from beginning.
    func trimStripGestures(_ link: TrimGestureLink) -> some View {
        gesture(TrimTouch(link: link)).gesture(TrimPinch(link: link)).gesture(TrimTwoFingerPan(link: link))
    }
}

/// The three recognisers know each other through this, so that a second finger can take over from the first.
///
/// They are those of UIKit: with the gestures of SwiftUI a pinch fails when its fingers land a few hundredths of a second apart,
/// which is what fingers do, and then one of them moves a handle.
@MainActor
final class TrimGestureLink: NSObject, UIGestureRecognizerDelegate {
    weak var viewModel: VideoTrimViewModel?
    /// The strip with the room around it where fingers still count, in the window
    var strip = CGRect.zero
    /// Where the film begins, in the window
    var filmStart: CGFloat = 0
    fileprivate weak var touch: UIGestureRecognizer?
    fileprivate weak var pinch: UIGestureRecognizer?
    fileprivate weak var pan: UIGestureRecognizer?
    fileprivate var isPinching = false
    fileprivate var isPanning = false
    /// On the whole trim screen, also while they rest
    fileprivate var fingers = 0 {
        didSet { if (fingers > 1) != (oldValue > 1) { viewModel?.secondFinger(isDown: fingers > 1) } }
    }
    /// A pinch does not begin at 1: the fingers have moved before it is one.
    private var firstScale: CGFloat = 1

    // MARK: - One finger

    fileprivate func touch(_ state: UIGestureRecognizer.State, at place: CGPoint) {
        let x = place.x - filmStart
        switch state {
        case .began:
            viewModel?.touchBegan(x: x)
            if fingers > 1 { viewModel?.secondFinger(isDown: true) }
        case .changed: viewModel?.touchMoved(x: x)
        case .ended:
            viewModel?.touchMoved(x: x) // A quick finger has gone on since the last time
            viewModel?.touchEnded()
        case .cancelled, .failed: viewModel?.touchCancelled()
        default: break
        }
    }

    // MARK: - Two fingers

    fileprivate func pinch(_ recognizer: UIPinchGestureRecognizer, at place: CGPoint) {
        if recognizer.state == .began { firstScale = recognizer.scale }
        twoFingers(recognizer, isActive: \.isPinching, at: place)
    }

    fileprivate func pan(_ recognizer: UIPanGestureRecognizer, at place: CGPoint) {
        twoFingers(recognizer, isActive: \.isPanning, at: place)
    }

    /// Zooming and panning go together. Whichever is recognised first begins, and it ends with the last one.
    private func twoFingers(_ recognizer: UIGestureRecognizer, isActive: ReferenceWritableKeyPath<TrimGestureLink, Bool>, at place: CGPoint) {
        let x = place.x - filmStart
        switch recognizer.state {
        case .began:
            let isFirst = !isPinching && !isPanning
            self[keyPath: isActive] = true
            guard isFirst else { return }
            // This takes the touch back. The first finger is not followed any more.
            viewModel?.twoFingersBegan(centre: x)
            touch?.isEnabled = false
            touch?.isEnabled = true
        case .changed:
            let scale = isPinching ? (pinch as? UIPinchGestureRecognizer)?.scale ?? firstScale : firstScale
            viewModel?.twoFingersChanged(scale: firstScale > 0 ? scale / firstScale : 1, centre: x, touches: recognizer.numberOfTouches)
        case .ended, .cancelled, .failed:
            guard self[keyPath: isActive] else { return }
            self[keyPath: isActive] = false
            if !isPinching, !isPanning { viewModel?.twoFingersEnded() }
        default: break
        }
    }

    // MARK: - Delegate

    private func isOurs(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer === touch || recognizer === pinch || recognizer === pan
    }

    func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer) -> Bool {
        isOurs(first) && isOurs(second)
    }

    /// One finger counts only on the strip.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        recognizer !== self.touch || strip.contains(touch.location(in: nil))
    }

    /// On the strip a finger is meant for the strip. Buttons take touches from some way outside, and a handle can stand right beside one.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        recognizer === touch && !isOurs(other)
    }

    /// Two count when at least one of them is there.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer !== touch else { return true }
        let isOnStrip = (0..<recognizer.numberOfTouches).contains { strip.contains(recognizer.location(ofTouch: $0, in: nil)) }
        return isOnStrip && viewModel?.canBeginTwoFingers == true
    }
}

private struct TrimTouch: UIGestureRecognizerRepresentable {
    let link: TrimGestureLink

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .infinity
        recognizer.delegate = link
        link.touch = recognizer
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        link.touch(recognizer.state, at: context.converter.location(in: .global))
    }
}

/// Also tells how many fingers are down before they are a pinch.
private final class CountingPinch: UIPinchGestureRecognizer {
    weak var link: TrimGestureLink?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        count(event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        count(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        count(event)
    }

    override func reset() {
        super.reset()
        link?.fingers = 0
    }

    private func count(_ event: UIEvent) {
        link?.fingers = event.touches(for: self)?.count { $0.phase != .ended && $0.phase != .cancelled } ?? 0
    }
}

private struct TrimPinch: UIGestureRecognizerRepresentable {
    let link: TrimGestureLink

    func makeUIGestureRecognizer(context: Context) -> CountingPinch {
        let recognizer = CountingPinch()
        recognizer.link = link
        recognizer.delegate = link
        link.pinch = recognizer
        link.isPinching = false // The strip can go away in the middle of a pinch
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: CountingPinch, context: Context) {
        link.pinch(recognizer, at: context.converter.location(in: .global))
    }
}

private struct TrimTwoFingerPan: UIGestureRecognizerRepresentable {
    let link: TrimGestureLink

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.minimumNumberOfTouches = 2
        recognizer.maximumNumberOfTouches = 2
        recognizer.delegate = link
        link.pan = recognizer
        link.isPanning = false
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        link.pan(recognizer, at: context.converter.location(in: .global))
    }
}
