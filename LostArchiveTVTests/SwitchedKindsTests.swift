//
//  SwitchedKindsTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
/// The kinds of film that `PlaybackSwitches` can switch on, each as the queue plays it with its switch off and with it on. The ways come
/// from the metadata through the router, as in the app, and nobody has looked into the file before.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct SwitchedKindsTests {
    struct Kind: CustomTestStringConvertible, Sendable {
        let cause: MethodRouter.IndexedCause
        var heavyFrom = PlaybackSwitches.heavyFrom
        let format: String
        /// Bytes a second for each connection.
        let pace: Int
        let start: Double
        /// The film has to play for so many seconds within the other number of seconds, with so many pictures in each of them. The clock
        /// alone says little: when a film comes too slowly, AVPlayer goes on with the sound and leaves the picture standing.
        let plays: Double, within: Double, pictures: Double
        let film: @Sendable () async throws -> (data: Data, seconds: Double)
        var testDescription: String { "\(cause.rawValue) from \(Int(heavyFrom / 1_000_000)) Mbit/s" }

        static let all = [
            // All pictures, then all sound
            Kind(cause: .soundApart, format: "HiRes MPEG4", pace: 400_000, start: 2000, plays: 3, within: 10, pictures: 6) {
                let film = try await RepeatedFilm.long(isApart: true)
                return (film.data, film.seconds)
            },
            // From servers that give each connection less than half of what the film needs
            Kind(cause: .heavy, format: "h.264", pace: 500_000, start: 0, plays: 9, within: 18, pictures: 7) { (try await noise(10_000_000), 40) },
            Kind(cause: .heavy, heavyFrom: 4_000_000, format: "h.264", pace: 270_000, start: 0, plays: 9, within: 18, pictures: 7) { (try await noise(5_500_000), 40) },
        ]

        /// 40 seconds with a tone every two seconds.
        private static func noise(_ bitrate: Int) async throws -> Data {
            let sound = URL.temporaryDirectory.appending(path: "\(UUID()).mp4")
            defer { try? FileManager.default.removeItem(at: sound) }
            try await RepeatedFilm(times: 10).data.write(to: sound)
            return try await StoredMemoryTests.noise(seconds: 40, bitrate: bitrate, sound: sound)
        }
    }

    @MainActor private struct Scene {
        let queue: PlaybackQueue
        let films: FilmScene
        let archive: RangeServer
        var time: Double { queue.current?.player?.currentTime().seconds ?? -1 }
    }

    private func scene(_ kind: Kind, _ settings: MethodRouter.Settings) async throws -> Scene {
        let film = try await kind.film()
        #expect(kind.cause != .heavy || Double(film.data.count) * 8 / film.seconds > kind.heavyFrom)
        let films = try await FilmScene(content: film.data, pace: kind.pace), archive = try await RangeServer(film.data)
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let url = try films.web.url(), download = try archive.url()
        let file = ArchiveFile(name: "film.mp4", format: kind.format, size: "\(film.data.count)", length: "\(film.seconds)")
        let sources = try VideoResolver.routed([file], direct: [.direct(file: file, url: url, download: download)], settings: settings, kinds: [:]) { _ in ([url], download) }
        // The waits of the app: these films are slow, and must not look broken because a test is in a hurry
        var configuration = PlaybackQueue.Configuration()
        configuration.films = films.films
        configuration.methods = settings.methods
        configuration.inspector = .isolated()
        configuration.probe = FilmProbe(kinds: KindCache(url: URL.temporaryDirectory.appending(path: "\(UUID()).json")), store: films.store)
        configuration.footprintLimit = .max
        let start = kind.start
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["odd"] + (1...9).map { "good\($0)" }) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file, videoURL: download,
                                    asset: sources[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        return Scene(queue: queue, films: films, archive: archive)
    }

    /// Whether the film has played for as long as it should, in the time that it has for that.
    private func plays(_ kind: Kind, _ scene: Scene) async throws -> Bool {
        let deadline = Date().addingTimeInterval(kind.within)
        var output = AVPlayerItemVideoOutput()
        var shown = 0, watched: AVPlayerItem?
        while Date() < deadline {
            if let item = scene.queue.current?.player?.currentItem {
                if item !== watched {
                    watched?.remove(output)
                    // One that was on another item leaves the picture of this one standing
                    output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                    item.add(output)
                    watched = item
                }
                if output.hasNewPixelBuffer(forItemTime: item.currentTime()), output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil { shown += 1 }
            }
            if scene.queue.current?.isReady == true, scene.time > kind.start + kind.plays { return Double(shown) >= kind.plays * kind.pictures }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// The player of iOS 26 sometimes manages the film with its sound apart by itself, so there it proves nothing.
    @Test(arguments: Kind.all) func switchedOff_itDoesNotPlayInTime(kind: Kind) async throws {
        if kind.cause == .soundApart { guard #available(iOS 27.0, *) else { return } }
        let scene = try await scene(kind, .init(methods: [.direct], heavyFrom: kind.heavyFrom))
        defer { scene.queue.endSession() }
        scene.queue.start()
        #expect(try await !plays(kind, scene), "The film is no proof for its switch")
    }

    /// The method alone, without a kind that goes first: the file begins, nothing of it plays, and the film from the index starts beside
    /// it and wins.
    @Test func methodWithoutAKind_helpsAFileThatDoesNotBegin() async throws {
        let kind = Kind.all[0], scene = try await scene(kind, .init(methods: [.direct, .indexed]))
        defer { scene.queue.endSession() }
        scene.queue.start()
        #expect(scene.queue.current?.source?.method != .indexed)
        #expect(try await plays(kind, scene), "at \(scene.time) after \(kind.within) s")
        let slot = try #require(scene.queue.current)
        #expect(slot.failures.isEmpty)
        // On iOS 26 the file itself sometimes begins in time
        guard #available(iOS 27.0, *) else { return }
        #expect(slot.source?.method == .indexed && slot.hadRival)
    }

    /// With its switch on it plays with its sound, goes on after the app was away, and the trim screen gets a file with both.
    @Test(arguments: Kind.all) func switchedOn_itPlays(kind: Kind) async throws {
        let scene = try await scene(kind, .init(methods: [.direct, .indexed], heavyFrom: kind.heavyFrom, indexed: [kind.cause]))
        defer { scene.queue.endSession() }
        let storage = try TestDefaults()
        let model = QueueFeedViewModel(favoritesManager: FavoritesManager(defaults: storage.defaults), queue: scene.queue)
        scene.queue.start()
        await eventually("has a player") { scene.queue.current?.player?.currentItem != nil }
        let slot = try #require(scene.queue.current), item = try #require(slot.player?.currentItem)
        var listener: Any?
        if #available(iOS 27.0, *) { listener = SoundListener(item) }
        #expect(try await plays(kind, scene), "at \(scene.time) after \(kind.within) s, \(slot.state)")
        #expect(slot.source?.method == .indexed && slot.attempts == 0 && slot.failures.isEmpty)
        if #available(iOS 27.0, *), let listener = listener as? SoundListener { #expect(listener.level > -40) }

        scene.queue.setInBackground(true)
        LostArchiveTVApp.tell(scene.films.films, about: .background)
        try await Task.sleep(for: .seconds(1))
        let left = scene.time
        LostArchiveTVApp.tell(scene.films.films, about: .active)
        scene.queue.setInBackground(false)
        await eventually("goes on", within: 8) { slot.isReady && scene.queue.isPlayingCurrent && scene.time > left + 1 }
        #expect(slot.source?.method == .indexed && slot.attempts == 0)

        guard case .file(let url) = model.currentClipSource else { Issue.record("AVFoundation reads this file, so it is trimmed from it"); return }
        #expect(url == slot.video?.videoURL)
        var file: ClipFile?
        let download = TrimDownloadViewModel()
        download.start(identifier: "odd", source: .file(url)) { file = $0 }
        await eventually("is downloaded", within: 30) { file != nil || download.errorMessage != nil }
        let clip = try #require(file, "\(download.errorMessage ?? "")")
        defer { try? FileManager.default.removeItem(at: clip.url) }
        let trimmed = URL.temporaryDirectory.appending(path: "\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: trimmed) }
        let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: clip.url), presetName: AVAssetExportPresetPassthrough))
        export.timeRange = CMTimeRange(start: CMTime(seconds: kind.start + 2, preferredTimescale: 600), duration: CMTime(seconds: 4, preferredTimescale: 600))
        try await export.export(to: trimmed, as: .mp4)
        let saved = AVURLAsset(url: trimmed)
        #expect(try await saved.loadTracks(withMediaType: .video).count == 1)
        #expect(try await saved.loadTracks(withMediaType: .audio).count == 1)
        #expect(abs(try await saved.load(.duration).seconds - 4) < 2.1)
    }
}
}
