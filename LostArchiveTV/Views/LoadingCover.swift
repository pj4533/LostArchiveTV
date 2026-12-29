//
//  LoadingCover.swift
//  LostArchiveTV
//

import SwiftUI

extension View {
    /// The full-screen animation, copied from the app Surf, over a screen that has nothing to show yet. It takes the touches until
    /// the screen opens from its centre.
    /// - Parameters:
    ///   - phase: set it to `.waiting` to begin.
    ///   - queue: for a player. The animation then ends by itself, as soon as the current video is on screen.
    ///   - isShown: false while something else is more important, such as an error.
    func loadingCover(_ phase: Binding<FirstSignalPhase>, theme: SignalTheme, until queue: PlaybackQueue? = nil, isShown: Bool = true) -> some View {
        modifier(LoadingCover(phase: phase, theme: theme, queue: queue, isShown: isShown))
    }

    /// For the home feed: at the start, and whenever it begins again without a video.
    func homeLoadingCover(_ viewModel: VideoPlayerViewModel, isInFront: Bool) -> some View {
        modifier(HomeLoadingCover(viewModel: viewModel, isInFront: isInFront))
    }

    /// For the player of a list: when the video that was tapped takes a moment. Swiping to another one never shows it.
    func listLoadingCover(_ queue: PlaybackQueue, isOn: Bool) -> some View {
        modifier(ListLoadingCover(queue: queue, video: queue.current?.id, isOffline: queue.health == .offline, isOn: isOn))
    }
}

extension SignalTheme {
    @MainActor private static var last = launch

    /// Another design than the one before, wherever that was.
    @MainActor static func next() -> Self {
        last = pick(excluding: last)
        return last
    }
}

private struct LoadingCover: ViewModifier {
    @Binding var phase: FirstSignalPhase
    let theme: SignalTheme
    let queue: PlaybackQueue?
    let isShown: Bool

    func body(content: Content) -> some View {
        let isVisible = phase.isVisible(hasError: !isShown), isClosed = isVisible && phase == .waiting
        content
            .allowsHitTesting(!isClosed)
            .accessibilityHidden(isClosed)
            .overlay {
                if isVisible {
                    FirstSignalView(revealing: phase == .revealing, theme: theme)
                        .background { if let queue { QueueWatch(queue: queue, phase: $phase).allowsHitTesting(false) } }
                        .task(id: phase) {
                            guard phase == .revealing else { return }
                            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                            phase = .finished
                        }
                }
            }
            // It would open once more when the user returns
            .onChange(of: isShown) { if !isShown, phase == .revealing { phase = .finished } }
    }
}

/// Only these two observe the queue and its video, and they go with the animation.
private struct QueueWatch: View {
    @ObservedObject var queue: PlaybackQueue
    @Binding var phase: FirstSignalPhase

    var body: some View {
        if let slot = queue.current { SlotWatch(slot: slot, phase: $phase).id(slot.id) }
    }
}

private struct SlotWatch: View {
    @ObservedObject var slot: QueueSlot
    @Binding var phase: FirstSignalPhase

    var body: some View {
        let isReady = slot.isReady, hasPicture = slot.isOnDisplay
        Color.clear
            .onChange(of: [isReady, hasPicture], initial: true) { phase.update(ready: isReady, hasPicture: hasPicture) }
            .task(id: isReady) {
                // One with sound only never has a picture
                guard isReady else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                phase.update(ready: true, hasPicture: true)
            }
            // The player says why
            .onChange(of: slot.isUnavailable, initial: true) { _, isUnavailable in if isUnavailable { phase = .finished } }
    }
}

private struct HomeLoadingCover: ViewModifier {
    @ObservedObject var viewModel: VideoPlayerViewModel
    let isInFront: Bool
    @State private var phase = FirstSignalPhase.waiting

    /// For a video that has come and is gone again before it was seen, as when the app was in the background and the connection is
    /// lost. The player says what it is waiting for, and nothing else would end the animation.
    private static let patience = 5.0

    func body(content: Content) -> some View {
        let isWithoutVideo = viewModel.isInitializing || viewModel.errorMessage != nil
        content
            .loadingCover($phase, theme: .launch, until: viewModel.feedQueue, isShown: isInFront && viewModel.errorMessage == nil)
            .onChange(of: isWithoutVideo) {
                if isWithoutVideo {
                    phase = .waiting
                } else if !isInFront {
                    // The video came while another tab was open, and is there when the user returns
                    phase = .finished
                }
            }
            .task(id: isWithoutVideo) {
                guard !isWithoutVideo else { return }
                do { try await Task.sleep(for: .seconds(Self.patience)) } catch { return }
                if phase == .waiting { phase = .finished }
            }
    }
}

private struct ListLoadingCover: ViewModifier {
    let queue: PlaybackQueue
    // Values: SwiftUI would not call this again for the same queue
    let video: QueueSlot.ID?
    let isOffline: Bool
    let isOn: Bool
    @State private var phase = FirstSignalPhase.finished
    @State private var theme = SignalTheme.launch

    /// Then the player says what it is waiting for, and the user can swipe on.
    private static let patience = 20.0

    func body(content: Content) -> some View {
        content
            .loadingCover($phase, theme: theme, until: queue, isShown: !isOffline)
            .task {
                guard isOn, let tapped = queue.current else { return }
                // Most waits are over before this
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard queue.current === tapped, !tapped.isReady, !tapped.isUnavailable, queue.health != .offline else { return }
                theme = .next()
                phase = .waiting
                do { try await Task.sleep(for: .seconds(Self.patience)) } catch { return }
                phase.update(ready: true, hasPicture: true)
            }
            // With the keys of a keyboard
            .onChange(of: video) { phase = .finished }
            // For good: the user has seen the player
            .onChange(of: isOffline) { if isOffline { phase = .finished } }
    }
}

#Preview {
    Color.gray.loadingCover(.constant(.waiting), theme: .next())
}
