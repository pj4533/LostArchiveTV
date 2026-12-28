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

    /// In a player opened from a list, which has no tab bar, the heart lay on the menu of the time line.
    @Test(arguments: [(CGSize(width: 390, height: 844), 47.0, 34.0), (CGSize(width: 402, height: 874), 62, 34), (CGSize(width: 440, height: 956), 62, 34)])
    func upright_theSystemsTimeLine_isAboveTheHeart(screen: CGSize, top: CGFloat, indicator: CGFloat) {
        for (bottom, isHome) in [(indicator + 49, true), (indicator, false)] {
            let page = CGSize(width: screen.width, height: screen.height - top - bottom)
            let video = PlayerLayout.videoFrame(in: page, isWide: false), inset = PlayerLayout.systemControlsInset(in: page, bottom: bottom)
            #expect(video.maxY - inset <= page.height - 324 + 9.01, "the heart begins there")
            #expect(video.maxY - inset > video.midY + 79, "off the play button")
            if isHome { #expect(inset == bottom, "as before") }
        }
        // The lowest phone has no room for it
        #expect(PlayerLayout.systemControlsInset(in: CGSize(width: 375, height: 647), bottom: 0) == 0)
    }

    @Test
    func upright_theVideoStaysWhereItWas() {
        let frame = PlayerLayout.videoFrame(in: CGSize(width: 402, height: 729), isWide: false)
        #expect(frame == CGRect(x: 0, y: 93.5, width: 402, height: 402))
        // Too low for any video, but never less than nothing
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: false).height == 0)
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: true, sideMargin: 62).width == 0)
    }

    /// Before issue #215, the size class of the height decided. For a phone it gives the same.
    @Test
    func shape_followsTheWindow() {
        for phone in Phone.all {
            #expect(PlayerLayout.shape(of: phone.size) == .low)
            #expect(PlayerLayout.shape(of: CGSize(width: phone.size.height, height: phone.size.width)) == .upright)
        }
        for pad in Pad.all {
            #expect(PlayerLayout.shape(of: pad.size) == (pad.size.width > pad.size.height ? .broad : .tall))
        }
        // An iPad window can be low, narrow, or as small as this
        #expect(PlayerLayout.shape(of: CGSize(width: 792, height: 486)) == .low)
        for narrow in [CGSize(width: 403, height: 834), CGSize(width: 507, height: 1376), CGSize(width: 375, height: 486)] {
            #expect(PlayerLayout.shape(of: narrow) == .upright)
        }
    }

    // MARK: - iPad

    /// A window on an iPad: all of the screen both ways, or half of it.
    struct Pad: Sendable {
        let size: CGSize
        static let whole = [(744, 1133), (834, 1210), (1032, 1376)].flatMap { [Pad(size: CGSize(width: $0.0, height: $0.1)), Pad(size: CGSize(width: $0.1, height: $0.0))] }
        static let all = whole + [Pad(size: CGSize(width: 605, height: 834)), Pad(size: CGSize(width: 566, height: 744))]
        /// With the tab bar at the top, in a list's player, and with the tab bar at the bottom.
        static let insets = [PlayerInsets(top: 64, bottom: 20), PlayerInsets(top: 0, bottom: 20), PlayerInsets(top: 24, bottom: 64)]
    }

    /// Issue #215: the picture was 470 points wide on a screen of 1210. See also `anotherSize_keepsThePlayer`.
    @Test(arguments: Pad.whole, [4.0 / 3, 16.0 / 9, 9.0 / 16])
    func iPad_theVideoIsAsLargeAsTheWindow(pad: Pad, shape: Double) {
        let frame = PlayerLayout.videoFrame(in: pad.size, isWide: PlayerLayout.shape(of: pad.size).isWide)
        let film = AVMakeRect(aspectRatio: CGSize(width: shape, height: 1), insideRect: frame)
        #expect(film == AVMakeRect(aspectRatio: CGSize(width: shape, height: 1), insideRect: CGRect(origin: .zero, size: pad.size)))
        #expect(abs(film.width - pad.size.width) < 0.01 || abs(film.height - pad.size.height) < 0.01)
    }

    @Test(arguments: Pad.all, [false, true])
    func iPad_noPartOfTheUICoversAnother(pad: Pad, hasBackButton: Bool) {
        for insets in Pad.insets {
            for isBesideStatus in [false, true] {
                let place = PlayerLayout.wide(in: pad.size, insets: insets, hasBackButton: hasBackButton, isBesideStatus: isBesideStatus)
                var parts = [place.details, place.buttons, place.controls]
                if hasBackButton { parts.append(CGRect(x: 0, y: insets.top, width: PlayerLayout.backButtonWidth, height: 56)) }

                let free = CGRect(x: 0, y: insets.top, width: pad.size.width, height: pad.size.height - insets.top - insets.bottom)
                for (index, part) in parts.enumerated() {
                    #expect(free.contains(part))
                    #expect(parts[(index + 1)...].allSatisfy { !$0.intersects(part) })
                }
                #expect(place.buttons.height >= 7 * 44 + 6 * 12, "all buttons fit")
                #expect(place.controls.width >= 450 && place.details.width >= 460)
                #expect(place.details.height >= (isBesideStatus ? 150 : 200))
                if isBesideStatus { #expect(place.details.minY > pad.size.height / 2 + 45) }
            }
        }
    }

    /// Nothing but the settings and the way back is on or beside the picture, so it needs no darkening either.
    @Test(arguments: Pad.whole.filter { $0.size.width < $0.size.height })
    func uprightIPad_theUIIsBelowA4To3Picture(pad: Pad) {
        let insets = Pad.insets[0], picture = AVMakeRect(aspectRatio: CGSize(width: 4, height: 3), insideRect: CGRect(origin: .zero, size: pad.size))
        let place = PlayerLayout.wide(in: pad.size, insets: insets, hasBackButton: false)
        #expect(place.details.minY >= picture.maxY && place.buttons.maxY - 6 * 44 >= picture.maxY - 2)
        #expect(!PlayerLayout.coversThePicture(in: pad.size, insets: insets))
        #expect(PlayerLayout.coversThePicture(in: CGSize(width: pad.size.height, height: pad.size.width), insets: insets))
        #expect(PlayerLayout.coversThePicture(in: CGSize(width: 605, height: 834), insets: insets))
    }

    /// As the system gave them for a window on the desktop of an iPad, and for one that fills the screen.
    @Test
    func windowButtons_areNotTheRoundingOfTheCorner() {
        #expect(PlayerLayout.windowButtons(CGSize(width: 66, height: 53)) == 53)
        #expect(PlayerLayout.windowButtons(CGSize(width: 30, height: 30)) == 0 && PlayerLayout.windowButtons(.zero) == 0)
    }

    @MainActor
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], Pad.all)
    func iPad_theDetailsStayInTheirPlace(letters: DynamicTypeSize, pad: Pad) throws {
        let insets = Pad.insets[0]
        let drawn = try #require(try Self.drawnDetails(page: pad.size, letters: letters, insets: insets))
        let place = PlayerLayout.wide(in: pad.size, insets: insets, hasBackButton: false).details
        #expect(place.insetBy(dx: -2, dy: -2).contains(drawn), "\(drawn) in \(place)")
        #expect(drawn.height > 100 && drawn.maxY > place.maxY - 12, "just above the controls")
    }

    // MARK: - Small windows

    /// The pages of the smallest window of an iPad, with the tab bar and in a list's player, and of one that is a bit wider.
    private static let lowPages = [CGSize(width: 372, height: 411), CGSize(width: 372, height: 460), CGSize(width: 500, height: 445)]

    /// The picture was 131 points wide.
    @Test(arguments: lowPages, [4.0 / 3, 16.0 / 9])
    func smallestWindow_theVideoIsNearlyAsWide(page: CGSize, shape: Double) {
        let film = AVMakeRect(aspectRatio: CGSize(width: shape, height: 1), insideRect: PlayerLayout.videoFrame(in: page, isWide: false))
        #expect(film.width >= page.width * 0.7)
        #expect(film.minX >= 0 && film.maxX <= page.width - PlayerLayout.buttonColumnWidth, "beside the buttons")
        #expect(film.minY >= 44, "below the buttons of the window")
        #expect(film.maxY <= page.height - PlayerLayout.detailsHeight(in: page) + 0.01)
        #expect(PlayerLayout.detailsHeight(in: page) >= 120)
    }

    @MainActor
    @Test(arguments: lowPages, [DynamicTypeSize.large, .accessibility3])
    func smallestWindow_theDetailsStayBelowThePicture(page: CGSize, letters: DynamicTypeSize) throws {
        let top = try #require(try Self.topOfDetails(page: page, letters: letters))
        #expect(top >= page.height - PlayerLayout.detailsHeight(in: page) && top < page.height - 60)
    }

    /// An iPhone SE, also with its display zoomed, is the lowest phone. There everything is where it was.
    @Test(arguments: [CGSize(width: 320, height: 499), CGSize(width: 375, height: 598), CGSize(width: 440, height: 800)])
    func smallestWindow_isNoPhone(page: CGSize) {
        let side = min(page.width, page.height - 280)
        #expect(PlayerLayout.videoFrame(in: page, isWide: false)
                == CGRect(x: (page.width - side) / 2, y: 70 + (page.height - 280 - side) / 2, width: side, height: side))
    }

    // MARK: - Upright phones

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

    /// Where the panel draws anything visible. With `insets`, in a wide window.
    @MainActor
    private static func drawnDetails(page: CGSize, letters: DynamicTypeSize, insets: PlayerInsets? = nil) throws -> CGRect? {
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        // In a window, because on iOS 26 `ImageRenderer` leaves out the title, which can have the focus of VoiceOver
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: page)
        let host = UIHostingController(rootView: Panel(queue: queue, insets: insets ?? PlayerInsets()).environment(\.dynamicTypeSize, letters)
            .environment(\.playerShape, insets == nil ? .upright : PlayerLayout.shape(of: page)).ignoresSafeArea())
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
