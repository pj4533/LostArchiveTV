//
//  PlayerLayoutTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import SwiftUI
import Testing
import UIKit
@testable import LATV

/// Issue #167: on its side, a phone showed the video 116 points high.
struct PlayerLayoutTests {
    /// An iPhone on its side: the window, the inset on both sides, and what the system takes at the bottom with and without a tab bar.
    struct Phone: Sendable {
        let size: CGSize
        let side: CGFloat
        let bottoms: [CGFloat]
        static let all = [Phone(size: CGSize(width: 667, height: 375), side: 0, bottoms: [49, 0]),
                          Phone(size: CGSize(width: 874, height: 402), side: 62, bottoms: [64, 20]),
                          Phone(size: CGSize(width: 956, height: 440), side: 62, bottoms: [64, 20])]
    }

    /// Issues #212 and #216: one pair of edges is always reached. That `QueueVideoView` asks for it like this is in `PictureShapesTests`.
    @Test(arguments: Phone.all, [4.0 / 3, 16.0 / 9, 2.39])
    func sideways_theVideoIsAsLargeAsTheScreen(phone: Phone, shape: Double) {
        let frame = PlayerLayout.videoFrame(in: phone.size, isWide: true, sideMargin: 0)
        let film = AVMakeRect(aspectRatio: CGSize(width: shape, height: 1), insideRect: frame)
        #expect(frame == CGRect(origin: .zero, size: phone.size))
        #expect(abs(film.height - phone.size.height) < 0.01 || abs(film.width - phone.size.width) < 0.01)
        // Next to the camera, whichever side it is on
        if shape < 1.8, phone.side > 0 { #expect(film.minX >= phone.side && film.maxX <= phone.size.width - phone.side) }
    }

    @Test(arguments: Phone.all, [false, true])
    func sideways_noPartOfTheUICoversAnother(phone: Phone, hasBackButton: Bool) {
        for bottom in phone.bottoms {
            for isBesideStatus in [false, true] {
                let insets = PlayerInsets(leading: phone.side, trailing: phone.side, bottom: bottom)
                let place = PlayerLayout.wide(in: phone.size, insets: insets, hasBackButton: hasBackButton, isBesideStatus: isBesideStatus)
                var parts = [place.details, place.buttons, place.controls]
                if hasBackButton { parts.append(CGRect(x: phone.side, y: 0, width: PlayerLayout.backButtonWidth, height: 56)) }

                let free = CGRect(x: phone.side, y: 0, width: phone.size.width - 2 * phone.side, height: phone.size.height - bottom)
                for (index, part) in parts.enumerated() {
                    #expect(free.contains(part))
                    #expect(parts[(index + 1)...].allSatisfy { !$0.intersects(part) })
                }
                #expect(place.buttons.height >= 7 * 44, "all buttons fit")
                #expect(place.controls.width >= 450 && place.controls.height == 44)
                #expect(place.details.height >= 120)
                if isBesideStatus { #expect(place.details.maxY < phone.size.height / 2 - 45) }
            }
        }
    }

    /// Of the panel on the picture. Larger letters leave something out instead.
    @MainActor
    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility5], Phone.all)
    func sideways_theDetailsStayInTheirPlace(letters: DynamicTypeSize, phone: Phone) throws {
        let insets = PlayerInsets(leading: phone.side, trailing: phone.side, bottom: phone.bottoms[0])
        let drawn = try #require(try Self.drawnDetails(page: phone.size, letters: letters, insets: insets))
        let place = PlayerLayout.wide(in: phone.size, insets: insets, hasBackButton: false).details
        #expect(place.insetBy(dx: -2, dy: -2).contains(drawn), "\(drawn) in \(place)")
        #expect(drawn.height > 100)
    }

    /// See `PlayerHost`.
    @Test
    func theSystemsTimeLine_isAsFarAboveTheSquare_inALowerView() {
        #expect(PlayerSurface.clearance(below: 83, raised: 0) == UIEdgeInsets(top: 0, left: 0, bottom: 83, right: 0))
        #expect(PlayerSurface.clearance(below: 83, raised: 50.5).bottom == 32.5)
        // A view that ends above the tab bar's height has nothing to keep clear of, and one that sticks out is not asked for more
        #expect(PlayerSurface.clearance(below: 83, raised: 120) == .zero)
        #expect(PlayerSurface.clearance(below: 34, raised: -10).bottom == 34)
        #expect(PlayerSurface.margin(isWide: true) == 0 && PlayerSurface.margin(isWide: false) > 83)
    }

    @Test
    func upright_theVideoStaysWhereItWas() {
        let frame = PlayerLayout.videoFrame(in: CGSize(width: 402, height: 729), isWide: false)
        #expect(frame == CGRect(x: 0, y: 93.5, width: 402, height: 402))
        // Too low for any video, but never less than nothing
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: false).height == 0)
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: true, sideMargin: 62).width == 0)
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
        try drawnDetails(page: page, letters: letters)?.minY
    }

    /// Where the panel draws anything visible. With `insets`, on a phone on its side.
    @MainActor
    private static func drawnDetails(page: CGSize, letters: DynamicTypeSize, insets: PlayerInsets? = nil) throws -> CGRect? {
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        // In a window, because on iOS 26 `ImageRenderer` leaves out the title, which can have the focus of VoiceOver
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: page)
        let host = UIHostingController(rootView: Panel(queue: queue, insets: insets ?? PlayerInsets()).environment(\.dynamicTypeSize, letters)
            .environment(\.verticalSizeClass, insets == nil ? .regular : .compact).ignoresSafeArea())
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
        // A phone on its side has none, and texts that let more of the picture through.
        let least = insets == nil ? 200 : 120
        let lit = alpha.indices.filter { alpha[$0] > least }
        let rows = lit.map { $0 / image.width }, columns = lit.map { $0 % image.width }
        guard let top = rows.min(), let bottom = rows.max(), let left = columns.min(), let right = columns.max() else { return nil }
        return CGRect(x: left, y: top, width: right + 1 - left, height: bottom + 1 - top)
    }

    private struct Panel: View {
        let queue: PlaybackQueue
        let insets: PlayerInsets
        @AccessibilityFocusState private var isTitleFocused: Bool

        var body: some View {
            BottomInfoPanel(title: "Manned Spacecraft Center Where Tomorrow Begins", collection: "avgeeks",
                            description: String(repeating: "Depicts the role of the NASA Manned Spacecraft Center. ", count: 5),
                            identifier: "id", filename: "manned_spacecraft_center.mp4", time: { VideoTime(current: 1470, duration: 1800) },
                            totalFiles: 1, queue: queue, accessibility: VideoAccessibility(state: "Playing"),
                            isTitleFocused: $isTitleFocused, insets: insets)
        }
    }
}
