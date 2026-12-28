//
//  PictureShapesTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import AVKit
import Foundation
import os
import SwiftUI
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
/// The black bars of a film, from the queue to the screen. Issue #216.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct PictureShapesTests {
    /// The Archive's small pictures of every film, from a server on this device.
    private struct Smalls {
        let server: LocalServer
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let broken = OSAllocatedUnfairLock(initialState: false)
        nonisolated static let names = (0..<12).map { "film.thumbs/film_\(String(format: "%06d", $0 * 30 + 1)).jpg" }

        /// - Parameter picture: by its number.
        init(_ picture: (Int) -> BarredPicture?) async throws {
            var files: [String: Data] = [:]
            for (index, name) in Self.names.enumerated() { files[String(name.split(separator: "/")[1])] = try picture(index)?.small(keepsShape: true) }
            server = try await LocalServer { [files, asked, broken] request in
                let name = String(request.target.split(separator: "/").last ?? "")
                asked.withLock { $0.append(name) }
                if broken.withLock({ $0 }) { return .init(status: 503) }
                return files[name].map { .init(body: $0) } ?? .init(status: 404)
            }
        }

        @MainActor func shapes() -> PictureShapes {
            PictureShapes { [url = server.url] in try await StillFrameLoader.data(from: url.appendingPathComponent($0.lastPathComponent)) }
        }
    }

    nonisolated private static func video(_ id: String, file: ArchiveFile = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil), url: URL,
                              hasSmalls: Bool = true) -> CachedVideo {
        let small = hasSmalls ? Smalls.names.map { ArchiveFile(name: $0, format: "Thumbnail", size: nil, length: nil, original: file.name) } : []
        return CachedVideo(identifier: id, collection: "test", metadata: ArchiveMetadata(files: [file] + small, metadata: nil), mp4File: file, videoURL: url,
                           asset: AVURLAsset(url: url), startPosition: 5, addedToFavoritesAt: nil, totalFiles: 1)
    }

    @MainActor private struct Scene {
        let queue: PlaybackQueue
        // The servers end with these
        let films: FilmScene, smalls: Smalls
        func end() { queue.endSession() }
    }

    /// A list of thirty films that all look like `picture`.
    private func scene(_ picture: BarredPicture, _ smalls: Smalls, method: PlaybackMethod = .direct, hasSmalls: Bool = true) async throws -> Scene {
        let films = try await FilmScene(content: Data(contentsOf: try await picture.film())), url = try films.web.url()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let source = method == .direct ? PlaybackSource.direct(file: file, url: url, download: url)
            : .stored(file: file, method: method, mirrors: [url], download: url)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, method]
        configuration.shapes = smalls.shapes()
        // The converter makes one film after the other
        configuration.stallDeadline = 20
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers((0..<30).map { "film\($0)" }) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            ResolvedVideo(video: Self.video(descriptor.identifier.identifier, file: file, url: url, hasSmalls: hasSmalls), sources: [source])
        }
        return Scene(queue: queue, films: films, smalls: smalls)
    }

    nonisolated private static var methods: [PlaybackMethod] {
        #if canImport(Packager)
        [.direct, .indexed, .packagedCopy, .packagedConvert]
        #else
        [.direct, .indexed]
        #endif
    }

    @Test(arguments: methods)
    func theNextVideo_hasItsShapeBeforeTheLanding(method: PlaybackMethod) async throws {
        let smalls = try await Smalls { _ in .letterbox }
        let scene = try await scene(.letterbox, smalls, method: method)
        defer { scene.end() }
        let queue = scene.queue
        queue.start()

        await eventually("known", within: 40) { queue.ahead.first?.crop != nil }
        let next = try #require(queue.ahead.first), crop = try #require(next.crop)
        #expect(next.source?.method == method && next.attempts == 0)
        #expect(crop.x == 0 && abs(crop.y - 51.0 / 360) <= 2.01 / 360, "\(crop)")
        #expect(crop.y <= 53.0 / 360, "nothing of the picture is cut")

        queue.advance()
        #expect(queue.current === next && next.crop == crop)
        // Also the first one, which was on screen before anybody knew
        await eventually("the first") { queue.behind.last?.crop != nil }
    }

    @Test
    func aFilmWithoutBars_asksForNothing() async throws {
        let smalls = try await Smalls { _ in .whole }
        let scene = try await scene(.whole, smalls)
        defer { scene.end() }
        let queue = scene.queue
        queue.start()
        await eventually("ready") { queue.readyAhead(3) && queue.ahead.prefix(3).contains { $0.picture != nil } }
        await always("no crop and no request", for: 1) { queue.allSlots.allSatisfy { $0.crop == nil } && smalls.asked.withLock { $0.isEmpty } }
    }

    @Test
    func oneSmallPictureWithSomethingInTheBar_isEnoughForTheWholeFile() async throws {
        let smalls = try await Smalls { $0 == 4 ? .letterbox.with { $0.marks = [BarredPicture.text] } : .letterbox }
        let scene = try await scene(.letterbox, smalls)
        defer { scene.end() }
        let queue = scene.queue
        queue.start()
        await eventually("asked for") { smalls.asked.withLock { $0.count { $0 == "film_000121.jpg" } } >= 3 }
        await always("whole", for: 1) { queue.allSlots.allSatisfy { $0.crop == nil } }
    }

    @Test
    func aFilmWithoutSmallPictures_staysWhole() async throws {
        let smalls = try await Smalls { _ in .letterbox }
        let scene = try await scene(.letterbox, smalls, hasSmalls: false)
        defer { scene.end() }
        let queue = scene.queue
        queue.start()
        await eventually("ready") { queue.readyAhead(2) && queue.ahead.first?.picture != nil }
        await always("whole", for: 1) { queue.allSlots.allSatisfy { $0.crop == nil } }
        #expect(smalls.asked.withLock { $0.isEmpty })
    }

    // MARK: - One film

    private func slot(_ shapes: PictureShapes) throws -> QueueSlot {
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "film", collection: "test")), shapes: shapes)
        slot.video = Self.video("film", url: try #require(URL(string: "https://archive.org/download/film/film.mp4")))
        return slot
    }

    @Test
    func aServerThatDidNotAnswer_isAskedAgainWithTheNextPicture() async throws {
        let smalls = try await Smalls { _ in .letterbox }
        smalls.broken.withLock { $0 = true }
        let slot = try slot(smalls.shapes())
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("asked") { smalls.asked.withLock { $0.count } == 8 }
        await always("no proof", for: 0.5) { slot.crop == nil }

        smalls.broken.withLock { $0 = false }
        slot.picture = try BarredPicture.letterbox.with { $0.light = 100 }.jpeg()
        await eventually("proven") { slot.crop != nil }
        let asked = smalls.asked.withLock { $0 }
        #expect(asked.count == 16 && Set(asked).count == 8)
        #expect(Set(asked).isSuperset(of: ["film_000001.jpg", "film_000031.jpg", "film_000331.jpg"]), "the opening and the end")
    }

    /// The crop belongs to the file, whoever has it, and ends when a picture says otherwise.
    @Test
    func theShape_isThatOfTheFile_andCanEnd() async throws {
        let smalls = try await Smalls { _ in .letterbox }, shapes = smalls.shapes()
        let slot = try slot(shapes)
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("proven") { slot.crop != nil }

        let again = try self.slot(shapes)
        #expect(again.crop == slot.crop, "known at once")
        let copy = ArchiveFile(name: "other.mp4", format: "h.264", size: nil, length: nil)
        again.video = Self.video("film", file: copy, url: try #require(URL(string: "https://archive.org/download/film/other.mp4")))
        #expect(again.crop == nil, "another copy can have other bars")

        slot.picture = try BarredPicture.letterbox.with { $0.marks = [BarredPicture.text] }.jpeg()
        await eventually("whole again") { slot.crop == nil }
        #expect(smalls.asked.withLock { $0.count } == 8, "nothing is loaded twice")
    }

    @Test
    func aRow_learnsTheShapeBeforeTheTap() async throws {
        let smalls = try await Smalls { _ in .letterbox }, shapes = smalls.shapes()
        let web = try await RangeServer(try Data(contentsOf: try await BarredPicture.letterbox.film()), pace: 600_000), url = try web.url()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil), video = Self.video("film", file: file, url: url)
        let rows = RowPreparer(lookUp: { _ in ResolvedVideo(video: video, sources: [.direct(file: file, url: url, download: url)]) })
        rows.shapes = shapes
        rows.rowAppeared(ArchiveIdentifier(identifier: "film", collection: "test"))
        await eventually("known") { shapes.crop(of: video) != nil }
        rows.isSuspended = true
        #expect(smalls.asked.withLock { $0.count } == 8 && web.sentBytes > 0)
    }

    // MARK: - On screen

    /// The lit part of a page, in points.
    private func picture(on page: CGSize, isWide: Bool, crop: Bool = true, _ film: BarredPicture = .letterbox) async throws -> CGRect {
        let smalls = try await Smalls { _ in crop ? film : nil }, slot = try slot(smalls.shapes())
        slot.picture = try film.jpeg()
        if crop { await eventually("known") { slot.crop != nil && !smalls.asked.withLock { $0.isEmpty } } }
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: page)
        window.traitOverrides.verticalSizeClass = isWide ? .compact : .regular
        // Not the current one, so that nothing lies on it
        let view = QueueVideoView(slot: slot, isCurrent: false, controls: .none, insets: PlayerInsets(leading: 62, trailing: 62), queue: queue, canTryAnother: false)
        let ui = PlayerUIState()
        ui.canHide = true
        ui.toggle()
        window.rootViewController = UIHostingController(rootView: view.environment(ui).ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }

        var found: CGRect?
        for _ in 0..<100 where found == nil {
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: page, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            guard let pixels = image.cgImage.flatMap({ PixelBlock($0) }), let bars = PictureBars(pixels) else { continue }
            found = CGRect(x: bars[.left] * page.width, y: bars[.top] * page.height, width: (1 - bars[.left] - bars[.right]) * page.width,
                           height: (1 - bars[.top] - bars[.bottom]) * page.height)
        }
        return try #require(found)
    }

    @Test
    func onItsSide_aWidePictureHasTheWholeWidth() async throws {
        let page = CGSize(width: 874, height: 402)
        let large = try await picture(on: page, isWide: true)
        #expect(large.minX < 1 && large.maxX > 873)
        #expect(abs(large.height - 874 * 254 / 640) < 3, "\(large) is all of it")
        // Without a proof as before
        let whole = try await picture(on: page, isWide: true, crop: false)
        #expect(abs(whole.width - 402 * 16 / 9) < 2)
        // A film that is wide itself, also next to the camera
        let wide = BarredPicture(file: CGSize(width: 854, height: 364), picture: CGRect(x: 0, y: 0, width: 854, height: 364))
        #expect(try await picture(on: page, isWide: true, crop: false, wide).width > 872)
    }

    /// The system player of an upright page under a status bar and a tab bar, with the page laid out at several heights: the pages
    /// of a feed are laid out above and below the screen, and UIKit does not look again when they are moved onto it.
    /// - Returns: for each height, where the player's view is on the page and the safe area that the system lays its controls out in.
    private func systemPlayer(on page: CGSize, crop: Bool, at heights: [CGFloat], _ film: BarredPicture) async throws -> [(frame: CGRect, safe: UIEdgeInsets)] {
        let smalls = try await Smalls { _ in crop ? film : nil }, slot = try slot(smalls.shapes())
        slot.picture = try film.jpeg()
        if crop { await eventually("known") { slot.crop != nil && !smalls.asked.withLock { $0.isEmpty } } }
        slot.player = AVPlayer()
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: page)
        window.traitOverrides.verticalSizeClass = .regular
        defer { window.isHidden = true }

        var found: [(frame: CGRect, safe: UIEdgeInsets)] = []
        for height in heights {
            let video = QueueVideoView(slot: slot, isCurrent: false, controls: .active, insets: PlayerInsets(bottom: 83), queue: queue, canTryAnother: false)
            let root = UIHostingController(rootView: video.environment(PlayerUIState()).offset(y: height).ignoresSafeArea())
            root.additionalSafeAreaInsets = UIEdgeInsets(top: 20, left: 0, bottom: 83, right: 0)
            window.rootViewController = root
            window.isHidden = false
            var player: AVPlayerViewController?
            await eventually("built") {
                window.layoutIfNeeded()
                player = Self.descendants(of: root).lazy.compactMap { $0 as? AVPlayerViewController }.first
                return player?.viewIfLoaded?.window != nil
            }
            let view = try #require(player?.view)
            // On the page, whatever its height
            found.append((view.convert(view.bounds, to: nil).offsetBy(dx: 0, dy: -height), view.safeAreaInsets))
        }
        return found
    }

    private static func descendants(of controller: UIViewController) -> [UIViewController] {
        controller.children.flatMap { [$0] + descendants(of: $0) }
    }

    /// The time line of the system is where it is for every film, and clear of the play button: 83 points above the lower edge of
    /// the square, which the view of a film with bars at its sides does not reach.
    @Test
    func upright_theSystemsControlsKeepTheirPlace_whereverThePageWasLaidOut() async throws {
        let page = CGSize(width: 402, height: 729), square = PlayerLayout.videoFrame(in: page, isWide: false)
        // On screen, below it, above it, and half under the tab bar
        let heights: [CGFloat] = [0, 729, -729, 250]
        let film = BarredPicture.whole.with { $0.picture = CGRect(x: 80, y: 0, width: 480, height: 360) }

        for player in try await systemPlayer(on: page, crop: false, at: heights, film) {
            #expect(abs(player.frame.minY - square.minY) < 1 && abs(player.frame.height - square.height) < 1, "\(player.frame)")
            #expect(player.safe == UIEdgeInsets(top: 0, left: 0, bottom: 83, right: 0))
        }
        for player in try await systemPlayer(on: page, crop: true, at: heights, film) {
            #expect(abs(player.frame.height - 400 * 3 / 4) < 4 && abs(player.frame.midY - square.midY) < 1, "\(player.frame)")
            // Above the lower edge of the square, as for the whole file
            #expect(abs(player.frame.maxY - player.safe.bottom - (square.maxY - 83)) < 1, "\(player)")
            #expect(player.safe.top == 0 && player.safe.left == 0 && player.safe.right == 0)
        }
    }

    @Test
    func upright_barsAtTheSidesGo() async throws {
        let film = BarredPicture.whole.with { $0.picture = CGRect(x: 80, y: 0, width: 480, height: 360) }, page = CGSize(width: 402, height: 729)
        let large = try await picture(on: page, isWide: false, film), whole = try await picture(on: page, isWide: false, crop: false, film)
        #expect(large.width > 398 && abs(large.height - 400 * 3 / 4) < 4 && abs(large.midY - whole.midY) < 1)
        #expect(abs(whole.width - 301) < 3)
    }
}
}
