import Testing
import SwiftUI
@testable import LATV

@MainActor
struct BufferingIndicatorTests {
    
    @Test(arguments: [
        (.unknown, .gray),
        (.empty, .red),
        (.critical, .red.opacity(0.8)),
        (.low, .orange),
        (.sufficient, .yellow),
        (.good, .green.opacity(0.7)),
        (.excellent, .green)
    ] as [(BufferState, Color)])
    func progressBarColor_matchesState(state: BufferState, expected: Color) {
        let bar = BufferingProgressBar(videoTitle: "T", bufferProgress: 0.5, bufferSeconds: 15, bufferState: state,
                                       isActivelyBuffering: false, bufferFillRate: 0, showReadinessMarker: true)
        
        #expect(bar.colorForState == expected)
    }
    
    /// The second bar needs both a monitor and a title.
    @Test(arguments: [
        (true, "Next", true),
        (true, nil, false),
        (false, "Next", false),
        (false, nil, false)
    ] as [(Bool, String?, Bool)])
    func nextVideoBar_isShownOnlyWhenThereIsANextVideo(hasMonitor: Bool, title: String?, expected: Bool) throws {
        let single = try renderedHeight(nextMonitor: nil, nextTitle: nil)
        
        let height = try renderedHeight(nextMonitor: hasMonitor ? BufferingMonitor() : nil, nextTitle: title)
        
        #expect((height > single) == expected)
    }
    
    private func renderedHeight(nextMonitor: BufferingMonitor?, nextTitle: String?) throws -> CGFloat {
        let view = BufferingIndicatorView(currentVideoMonitor: BufferingMonitor(), nextVideoMonitor: nextMonitor,
                                          currentVideoTitle: "Current", nextVideoTitle: nextTitle)
        return try #require(ImageRenderer(content: view.frame(width: 300)).uiImage).size.height
    }
}
