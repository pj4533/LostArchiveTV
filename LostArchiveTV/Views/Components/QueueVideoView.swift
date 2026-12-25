//
//  QueueVideoView.swift
//  LostArchiveTV
//

import AVKit
import SwiftUI

/// The video of one slot. Until its picture is there, it shows a still frame of the same video.
struct QueueVideoView: View {
    @ObservedObject var slot: QueueSlot
    let isCurrent: Bool
    var isOffline = false
    var hasBackButton = false
    /// Offered when the video cannot be played.
    var tryAnother: (() -> Void)?

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var pictureOf: ObjectIdentifier?

    private var hasPicture: Bool {
        guard let player = slot.player else { return false }
        return pictureOf == ObjectIdentifier(player)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VideoPlacement(isWide: PlayerLayout.isWide(verticalSizeClass), hasBackButton: hasBackButton) {
                ZStack {
                    if let player = slot.player {
                        PlayerSurface(player: player, showsControls: isCurrent) { [weak slot] in
                            // The picture of a player that is still on its way to the start would be the wrong one
                            guard slot?.player === player else { return }
                            pictureOf = ObjectIdentifier(player)
                            if let slot { SwipeMetrics.event("displayed", ["id": slot.identifier, "slot": "\(slot.number)"]) }
                        }
                        .id(ObjectIdentifier(player))
                    }
                    StillFrameView(slot: slot)
                        .opacity(hasPicture ? 0 : 1)
                        .animation(.easeOut(duration: 0.15), value: hasPicture)
                        .allowsHitTesting(false)
                    if isCurrent, !slot.isReady {
                        SlotStatusView(slot: slot, isOffline: isOffline, tryAnother: tryAnother)
                    }
                }
            }
        }
    }
}

/// The system player with its controls, which reports when it has a picture.
private struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let showsControls: Bool
    let onPicture: @MainActor () -> Void

    final class Coordinator {
        var observation: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        setControls(of: controller)
        controller.view.backgroundColor = .clear
        controller.player = player
        context.coordinator.observation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { controller, _ in
            guard controller.isReadyForDisplay else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { onPicture() } }
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.showsPlaybackControls != showsControls { setControls(of: controller) }
    }

    private func setControls(of controller: AVPlayerViewController) {
        controller.showsPlaybackControls = showsControls
        controller.updatesNowPlayingInfoCenter = showsControls
        // Otherwise the system looks for text and people in the paused pictures of the neighbours
        controller.allowsVideoFrameAnalysis = showsControls
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.observation = nil
        controller.player = nil
    }
}

/// The picture that the video starts with, when it is known. Otherwise a small one of the same video, softened because it is
/// only about 160 points wide.
private struct StillFrameView: View {
    @ObservedObject var slot: QueueSlot
    @State private var image: UIImage?
    @State private var first: (data: Data, image: UIImage)?

    /// The best picture that is already in memory, so that a page never appears empty without need.
    private var picture: UIImage? {
        image ?? slot.stillFrames.lazy.compactMap { StillFrameLoader.shared.cached($0) }.first
    }

    var body: some View {
        ZStack {
            Color.black
            if let first, first.data == slot.picture {
                Image(uiImage: first.image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if let picture {
                Image(uiImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .blur(radius: 5)
                    .clipped()
            }
        }
        .accessibilityHidden(true)
        .task(id: slot.picture) {
            guard let data = slot.picture else { return first = nil }
            // Decoded in the background, long before it is needed
            let image = await UIImage(data: data)?.byPreparingForDisplay()
            if !Task.isCancelled { first = image.map { (data, $0) } }
        }
        .task(id: slot.stillFrames) {
            for url in slot.stillFrames {
                if let loaded = await StillFrameLoader.shared.image(for: url) {
                    if !Task.isCancelled { image = loaded }
                    return
                }
            }
        }
    }
}

/// What the user is waiting for, when a video takes a moment, or why it will not play.
private struct SlotStatusView: View {
    @ObservedObject var slot: QueueSlot
    let isOffline: Bool
    let tryAnother: (() -> Void)?
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 12) {
            if case .unavailable(let failure) = slot.state {
                Image(systemName: "film")
                    .font(.largeTitle)
                Text(Self.explanation(failure))
                    .multilineTextAlignment(.center)
                if let tryAnother {
                    Button("Try Another Video", action: tryAnother)
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                if isOffline {
                    Text("No internet connection")
                } else if slot.isSlow {
                    Text("Still loading from the Internet Archive")
                }
            }
        }
        .font(.subheadline)
        .foregroundColor(.white)
        .shadow(radius: 4)
        .padding(.horizontal, 40)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(slot.isUnavailable)
        .task {
            // Most waits are over before this
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            withAnimation { isVisible = true }
        }
    }

    private static func explanation(_ failure: PlaybackFailure) -> String {
        switch failure {
        case .itemUnavailable, .fileMissing: "This video is no longer available on Archive.org"
        default: "This video cannot be played"
        }
    }
}
