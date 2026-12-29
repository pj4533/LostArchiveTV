//
//  PlayerUIState.swift
//  LostArchiveTV
//

import SwiftUI

/// Whether the player's UI is shown. In a wide window, see `PlayerShape`, one tap leaves nothing but the video and the coloured
/// screen edge, and another brings everything back.
///
/// There is one for each `AppContainer`, and everything on that screen reads it: details, buttons, player controls, tab bar
/// and home indicator. So no part can be there without the others. The screen edge always stays: it tells whether the next video
/// is ready.
@Observable @MainActor
final class PlayerUIState {
    private(set) var isHidden = false

    /// The video has the whole window. Set by the player.
    var isWide = false {
        didSet { if !canHide { show() } }
    }

    /// Who uses VoiceOver or Switch Control could not find what is hidden. Set by `AppContainer`.
    var needsUI = false {
        didSet { if !canHide { show() } }
    }

    var canHide: Bool { isWide && !needsUI }

    func toggle() { isHidden = canHide && !isHidden }

    func show() { if isHidden { isHidden = false } }

    /// The phone is being laid on its side, or an iPad turned. The UI has its new places at once and the screen has not, so it
    /// waits until they fit.
    private(set) var isTurning = false
    @ObservationIgnored private var turn: Task<Void, Never>?

    /// As long as the system takes to turn the screen.
    static let turnTime = Duration.milliseconds(350)

    func beginTurn(for time: Duration = turnTime) {
        isTurning = true
        turn?.cancel()
        turn = Task {
            do { try await Task.sleep(for: time) } catch { return }
            isTurning = false
        }
    }

    /// What lies on the player and is not a part of it. The keys of a keyboard are for that then.
    enum Cover { case screen, settings }
    private(set) var covers: Set<Cover> = []

    func set(_ cover: Cover, _ isThere: Bool) {
        if isThere { covers.insert(cover) } else { covers.remove(cover) }
    }

    static let fade = Animation.easeOut(duration: 0.2)
}

extension View {
    /// For a part of the player's UI: goes and comes with all the others.
    func hidesWithPlayerUI() -> some View { modifier(HidesWithPlayerUI()) }

    /// For the content of the tab with the player.
    func hidesTabBarWithPlayerUI() -> some View { modifier(HidesTabBarWithPlayerUI()) }

    /// For a whole screen.
    func hidesSystemUIWithPlayerUI() -> some View { modifier(HidesSystemUIWithPlayerUI()) }
}

// Modifiers of their own, so that a tap changes only them and none of the pages.

private struct HidesWithPlayerUI: ViewModifier {
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?

    func body(content: Content) -> some View {
        let isHidden = ui?.isHidden ?? false, isTurning = ui?.isTurning ?? false
        content
            // Only the opacity: the page can be laid out at the same moment
            .animation(isTurning ? nil : PlayerUIState.fade) { $0.opacity(isHidden || isTurning ? 0 : 1) }
            .allowsHitTesting(!isHidden && !isTurning)
            // Without the first, the player's controls could still be found when the tab bar goes at the same moment
            .accessibilityElement(children: isHidden ? .ignore : .contain)
            .accessibilityHidden(isHidden)
    }
}

private struct HidesTabBarWithPlayerUI: ViewModifier {
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?

    func body(content: Content) -> some View {
        content.toolbarVisibility(ui?.isHidden == true ? .hidden : .automatic, for: .tabBar)
    }
}

private struct HidesSystemUIWithPlayerUI: ViewModifier {
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?

    func body(content: Content) -> some View {
        let isHidden = ui?.isHidden ?? false
        content
            // Only an iPad has a status bar here. The system takes it away as soon as there is a video, which moved everything
            // up while one was opened, so it is never there. Nothing is said about it otherwise: "not hidden" would put the clock
            // on the home feed of a phone.
            .background { if ui?.isWide == true, ui?.covers.contains(.screen) != true { Color.clear.statusBarHidden() } }
            // A wish: the system hides the home indicator a moment after the last touch
            .persistentSystemOverlays(isHidden ? .hidden : .automatic)
    }
}

/// Takes the taps on the page of a video, below its buttons.
struct PlayerTapLayer: View {
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?
    @Environment(\.playerShape) private var shape

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            // A drag comes first and does nothing here. Otherwise a short flick would swipe and count as a tap too.
            .gesture(DragGesture(minimumDistance: 8).exclusively(before: TapGesture().onEnded { ui?.toggle() }))
            // Otherwise, the taps are for the system's controls
            .allowsHitTesting(shape.isWide)
            .accessibilityElement()
            .accessibilityLabel("Show or Hide Controls")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { ui?.toggle() }
            .accessibilityHidden(ui?.canHide != true)
    }
}
