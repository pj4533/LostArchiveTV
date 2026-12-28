//
//  DoubleSpeedGesture.swift
//  LostArchiveTV
//

import OSLog
import SwiftUI

/// Plays at double speed while the user holds a finger on the video.
struct DoubleSpeedGesture: ViewModifier {
    let provider: any VideoControlProvider
    /// Double speed ends when this changes: the feed moved to another video.
    let video: AnyHashable?
    /// What the system takes at the top of a wide window.
    var top: CGFloat = 0

    @State private var isActive = false
    @Environment(\.playerShape) private var shape

    func body(content: Content) -> some View {
        ZStack {
            content.simultaneousGesture(gesture)

            if isActive {
                VStack {
                    FastForwardIndicator()
                        .padding(.top, shape.isWide ? top : 50) // Below the status bar
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .onChange(of: video) { isActive = false }
    }

    private var gesture: some Gesture {
        LongPressGesture(minimumDuration: 1)
            .onEnded { _ in begin() }
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onEnded { _ in end() }
    }

    private func begin() {
        Logger.videoPlayback.debug("Double speed on")
        isActive = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        provider.setTemporaryPlaybackRate(rate: 2)
        announce("Double speed playback activated")
    }

    private func end() {
        guard isActive else { return }
        Logger.videoPlayback.debug("Double speed off")
        isActive = false
        provider.resetPlaybackRate()
        announce("Normal playback speed resumed")
    }

    private func announce(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            UIAccessibility.post(notification: .announcement, argument: text)
        }
    }
}
