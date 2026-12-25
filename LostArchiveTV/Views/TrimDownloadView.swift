import SwiftUI

struct TrimDownloadView<Provider: VideoControlProvider>: View {
    @ObservedObject var provider: Provider
    var onDownloadComplete: (URL?) -> Void
    var videoURL: URL? // Add videoURL parameter for direct file access

    @StateObject private var download = TrimDownloadViewModel()
    
    var body: some View {
        // Simple transparent modal overlay with progress indicator
        ZStack {
            // Semi-transparent background
            Color.black.opacity(0.7)
                .edgesIgnoringSafeArea(.all)
            
            // Container with rounded corners
            VStack(spacing: 16) {
                // Download progress indicator
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.3), lineWidth: 4)
                        .frame(width: 60, height: 60)
                    
                    if download.errorMessage == nil {
                        Circle()
                            .trim(from: 0, to: CGFloat(download.progress))
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 60, height: 60)
                            .rotationEffect(.degrees(-90))
                    }
                    
                    // Show error icon if there's an error
                    if download.errorMessage != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.red)
                    } else {
                        // Download icon
                        Image(systemName: "arrow.down")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 70, height: 70)
                
                // Status text
                if let errorMessage = download.errorMessage {
                    Text("Download Failed")
                        .font(.headline)
                        .foregroundColor(.white)
                    
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal)
                } else {
                    Text("Preparing for trim...")
                        .font(.headline)
                        .foregroundColor(.white)
                }
                
                if download.errorMessage != nil {
                    Button("Try Again") { download.retry() }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                }
                
                // Cancel button - smaller and less prominent
                Button(action: {
                    // Stop the download, dismiss the view and return to the main player
                    download.cancel()
                    onDownloadComplete(nil)
                }) {
                    Text("Cancel")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                        .background(Color.gray.opacity(0.3))
                        .cornerRadius(8)
                }
                .padding(.top, 8)
            }
            .padding(24)
            .background(Color.black.opacity(0.7))
            .cornerRadius(16)
            .shadow(radius: 10)
        }
        .onAppear {
            // Start downloading when view appears
            download.start(identifier: provider.currentIdentifier, videoURL: videoURL) { file in
                onDownloadComplete(file)
            }
        }
        .onDisappear {
            // The sheet can also be swiped away
            download.cancel()
        }
    }
}

#Preview {
    TrimDownloadView(
        provider: VideoPlayerViewModel(favoritesManager: FavoritesManager()),
        onDownloadComplete: { _ in },
        videoURL: URL(string: "https://example.com/video.mp4")
    )
}
