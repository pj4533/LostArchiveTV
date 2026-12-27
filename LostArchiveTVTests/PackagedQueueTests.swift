//
//  PackagedQueueTests.swift
//  LostArchiveTVTests
//

#if canImport(Packager)
import AVFoundation
import Foundation
import ImageIO
import os
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
/// Films that the packager library reads, in a queue: a container that iOS does not read under a name that the app offers, the
/// first picture without a player, and the life of the app.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct PackagedQueueTests {
    @MainActor struct Scene {
        let films: FilmScene
        let queue: PlaybackQueue
        let server: TestVideoServer
        let center: NotificationCenter

        func slot(_ name: String = "odd") -> QueueSlot? { queue.allSlots.first { $0.identifier == name } }
        var time: Double { queue.current?.player?.currentTime().seconds ?? -1 }

        /// Everything that hears about it in the app.
        func leave() {
            queue.setInBackground(true)
            LostArchiveTVApp.tell(films.films, about: .background)
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }

        func comeBack() {
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            queue.setInBackground(false)
            LostArchiveTVApp.tell(films.films, about: .active)
        }

        func end() {
            queue.endSession()
            server.stop()
        }
    }

    static let good = (1...30).map { "good\($0)" }

    /// A list in which every name that begins with `odd` is the clip, and all others play a good file.
    ///
    /// - Parameters:
    ///   - clip: with its type, like `ts-as-mp4.mp4`.
    ///   - sources: the ways to play it, from its file and its address. Nil asks the real table, with what `kind` says is known.
    static func scene(_ clip: String, names: [String], methods: Set<PlaybackMethod>, start: Double = 0, kind: MediaKind? = nil,
                      configure: (inout PlaybackQueue.Configuration) -> Void = { _ in },
                      sources: ((ArchiveFile, URL) -> [PlaybackSource])? = nil) async throws -> Scene {
        let center = NotificationCenter()
        let web = try await FilmScene(clip)
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good), library = Library(good: good), url = try web.web.url()
        // What the app offers today: the name of an MP4 file, whatever is inside
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let settings = MethodRouter.Settings(methods: methods)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = web.films
        configuration.probe = FilmProbe(kinds: KindCache(url: FileManager.default.temporaryDirectory.appending(path: "kinds-\(UUID().uuidString).json"), delay: 60),
                                        store: web.store)
        configuration.methods = methods
        configure(&configuration)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier
            guard name.hasPrefix("odd") else { return try await library.resolve(descriptor) }
            let direct = PlaybackSource.direct(file: file, url: url, download: url)
            let ways = try sources?(file, url) ?? VideoResolver.routed([file], direct: [direct], settings: settings,
                                                                       kinds: kind.map { [file.name: $0] } ?? [:]) { _ in ([url], url) }
            let video = CachedVideo(identifier: name, collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: url, asset: ways[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: ways)
        }
        return Scene(films: web, queue: queue, server: server, center: center)
    }

    static func stored(_ methods: PlaybackMethod...) -> (ArchiveFile, URL) -> [PlaybackSource] {
        { file, url in methods.map { .stored(file: file, method: $0, mirrors: [url], download: url, needsPieces: true) } }
    }

    static func film(of slot: QueueSlot?) -> PackagedFilm? { slot?.session?.film as? PackagedFilm }

    // MARK: - The switch

    /// A transport stream that somebody named `.mp4`. The metadata calls it h.264 like any other, and AVPlayer cannot read it.
    /// With the packaged copy switched on it plays, picture and sound, and nothing is counted against the video on the way.
    @Test(arguments: [false, true]) func transportStreamNamedMP4_playsOnlyWithItsSwitch(isOn: Bool) async throws {
        let scene = try await Self.scene("ts-as-mp4.mp4", names: ["odd"] + Self.good, methods: isOn ? [.direct, .packagedCopy] : [.direct])
        defer { scene.end() }
        scene.queue.start()
        guard isOn else {
            await eventually("the file is given up", within: 60) { scene.slot()?.isUnavailable == true }
            #expect(scene.films.films.count == 0)
            return
        }
        await eventually("plays", within: 60) { scene.slot()?.isReady == true && scene.time > 0.5 }
        let odd = try #require(scene.slot()), film = try #require(Self.film(of: odd)), description = try #require(await film.description)
        #expect(scene.queue.current === odd && odd.source?.method == .packagedCopy && !odd.isUnavailable)
        #expect(description.container.contains("mpegts") && !description.convertsPicture && description.sound == "aac")
        let tracks = odd.player?.currentItem?.tracks ?? []
        #expect(tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled } && odd.player?.isMuted == false, "It has its sound")
        #expect(odd.player?.allowsExternalPlayback == false && scene.films.films.ports == 1)
    }

    // MARK: - First seconds without a player

    /// Beyond the neighbours, a packaged film gets its first pieces and its first picture without a player. A swipe finds the picture
    /// that its player then starts with.
    @Test func packagedFilm_isPrimedWithoutAPlayer_andItsPlayerBeginsWithThatPicture() async throws {
        let scene = try await Self.scene("mkv-h264.mkv", names: Array(Self.good.prefix(6)) + ["odd"] + Self.good.dropFirst(6),
                                         methods: [.direct, .packagedCopy], start: 2.6, sources: Self.stored(.packagedCopy))
        defer { scene.end() }
        scene.queue.start()
        var hadPlayer = false, wasPreparing = false
        await eventually("primed", within: 30) {
            if scene.slot()?.player != nil { hadPlayer = true }
            if scene.slot()?.isPreparing == true { wasPreparing = true }
            return scene.slot()?.isPrimed == true
        }
        let odd = try #require(scene.slot()), session = try #require(odd.session), place = try #require(odd.primedTime)
        #expect(!hadPlayer && wasPreparing && odd.player == nil && odd.state == .idle && !session.hasPlayer)
        #expect(odd.attempts == 0 && odd.failures.isEmpty && session.stretch(from: place).isEnough && odd.holdsData)
        #expect(scene.films.films.ports == 1, "The port is open before anybody swipes")

        // The same pieces from a film of their own, read by Apple's reader: the picture is the first one of the piece
        let clip = try await PackagedClip("mkv-h264", type: "mkv", start: 2.6), film = try #require(Self.film(of: odd))
        try await clip.film.open()
        let first = try #require(await clip.film.description?.firstPiece), start = try #require(await film.description?.start)
        #expect(abs(place - start) < 0.002 && first > 0, "primed at \(place), the film begins at \(start) in piece \(first)")
        let file = try await clip.file(of: [first, first + 1])
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let begin = try await track.load(.timeRange).start.seconds
        let picture = try #require(odd.picture.flatMap(Self.image))
        let near = Self.distance(picture, try await Self.picture(of: asset, at: begin))
        let far = Self.distance(picture, try await Self.picture(of: asset, at: begin + 1))
        #expect(near < 6 && near * 2 < far, "\(near) from its own picture, \(far) from the one a second later")

        // And its player begins there
        for _ in 0..<12 where scene.queue.current !== odd {
            scene.queue.advance()
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(scene.queue.current === odd)
        var began: Double?
        await eventually("plays") {
            if odd.isReady, began == nil { began = odd.lastReading?.time }
            return odd.isReady && scene.time > place + 0.3
        }
        #expect(odd.startTime == place && abs((began ?? -1) - place) < 0.25, "ready at \(String(describing: began))")
        #expect(odd.attempts == 0 && odd.session === session && scene.films.films.count == 1)
    }

    /// Where a piece begins between two keyframes, its first picture leans on earlier ones, and nobody can show it but a player.
    /// The film says so, and is then primed through a player.
    @Test func pieceBetweenKeyframes_givesNoPicture() async throws {
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
        try await clip.film.build(from: 0)
        let beginning = try #require(try await clip.film.beginning(at: 0))
        let picture = try await PackagedPicture.decode(header: beginning.header, piece: beginning.piece, seconds: beginning.seconds)
        #expect(picture.image.width == 128 && picture.image.height == 96 && abs(picture.seconds) < 0.2)

        try await clip.film.build(from: 4.5)
        let between = try #require(try await clip.film.beginning(at: 4.5))
        #expect(throws: FirstPicture.Failure.noDecoder(0)) { _ = try PackagedPicture.parts(header: between.header, piece: between.piece) }
        await #expect(throws: FirstPicture.Failure.noDecoder(0)) { _ = try await clip.film.picture(at: 4.5) }
        #expect(FilmFailure(FirstPicture.Failure.noDecoder(0)) == .needsPlayer)
        await clip.film.close()
    }

    // MARK: - Sound

    /// The only sound of a film is of a kind that nobody here can read. The film is refused, so that the next way is tried: it never
    /// plays without its sound.
    @Test(arguments: [false, true]) func filmWhoseOnlySoundCannotBeUsed_isRefused(converts: Bool) async throws {
        var content = try Data(contentsOf: QueueTestClips.file("mkv-h264", type: "mkv"))
        let known = Data("A_AAC".utf8), place = try #require(content.range(of: known))
        content.replaceSubrange(place, with: Data("A_XYZ".utf8))
        let clip = try await PackagedClip("", type: "", content: content, converts: converts)
        do {
            try await clip.film.open()
            Issue.record("It opened, with \(String(describing: await clip.film.description?.sound))")
        } catch {
            guard case .notThisWay(let reason) = error as? PackagerError else { throw error }
            #expect(reason.contains("sound"), "\(reason)")
            #expect(FilmFailure(error) == .wrongMethod)
        }
        await clip.film.close()
    }

    // MARK: - The life of the app

    /// The user leaves in the middle of a packaged film and comes back. It goes on where it was, and nothing counts against it.
    @Test func packagedFilm_goesOnAfterTheAppWasAway() async throws {
        let scene = try await Self.scene("ts-keyframes-10s.mp4", names: ["odd"] + Self.good, methods: [.direct, .packagedCopy],
                                         sources: Self.stored(.packagedCopy))
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays", within: 30) { scene.slot()?.isReady == true && scene.time > 1 }
        let odd = try #require(scene.slot()), session = try #require(odd.session)
        scene.leave()
        let left = scene.time
        try await Task.sleep(for: .seconds(2))
        #expect(abs(scene.time - left) < 0.3 && !scene.queue.isPlayingCurrent)
        scene.comeBack()
        await eventually("goes on", within: 15) { scene.queue.current === odd && odd.isReady && scene.time > left + 3 }
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.source?.method == .packagedCopy)
        #expect(odd.session === session && !session.isEnded && scene.films.films.count == 1)
    }

    // MARK: - Pictures

    static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    static func picture(of asset: AVAsset, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
    }

    /// How different two pictures are on average, of 255.
    static func distance(_ one: CGImage, _ other: CGImage) -> Double {
        func pixels(_ image: CGImage) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 128 * 96)
            pixels.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(),
                          bitmapInfo: CGImageAlphaInfo.none.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 96))
            }
            return pixels
        }
        return zip(pixels(one), pixels(other)).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(128 * 96)
    }
}
}
#endif
