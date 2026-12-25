import SwiftUI

struct PlayerButtonPanel<Provider: VideoControlProvider>: View {
    /// Not observed: what the buttons show is passed in, for the video of their own page.
    let provider: Provider
    var showSettingsButton: Bool = true
    var settingsAction: (() -> Void)? = nil
    /// Pauses the video itself, if it can be trimmed.
    var trimAction: (() -> Void)
    let canTrim: Bool
    let canRestart: Bool
    let identifier: String?
    let isFavorite: Bool
    let canFavorite: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    
    var body: some View {
        HStack {
            Spacer() // This pushes the VStack to the right edge
            
            VStack(spacing: PlayerLayout.isWide(verticalSizeClass) ? 0 : 12) {
                // Top button - either Settings or placeholder
                if showSettingsButton, let settingsAction = settingsAction {
                    SettingsButton(
                        action: {
                            Task {
                                await provider.pausePlayback()
                                settingsAction()
                            }
                        },
                        disabled: false
                    )
                } else {
                    // Empty space for layout consistency
                    Color.clear
                        .frame(width: 22, height: 22)
                }
                
                Spacer()
                
                // Favorite button
                FavoriteButton(
                    isFavorite: isFavorite,
                    action: { provider.toggleFavorite() },
                    disabled: !canFavorite
                )

                // Save identifier button
                SaveIdentifierButton(
                    action: {
                        Task {
                            await provider.saveIdentifier()
                        }
                    },
                    disabled: identifier == nil
                )
                
                // Restart video button
                RestartButton(
                    action: { provider.restartVideo() },
                    disabled: !canRestart
                )
                
                // Similar videos button
                SimilarButton(
                    action: {
                        // The video pauses while the new screen covers it, and goes on when the user is back. A pause
                        // from here would count as the user's own and stay.
                        guard let identifier = provider.currentIdentifier else { return }
                        NotificationCenter.default.post(
                            name: .showSimilarVideos,
                            object: nil,
                            userInfo: ["identifier": identifier]
                        )
                    },
                    disabled: identifier == nil
                )
                
                // Trim button
                TrimButton(
                    action: trimAction,
                    disabled: !canTrim
                )
                
                // Archive.org link button
                ArchiveButton(identifier: identifier)
            }
            .padding(.trailing, 8)
        }
    }
}

extension Notification.Name {
    /// Asks for the videos that are similar to the one with the `identifier` in `userInfo`.
    static let showSimilarVideos = Notification.Name("showSimilarVideos")
}
