//
//  PlayerUIState.swift
//  LostArchiveTV
//

import SwiftUI

/// Whether the player's UI is shown. On its side, the phone shows nothing but the video after one tap, and everything again
/// after another.
///
/// There is one for each `AppContainer`, and everything on that screen reads it: details, buttons, player controls, tab bar,
/// home indicator and screen edge. So no part can be there without the others.
@Observable @MainActor
final class PlayerUIState {
    private(set) var isHidden = false

    /// The phone lies on its side, and nobody needs the UI to stay.
    var canHide = false {
        didSet { if !canHide { show() } }
    }

    /// Who uses VoiceOver or Switch Control could not find what is hidden.
    static func canHide(isWide: Bool, isVoiceOverOn: Bool, isSwitchControlOn: Bool) -> Bool {
        isWide && !isVoiceOverOn && !isSwitchControlOn
    }

    func toggle() { isHidden = canHide && !isHidden }

    func show() { if isHidden { isHidden = false } }

    /// The phone is being laid on its side. The UI has its new places at once and the screen has not, so it waits until they fit.
    private(set) var isTurning = false
    @ObservationIgnored private var turn: Task<Void, Never>?

    func beginTurn(for time: Duration = .milliseconds(350)) {
        isTurning = true
        turn?.cancel()
        turn = Task {
            do { try await Task.sleep(for: time) } catch { return }
            isTurning = false
        }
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
            // Nothing about the status bar: it is never there on a phone on its side, and saying so would change it upright.
            // A wish: the system hides the home indicator a moment after the last touch
            .persistentSystemOverlays(isHidden ? .hidden : .automatic)
    }
}

/// Takes the taps on the page of a video, below its buttons.
struct PlayerTapLayer: View {
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            // A drag comes first and does nothing here. Otherwise a short flick would swipe and count as a tap too.
            .gesture(DragGesture(minimumDistance: 8).exclusively(before: TapGesture().onEnded { ui?.toggle() }))
            // Upright, the taps are for the system's controls
            .allowsHitTesting(PlayerLayout.isWide(verticalSizeClass))
            .accessibilityElement()
            .accessibilityLabel("Show or Hide Controls")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { ui?.toggle() }
            .accessibilityHidden(ui?.canHide != true)
    }
}
