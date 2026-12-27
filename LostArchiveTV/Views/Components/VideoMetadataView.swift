import SwiftUI
import AVFoundation
import OSLog

struct VideoMetadataView: View {
    let title: String?
    let collection: String?
    let description: String?
    let identifier: String?
    let filename: String?
    let time: () -> VideoTime?
    var totalFiles: Int? = nil
    /// In a narrow panel beside the video: more lines, and no buttons to keep clear of.
    var isInPanel = false
    var details = VideoDetails.all
    let accessibility: VideoAccessibility
    let isTitleFocused: AccessibilityFocusState<Bool>.Binding
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title ?? identifier ?? "Unknown Title")
                .font(.headline)
                .foregroundColor(.white)
                .lineLimit(isInPanel ? 3 : 1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(accessibility.state())
                // VoiceOver's own gesture for the next or previous of something: swipe up or down on it
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: accessibility.next?()
                    case .decrement: accessibility.previous?()
                    @unknown default: break
                    }
                }
                .accessibilityFocused(isTitleFocused)
            
            if let collection = collection, details >= .collection {
                Text("Collection: \(collection)")
                    .font(.footnote)
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(1)
            }
            
            if let filename = filename, details >= .file {
                if let totalFiles = totalFiles, totalFiles > 1 {
                    Text("\(totalFiles) Files: \(filename)")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                        // Removed noisy logging
                        .id("\(totalFiles)_\(filename)") // Force refresh when either totalFiles or filename changes
                } else {
                    Text("File: \(filename)")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                        // Removed noisy logging
                        .id("\(totalFiles ?? 0)_\(filename)") // Force refresh when either totalFiles or filename changes
                }
            }
            
            if details >= .time { VideoTimeText(time: time) }
            
            if details.descriptionLines > 0 {
                Text(description ?? "Internet Archive random video clip")
                    .font(.subheadline)
                    .foregroundColor(.gray)
                    .lineLimit(isInPanel ? nil : details.descriptionLines)
                    .fixedSize(horizontal: false, vertical: !isInPanel)
            }
        }
        .padding(.horizontal, isInPanel ? 0 : 20)
        .padding(.vertical, isInPanel ? 0 : 15)
        .padding(.trailing, isInPanel ? 0 : 60) // Make room for the buttons on the right
    }
}

/// A place in a video, in seconds.
struct VideoTime {
    let current: Double
    let duration: Double
}

/// The only text that changes while a video plays. A view of its own, so that nothing else is laid out again for it.
private struct VideoTimeText: View {
    let time: () -> VideoTime?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let time = time() {
            Text("Time: \(formatTime(time.current)) / \(formatTime(time.duration))")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 1)
                // Smaller only when it is too wide
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        // Check for invalid values (NaN or infinity)
        guard !seconds.isNaN && !seconds.isInfinite else {
            return "0:00"
        }
        
        // Convert to positive value and round to nearest second
        let totalSeconds = Int(max(0, seconds.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}
