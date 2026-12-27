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
    let controls: PageControls
    /// Whether the view of a new player may be built now. It takes about two frames, which the moving pages need.
    var mayBuild = true
    var isOffline = false
    var hasBackButton = false
    let queue: PlaybackQueue
    /// Offered when the video cannot be played.
    let canTryAnother: Bool

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var pictureOf: ObjectIdentifier?
    @State private var built: ObjectIdentifier?

    private var hasPicture: Bool {
        guard let player = slot.player else { return false }
        return pictureOf == ObjectIdentifier(player)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VideoPlacement(isWide: PlayerLayout.isWide(verticalSizeClass), hasBackButton: hasBackButton) {
                ZStack {
                    if let player = slot.player, mayBuild || built == ObjectIdentifier(player) {
                        PlayerSurface(player: player, controls: controls) { [weak slot] in
                            // The picture of a player that is still on its way to the start would be the wrong one
                            guard slot?.player === player else { return }
                            pictureOf = ObjectIdentifier(player)
                            if let slot { SwipeMetrics.event("displayed", ["id": slot.identifier, "slot": "\(slot.number)"]) }
                        }
                        .id(ObjectIdentifier(player))
                        .onAppear { built = ObjectIdentifier(player) }
                    }
                    StillFrameView(slot: slot)
                        .opacity(hasPicture ? 0 : 1)
                        .animation(.easeOut(duration: 0.15), value: hasPicture)
                        .allowsHitTesting(false)
                    if isCurrent, !slot.isReady {
                        SlotStatusView(slot: slot, isOffline: isOffline, tryAnother: canTryAnother ? { queue.advance() } : nil)
                    }
                }
            }
        }
    }
}

/// The system player with its controls, which reports when it has a picture.
private struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let controls: PageControls
    let onPicture: @MainActor () -> Void

    final class Coordinator {
        var observation: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        update(controller)
        controller.view.backgroundColor = .clear
        controller.player = player
        context.coordinator.observation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { controller, _ in
            guard controller.isReadyForDisplay else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { onPicture() } }
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        update(controller)
    }

    private func update(_ controller: AVPlayerViewController) {
        let hasControls = controls != .none, isActive = controls == .active
        if controller.showsPlaybackControls != hasControls { controller.showsPlaybackControls = hasControls }
        // Both ask the player for its place whenever it starts or stops, and a player that has just done so takes up to
        // 40 ms to answer. Landing on the next video stops this one, so they end when a finger begins to move the page.
        if controller.updatesNowPlayingInfoCenter != isActive { controller.updatesNowPlayingInfoCenter = isActive }
        // Looks for text and people in paused pictures, which would also be those of the neighbours
        if controller.allowsVideoFrameAnalysis != isActive { controller.allowsVideoFrameAnalysis = isActive }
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
struct SlotStatusView: View {
    @ObservedObject var slot: QueueSlot
    let isOffline: Bool
    let tryAnother: (() -> Void)?
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 12) {
            if let explanation = Self.explanation(slot.state) {
                Image(systemName: "film")
                    .font(.largeTitle)
                Text(explanation)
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
        // Only the opacity: the page can be laid out at the same moment
        .animation(.default) { $0.opacity(isVisible ? 1 : 0) }
        .allowsHitTesting(slot.isUnavailable)
        .task {
            // Most waits are over before this
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            isVisible = true
        }
    }

    /// Nil while there is still something to wait for.
    static func explanation(_ state: QueueSlot.State) -> String? {
        switch state {
        case .unavailable(let proof):
            switch proof.reason {
            case .takenDown, .goneEverywhere: "This video is no longer available on Archive.org"
            case .noVideoInItem, .everyVideoPrivate, .nothingInside, .noDecoderForIt: "This video cannot be played"
            }
        case .setAside: "This video cannot be played"
        case .idle, .resolving, .buffering, .ready, .waiting: nil
        }
    }
}
