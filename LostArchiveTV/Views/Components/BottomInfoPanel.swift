import SwiftUI

struct BottomInfoPanel: View {
    let title: String?
    let collection: String?
    let description: String?
    let identifier: String?
    let filename: String?
    let currentTime: Double?
    let duration: Double
    let totalFiles: Int?
    /// The feed's videos, for the buffer display.
    let queue: PlaybackQueue

    var body: some View {
        VStack {
            Spacer()

            // Bottom overlay with title and description
            VStack(alignment: .leading, spacing: 8) {
                // Video metadata (title, collection, description, filename)
                VideoMetadataView(
                    title: title,
                    collection: collection,
                    description: description,
                    identifier: identifier,
                    filename: filename,
                    currentTime: currentTime,
                    duration: duration.isFinite ? duration : 0,
                    totalFiles: totalFiles
                )
                .id(duration) // Force view refresh when duration updates

                // Buffering indicators with swipe hint below
                VStack(spacing: 12) {
                    if PlaybackPreferences.shared.showBufferIndicators {
                        QueueBufferIndicator(queue: queue)
                            .padding(.leading, 20)
                            .padding(.trailing, 80) // Leave space for right-side buttons
                    }

                    Text("Swipe up for next video")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                }
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    gradient: Gradient(colors: [.clear, .black.opacity(0.7)]),
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }
}
