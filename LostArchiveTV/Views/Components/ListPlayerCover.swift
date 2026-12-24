//
//  ListPlayerCover.swift
//  LostArchiveTV
//

import SwiftUI

extension View {
    /// Shows the player of a list on top of it. Leaving silences the video at once, and ends all loading as soon as
    /// the player is off the screen.
    func listPlayer(isPresented: Binding<Bool>, viewModel: ListFeedViewModel) -> some View {
        modifier(ListPlayerCover(isPresented: isPresented, viewModel: viewModel))
    }
}

private struct ListPlayerCover: ViewModifier {
    @Binding var isPresented: Bool
    let viewModel: ListFeedViewModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isPresented, onDismiss: didDismiss) {
                AppContainer {
                    SwipeablePlayerView(viewModel: viewModel, isPresented: $isPresented)
                }
            }
            .onChange(of: isPresented) { _, isPresented in
                if isPresented {
                    PreloadingIndicatorManager.shared.registerActiveProvider(viewModel)
                } else {
                    viewModel.leave()
                }
            }
            .onChange(of: scenePhase) { _, phase in viewModel.scenePhaseDidChange(phase) }
    }

    private func didDismiss() {
        // Another entry can be chosen while the player is still closing
        guard !isPresented else { return }
        viewModel.close()
        PreloadingIndicatorManager.shared.unregisterProvider()
    }
}
