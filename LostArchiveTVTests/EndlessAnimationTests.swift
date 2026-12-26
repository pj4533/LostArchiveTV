//
//  EndlessAnimationTests.swift
//  LostArchiveTVTests
//

import Accelerate
import AVKit
import OSLog
import SwiftUI
import Testing
import UIKit
import os
@testable import LATV

extension SideBySideSuites {
/// On one launch in ten, the home page slid to its place over and over. The coloured edge had begun its endless animation
/// with `withAnimation` at the moment in which the page got its size, so that change was repeated for ever too.
@MainActor
struct EndlessAnimationTests {
    /// When the screen gets its real size.
    enum Moment: CaseIterable {
        case inAppear, afterAppear
        /// Together with everything that was to happen within the first 30 ms.
        case afterBusyMoment
    }

    fileprivate static let sizes: [CGFloat] = [0, 200]

    /// A window in which `view` first has a size of `first`, and then the whole screen.
    fileprivate func open(_ view: some View, first: CGFloat, moment: Moment) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let screen = window.frame
        window.frame = CGRect(x: 0, y: 0, width: first, height: first)
        // Weak: otherwise the window keeps itself alive, and its animations go on during all later tests
        let host = UIHostingController(rootView: view.onAppear { [weak window] in
            switch moment {
            case .inAppear: window?.frame = screen
            case .afterAppear: DispatchQueue.main.async { window?.frame = screen }
            case .afterBusyMoment: break
            }
        })
        host.view.backgroundColor = .black
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        if moment == .afterBusyMoment {
            // What was due meanwhile runs just before the new size, without a frame between them
            Self.holdMainThread()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    window.frame = screen
                    continuation.resume()
                }
            }
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(window.frame == screen)
        return window
    }

    /// A hidden window goes on with its animations, so its views have to go too.
    fileprivate func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private static func holdMainThread() { Thread.sleep(forTimeInterval: 0.03) }

    private func players(in controller: UIViewController?) -> [AVPlayerViewController] {
        guard let controller else { return [] }
        return (controller as? AVPlayerViewController).map { [$0] } ?? controller.children.flatMap { players(in: $0) }
    }

    @Test(arguments: Moment.allCases, sizes)
    func home_comesToRest(moment: Moment, first: CGFloat) async throws {
        // Arrange
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let queue = makeQueue(countingSource(), library)
        defer { queue.endSession() }

        // Act
        let window = try await open(ContentView(homeQueue: queue), first: first, moment: moment)
        defer { close(window) }
        @MainActor func page() -> UIView? {
            players(in: window.rootViewController).first { $0.player != nil && $0.player === queue.current?.player }?.view
        }
        await eventually("on screen") { queue.isPlayingCurrent && page() != nil }
        try await Task.sleep(for: .seconds(0.5))

        // Assert
        let view = try #require(page())
        var places: Set<[Int]> = []
        for _ in 0..<30 {
            let place = view.convert(view.bounds, to: window)
            places.insert([place.minX, place.minY, place.width, place.height].map { Int($0.rounded()) })
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(places.count == 1, "still moving: \(places.sorted { $0[0] < $1[0] })")
        #expect(places.first?[0] == 0 && places.first?[2] == Int(window.bounds.width.rounded()))
    }

    @Test(arguments: Moment.allCases, sizes)
    func loadingIcon_turnsInItsPlace(moment: Moment, first: CGFloat) async throws {
        let window = try await open(LoadingView(), first: first, moment: moment)
        defer { close(window) }
        let pictures = try await film(window)
        let bounds = Set(pictures.map(\.lit))
        #expect(Set(pictures.map(\.pixels)).count > 20, "turns")
        #expect(bounds.allSatisfy { $0.width < 200 && $0.height < 300 }, "only the icon and the text")
        // The outline of the icon is round. Its edge can fall on either side of a pixel.
        for side in [bounds.map(\.minX), bounds.map(\.maxX), bounds.map(\.minY), bounds.map(\.maxY)] {
            #expect(try #require(side.max()) - (try #require(side.min())) <= 2, "stays")
        }
        #expect(abs(try #require(bounds.first).midX - window.bounds.midX) <= 2)
    }

    fileprivate struct Picture {
        let pixels: [UInt8]
        /// The part in which anything is visible.
        let lit: CGRect
        /// The mean of all pixels.
        let brightness: Float
    }

    /// What is on screen, 30 times within about two seconds.
    fileprivate func film(_ window: UIWindow) async throws -> [Picture] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = window.bounds.size, width = Int(size.width), height = Int(size.height)
        var pictures: [Picture] = []
        for _ in 0..<30 {
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            var pixels = [UInt8](repeating: 0, count: width * height)
            let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(try #require(image.cgImage), in: window.bounds)
            // Going through the pixels in Swift took longer than the pause between two pictures
            let levels = vDSP.integerToFloatingPoint(pixels, floatingPointType: Float.self)
            func isLit(from first: Int, step: Int, count: Int) -> Bool {
                var most: Float = 0
                levels.withUnsafeBufferPointer { if let base = $0.baseAddress { vDSP_maxv(base + first, step, &most, vDSP_Length(count)) } }
                return most > 24
            }
            let columns = (0..<width).filter { isLit(from: $0, step: width, count: height) }
            let rows = (0..<height).filter { isLit(from: $0 * width, step: 1, count: width) }
            let left = try #require(columns.first, "nothing on screen"), right = try #require(columns.last)
            let top = try #require(rows.first), bottom = try #require(rows.last)
            pictures.append(Picture(pixels: pixels, lit: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1),
                                    brightness: vDSP.mean(levels)))
            try await Task.sleep(for: .milliseconds(60))
        }
        return pictures
    }
}
}

