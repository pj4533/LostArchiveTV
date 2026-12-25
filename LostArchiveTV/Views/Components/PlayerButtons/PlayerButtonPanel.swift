import SwiftUI

struct PlayerButtonPanel<Provider: VideoControlProvider>: View {
    @ObservedObject var provider: Provider
    var showSettingsButton: Bool = true
    var settingsAction: (() -> Void)? = nil
    var backAction: (() -> Void)? = nil
    /// Pauses the video itself, if it can be trimmed.
    var trimAction: (() -> Void)
    let canTrim: Bool
    var identifier: String?
    /// For a page that shows another video than the provider's current one.
    var isFavorite: Bool?
    var canFavorite = true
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
                    isFavorite: isFavorite ?? provider.isFavorite,
                    action: { provider.toggleFavorite() },
                    disabled: provider.currentIdentifier == nil || !canFavorite
                )

                // Save identifier button
                SaveIdentifierButton(
                    action: {
                        Task {
                            await provider.saveIdentifier()
                        }
                    },
                    disabled: provider.currentIdentifier == nil
                )
                
                // Restart video button
                RestartButton(
                    action: { provider.restartVideo() },
                    disabled: provider.player == nil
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
                    disabled: provider.currentIdentifier == nil
                )
                
                // Trim button
                TrimButton(
                    action: trimAction,
                    disabled: !canTrim
                )
                
                // Download button with progress indicator
                // VideoDownloadButton(
                //     downloadViewModel: provider.downloadViewModel,
                //     provider: provider,
                //     disabled: provider.currentIdentifier == nil
                // )
                
                // Archive.org link button
                ArchiveButton(identifier: identifier ?? provider.currentIdentifier)
            }
            .padding(.trailing, 8)
        }
    }
}

extension Notification.Name {
    /// Asks for the videos that are similar to the one with the `identifier` in `userInfo`.
    static let showSimilarVideos = Notification.Name("showSimilarVideos")
}
