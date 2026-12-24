import SwiftUI
import OSLog
import AVFoundation

struct TrimDownloadView<Provider: VideoProvider & ObservableObject>: View {
    @ObservedObject var provider: Provider
    var onDownloadComplete: (URL?) -> Void
    var videoURL: URL? // Add videoURL parameter for direct file access

    @State private var isDownloading = true
    @State private var downloadProgress: Float = 0
    @State private var error: String? = nil

    // Get the current identifier directly from provider
    private var currentIdentifier: String? {
        return provider.currentIdentifier
    }

    // Logger for debugging
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "trimming")
    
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
                    
                    if isDownloading {
                        Circle()
                            .trim(from: 0, to: CGFloat(downloadProgress))
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 60, height: 60)
                            .rotationEffect(.degrees(-90))
                    }
                    
                    // Show error icon if there's an error
                    if let _ = error {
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
                if let errorMessage = error {
                    Text("Download Failed")
                        .font(.headline)
                        .foregroundColor(.white)
                    
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal)
                } else {
                    Text("Preparing for trim...")
                        .font(.headline)
                        .foregroundColor(.white)
                }
                
                // Cancel button - smaller and less prominent
                Button(action: {
                    // Dismiss view and return to main player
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
        // Ends with the view. A download that went on after Cancel used to open the trim view later, by itself.
        .task { await downloadVideoForTrimming() }
    }
    
    private func downloadVideoForTrimming() async {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("trim_\(UUID().uuidString)")
            .appendingPathExtension("mp4")
        do {
            let source = try await sourceURL()
            logger.debug("Downloading for trimming: \(source.lastPathComponent)")
            try await download(source, to: file)
            guard !Task.isCancelled else { return try FileManager.default.removeItem(at: file) }
            onDownloadComplete(file)
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Download for trimming failed: \(error.localizedDescription)")
            self.error = error.localizedDescription
            isDownloading = false
        }
    }

    /// The file that is playing, or else the first playable one of the item.
    private func sourceURL() async throws -> URL {
        if let videoURL { return videoURL }
        guard let identifier = currentIdentifier else { throw TrimDownloadError.noVideo }
        let archiveService = ArchiveService()
        let metadata = try await archiveService.fetchMetadata(for: identifier)
        guard let file = await archiveService.findPlayableFiles(in: metadata).first,
              let url = await archiveService.getFileDownloadURL(for: file, identifier: identifier) else {
            throw TrimDownloadError.noVideo
        }
        return url
    }

    private func download(_ url: URL, to destination: URL) async throws {
        var request = URLRequest(url: url)
        if EnvironmentService.shared.hasArchiveCookie {
            request.setValue(EnvironmentService.shared.archiveCookie, forHTTPHeaderField: "Cookie")
        }
        let observer = DownloadProgressObserver { fraction in
            Task { @MainActor in downloadProgress = Float(fraction) }
        }
        let (file, response) = try await URLSession.shared.download(for: request, delegate: observer)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) {
            throw TrimDownloadError.badStatus(status)
        }
        try FileManager.default.moveItem(at: file, to: destination)
        let size = try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? UInt64 ?? 0
        if size == 0 { throw TrimDownloadError.emptyFile }
    }
}

private enum TrimDownloadError: LocalizedError {
    case noVideo, badStatus(Int), emptyFile

    var errorDescription: String? {
        switch self {
        case .noVideo: "No video selected for trimming"
        case .badStatus(let status): "Download failed with HTTP status: \(status)"
        case .emptyFile: "Downloaded file is empty"
        }
    }
}

/// Reports how far a download is, from 0 to 1.
private final class DownloadProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [onProgress] progress, _ in
            onProgress(progress.fractionCompleted)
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
