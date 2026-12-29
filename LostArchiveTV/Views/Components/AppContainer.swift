import SwiftUI

/// A container view that holds the app content and the preloading indicator
struct AppContainer<Content: View>: View {
    @StateObject private var preloadingIndicatorManager = PreloadingIndicatorManager.shared
    @State private var ui = PlayerUIState()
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
            
            // Preloading indicator overlay. Who hides the player's UI still sees whether the next video is ready.
            RetroEdgePreloadIndicator(
                state: preloadingIndicatorManager.state
            )
            .allowsHitTesting(false) // Ensure the indicator doesn't block interaction
            .accessibilityHidden(true)
        }
        .hidesSystemUIWithPlayerUI()
        .environment(ui)
        .onChange(of: isVoiceOverOn || isSwitchControlOn, initial: true) { _, needsUI in ui.needsUI = needsUI }
    }
}
