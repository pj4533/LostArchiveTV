import SwiftUI

/// The clock outlives the short-lived launch, library and player views.
/// No timer, display link or GPU surface survives the first picture.
struct FirstSignalView: View {
    let revealing: Bool
    var theme: SignalTheme = .launch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var revealStart: TimeInterval?
    private static let origin = ProcessInfo.processInfo.systemUptime

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: phase == .background || (reduceMotion && !revealing))) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = reduceMotion ? 0.4 : max(0, now - Self.origin)
            let progress = min(1, max(0, (now - (revealStart ?? now)) / 0.5))
            SignalArtwork(time: elapsed, progress: progress, still: reduceMotion, theme: theme)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading video")
        .onChange(of: revealing, initial: true) { _, active in
            revealStart = active ? ProcessInfo.processInfo.systemUptime : nil
        }
    }
}
