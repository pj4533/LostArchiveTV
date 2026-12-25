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
    let accessibility: VideoAccessibility
    let isTitleFocused: AccessibilityFocusState<Bool>.Binding

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    var body: some View {
        if PlayerLayout.isWide(verticalSizeClass) { sidePanel } else { bottomPanel }
    }
    
    private func metadata(isInPanel: Bool, details: VideoDetails = .all) -> some View {
        // Video metadata (title, collection, description, filename)
        VideoMetadataView(
            title: title,
            collection: collection,
            description: description,
            identifier: identifier,
            filename: filename,
            currentTime: currentTime,
            duration: duration.isFinite ? duration : 0,
            totalFiles: totalFiles,
            isInPanel: isInPanel,
            details: details,
            accessibility: accessibility,
            isTitleFocused: isTitleFocused
        )
    }
    
    private var swipeHint: some View {
        Text("Swipe up for next video")
            .font(.caption)
            .foregroundColor(.white.opacity(0.7))
            .frame(maxWidth: .infinity)
            .accessibilityRepresentation {
                HStack {
                    Button("Previous Video") { accessibility.previous?() }
                        .disabled(accessibility.previous == nil)
                    Button("Next Video") { accessibility.next?() }
                        .disabled(accessibility.next == nil)
                }
            }
    }
    
    /// On the right of the video, left of the buttons.
    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            metadata(isInPanel: true)
                .frame(maxHeight: .infinity, alignment: .top)
            if PlaybackPreferences.shared.showBufferIndicators {
                QueueBufferIndicator(queue: queue)
            }
            swipeHint
        }
        // Larger letters would leave a word or two of each line
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.leading, 12)
        .padding(.vertical, 8)
        .frame(width: PlayerLayout.panelWidth - PlayerLayout.buttonColumnWidth)
        .padding(.trailing, PlayerLayout.buttonColumnWidth)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    
    private var bottomPanel: some View {
        GeometryReader { page in
            // As much as fits below the picture, starting with what matters least
            ViewThatFits(in: .vertical) {
                ForEach(VideoDetails.allCases.reversed(), id: \.self) { bottomPanel($0) }
            }
            .frame(maxHeight: PlayerLayout.detailsHeight(in: page.size), alignment: .bottom)
            .frame(width: page.size.width, height: page.size.height, alignment: .bottom)
        }
    }

    private func bottomPanel(_ details: VideoDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            metadata(isInPanel: false, details: details)

            // Buffering indicators with swipe hint below
            VStack(spacing: 12) {
                if PlaybackPreferences.shared.showBufferIndicators {
                    QueueBufferIndicator(queue: queue)
                        .padding(.leading, 20)
                        .padding(.trailing, 80) // Leave space for right-side buttons
                }

                swipeHint
                    // On one line between the edges and the buttons
                    .lineLimit(1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.5 : 1)
                    .padding(.horizontal, 60)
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
