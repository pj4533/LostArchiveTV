import SwiftUI

/// A container view that holds the app content and the preloading indicator
struct AppContainer<Content: View>: View {
    @StateObject private var preloadingIndicatorManager = PreloadingIndicatorManager.shared
    @State private var ui = PlayerUIState()
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.accessibilitySwitchControlEnabled) private var isSwitchControlOn
    let content: Content
    
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    
    var body: some View {
        ZStack {
            // Main app content
            content
            
            // Preloading indicator overlay
            RetroEdgePreloadIndicator(
                state: preloadingIndicatorManager.state
            )
            .allowsHitTesting(false) // Ensure the indicator doesn't block interaction
            .hidesWithPlayerUI()
        }
        .hidesSystemUIWithPlayerUI()
        .environment(ui)
        .onChange(of: PlayerLayout.isWide(verticalSizeClass)) { _, isWide in
            if isWide { ui.beginTurn() }
        }
        .onChange(of: canHideUI, initial: true) { _, canHide in ui.canHide = canHide }
    }
    
    /// Who uses VoiceOver or Switch Control could not find what is hidden.
    private var canHideUI: Bool {
        PlayerLayout.isWide(verticalSizeClass) && !isVoiceOverOn && !isSwitchControlOn
    }
}
