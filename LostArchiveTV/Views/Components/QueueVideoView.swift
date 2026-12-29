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
    /// For a wide window.
    var insets = PlayerInsets()
    var hasBackButton = false
    let queue: PlaybackQueue
    /// Offered when the video cannot be played.
    let canTryAnother: Bool

    @Environment(\.playerShape) private var shape
    @State private var pictureOf: ObjectIdentifier?
    @State private var built: ObjectIdentifier?

    private var isWide: Bool { shape.isWide }

    private var hasPicture: Bool {
        guard let player = slot.player else { return false }
        return pictureOf == ObjectIdentifier(player)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // The whole screen of a phone on its side: a picture that is wide enough reaches both ends of it
            VideoPlacement(isWide: isWide, sideMargin: 0) {
                PicturePlace(slot: slot, isCurrent: isCurrent, hasPicture: hasPicture, mayStickOut: isWide) { [slot] fills, raised, change in
                    if let player = slot.player, mayBuild || built == ObjectIdentifier(player) {
                        PlayerSurface(player: player, controls: controls, isWide: isWide, fills: fills, change: change,
                                      keepsClear: PlayerSurface.clearance(below: insets.systemControls, raised: raised)) { [weak slot] in
                            // The picture of a player that is still on its way to the start would be the wrong one
                            guard slot?.player === player else { return }
                            pictureOf = ObjectIdentifier(player)
                            slot?.display.player = pictureOf
                            if let slot { SwipeMetrics.event("displayed", ["id": slot.identifier, "slot": "\(slot.number)"]) }
                        }
                        .padding(.vertical, -PlayerSurface.margin(isWide: isWide))
                        .id(ObjectIdentifier(player))
                        .onAppear {
                            built = ObjectIdentifier(player)
                            // A new view of the same player begins without a picture
                            if !hasPicture { slot.display.player = nil }
                        }
                    }
                    StillFrameView(slot: slot, fills: fills)
                        .opacity(hasPicture ? 0 : 1)
                        // At once when another player takes over: the view of that is black until it has its picture
                        .animation(hasPicture ? .easeOut(duration: 0.15) : nil, value: hasPicture)
                        .allowsHitTesting(false)
                }
            }

            if isWide {
                WideScrims(insets: insets, hasBackButton: hasBackButton)
                    .hidesWithPlayerUI()
            }

            PlayerTapLayer()

            // Stands in for the picture, so it stays when the UI is hidden
            VideoPlacement(isWide: isWide, sideMargin: insets.sideMargin) {
                if isCurrent, !slot.isReady {
                    SlotStatusView(slot: slot, isOffline: isOffline, tryAnother: canTryAnother ? { queue.advance() } : nil)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// Darkens the picture behind the details and the buttons. Old films are often bright.
private struct WideScrims: View {
    let insets: PlayerInsets
    let hasBackButton: Bool
    @Environment(\.playerShape) private var shape

    var body: some View {
        GeometryReader { page in
            let place = PlayerLayout.wide(in: page.size, insets: insets, hasBackButton: hasBackButton)
            let isOnPicture = PlayerLayout.coversThePicture(in: page.size, insets: insets)
            HStack(spacing: 0) {
                if !shape.isRoomy {
                    scrim(from: .leading, to: .trailing)
                        .frame(width: place.details.maxX + 64)
                }
                Spacer(minLength: 0)
                if isOnPicture {
                    scrim(from: .trailing, to: .leading)
                        .frame(width: page.size.width - place.buttons.minX + 48)
                }
            }
            if shape.isRoomy {
                // Only the corner with the details, and a low one for the controls. Where the details are below most pictures, it
                // hardly reaches into them.
                let fade: CGFloat = isOnPicture ? 120 : 24, height = page.size.height - place.details.minY + fade
                scrim(from: .bottom, to: .top, until: 1 - fade / height)
                    .mask { scrim(from: .leading, to: .trailing, darkest: 1) }
                    .frame(width: place.details.maxX * 1.5, height: height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .frame(height: page.size.height - place.controls.minY + 40)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// - Parameter fade: where it begins to end.
    private func scrim(from start: UnitPoint, to end: UnitPoint, darkest: Double = 0.7, until fade: Double = 0.6) -> some View {
        LinearGradient(stops: [.init(color: .black.opacity(darkest), location: 0), .init(color: .black.opacity(darkest * 6 / 7), location: fade),
                               .init(color: .clear, location: 1)], startPoint: start, endPoint: end)
    }
}

/// The system player with its controls, which reports when it has a picture.
///
/// The controls come and go as they like, and nobody can tell whether they are there. In a wide window, one tap has to hide
/// everything, so there `WidePlayerControls` takes their place.
struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let controls: PageControls
    let isWide: Bool
    /// Whether the edges of the video are cut off to fill the view, see `PictureFit`.
    var fills = false
    /// Set when the video has got another size while somebody watched.
    var change: PictureFit.Change?
    /// What the system's controls keep clear of at the edges of the player's view, upright.
    var keepsClear = UIEdgeInsets.zero
    let onPicture: @MainActor () -> Void

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var observation: NSKeyValueObservation?
        var surface: PlayerSurface
        /// The system's own full screen, opened from its controls. It needs them for the way back.
        private var isFullScreen = false
        weak var host: PlayerHost?
        private var change: PictureFit.Change?
        /// A new view has its size from the start.
        private var isNew = true

        init(_ surface: PlayerSurface) { self.surface = surface }

        func update(_ controller: AVPlayerViewController) {
            let settings = PlayerSurface.settings(surface.controls, isWide: surface.isWide && !isFullScreen)
            // The system's full screen has another shape than the view, and would cut the picture itself off
            let gravity: AVLayerVideoGravity = surface.fills && !isFullScreen ? .resizeAspectFill : .resizeAspect
            if !isNew, !isFullScreen, let new = surface.change, new != change { host?.resize(from: new.from, gravity) }
            if controller.videoGravity != gravity { controller.videoGravity = gravity }
            change = surface.change
            isNew = false
            host?.margin = PlayerSurface.margin(isWide: surface.isWide)
            // Sideways the system shows its controls only on its own full screen, which has its own edges
            host?.keepsClear = surface.isWide || isFullScreen ? .zero : surface.keepsClear
            if controller.showsPlaybackControls != settings.controls { controller.showsPlaybackControls = settings.controls }
            // Both ask the player for its place whenever it starts or stops, and a player that has just done so takes up to
            // 40 ms to answer. Landing on the next video stops this one, so they end when a finger begins to move the page.
            if controller.updatesNowPlayingInfoCenter != settings.nowPlaying { controller.updatesNowPlayingInfoCenter = settings.nowPlaying }
            // Looks for text and people in paused pictures, which would also be those of the neighbours
            if controller.allowsVideoFrameAnalysis != settings.frameAnalysis { controller.allowsVideoFrameAnalysis = settings.frameAnalysis }
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
            isFullScreen = true
            if controller.videoGravity != .resizeAspect { controller.videoGravity = .resizeAspect }
            coordinator.animate(alongsideTransition: nil) { context in
                guard context.isCancelled else { return }
                self.isFullScreen = false
                self.update(controller)
            }
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
            coordinator.animate(alongsideTransition: nil) { context in
                // Pulled down and let go again
                guard !context.isCancelled else { return }
                self.isFullScreen = false
                self.update(controller)
            }
        }
    }

    /// Frame analysis puts a button on a paused picture, also without controls. A tap could not hide it.
    static func settings(_ controls: PageControls, isWide: Bool) -> (controls: Bool, nowPlaying: Bool, frameAnalysis: Bool) {
        (controls != .none && !isWide, controls == .active, controls == .active && !isWide)
    }

    /// The time line of every upright video lies as far above the lower edge of the video's place as the tab bar is high, which
    /// keeps it off the buttons beside the video. A view whose lower edge is `raised` above that edge is clear by that much already.
    static func clearance(below: CGFloat, raised: CGFloat) -> UIEdgeInsets {
        UIEdgeInsets(top: 0, left: 0, bottom: max(0, below - max(0, raised)), right: 0)
    }

    /// How far the view of `PlayerHost` reaches beyond the player, above and below. The view of this surface is that much larger.
    /// Sideways the system's controls are off, and the next page would lie on the buttons of this one.
    static func margin(isWide: Bool) -> CGFloat { isWide ? 0 : 96 }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> PlayerHost {
        let host = PlayerHost()
        let controller = host.player
        context.coordinator.host = host
        controller.delegate = context.coordinator
        context.coordinator.update(controller)
        host.view.backgroundColor = .clear
        controller.view.backgroundColor = .clear
        controller.player = player
        context.coordinator.observation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { controller, _ in
            guard controller.isReadyForDisplay else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { onPicture() } }
        }
        return host
    }

    func updateUIViewController(_ host: PlayerHost, context: Context) {
        context.coordinator.surface = self
        context.coordinator.update(host.player)
    }

    static func dismantleUIViewController(_ host: PlayerHost, coordinator: Coordinator) {
        coordinator.observation = nil
        host.player.player = nil
    }
}

/// The picture that the video starts with, when it is known. Otherwise a small one of the same video, softened because it is
/// only about 160 points wide.
private struct StillFrameView: View {
    @ObservedObject var slot: QueueSlot
    /// As the player does, so that nobody sees the change.
    let fills: Bool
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
                Color.clear.overlay {
                    Image(uiImage: first.image)
                        .resizable()
                        .aspectRatio(contentMode: fills ? .fill : .fit)
                }
                .clipped()
            } else if fills, let crop = slot.crop, let whole = picture.flatMap({ SmallStill.film(in: $0, ofShape: crop.aspect) }) {
                Color.clear.overlay {
                    Image(uiImage: whole)
                        .resizable()
                        .aspectRatio(crop.aspect, contentMode: .fill)
                        .blur(radius: 5)
                }
                .clipped()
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
                // Only the button takes touches. A tap on the rest is one on the video.
                Group {
                    Image(systemName: "film")
                        .font(.largeTitle)
                    Text(explanation)
                        .multilineTextAlignment(.center)
                }
                .allowsHitTesting(false)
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
        // It can lie on a bright picture
        .shadow(color: .black, radius: 2)
        .shadow(color: .black.opacity(0.8), radius: 8)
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

    static func hasText(_ slot: QueueSlot, isOffline: Bool) -> Bool {
        !slot.isReady && (isOffline || slot.isSlow || explanation(slot.state) != nil)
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
