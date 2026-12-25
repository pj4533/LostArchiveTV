import SwiftUI
import AVFoundation
import AVKit

/// The screen for choosing and saving a clip.
struct VideoTrimView: View {
    // Observed here directly. Inside another object, its errors and progress would not reach the screen.
    @StateObject private var viewModel: VideoTrimViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    
    init(videoURL: URL, currentTime: CMTime, duration: CMTime) {
        _viewModel = StateObject(wrappedValue: VideoTrimViewModel(
            assetURL: videoURL, currentPlaybackTime: currentTime, duration: duration
        ))
    }
    
    private let thumbnailHeight: CGFloat = 50
    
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
                    VStack(spacing: 0) {
                        // Top toolbar
                        HStack {
                            Button("Cancel") {
                                dismiss()
                            }
                            .foregroundColor(.white)
                            
                            Spacer()
                            
                            Text("Adjust clip")
                                .foregroundColor(.white)
                                .fontWeight(.semibold)
                            
                            Spacer()
                            
                            Button("Save") {
                                save()
                            }
                            .foregroundColor(.white)
                            .disabled(viewModel.failure?.step == .opening)
                        }
                        .lineLimit(1)
                        // Like the bars of the system. Larger letters would cut off the words.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding()
                        
                        Spacer()
                        
                        // Simple video player with ZStack for stable layout
                        ZStack {
                            VideoPlayer(player: viewModel.player)

                            // Play button overlay with opacity change to prevent layout shifts
                            Button(action: {
                                viewModel.togglePlayback()
                            }) {
                                ZStack {
                                    Circle()
                                        .fill(Color.black.opacity(0.3))
                                        .frame(width: 80, height: 80)

                                    Image(systemName: viewModel.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                        .font(.system(size: 50))
                                        .foregroundColor(.white)
                                        .shadow(radius: 3)
                                }
                            }
                            .accessibilityLabel(viewModel.isPlaying ? "Pause" : "Play")
                            .opacity(viewModel.shouldShowPlayButton ? 1.0 : 0.0)
                            .animation(.easeInOut(duration: 0.2), value: viewModel.shouldShowPlayButton)
                        }
                        // Before the empty space around it, which is scarce when the phone is on its side
                        .layoutPriority(1)
                        
                        Spacer()
                        
                        // Duration text
                        HStack {
                            Text(formatTime(viewModel.startTrimTime.seconds))
                                .font(.caption)
                                .foregroundColor(.white)
                            
                            Spacer()
                            
                            Text("\(formatDuration(from: viewModel.startTrimTime, to: viewModel.endTrimTime)) selected")
                                .font(.footnote)
                                .foregroundColor(.white)
                            
                            Spacer()
                            
                            Text(formatTime(viewModel.endTrimTime.seconds))
                                .font(.caption)
                                .foregroundColor(.white)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .padding(.horizontal)
                        .padding(.bottom, 4)
                        
                        // Timeline view
                        GeometryReader { geo in
                            TimelineView(viewModel: viewModel, timelineWidth: geo.size.width)
                        }
                        .frame(height: thumbnailHeight)
                        .padding(.horizontal)
                        .padding(.bottom, 30)
                        .padding(.top, 10)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.shouldShowPlayButton = true
                    }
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
        .task { await viewModel.prepareForTrimming() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { viewModel.pause() }
        }
        // A clip that is being saved still needs the file
        .interactiveDismissDisabled(viewModel.isSaving)
        // The sheet can also be swiped away
        .onDisappear { viewModel.prepareForDismissal() }
    }
    
    private var isShowingFailure: Binding<Bool> {
        Binding(get: { viewModel.failure != nil }, set: { if !$0 { viewModel.failure = nil } })
    }
    
    private func save() {
        Task { await viewModel.saveTrimmedVideo() }
    }
    
    // Formatter utilities
    private func formatTime(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", minutes, secs)
    }
    
    private func formatDuration(from start: CMTime, to end: CMTime) -> String {
        let durationSeconds = end.seconds - start.seconds
        return "\(String(format: "%.1f", durationSeconds))s"
    }
}
