//
//  VideoTrimViewModel+Timeline.swift
//  LostArchiveTV
//

import AVFoundation
import QuartzCore
import SwiftUI

// MARK: - Fingers and VoiceOver
/// Passes on to the timeline what happens on the strip, and does what the timeline asks for.
extension VideoTrimViewModel {
    func setStripWidth(_ width: CGFloat) { change { $0.setWidth(width, at: CACurrentMediaTime()) } }
    
    func touchBegan(x: CGFloat) {
        guard !isSaving else { return }
        haptics.prepare()
        change { $0.touchBegan(x: x, at: CACurrentMediaTime(), isPlaying: isPlaying); return [] }
    }
    
    func touchMoved(x: CGFloat) { change { $0.touchMoved(x: x, at: CACurrentMediaTime()) } }
    
    func touchEnded() {
        change { $0.touchEnded(at: CACurrentMediaTime()) }
        logTimeline("finger")
    }
    
    func touchCancelled() { change { $0.touchCancelled() } }
    
    /// Before saving. The clock would go on moving things while a finger is down, and the strip goes away under it.
    func letGo() { change { $0.letGo(at: CACurrentMediaTime()) } }
    
    func secondFinger(isDown: Bool) { change { $0.secondFinger(isDown: isDown, at: CACurrentMediaTime()); return [] } }
    
    var canBeginTwoFingers: Bool { !isSaving && timeline.canBeginTwoFingers }
    
    func twoFingersBegan(centre: CGFloat) { change { $0.twoFingersBegan(centre: centre) } }
    
    func twoFingersChanged(scale: CGFloat, centre: CGFloat, touches: Int) {
        change { $0.twoFingersChanged(scale: scale, centre: centre, touches: touches) }
    }
    
    func twoFingersEnded() {
        change { $0.twoFingersEnded(); return [] }
        logTimeline("two fingers")
    }
    
    func toggleZoom() {
        change { $0.toggleZoom() }
        logTimeline("zoom")
    }
    
    func move(_ grip: TrimTimeline.Grip, by seconds: Double) {
        change { $0.move(grip, by: seconds) }
        logTimeline("step")
    }
    
    func moveToPlayhead(_ grip: TrimTimeline.Grip) { change { $0.moveToPlayhead(grip) } }
    
    // MARK: - Effects
    
    func change(_ change: (inout TrimTimeline) -> [TrimTimeline.Effect]) {
        var next = timeline
        let effects = change(&next)
        // A wider strip shows closer pictures of the same part
        let needsPictures = next.viewport != timeline.viewport || next.width != timeline.width
        if next != timeline { show(next, animated: effects) }
        for effect in effects {
            switch effect {
            case .pause: pause()
            case .resume:
                // Not only `show`: until the player is back, its time must not count
                seek(to: timeline.playhead)
                startPlaying()
            case .show(let time, let moving): seeker.show(time, moving: moving, secondsPerPoint: timeline.secondsPerPoint)
            case .tick: haptics.tick()
            case .bump: haptics.bump()
            case .animate: break
            }
        }
        if needsPictures { loadPictures() }
        runClock(timeline.touch != nil)
    }
    
    private func show(_ next: TrimTimeline, animated effects: [TrimTimeline.Effect]) {
        for case .animate(let seconds) in effects where !UIAccessibility.isReduceMotionEnabled {
            return withAnimation(.easeOut(duration: seconds)) { timeline = next }
        }
        timeline = next
    }
    
    /// A finger that does not move sends nothing, but resting and being at the edge of the strip mean something.
    private func runClock(_ isOn: Bool) {
        guard isOn else {
            clock?.cancel()
            clock = nil
            return
        }
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                self?.change { $0.tick(at: CACurrentMediaTime()) }
            }
        }
    }
    
    /// Pictures for the visible part and a strip more on either side, once it has stayed the same for a moment.
    func loadPictures(after delay: Duration = .milliseconds(100)) {
        pictureTask?.cancel()
        pictureTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            pictures?.want(FilmStripTiles.visible(in: timeline.viewport, width: timeline.width, duration: timeline.duration,
                                                  margin: timeline.viewport.span))
        }
    }
    
    private func logTimeline(_ cause: String) {
        let t = timeline
        logger.debug("""
            TRIM \(cause, privacy: .public) start=\(t.start, format: .fixed(precision: 3)) end=\(t.end, format: .fixed(precision: 3)) \
            head=\(t.playhead, format: .fixed(precision: 3)) \
            view=\(t.viewport.lower, format: .fixed(precision: 3))-\(t.viewport.upper, format: .fixed(precision: 3))
            """)
    }
}

/// What a finger feels on the strip
@MainActor
struct TrimHaptics {
    private let selection = UISelectionFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .rigid)
    
    func prepare() {
        selection.prepare()
        impact.prepare()
    }
    
    /// Took hold of something, or zoomed
    func tick() { selection.selectionChanged() }
    /// Reached the end of the video, the other handle, or the last zoom
    func bump() { impact.impactOccurred() }
}
