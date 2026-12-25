import Testing
import SwiftUI
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct BufferingIndicatorTests {
    
    /// There is a bar for the next video only when there is a next video. The colours are in `BufferDisplayTests`.
    @Test
    func nextVideoBar_isShownOnlyWhenThereIsANextVideo() async throws {
        let single = try await renderedHeight(["a"])
        let double = try await renderedHeight(["a", "b"])
        
        #expect(single > 0)
        #expect(double > single)
    }
    
    private func renderedHeight(_ names: [String]) async throws -> CGFloat {
        let library = Library(good: URL(fileURLWithPath: "/dev/null"), Dictionary(uniqueKeysWithValues: names.map { ($0, .never) }))
        let queue = makeQueue(ListFeedSource(items: { identifiers(names) }), library)
        queue.start()
        defer { queue.endSession() }
        await eventually("on screen") { queue.current != nil && (queue.next != nil) == (names.count > 1) }
        return try #require(ImageRenderer(content: QueueBufferIndicator(queue: queue).frame(width: 300)).uiImage).size.height
    }
}
}
