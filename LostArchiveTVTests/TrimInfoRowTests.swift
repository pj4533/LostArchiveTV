//
//  TrimInfoRowTests.swift
//  LostArchiveTVTests
//

import SwiftUI
import Testing
@testable import LATV

@MainActor
struct TrimInfoRowTests {
    /// With large letters and hundredths, "1:44:11.391:00.80 selected1:45:12.20" stood there.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [false, true])
    func times_neverTouchEachOther(size: DynamicTypeSize, isPlayheadDragged: Bool) throws {
        // Arrange - three hours, as close as it gets
        var timeline = TrimTimeline(duration: 10_800, selection: 6251.39...6312.2)
        timeline.resting = TimelineViewport(lower: 6250, upper: 6255.6)
        if isPlayheadDragged {
            timeline.touchBegan(x: 200, at: 0)
            _ = timeline.touchMoved(x: 210, at: 0.1)
            #expect(timeline.dragged == .playhead)
        }
        #expect(timeline.step == 0.01)

        // Act - 370 points, as on an iPhone 18 Pro
        let renderer = ImageRenderer(content: TrimInfoRow(timeline: timeline).frame(width: 370).background(.black).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)

        // Assert - three texts with room between them. The space between two words is smaller, or the second word is left out.
        let gaps = try emptyColumns(image)
        #expect(gaps.filter { $0 >= 7 }.count == 2, "\(gaps)")
    }

    /// How wide the dark stretches between the letters are
    private func emptyColumns(_ image: CGImage) throws -> [Int] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let isLit = (0..<image.width).map { x in (0..<image.height).contains { pixels[$0 * image.width + x] > 60 } }
        let first = try #require(isLit.firstIndex(of: true)), last = try #require(isLit.lastIndex(of: true))
        return isLit[first...last].split(separator: true).map(\.count)
    }
}
