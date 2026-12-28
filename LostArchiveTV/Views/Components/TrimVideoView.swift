//
//  TrimVideoView.swift
//  LostArchiveTV
//

import AVFoundation
import SwiftUI

/// The picture of the trim screen, without the controls of the system.
struct TrimVideoView: UIViewRepresentable {
    let player: AVPlayer
    let onTap: () -> Void

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer?.videoGravity = .resizeAspect
        view.playerLayer?.player = player
        // Not a gesture of SwiftUI. That would count a finger of a pinch as a tap, and end the pinch.
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Tap.tapped)))
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) { context.coordinator.action = onTap }

    func makeCoordinator() -> Tap { Tap(action: onTap) }

    static func dismantleUIView(_ view: PlayerView, coordinator: Tap) {
        view.playerLayer?.player = nil
    }

    @MainActor
    final class Tap: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func tapped() { action() }
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }
}
