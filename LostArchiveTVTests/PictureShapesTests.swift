//
//  PictureShapesTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import AVKit
import Combine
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
        /// How many the film has.
        let count: Int
        nonisolated static func names(_ count: Int = 12) -> [String] {
            (0..<count).map { "film.thumbs/film_\(String(format: "%06d", $0 * 30 + 1)).jpg" }
        }

        /// - Parameter picture: by its number.
        init(_ count: Int = 12, _ picture: (Int) -> BarredPicture?) async throws {
            self.count = count
            var files: [String: Data] = [:]
            for (index, name) in Self.names(count).enumerated() { files[String(name.split(separator: "/")[1])] = try picture(index)?.small(keepsShape: true) }
            server = try await LocalServer { [files, asked, broken] request in
                let name = String(request.target.split(separator: "/").last ?? "")
                asked.withLock { $0.append(name) }
                if broken.withLock({ $0 }) { return .init(status: 503) }
                return files[name].map { .init(body: $0) } ?? .init(status: 404)
            }
        }

        @MainActor func shapes(pauses: [Duration] = []) -> PictureShapes {
            PictureShapes(pauses: pauses) { [url = server.url] in try await StillFrameLoader.data(from: url.appendingPathComponent($0.lastPathComponent)) }
        }
    }

    nonisolated private static func video(_ id: String, file: ArchiveFile = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil), url: URL,
                              smalls: Int = 12) -> CachedVideo {
        let small = Smalls.names(smalls).map { ArchiveFile(name: $0, format: "Thumbnail", size: nil, length: nil, original: file.name) }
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
            ResolvedVideo(video: Self.video(descriptor.identifier.identifier, file: file, url: url, smalls: hasSmalls ? smalls.count : 0), sources: [source])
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

    private func slot(_ shapes: PictureShapes, smalls: Int = 12) throws -> QueueSlot {
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "film", collection: "test")), shapes: shapes)
        slot.video = Self.video("film", url: try #require(URL(string: "https://archive.org/download/film/film.mp4")), smalls: smalls)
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
        await eventually("the others too") { smalls.asked.withLock { $0.count } == 20 }
        let asked = smalls.asked.withLock { $0 }
        #expect(Set(asked.prefix(8)) == Set(asked.dropFirst(8).prefix(8)) && Set(asked).count == 12 && asked.count == 20)
        #expect(Set(asked.prefix(8)).isSuperset(of: ["film_000001.jpg", "film_000031.jpg", "film_000331.jpg"]), "the opening and the end")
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
        #expect(smalls.asked.withLock { $0.count } == 12, "nothing is loaded twice")
    }

    /// A few small pictures did not show it: one line of a subtitle, or one scene in another shape.
    @Test(arguments: [BarredPicture.letterbox.with { $0.marks = [BarredPicture.text] }, .whole])
    func somethingBetweenTheFirstFew_isFound(odd: BarredPicture) async throws {
        let few = PictureShapes.smallPictures(of: Self.video("film", url: URL(fileURLWithPath: "/none"), smalls: 40)).few.map(\.lastPathComponent)
        let at = try #require((0..<40).first { !few.contains(String(Smalls.names(40)[$0].split(separator: "/")[1])) })
        let smalls = try await Smalls(40) { $0 == at ? odd : .letterbox }
        let slot = try slot(smalls.shapes(), smalls: 40)
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("all asked for") { smalls.asked.withLock { $0.count } == 40 }
        await eventually("whole") { slot.crop == nil }
        await always("for good", for: 0.5) { slot.crop == nil }
    }

    /// Eight small pictures from all over the film are enough. The others can only end it.
    @Test
    func theFirstFew_areEnough() async throws {
        let others = Set(PictureShapes.smallPictures(of: Self.video("film", url: URL(fileURLWithPath: "/none"), smalls: 40)).others.map(\.lastPathComponent))
        let isOpen = OSAllocatedUnfairLock(initialState: false), text = try BarredPicture.letterbox.with { $0.marks = [BarredPicture.text] }.small()
        let small = try BarredPicture.letterbox.small(), last = others.max()
        let shapes = PictureShapes { url in
            guard others.contains(url.lastPathComponent) else { return small }
            while !isOpen.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
            return url.lastPathComponent == last ? text : small
        }
        let slot = try slot(shapes, smalls: 40)
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("known while the others are on their way") { slot.crop != nil }
        isOpen.withLock { $0 = true }
        await eventually("one of them ends it") { slot.crop == nil }
        await always("for good", for: 0.3) { slot.crop == nil }
    }

    /// Issue #216: the network came back after more than a minute, and the film on screen was never asked about again.
    @Test
    func aLongTimeWithoutNetwork_isNotTheEnd() async throws {
        let smalls = try await Smalls { _ in .letterbox }, slot = try slot(smalls.shapes(pauses: [.milliseconds(20), .milliseconds(100)]))
        smalls.broken.withLock { $0 = true }
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("more often than there are pauses") { smalls.asked.withLock { $0.count } >= 40 }
        smalls.broken.withLock { $0 = false }
        await eventually("known without another picture") { slot.crop != nil }
    }

    /// Only 300 films are remembered. The crop of one that is still on screen has to end like any other.
    @Test
    func aFilmThatSomebodyHas_isNotForgotten() async throws {
        let smalls = try await Smalls { _ in .letterbox }, shapes = smalls.shapes(), slot = try slot(shapes)
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("known") { slot.crop != nil }
        let whole = try BarredPicture.whole.jpeg(), url = URL(fileURLWithPath: "/none")
        for number in 0..<310 { shapes.note(whole, of: Self.video("other\(number)", url: url)) }
        // They are measured one after the other
        shapes.note(try BarredPicture.letterbox.jpeg(), of: Self.video("last", url: url)) { true }
        await eventually("all measured", within: 40) { shapes.crop(of: Self.video("last", url: url)) != nil }
        let image = try BarredPicture.whole.image(), pixels = try #require(PixelBlock(image)), bars = try #require(PictureBars(pixels))
        slot.measured([bars], isAll: false)
        #expect(slot.crop == nil)
    }

    @Test
    func aLongFilm_isLookedAtEverywhere() {
        func numbers(_ count: Int) -> (few: [Int], all: [Int]) {
            let names = Smalls.names(count).map { String($0.split(separator: "/")[1]) }
            let chosen = PictureShapes.smallPictures(of: Self.video("film", url: URL(fileURLWithPath: "/none"), smalls: count))
            let few = chosen.few.compactMap { names.firstIndex(of: $0.lastPathComponent) }
            return (few, few + chosen.others.compactMap { names.firstIndex(of: $0.lastPathComponent) })
        }
        #expect(numbers(0).all.isEmpty && numbers(5).few == [0, 1, 2, 3, 4])
        #expect(numbers(25).few.count == 8 && numbers(25).all.sorted() == Array(0..<25))
        let long = numbers(278).all.sorted()
        #expect(long.count == 60 && Set(long).count == 60 && long.first == 0 && long.last == 277)
        #expect(zip(long, long.dropFirst()).allSatisfy { $1 - $0 <= 5 })
    }

    /// The queue prepares many films at the same moment.
    @Test
    func manyFilmsAtOnce_theNextOneIsNotTheLast() async throws {
        let smalls = try await Smalls(40) { _ in .letterbox }, url = smalls.server.url
        let shapes = PictureShapes {
            try await Task.sleep(for: .milliseconds(10))
            return try await StillFrameLoader.data(from: url.appendingPathComponent($0.lastPathComponent))
        }
        let picture = try BarredPicture.letterbox.jpeg()
        let slots = try (0..<8).map { number in
            let name = "film\(number)", slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: name, collection: "test")), shapes: shapes)
            slot.video = Self.video(name, url: try #require(URL(string: "https://archive.org/download/\(name)/film.mp4")), smalls: 40)
            return slot
        }
        // Somebody has flicked to the last one
        slots[7].distance = 0
        var order: [(slot: Int, asked: Int)] = []
        let subscriptions = slots.enumerated().map { number, slot in
            slot.$crop.compactMap { $0 }.sink { _ in order.append((number, smalls.asked.withLock { $0.count })) }
        }
        for slot in slots { slot.picture = picture }
        await eventually("all") { order.count == 8 }
        subscriptions.forEach { $0.cancel() }
        #expect(order.first.map { $0.asked < 160 } == true, "\(order)")
        #expect(order.prefix(4).contains { $0.slot == 7 }, "\(order)")
    }

    /// Somebody lands on a film while others are in the middle of theirs, from a slow server. And those that left the queue ask for no more.
    @Test
    func theFilmOnScreen_doesNotWaitForItsNeighbours() async throws {
        let asked = OSAllocatedUnfairLock(initialState: [String]()), small = try BarredPicture.letterbox.small()
        let shapes = PictureShapes { url in
            asked.withLock { $0.append(url.pathComponents.first { $0.hasPrefix("film") } ?? "") }
            try await Task.sleep(for: .milliseconds(40))
            return small
        }
        func slot(_ name: String) throws -> QueueSlot {
            let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: name, collection: "test")), shapes: shapes)
            slot.video = Self.video(name, url: try #require(URL(string: "https://archive.org/download/\(name)/film.mp4")), smalls: 40)
            return slot
        }
        let picture = try BarredPicture.letterbox.jpeg(), near = try slot("film1"), landed = try slot("film0")
        var gone: QueueSlot? = try slot("film2")
        near.distance = 1
        gone?.distance = 2
        near.picture = picture
        gone?.picture = picture
        await eventually("both load") { Set(asked.withLock { $0 }).count == 2 && asked.withLock { $0.count } > 8 }
        landed.distance = 0
        landed.picture = picture
        await eventually("on screen") { landed.crop != nil }
        #expect(asked.withLock { $0.count { $0 == "film2" } } < 40, "before the farther one was done, which had begun")

        gone = nil
        await eventually("then the next") { near.crop != nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked.withLock { $0.count { $0 == "film2" } } < 40, "for nobody")
    }

    /// One in a hundred requests fails on a weak connection, and a film needs all of its pictures.
    @Test
    func aSmallPictureThatFailed_isAskedForAgain() async throws {
        let failed = OSAllocatedUnfairLock(initialState: Set<URL>()), small = try BarredPicture.letterbox.small()
        let shapes = PictureShapes(pauses: [.milliseconds(50)]) { url in
            if url.lastPathComponent.hasSuffix("61.jpg"), failed.withLock({ $0.insert(url).inserted }) { throw URLError(.timedOut) }
            return small
        }
        let slot = try slot(shapes)
        slot.picture = try BarredPicture.letterbox.jpeg()
        await eventually("known without another picture") { slot.crop != nil }
        #expect(!failed.withLock { $0.isEmpty })
    }

    // MARK: - While somebody watches

    /// What the page of a playing film shows, without what the system does: how wide the film is drawn, in points.
    private func filmWidth(in screen: Screen) -> CGFloat? {
        guard let root = screen.window.rootViewController,
              let player = Self.descendants(of: root).lazy.compactMap({ $0 as? AVPlayerViewController }).first, let view = player.viewIfLoaded else { return nil }
        // What waits for the next frame is not on screen either
        screen.window.layoutIfNeeded()
        CATransaction.flush()
        // As it is drawn at this moment, in the middle of an animation too
        let layer = view.layer.presentation() ?? view.layer, window = screen.window.layer.presentation() ?? screen.window.layer
        // Its new size is not on screen yet
        guard layer.bounds.size == view.bounds.size else { return nil }
        let frame = layer.convert(layer.bounds, to: window), whole = min(frame.width, frame.height * 16 / 9), filled = max(frame.width, frame.height * 16 / 9)
        return player.videoGravity == .resizeAspectFill ? filled : whole
    }

    /// AVFoundation can move the video inside of its view as well, which `filmWidth` does not show: one that grows would become smaller first.
    private func movesInside(_ screen: Screen) -> Bool {
        func moves(_ layer: CALayer) -> Bool { (layer.sublayers ?? []).contains { $0.animationKeys()?.isEmpty == false || moves($0) } }
        let player = screen.window.rootViewController.flatMap { Self.descendants(of: $0).lazy.compactMap { $0 as? AVPlayerViewController }.first }
        return player?.viewIfLoaded.map { moves($0.layer) } == true
    }

    /// For a test that fails.
    private static func steps(_ widths: [CGFloat]) -> [Int] {
        widths.map { Int($0.rounded()) }.reduce(into: []) { steps, width in if steps.last != width { steps.append(width) } }
    }

    enum Opened: CaseIterable { case fromAList, firstOfTheLaunch }

    /// Issue #216. The picture is there, and the small ones come later. The films of `film` are 640 by 360.
    private func open(_ opened: Opened, _ film: BarredPicture, _ smalls: Smalls) async throws -> (queue: PlaybackQueue, end: () -> Void) {
        let shapes = smalls.shapes(pauses: [.milliseconds(100)])
        let web = try await RangeServer(Data(contentsOf: try await film.film())), url = try web.url()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let resolve: @Sendable (FeedDescriptor) async throws -> ResolvedVideo = { descriptor in
            ResolvedVideo(video: Self.video(descriptor.identifier.identifier, file: file, url: url), sources: [.direct(file: file, url: url, download: url)])
        }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.shapes = shapes
        configuration.stallDeadline = 20
        configuration.methods = [.direct]
        let connectivity = AsyncStream { $0.yield(NetworkConditions()) }, names = identifiers((0..<6).map { "film\($0)" })
        switch opened {
        case .fromAList:
            let model = SearchViewModel(favoritesManager: try .isolated(), configuration: configuration, connectivity: connectivity, resolve: resolve)
            model.rows.delay = 0.05
            model.rows.isThrottled = { false }
            model.rows.shapes = shapes
            model.searchResults = names.map { SearchResult(identifier: $0, score: 1, metadata: [:]) }
            model.rows.rowAppeared(names[1])
            await eventually("the row is ready") { model.rows.primedRows == ["film1"] && !smalls.asked.withLock { $0.isEmpty } }
            model.play(at: 1)
            #expect(model.feedQueue.current?.crop == nil)
            return (model.feedQueue, { _ = web; model.close() })
        case .firstOfTheLaunch:
            let queue = PlaybackQueue(source: ListFeedSource(items: { names }), configuration: configuration, connectivity: connectivity, resolve: resolve)
            queue.start()
            return (queue, { _ = web; queue.endSession() })
        }
    }

    /// - Returns: every width that the film had, from the moment when the small pictures can be had.
    private func widths(of slot: QueueSlot, in screen: Screen, _ smalls: Smalls) async throws -> [CGFloat] {
        await eventually("on screen") { slot.isReady && slot.player?.timeControlStatus == .playing && self.filmWidth(in: screen).map { abs($0 - 402) < 1 } == true }
        try await Task.sleep(for: .milliseconds(300))
        smalls.broken.withLock { $0 = false }
        var widths: [CGFloat] = []
        let end = Date().addingTimeInterval(8)
        while Date() < end, abs((widths.last ?? 0) - 531) > 4 {
            if let width = filmWidth(in: screen) { widths.append(width) }
            #expect(!movesInside(screen))
            try await Task.sleep(for: .milliseconds(5))
        }
        // And stays there
        for _ in 0..<60 {
            if let width = filmWidth(in: screen) { widths.append(width) }
            try await Task.sleep(for: .milliseconds(5))
        }
        return widths
    }

    @Test(arguments: Opened.allCases, [false, true])
    func aProofThatComesLate_letsThePictureGrowCalmly(opened: Opened, reducesMotion: Bool) async throws {
        let smalls = try await Smalls { _ in Self.pillarbox }
        smalls.broken.withLock { $0 = true }
        let (queue, end) = try await open(opened, Self.pillarbox, smalls)
        defer { end() }
        let slot = try #require(queue.current ?? queue.ahead.first)
        let screen = try Screen(Self.uprightPage, isWide: false, page(slot, isCurrent: true).environment(\._accessibilityReduceMotion, reducesMotion))
        defer { screen.close() }
        let widths = try await widths(of: slot, in: screen, smalls)
        #expect(slot.crop != nil && slot.isCropSeen && abs((widths.last ?? 0) - 531) < 4, "\(widths.last ?? 0)")
        #expect(zip(widths, widths.dropFirst()).allSatisfy { $1 - $0 > -0.5 }, "never smaller: \(Self.steps(widths))")
        let between = widths.count { $0 > 410 && $0 < 522 }
        #expect(reducesMotion ? between == 0 : between > 3, "\(Self.steps(widths))")
        #expect(slot.attempts == 0 && slot.player?.timeControlStatus == .playing)
    }

    /// The first look at the film finds a little more picture than the small ones showed. The picture grows all the same, to what is left.
    @Test
    func aCropThatTheFirstLookMakesSmaller_isUsedToo() async throws {
        let smalls = try await Smalls { _ in Self.pillarbox }
        smalls.broken.withLock { $0 = true }
        // Beside the picture, after the one that the film starts with
        let film = Self.pillarbox.with { $0.late = .init(mark: CGRect(x: 72, y: 0, width: 8, height: 360), from: 6) }
        let (queue, end) = try await open(.firstOfTheLaunch, film, smalls)
        defer { end() }
        let slot = try #require(queue.current ?? queue.ahead.first)
        let screen = try Screen(Self.uprightPage, isWide: false, page(slot, isCurrent: true))
        defer { screen.close() }
        var crops: [Double] = []
        let subscription = slot.$crop.sink { crops.append($0?.x ?? 0) }
        defer { subscription.cancel() }
        let widths = try await widths(of: slot, in: screen, smalls)
        let last = try #require(slot.crop).x
        #expect(last < 72.5 / 640 && (crops.max() ?? 0) > 75.0 / 640, "\(crops)")
        #expect(slot.isCropSeen && abs((widths.last ?? 0) - 402 / (1 - 2 * last)) < 4, "\(Self.steps(widths))")
    }

    /// A second server wins while the picture of the first is on screen. The new player has none yet, and its view is black.
    @Test
    func whenAnotherPlayerTakesOver_theStillIsThereAtOnce() async throws {
        let film = Self.pillarbox, smalls = try await Smalls { _ in nil }, slot = try slot(smalls.shapes())
        let player = AVPlayer(url: try await film.film())
        slot.state = .ready
        slot.picture = try film.jpeg()
        let screen = try Screen(Self.uprightPage, isWide: false, page(slot, isCurrent: true))
        defer { screen.close() }
        _ = try await screen.picture()
        slot.player = player
        let root = try #require(screen.window.rootViewController)
        await eventually("the player has its picture") { Self.descendants(of: root).contains { ($0 as? AVPlayerViewController)?.isReadyForDisplay == true } }
        try await Task.sleep(for: .milliseconds(300))
        await eventually("the still is gone") { !screen.fades() }
        slot.player = AVPlayer()
        for _ in 0..<10 {
            #expect(!screen.fades())
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(screen.lit() != nil)
    }

    /// No small picture shows the text, but the film does at this moment.
    @Test(arguments: Opened.allCases)
    func aTextInTheBar_keepsTheWholeFileOnScreen(opened: Opened) async throws {
        let smalls = try await Smalls { _ in Self.pillarbox }
        smalls.broken.withLock { $0 = true }
        // After the picture that the film starts with
        let film = Self.pillarbox.with { $0.late = .init(mark: CGRect(x: 10, y: 150, width: 40, height: 30), from: 6) }
        let (queue, end) = try await open(opened, film, smalls)
        defer { end() }
        let slot = try #require(queue.current ?? queue.ahead.first)
        let screen = try Screen(Self.uprightPage, isWide: false, page(slot, isCurrent: true))
        defer { screen.close() }
        await eventually("the text is there") { (slot.player?.currentTime().seconds ?? 0) > 6.2 }
        var wasKnown = false
        let subscription = slot.$crop.sink { if $0 != nil { wasKnown = true } }
        defer { subscription.cancel() }
        let widths = try await widths(of: slot, in: screen, smalls)
        #expect(wasKnown && slot.crop == nil)
        #expect(widths.allSatisfy { abs($0 - 402) < 1 }, "\(widths.max() ?? 0)")
    }

    // MARK: - While it plays

    /// No small picture shows the text. It is found before it is on screen.
    @Test(arguments: methods)
    func aTextThatTheSmallPicturesMiss_isNeverCutOff(method: PlaybackMethod) async throws {
        let smalls = try await Smalls { _ in .letterbox }
        let scene = try await scene(.letterbox.with { $0.late = .init(mark: BarredPicture.text, from: 13) }, smalls, method: method)
        defer { scene.end() }
        let queue = scene.queue
        queue.start()
        await eventually("known", within: 40) { queue.current?.crop != nil }
        let slot = try #require(queue.current)
        var last = 0.0
        await eventually("whole", within: 40) {
            if slot.crop != nil { last = slot.player?.currentTime().seconds ?? last }
            return slot.crop == nil
        }
        #expect(last > 8 && last < 13, "\(last)")
        #expect(slot.attempts == 0 && slot.player?.timeControlStatus == .playing)
    }

    @Test
    func aFilmThatIsWatched_playsToItsEnd() async throws {
        let smalls = try await Smalls { _ in .letterbox }
        let scene = try await scene(.letterbox, smalls)
        defer { scene.end() }
        scene.queue.start()
        await eventually("watched", within: 40) { scene.queue.current?.watch?.isOn == true }
        let slot = try #require(scene.queue.current), player = try #require(slot.player)
        // Not while it is a neighbour
        scene.queue.advance()
        await eventually("not watched") { slot.watch?.isOn != true }
        scene.queue.goBack()
        await eventually("watched again") { slot.watch?.isOn == true }
        await eventually("at the end", within: 40) { player.currentTime().seconds > 19.5 }
        #expect(slot.crop != nil && slot.attempts == 0 && slot.player === player)
    }

    /// A film breaks, and the picture that stands on the screen is still that of the copy before.
    @Test
    func theStandingPictureOfAnotherCopy_isNotMeasured() async throws {
        let smalls = try await Smalls { _ in .letterbox }, slot = try slot(smalls.shapes()), old = slot.video?.mp4File.name
        let copy = ArchiveFile(name: "other.mp4", format: "h.264", size: nil, length: nil), picture = try BarredPicture.letterbox.jpeg()
        slot.video = Self.video("film", file: copy, url: try #require(URL(string: "https://archive.org/download/film/other.mp4")))
        slot.show(picture, of: old)
        #expect(slot.picture == picture && slot.lacksOwnPicture)
        await always("not measured", for: 0.5) { smalls.asked.withLock { $0.isEmpty } }
        slot.show(picture, of: copy.name)
        #expect(!slot.lacksOwnPicture)
        await eventually("its own is") { slot.crop != nil }
    }

    @Test
    func aFilmThatStartsBlack_getsItsShapeToo() async throws {
        let smalls = try await Smalls { $0 == 0 ? .letterbox.with { $0.light = 0 } : .letterbox }
        let slot = try slot(smalls.shapes())
        slot.picture = try BarredPicture.letterbox.with { $0.light = 0 }.jpeg()
        await eventually("known") { slot.crop != nil }
        #expect(try #require(slot.crop).y <= 53.0 / 360)
    }

    /// The picture is made in the background. By the time it comes, the slot can have gone on to another copy of the video.
    @Test
    func aLatePicture_isNotThatOfAnotherCopy() async throws {
        let smalls = try await Smalls { _ in .letterbox }, shapes = smalls.shapes(), slot = try slot(shapes)
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        let late = queue.pictureHandler(for: slot), first = slot.video
        let copy = ArchiveFile(name: "other.mp4", format: "h.264", size: nil, length: nil)
        slot.video = Self.video("film", file: copy, url: try #require(URL(string: "https://archive.org/download/film/other.mp4")))
        late(try BarredPicture.letterbox.jpeg())
        await always("not measured", for: 0.5) { slot.picture == nil && slot.crop == nil && smalls.asked.withLock { $0.isEmpty } }

        slot.video = first
        late(try BarredPicture.letterbox.jpeg())
        await eventually("its own is") { slot.crop != nil }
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
        await eventually("all of them") { smalls.asked.withLock { $0.count } == 12 && web.sentBytes > 0 }
    }

    /// Issue #216: the second of two servers was first, and nobody ever looked at its picture. With and without a tap on a row.
    @Test(arguments: [true, false])
    func theServerThatWins_hasItsPictureMeasured(isRow: Bool) async throws {
        let server = try await TestVideoServer.start(serving: try await Self.pillarbox.film())
        defer { server.stop() }
        let smalls = try await Smalls { _ in Self.pillarbox }, shapes = smalls.shapes()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let first = try server.url("silent", "film.mp4"), second = try server.url("slow-1", "film.mp4"), permanent = try server.url("permanent", "film.mp4")
        var configuration = PlaybackQueue.Configuration.quick
        configuration.shapes = shapes
        configuration.methods = [.direct]
        (configuration.slowAfter, configuration.stallDeadline, configuration.directStallDeadline) = (30, 30, 30)
        configuration.rivalAfter = isRow ? 60 : 0.4
        let model = SearchViewModel(favoritesManager: try .isolated(), configuration: configuration, connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            ResolvedVideo(video: Self.video(descriptor.identifier.identifier, file: file, url: first),
                          sources: [first, second, permanent].map { .direct(file: file, url: $0, download: permanent) })
        }
        defer { model.close() }
        model.rows.delay = 0.05
        model.rows.isThrottled = { false }
        model.rows.shapes = shapes
        model.rows.secondAfter = 0.3
        model.searchResults = identifiers(["film"]).map { SearchResult(identifier: $0, score: 1, metadata: [:]) }
        if isRow {
            model.rows.rowAppeared(ArchiveIdentifier(identifier: "film", collection: "test"))
            await eventually("both asked") { server.requestCount("slow-1") == 1 }
        }
        model.play(at: 0)
        await eventually("plays from the second") { model.feedQueue.current?.source?.directURL == second && model.feedQueue.isPlayingCurrent }
        await eventually("known") { model.feedQueue.current?.crop != nil }
    }

    // MARK: - On screen

    /// A window with one page.
    @MainActor private struct Screen {
        let window: UIWindow

        /// - Parameter isWide: like a phone on its side, whatever tells the app so.
        init(_ page: CGSize, isWide: Bool, _ view: some View) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: page)
            window.traitOverrides.verticalSizeClass = isWide ? .compact : .regular
            let root = UIHostingController(rootView: view)
            // The camera
            if isWide { root.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 62, bottom: 20, right: 62) }
            window.rootViewController = root
            window.isHidden = false
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        /// Whether something is on its way in or out at this moment.
        func fades() -> Bool {
            func fades(_ layer: CALayer) -> Bool {
                let opacity = (layer.presentation() ?? layer).opacity
                return opacity > 0.001 && opacity < 0.98 || layer.animationKeys()?.contains("opacity") == true || (layer.sublayers ?? []).contains(where: fades)
            }
            window.layoutIfNeeded()
            CATransaction.flush()
            return fades(window.layer)
        }

        private func drawn() -> PixelBlock? {
            let page = window.bounds.size
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: page, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            return image.cgImage.flatMap { PixelBlock($0) }
        }

        /// The lit part, in points. Nil while all of it is black.
        func lit() -> CGRect? {
            let page = window.bounds.size
            guard let pixels = drawn(), let bars = PictureBars(pixels) else { return nil }
            return CGRect(x: bars[.left] * page.width, y: bars[.top] * page.height, width: (1 - bars[.left] - bars[.right]) * page.width,
                          height: (1 - bars[.top] - bars[.bottom]) * page.height)
        }

        func picture() async throws -> CGRect {
            var found: CGRect?
            for _ in 0..<100 where found == nil {
                try await Task.sleep(for: .milliseconds(50))
                found = lit()
            }
            return try #require(found)
        }
    }

    /// The UI of a page is hidden, so that only the picture is lit.
    private static func hiddenUI() -> PlayerUIState {
        let ui = PlayerUIState()
        ui.isWide = true
        ui.toggle()
        return ui
    }

    private func proven(_ film: BarredPicture, _ smalls: Smalls, _ shapes: PictureShapes) async throws -> QueueSlot {
        let slot = try slot(shapes)
        slot.picture = try film.jpeg()
        await eventually("known") { slot.crop != nil }
        return slot
    }

    @Test
    func aPoster_isNoStillOfTheFilm() throws {
        func still(_ width: Int, _ height: Int) throws -> UIImage? {
            let picture = try #require(UIImage(data: BarredPicture.whole.small(CGSize(width: width, height: height))))
            return SmallStill.film(in: picture, ofShape: 16 / 9)
        }
        #expect(try still(720, 404) != nil && still(160, 110) != nil && still(180, 124) != nil)
        #expect(try still(300, 450) == nil && still(200, 200) == nil && still(640, 440) == nil)
    }

    private func page(_ slot: QueueSlot, isCurrent: Bool = false) -> some View {
        let queue = PlaybackQueue(source: ListFeedSource(items: { [] }), resolve: { _ in throw CancellationError() })
        return QueueVideoView(slot: slot, isCurrent: isCurrent, controls: .none, queue: queue, canTryAnother: false)
            .environment(Self.hiddenUI()).ignoresSafeArea()
    }

    /// The lit part of an upright page that is not the current one, so that nothing lies on it.
    private func upright(_ film: BarredPicture, crop: Bool) async throws -> CGRect {
        let smalls = try await Smalls { _ in crop ? film : nil }
        let slot = try slot(smalls.shapes())
        slot.picture = try film.jpeg()
        if crop { await eventually("known") { slot.crop != nil } }
        let screen = try Screen(Self.uprightPage, isWide: false, page(slot))
        defer { screen.close() }
        return try await screen.picture()
    }

    private static let uprightPage = CGSize(width: 402, height: 729)
    nonisolated private static let pillarbox = BarredPicture.pillarboxed

    /// The lit part of the real player on a phone on its side. The whole player, because it decides what is wide.
    private func onItsSide(_ film: BarredPicture, crop: Bool) async throws -> CGRect {
        let smalls = try await Smalls { _ in crop ? film : nil }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.shapes = smalls.shapes()
        // The film is never found, so the page keeps its first picture
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["film"]) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { _ in
            try await Task.sleep(for: .seconds(100))
            throw CancellationError()
        }
        defer { queue.endSession() }
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: queue)
        queue.start()
        await eventually("on screen") { queue.current != nil }
        let slot = try #require(queue.current)
        slot.video = try self.slot(smalls.shapes()).video
        slot.stillFrames = []
        slot.picture = try film.jpeg()
        if crop { await eventually("known") { slot.crop != nil } }
        let screen = try Screen(CGSize(width: 874, height: 402), isWide: true, SwipeablePlayerView(viewModel: model).environment(Self.hiddenUI()))
        defer { screen.close() }
        return try await screen.picture()
    }

    /// The first picture of a film is not there when it is opened again or tried again. The small one lies where the film will.
    @Test(arguments: [true, false])
    func theSmallStill_isAsLargeAsTheFilm(isPadded: Bool) async throws {
        for film in [Self.pillarbox, .whole.with { $0.picture = CGRect(x: 219, y: 0, width: 202, height: 360) }] {
            let smalls = try await Smalls { _ in film }, shapes = smalls.shapes()
            _ = try await proven(film, smalls, shapes)
            let small = try film.small(keepsShape: isPadded)
            let server = try await LocalServer { _ in .init(body: small) }

            let again = try slot(shapes)
            again.stillFrames = [server.url.appendingPathComponent("\(UUID().uuidString).jpg")]
            #expect(again.crop != nil && again.picture == nil)
            _ = await StillFrameLoader.shared.image(for: again.stillFrames[0])
            let screen = try Screen(Self.uprightPage, isWide: false, page(again))
            defer { screen.close() }
            // Its edges are soft
            let still = try await screen.picture(), size = film.picture.width == 480 ? CGSize(width: 402, height: 300) : CGSize(width: 226, height: 402)
            #expect(abs(still.width - size.width) < 20 && abs(still.height - size.height) < 20, "\(still)")
        }
    }

    /// Of the current page, whose picture is there before the proof.
    @Test
    func untilTheFilmWasLookedAt_theVideoDoesNotGrow_butShowsWhatWasCutOff() async throws {
        let film = Self.pillarbox, smalls = try await Smalls { _ in film }, slot = try slot(smalls.shapes())
        smalls.broken.withLock { $0 = true }
        slot.state = .ready
        slot.picture = try film.jpeg()
        let screen = try Screen(Self.uprightPage, isWide: false, page(slot, isCurrent: true))
        defer { screen.close() }
        await eventually("asked") { smalls.asked.withLock { $0.count } == 8 }
        await always("whole", for: 0.5) { abs((screen.lit()?.width ?? 301) - 301) < 4 }

        smalls.broken.withLock { $0 = false }
        slot.measure(try film.with { $0.light = 100 }.jpeg())
        await eventually("known") { slot.crop != nil }
        await always("the same size, because nobody has looked at the film", for: 0.5) { abs((screen.lit()?.width ?? 0) - 301) < 4 }

        // Another page of the same film has the crop from the start, until a picture shows something in the bar
        let other = try Screen(Self.uprightPage, isWide: false, page(slot, isCurrent: true))
        defer { other.close() }
        #expect(try await other.picture().width > 398)
        slot.measure(try film.with { $0.marks = [CGRect(x: 10, y: 150, width: 40, height: 30)] }.jpeg())
        await eventually("not proven any more") { slot.crop == nil }
        await eventually("whole") { abs((other.lit()?.width ?? 0) - 301) < 4 }
    }

    /// A page that is told of the crop while two of them are on screen must not change its size.
    @Test
    func aSwipe_tellsThePagesThatTheyMove() async throws {
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["a", "b", "c"]) }), configuration: .quick,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { _ in
            try await Task.sleep(for: .seconds(100))
            throw CancellationError()
        }
        defer { queue.endSession() }
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: queue)
        queue.start()
        await eventually("on screen") { queue.current != nil && queue.canAdvance }
        let told = Told()
        let screen = try Screen(Self.uprightPage, isWide: false, QueuePagerView(queue: queue, doubleSpeed: DoubleSpeedGesture(provider: model, video: nil)) { _, _, _, _ in
            Probe(told: told)
        } fixed: { _ in EmptyView() })
        defer { screen.close() }
        await eventually("at rest") { told.areStill == true }
        queue.advance()
        await eventually("moving") { told.areStill == false }
        await eventually("at rest again") { told.areStill == true }
    }

    @MainActor private final class Told { var areStill: Bool? }

    private struct Probe: View {
        let told: Told
        @Environment(\.pagesAreStill) private var areStill
        var body: some View { Color.gray.onChange(of: areStill, initial: true) { told.areStill = areStill } }
    }

    @Test
    func onItsSide_aWidePictureHasTheWholeWidth() async throws {
        let large = try await onItsSide(.letterbox, crop: true)
        #expect(large.minX < 1 && large.maxX > 873)
        #expect(abs(large.height - 874 * 254 / 640) < 3, "\(large) is all of it")
        // Without a proof as before
        let whole = try await onItsSide(.letterbox, crop: false)
        #expect(abs(whole.width - 402 * 16 / 9) < 2)
        // A film that is wide itself, also next to the camera
        let wide = BarredPicture(file: CGSize(width: 854, height: 364), picture: CGRect(x: 0, y: 0, width: 854, height: 364))
        #expect(try await onItsSide(wide, crop: false).width > 872)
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
            let video = QueueVideoView(slot: slot, isCurrent: false, controls: .active, insets: PlayerInsets(bottom: 83, systemControls: 83), queue: queue, canTryAnother: false)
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
    func onItsSide_barsOnAllSidesGoToo() async throws {
        let large = try await onItsSide(.whole.with { $0.picture = CGRect(x: 80, y: 45, width: 480, height: 270) }, crop: true)
        #expect(large.height > 394 && abs(large.width / large.height - 16.0 / 9) < 0.03 && abs(large.midX - 437) < 2, "\(large)")
    }

    @Test
    func upright_barsAtTheSidesGo() async throws {
        let large = try await upright(Self.pillarbox, crop: true), whole = try await upright(Self.pillarbox, crop: false)
        #expect(large.width > 398 && abs(large.height - 400 * 3 / 4) < 4 && abs(large.midY - whole.midY) < 1)
        #expect(abs(whole.width - 301) < 3)
    }
}
}
