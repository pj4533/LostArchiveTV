//
//  EndlessAnimationTests.swift
//  LostArchiveTVTests
//

import AVKit
import SwiftUI
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
/// On one launch in ten, the home page slid to its place over and over. The coloured edge had begun its endless animation
/// with `withAnimation` at the moment in which the page got its size, so that change was repeated for ever too.
@MainActor
@Suite(.serialized)
struct EndlessAnimationTests {
    /// When the screen gets its real size.
    enum Moment: CaseIterable {
        case inAppear, afterAppear
        /// Together with everything that was to happen within the first 30 ms.
        case afterBusyMoment
    }

    private static let sizes: [CGFloat] = [0, 200]

    /// A window in which `view` first has a size of `first`, and then the whole screen.
    private func open(_ view: some View, first: CGFloat, moment: Moment) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let screen = window.frame
        window.frame = CGRect(x: 0, y: 0, width: first, height: first)
        let host = UIHostingController(rootView: view.onAppear {
            switch moment {
            case .inAppear: window.frame = screen
            case .afterAppear: DispatchQueue.main.async { window.frame = screen }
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
        defer { window.isHidden = true }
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
        defer { window.isHidden = true }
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

    @Test(arguments: Moment.allCases, sizes)
    func edge_pulsesRoundTheWholeScreen(moment: Moment, first: CGFloat) async throws {
        let window = try await open(RetroEdgePreloadIndicator(state: .preloading), first: first, moment: moment)
        defer { window.isHidden = true }
        let pictures = try await film(window)
        let brightness = pictures.map { picture in picture.pixels.reduce(0) { $0 + Int($1) } }
        #expect(Double(try #require(brightness.max())) > Double(try #require(brightness.min())) * 1.3, "pulses")
        for picture in pictures {
            #expect(picture.lit.minX <= 3 && picture.lit.minY <= 3)
            #expect(picture.lit.maxX >= window.bounds.width - 3 && picture.lit.maxY >= window.bounds.height - 3)
        }
    }

    private struct Picture {
        let pixels: [UInt8]
        /// The part in which anything is visible.
        let lit: CGRect
    }

    /// What is on screen, 30 times within about two seconds.
    private func film(_ window: UIWindow) async throws -> [Picture] {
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
            let lit = pixels.indices.filter { pixels[$0] > 24 }
            let columns = lit.map { $0 % width }
            let left = try #require(columns.min(), "nothing on screen"), right = try #require(columns.max())
            let top = try #require(lit.first) / width, bottom = try #require(lit.last) / width
            pictures.append(Picture(pixels: pixels, lit: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)))
            try await Task.sleep(for: .milliseconds(60))
        }
        return pictures
    }
}
}