extension SideBySideSuites {
/// The coloured edge. One after the other, because all borders of the app report where they are drawn to the same place.
@MainActor
@Suite(.serialized)
struct EndlessEdgeTests {
    private let base = EndlessAnimationTests()

    @Test(arguments: EndlessAnimationTests.Moment.allCases, EndlessAnimationTests.sizes)
    func edge_pulsesRoundTheWholeScreen(moment: EndlessAnimationTests.Moment, first: CGFloat) async throws {
        let window = try await base.open(RetroEdgePreloadIndicator(state: .preloading), first: first, moment: moment)
        defer { base.close(window) }
        let (pictures, drawn) = try await filmBorders(window)
        let brightness = pictures.map(\.brightness)
        #expect(try #require(brightness.max()) > (try #require(brightness.min())) * 1.3, "pulses")
        expectOnScreenEdge(pictures, in: window)
        #expect(drawn == [window.bounds.size], "a border of an earlier size goes on")
    }

    /// The pictures, and the size of each border that was drawn meanwhile, seen or not.
    private func filmBorders(_ window: UIWindow) async throws -> ([EndlessAnimationTests.Picture], drawn: Set<CGSize>) {
        let drawn = OSAllocatedUnfairLock(initialState: Set<CGSize>())
        EdgeBorder.onDraw.withLock { $0 = { size in drawn.withLock { _ = $0.insert(size) } } }
        defer { EdgeBorder.onDraw.withLock { $0 = nil } }
        let pictures = try await base.film(window)
        return (pictures, drawn.withLock { $0 })
    }

    private func expectOnScreenEdge(_ pictures: [EndlessAnimationTests.Picture], in window: UIWindow) {
        for picture in pictures {
            #expect(picture.lit.minX <= 3 && picture.lit.minY <= 3)
            #expect(picture.lit.maxX >= window.bounds.width - 3 && picture.lit.maxY >= window.bounds.height - 3)
        }
    }

    /// The window turns to the side while the border pulses, with and without the animation of a rotation.
    @Test(arguments: [false, true])
    func edge_followsANewSize(animated: Bool) async throws {
        // Arrange
        let window = try await base.open(RetroEdgePreloadIndicator(state: .preloading), first: 200, moment: .afterAppear)
        defer { base.close(window) }
        let turned = CGRect(x: 0, y: 0, width: window.frame.height, height: window.frame.width)

        // Act
        UIView.animate(withDuration: animated ? 0.3 : 0) {
            window.frame = turned
            window.layoutIfNeeded()
        }
        try await Task.sleep(for: .seconds(1))

        // Assert
        let (pictures, drawn) = try await filmBorders(window)
        expectOnScreenEdge(pictures, in: window)
        #expect(drawn == [turned.size], "a border of an earlier size goes on")
    }

    private final class EdgeModel: ObservableObject { @Published var state = PreloadingState.preloading }

    private struct Edge: View {
        @ObservedObject var model: EdgeModel
        var body: some View { RetroEdgePreloadIndicator(state: model.state) }
    }

    /// The next video can be ready in the moment in which the border appears, or later.
    @Test(arguments: [true, false])
    func edge_isStillWhenTheNextVideoIsReady(atOnce: Bool) async throws {
        // Arrange
        let model = EdgeModel()
        let view = Edge(model: model).onAppear { if atOnce { model.state = .preloaded } }
        let window = try await base.open(view, first: 200, moment: .afterAppear)
        defer { base.close(window) }

        // Act
        if !atOnce {
            model.state = .preloaded
            try await Task.sleep(for: .seconds(1.5))
        }

        // Assert
        let (pictures, drawn) = try await filmBorders(window)
        #expect(drawn.isEmpty, "something still moves behind the green border")
        #expect(Set(pictures.map(\.pixels)).count == 1)
        expectOnScreenEdge(pictures, in: window)
    }

    /// CoreGraphics reports each invalid number. The border drew itself without a size, for ever.
    @Test(arguments: EndlessAnimationTests.Moment.allCases)
    func edge_withoutASizeDrawsNothing(moment: EndlessAnimationTests.Moment) async throws {
        let start = Date.now
        let window = try await base.open(RetroEdgePreloadIndicator(state: .preloading), first: 0, moment: moment)
        defer { base.close(window) }
        // Away from the main thread, and only the lines in question: this process has written very many by now
        let messages = try await Task.detached {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            return try store.getEntries(at: store.position(date: start), matching: NSPredicate(format: "composedMessage CONTAINS 'invalid numeric value'"))
                .filter { $0.date >= start }.map(\.composedMessage)
        }.value
        #expect(messages.isEmpty)
    }

    @Test(arguments: [0, 1, 4, 9, 9.5, 200] as [CGFloat])
    func borderPath_hasOnlyValidNumbers(side: CGFloat) {
        let path = DeviceScreenShape.borderPath(in: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: 62, lineWidth: 4.5)
        #expect(path.isEmpty == (side <= 9))
        path.forEach { element in
            let points: [CGPoint] = switch element {
            case .move(let end), .line(let end): [end]
            case .quadCurve(let end, let control): [end, control]
            case .curve(let end, let control1, let control2): [end, control1, control2]
            case .closeSubpath: []
            }
            #expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }
    }
}
}
