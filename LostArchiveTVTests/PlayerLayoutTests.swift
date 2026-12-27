//
//  PlayerLayoutTests.swift
//  LostArchiveTVTests
//

import SwiftUI
import Testing
import UIKit
@testable import LATV

/// Issue #167: on its side, a phone showed the video 116 points high.
struct PlayerLayoutTests {
    /// Pages of an iPhone SE, 18 Pro and 18 Pro Max on their sides, without the safe areas.
    @Test(arguments: [CGSize(width: 667, height: 326), CGSize(width: 750, height: 338), CGSize(width: 832, height: 376)], [false, true])
    func sideways_theVideoGetsTheRoom(page: CGSize, hasBackButton: Bool) {
        let frame = PlayerLayout.videoFrame(in: page, isWide: true, hasBackButton: hasBackButton)
        let film = min(frame.height, frame.width * 3 / 4)
        #expect(film > page.height * 0.8)
        #expect(frame.maxX <= page.width - PlayerLayout.panelWidth, "clear of the details")
        #expect(frame.minX >= (hasBackButton ? PlayerLayout.backButtonWidth : 0))
        #expect(page.height >= 7 * 44, "all buttons fit")
    }

    @Test
    func upright_theVideoStaysWhereItWas() {
        let frame = PlayerLayout.videoFrame(in: CGSize(width: 402, height: 729), isWide: false, hasBackButton: true)
        #expect(frame == CGRect(x: 0, y: 93.5, width: 402, height: 402))
        // Too low for any video, but never less than nothing
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: false, hasBackButton: false).height == 0)
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: true, hasBackButton: true).width == 0)
    }

    @Test
    func onlyALowScreen_isWide() {
        #expect(PlayerLayout.isWide(.compact) && !PlayerLayout.isWide(.regular) && !PlayerLayout.isWide(nil))
    }

    /// Upright pages of an iPhone 18 Pro and an iPhone SE, above the tab bar.
    private static let uprightPages = [CGSize(width: 402, height: 729), CGSize(width: 375, height: 598)]

    /// With the largest letters, the details covered the lower half of the picture.
    @MainActor
    @Test(arguments: uprightPages, [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5])
    func upright_theDetailsStayBelowThePicture(page: CGSize, letters: DynamicTypeSize) throws {
        let top = try #require(try Self.topOfDetails(page: page, letters: letters))
        #expect(top >= page.height - PlayerLayout.detailsHeight(in: page))
        #expect(top < page.height - 100, "the title is still there")
    }

    /// The page as it is for most people: everything is told, as before.
    @MainActor
    @Test(arguments: uprightPages)
    func upright_normalLetters_leaveNothingOut(page: CGSize) throws {
        let top = try #require(try Self.topOfDetails(page: page, letters: .large))
        #expect(page.height - top > 185)
    }

    /// The highest line in which the panel draws anything visible.
    @MainActor
    private static func topOfDetails(page: CGSize, letters: DynamicTypeSize) throws -> CGFloat? {
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        // In a window, because on iOS 26 `ImageRenderer` leaves out the title, which can have the focus of VoiceOver
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: page)
        let host = UIHostingController(rootView: Panel(queue: queue).environment(\.dynamicTypeSize, letters)
            .environment(\.verticalSizeClass, .regular).ignoresSafeArea())
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let picture = UIGraphicsImageRenderer(size: page, format: format).image { host.view.layer.render(in: $0.cgContext) }
        let image = try #require(picture.cgImage)
        #expect(image.width == Int(page.width) && image.height == Int(page.height))
        var alpha = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(data: &alpha, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
        context.draw(image, in: CGRect(origin: .zero, size: page))
        // The first pixel row is the top. The dark background fades in below this.
        return alpha.firstIndex { $0 > 200 }.map { CGFloat($0 / image.width) }
    }

    private struct Panel: View {
        let queue: PlaybackQueue
        @AccessibilityFocusState private var isTitleFocused: Bool

        var body: some View {
            BottomInfoPanel(title: "Manned Spacecraft Center Where Tomorrow Begins", collection: "avgeeks",
                            description: String(repeating: "Depicts the role of the NASA Manned Spacecraft Center. ", count: 5),
                            identifier: "id", filename: "manned_spacecraft_center.mp4", time: { VideoTime(current: 1470, duration: 1800) },
                            totalFiles: 1, queue: queue, accessibility: VideoAccessibility(state: "Playing"),
                            isTitleFocused: $isTitleFocused)
        }
    }
}
