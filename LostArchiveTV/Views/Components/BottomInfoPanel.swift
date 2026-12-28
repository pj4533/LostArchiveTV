import SwiftUI

struct BottomInfoPanel: View {
    let title: String?
    let collection: String?
    let description: String?
    let identifier: String?
    let filename: String?
    let time: () -> VideoTime?
    let totalFiles: Int?
    /// The feed's videos, for the buffer display.
    let queue: PlaybackQueue
    let accessibility: VideoAccessibility
    let isTitleFocused: AccessibilityFocusState<Bool>.Binding
    /// For a wide window.
    var insets = PlayerInsets()
    var hasBackButton = false
    /// The middle of the picture has a text about the video, which the details must not cover.
    var isBesideStatus = false

    @Environment(\.playerShape) private var shape
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    var body: some View {
        if shape.isWide { widePanel } else { bottomPanel }
    }
    
    private func metadata(isInPanel: Bool, details: VideoDetails = .all) -> some View {
        // Video metadata (title, collection, description, filename)
        VideoMetadataView(
            title: title,
            collection: collection,
            description: description,
            identifier: identifier,
            filename: filename,
            time: time,
            totalFiles: totalFiles,
            isInPanel: isInPanel,
            isLarge: shape.isRoomy,
            details: details,
            accessibility: accessibility,
            isTitleFocused: isTitleFocused
        )
    }
    
    private var swipeHint: some View {
        Text("Swipe up for next video")
            .font(shape.isRoomy ? .footnote : .caption)
            .foregroundColor(.white.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: shape.isWide ? .leading : .center)
            .accessibilityRepresentation {
                HStack {
                    Button("Previous Video") { accessibility.previous?() }
                        .disabled(accessibility.previous == nil)
                    Button("Next Video") { accessibility.next?() }
                        .disabled(accessibility.next == nil)
                }
            }
    }
    
    /// On the video: at the top left, or with more room at the bottom left.
    private var widePanel: some View {
        GeometryReader { page in
            let place = PlayerLayout.wide(in: page.size, insets: insets, hasBackButton: hasBackButton, isBesideStatus: isBesideStatus).details
            // As much as fits above the player's controls
            ViewThatFits(in: .vertical) {
                ForEach(VideoDetails.allCases.reversed(), id: \.self) { widePanel($0) }
            }
            // Larger letters would leave a word or two of each line
            .dynamicTypeSize(...(shape.isRoomy ? DynamicTypeSize.accessibility1 : .xxLarge))
            .frame(width: place.width, height: place.height, alignment: shape.isRoomy ? .bottomLeading : .topLeading)
            .offset(x: place.minX, y: place.minY)
            // A tap on a text counts as one on the video. VoiceOver does not need this for its actions.
            .allowsHitTesting(false)
        }
    }
    
    private func widePanel(_ details: VideoDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            metadata(isInPanel: true, details: details)
            if PlaybackPreferences.shared.showBufferIndicators {
                QueueBufferIndicator(queue: queue)
            }
            swipeHint
        }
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
