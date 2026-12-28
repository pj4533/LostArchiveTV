//
//  WidePlayerControls.swift
//  LostArchiveTV
//

import AVKit
import SwiftUI

/// The player's controls in a wide window, such as that of a phone on its side or of an iPad, in one row at the bottom. They can
/// do what the system's can in a narrow one, and go with the rest of the UI when the user taps the video.
///
/// There is one row for all pages. It stays in place while they move.
struct WidePlayerControls: View {
    let viewModel: QueueFeedViewModel
    @ObservedObject var slot: QueueSlot
    /// Where there is more room, as on an iPad.
    let isLarge: Bool
    @State private var remote: PlayerRemote
    @Environment(PlayerUIState.self) private var ui: PlayerUIState?

    init(viewModel: QueueFeedViewModel, slot: QueueSlot, isLarge: Bool = false) {
        self.viewModel = viewModel
        self.slot = slot
        self.isLarge = isLarge
        _remote = State(initialValue: PlayerRemote(viewModel))
    }

    var body: some View {
        let isEnabled = slot.isReady && slot.player != nil
        HStack(spacing: 0) {
            button(remote.isPlaying ? "Pause" : "Play", icon: remote.isPlaying ? "pause.fill" : "play.fill") {
                Task { await remote.playOrPause() }
            }
            button("Skip Back 10 Seconds", icon: "10.arrow.trianglehead.counterclockwise") { remote.skip(-10) }
            button("Skip Forward 10 Seconds", icon: "10.arrow.trianglehead.clockwise") { remote.skip(10) }
            TimeLine(viewModel: viewModel, slot: slot, remote: remote)
                .font(.system(size: isLarge ? 15 : 13).monospacedDigit())
                .padding(.horizontal, 8)
            button(remote.isMuted ? "Unmute" : "Mute", icon: remote.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                remote.toggleSound()
            }
            speedMenu
            RoutePicker(tint: isEnabled ? .white : .gray)
                .frame(width: 44, height: 44)
        }
        .foregroundStyle(isEnabled ? .white : .gray)
        .disabled(!isEnabled)
        // Not only disabled: a player behind another one, or behind a text field, would take the key away
        .background { if ui?.covers.isEmpty != false, !viewModel.isShowingPresetSelection { keys } }
        // The row has no room for larger ones
        .dynamicTypeSize(.large)
        .onChange(of: slot.player.map(ObjectIdentifier.init), initial: true) { remote.follow(slot.player) }
    }

    /// What a keyboard does. These buttons are never seen, and work while the UI is hidden.
    private var keys: some View {
        Group {
            key("Play or Pause", .space) { Task { await remote.playOrPause() } }
            key("Skip Back 10 Seconds", .leftArrow) { remote.skip(-10) }
            key("Skip Forward 10 Seconds", .rightArrow) { remote.skip(10) }
            key("Next Video", .downArrow) { viewModel.showNextVideo() }
            key("Previous Video", .upArrow) { viewModel.showPreviousVideo() }
            // On top of a list, the system closes the player instead
            key("Show Controls", .escape) { ui?.show() }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func key(_ name: LocalizedStringKey, _ key: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(name) {
            // Such as while a video is trimmed
            if !viewModel.feedQueue.isPaused { action() }
        }
        .keyboardShortcut(key, modifiers: [])
    }

    private func button(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: isLarge ? 22 : 20))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private var speedMenu: some View {
        let name = PlayerRemote.speeds.first { $0.rate == remote.speed }?.localizedNumericName ?? "\(remote.speed.formatted())×"
        return Menu {
            Picker("Playback Speed", selection: Binding(get: { remote.speed }, set: { remote.setSpeed($0) })) {
                ForEach(PlayerRemote.speeds, id: \.rate) { Text($0.localizedNumericName).tag($0.rate) }
            }
        } label: {
            Text(name)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .frame(width: 52, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Playback Speed")
        .accessibilityValue(name)
    }
}

/// The time, how far the video is, and its length. The only part that follows the clock.
private struct TimeLine: View {
    let viewModel: QueueFeedViewModel
    let slot: QueueSlot
    let remote: PlayerRemote

    @Environment(\.isEnabled) private var isEnabled
    @State private var drag: TimeLineDrag?
    @GestureState private var isTouching = false

    var body: some View {
        // Read in any case, or nothing would bring the clock back after a swipe away and back. While another video is on
        // screen, the time does not come from the clock.
        let _ = viewModel.playbackManager.player
        let time = viewModel.time(of: slot) ?? VideoTime(current: 0, duration: 0)
        // A video that cannot be played may have a place to start at, but no length
        let place = isEnabled || time.duration > 0 ? time.current : 0
        let current = drag?.fraction.map { $0 * time.duration } ?? remote.target ?? place
        HStack(spacing: 10) {
            Text(VideoTime.text(current))
            bar(time.duration > 0 ? min(max(0, current / time.duration), 1) : 0, duration: time.duration)
            Text(VideoTime.text(time.duration))
        }
        .lineLimit(1)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(VideoTime.text(current)) of \(VideoTime.text(time.duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: remote.skip(10)
            case .decrement: remote.skip(-10)
            @unknown default: break
            }
        }
        .onChange(of: isTouching) { _, isTouching in
            // The system can take the touch away, and then the gesture never ends
            if !isTouching { DispatchQueue.main.async { drag = nil } }
        }
    }

    private func bar(_ fraction: Double, duration: Double) -> some View {
        GeometryReader { place in
            let width = place.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.35)).frame(height: 4)
                Capsule().frame(width: width * fraction, height: 4)
                Circle().frame(width: 14, height: 14).offset(x: (width - 14) * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouching) { _, state, _ in state = true }
                    .onChanged { value in
                        drag = (drag ?? TimeLineDrag()).moved(to: value.location.x / max(1, width), by: value.translation)
                    }
                    .onEnded { value in
                        let end = (drag ?? TimeLineDrag()).moved(to: value.location.x / max(1, width), by: value.translation)
                        if isEnabled, let fraction = end.fraction { remote.seek(to: fraction * duration) }
                        drag = nil
                    }
            )
        }
        .frame(height: 44)
    }
}

/// A finger on the time line. When it goes up or down it swipes the page, and the video stays where it is.
struct TimeLineDrag: Equatable {
    private enum Direction { case along, across }
    private var direction: Direction?
    /// Where the finger is, from 0 to 1. Nil when it is on its way up or down.
    private(set) var fraction: Double?

    func moved(to place: Double, by distance: CGSize) -> Self {
        var next = self
        if direction == nil, max(abs(distance.width), abs(distance.height)) > 8 {
            next.direction = abs(distance.width) >= abs(distance.height) ? .along : .across
        }
        next.fraction = next.direction == .across ? nil : min(max(0, place), 1)
        return next
    }
}

/// The system's AirPlay button.
private struct RoutePicker: UIViewRepresentable {
    let tint: UIColor

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.activeTintColor = .systemBlue
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) { view.tintColor = tint }
}
