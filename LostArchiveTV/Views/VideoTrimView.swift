import SwiftUI
import AVFoundation

/// The screen for choosing and saving a clip.
struct VideoTrimView: View {
    // Observed here directly. Inside another object, its errors and progress would not reach the screen.
    @StateObject private var viewModel: VideoTrimViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// On a phone on its side, or in a low window of an iPad, where the sheet can have any size.
    @State private var isLow = false
    @State private var isAskingToDiscard = false
    @State private var link = TrimGestureLink()
    
    init(videoURL: URL, currentTime: CMTime, duration: CMTime) {
        _viewModel = StateObject(wrappedValue: VideoTrimViewModel(
            assetURL: videoURL, currentPlaybackTime: currentTime, duration: duration
        ))
    }
    
    var body: some View {
        ZStack {
            // Background
            Color.black.edgesIgnoringSafeArea(.all)
            
            // Main content
            Group {
                if viewModel.isSaving {
                    // Saving progress view
                    VStack {
                        Text("Saving trimmed video")
                            .foregroundColor(.white)
                            .font(.headline)
                            .padding(.bottom, 10)
                        
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(1.5)
                            .padding(.bottom, 20)
                        
                        Text("This will only take a moment")
                            .foregroundColor(.white.opacity(0.7))
                            .font(.caption)
                    }
                } else if viewModel.isLoading {
                    // Loading progress view
                    VStack {
                        Text("Preparing video for trimming")
                            .foregroundColor(.white)
                            .font(.headline)
                            .padding(.bottom, 10)

                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(1.5)
                            .padding(.bottom, 20)

                        Text("This will only take a moment")
                            .foregroundColor(.white.opacity(0.7))
                            .font(.caption)
                    }
                } else {
                    Group {
                        if isLow { wideLayout } else { tallLayout }
                    }
                    .contentShape(Rectangle())
                    .trimStripGestures(link)
                    .onAppear { link.viewModel = viewModel }
                }
            }
        }
        .alert(viewModel.failure?.title ?? "", isPresented: isShowingFailure, presenting: viewModel.failure) { failure in
            switch failure.step {
            case .opening:
                Button("Close") { dismiss() }
            case .saving:
                Button("Try Again") { save() }
                Button("Cancel", role: .cancel) {}
            case .photoAccess:
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { failure in
            Text(failure.message)
        }
        .alert("Video Saved", isPresented: .constant(viewModel.isSaved)) {
            Button("OK") { dismiss() }
        } message: {
            Text("Your trimmed video has been successfully saved to Photos!")
        }
        .onGeometryChange(for: Bool.self) { Self.isLow($0.size.height) } action: { isLow = $0 }
        .task { await viewModel.prepareForTrimming() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { viewModel.pause() }
        }
        // A clip that is being saved still needs the file, and a selection is easily lost by a swipe that was meant for the strip
        .interactiveDismissDisabled(viewModel.isSaving || viewModel.timeline.hasChanges)
        // The sheet can also be swiped away
        .onDisappear { viewModel.prepareForDismissal() }
    }
    
    static func isLow(_ height: CGFloat) -> Bool { height < 500 }
    
    private var isShowingFailure: Binding<Bool> {
        Binding(get: { viewModel.failure != nil }, set: { if !$0 { viewModel.failure = nil } })
    }
    
    private func save() {
        Task { await viewModel.saveTrimmedVideo() }
    }
    
    // MARK: - Layouts
    
    private var tallLayout: some View {
        VStack(spacing: 0) {
            HStack {
                cancelButton
                Spacer()
                Text("Adjust clip")
                    .foregroundStyle(.white)
                    .fontWeight(.semibold)
                Spacer()
                saveButton
            }
            .lineLimit(1)
            // Like the bars of the system. Larger letters would cut off the words.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            
            video
            
            TrimInfoRow(timeline: viewModel.timeline)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)
            TrimTimelineView(viewModel: viewModel, reach: 16, link: link)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            HStack {
                Color.clear.frame(width: 44, height: 44)
                Spacer()
                playButton
                Spacer()
                zoomButton
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }
    
    /// On its side a phone has little height, and the video gets nearly all of it.
    private var wideLayout: some View {
        VStack(spacing: 0) {
            video
                .overlay(alignment: .topLeading) { cancelButton.buttonStyle(OverVideoStyle()).padding(6) }
                .overlay(alignment: .topTrailing) { saveButton.buttonStyle(OverVideoStyle()).padding(6) }
            TrimInfoRow(timeline: viewModel.timeline)
                .padding(.horizontal, 52)
                .padding(.vertical, 4)
            HStack(alignment: .top, spacing: 8) {
                playButton
                TrimTimelineView(viewModel: viewModel, reach: 4, link: link)
                zoomButton
            }
            .padding(.bottom, 6)
        }
    }
    
    private struct OverVideoStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(6)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
        }
    }
    
    // MARK: - Parts
    
    private var video: some View {
        TrimVideoView(player: viewModel.player) { [viewModel] in viewModel.togglePlayback() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The play button does the same
            .accessibilityHidden(true)
            .layoutPriority(1)
    }
    
    private var cancelButton: some View {
        Button {
            if viewModel.timeline.hasChanges { isAskingToDiscard = true } else { dismiss() }
        } label: {
            barLabel("Cancel")
        }
        .foregroundStyle(.white)
        // Not a confirmation dialog: iOS leaves "Keep Editing" out of that
        .alert("Discard Changes?", isPresented: $isAskingToDiscard) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your selection will be lost.")
        }
    }
    
    private var saveButton: some View {
        Button { save() } label: { barLabel("Save") }
            .fontWeight(.semibold)
            .foregroundStyle(viewModel.failure?.step == .opening ? .gray : .yellow)
            .disabled(viewModel.failure?.step == .opening)
    }
    
    /// The words alone are a small thing to hit.
    private func barLabel(_ name: LocalizedStringKey) -> some View {
        Text(name)
            .frame(minWidth: 44, minHeight: isLow ? nil : 44)
            .contentShape(Rectangle())
    }
    
    private var playButton: some View {
        iconButton(viewModel.isPlaying ? "Pause" : "Play", icon: viewModel.isPlaying ? "pause.fill" : "play.fill") { viewModel.togglePlayback() }
            .accessibilityIdentifier("trim.play")
    }
    
    private var zoomButton: some View {
        let timeline = viewModel.timeline
        return iconButton(timeline.isWhole ? "Zoom In" : "Show Whole Video",
                          icon: timeline.isWhole ? "plus.magnifyingglass" : "minus.magnifyingglass") { viewModel.toggleZoom() }
            .accessibilityIdentifier("trim.zoom")
            // A very short video is always shown as a whole. The room stays, so that nothing moves.
            .opacity(timeline.canZoom ? 1 : 0)
            .disabled(!timeline.canZoom)
    }
    
    private func iconButton(_ name: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .accessibilityShowsLargeContentViewer {
            Image(systemName: icon)
            Text(name)
        }
    }
}
