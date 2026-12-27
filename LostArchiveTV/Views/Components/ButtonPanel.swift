import SwiftUI
import OSLog
import Mixpanel

struct ButtonPanel: View {
    let viewModel: QueueFeedViewModel
    var showsSettingsButton = true
    @Binding var showSettings: Bool
    let identifier: String?
    let isFavorite: Bool
    let canFavorite: Bool
    let canTrim: Bool
    let canRestart: Bool
    let startTrimFlow: () -> Void
    
    var body: some View {
        // Use the reusable PlayerButtonPanel
        PlayerButtonPanel(
            provider: viewModel,
            showSettingsButton: showsSettingsButton,
            settingsAction: { 
                Mixpanel.mainInstance().track(event: "Open Settings")
                showSettings = true 
            },
            trimAction: startTrimFlow,
            canTrim: canTrim,
            canRestart: canRestart,
            identifier: identifier,
            isFavorite: isFavorite,
            canFavorite: canFavorite
        )
        .sheet(isPresented: $showSettings) {
            // Resume playback when the sheet is dismissed
            Task {
                await viewModel.resumePlayback()
            }
        } content: {
            SettingsView()
        }
    }
}
