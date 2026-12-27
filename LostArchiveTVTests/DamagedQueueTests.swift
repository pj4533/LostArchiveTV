//
//  DamagedQueueTests.swift
//  LostArchiveTVTests
//
//  Damaged films in a feed: from the lookup to the picture, through the background and into the trim screen.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct DamagedQueueTests {
    @MainActor private struct Scene {
        let films: FilmScene
        let queue: PlaybackQueue
        let server: TestVideoServer
        let model: QueueFeedViewModel
        let storage: TestDefaults
        var time: Double { queue.current?.player?.currentTime().seconds ?? -1 }

        func end() {
            queue.endSession()
            server.stop()
        }
    }

    /// A list that begins with the damaged film, under the ways that the router gives it. Nobody has looked into the file, so the
    /// router knows what the metadata say.
    private func scene(_ films: FilmScene, methods: Set<PlaybackMethod>) async throws -> Scene {
        let good = try await QueueTestClips.shared.clip(seconds: 30), server = try await TestVideoServer.start(serving: good), library = Library(good: good)
        let file = ArchiveFile(name: "film.mov", format: "QuickTime", size: nil, length: nil), url = try films.web.url()
        let sources = try VideoResolver.routed([file], direct: [.direct(file: file, url: url, download: url)], settings: .init(methods: methods), kinds: [:]) { _ in ([url], url) }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = methods
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["odd"] + (1...30).map { "good\($0)" }) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file, videoURL: url,
                                    asset: sources[0].asset, startPosition: 0, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        let storage = try TestDefaults()
        return Scene(films: films, queue: queue, server: server,
                     model: QueueFeedViewModel(favoritesManager: FavoritesManager(defaults: storage.defaults), queue: queue), storage: storage)
    }

    private static let clips = ["end-only.mov", "start-overwritten.mov"]
    #if canImport(Packager)
    private static let ways: [PlaybackMethod] = [.indexed, .packagedCopy]
    #else
    private static let ways: [PlaybackMethod] = [.indexed]
    #endif

    /// The player refuses the file, and the film plays in the other way, with nothing for the user to notice but that it took a moment.
    /// Then a part of it is saved, although nobody can open the file.
    @Test(arguments: clips, ways) func damagedFilm_plays_andIsTrimmed(clip: String, way: PlaybackMethod) async throws {
        let scene = try await scene(try await FilmScene(clip), methods: [.direct, way])
        defer { scene.end() }
        #expect(scene.queue.allSlots.isEmpty)
        scene.queue.start()
        await eventually("plays", within: 20) { scene.queue.current?.identifier == "odd" && scene.queue.isPlayingCurrent && scene.time > 0.5 }
        let slot = try #require(scene.queue.current)
        #expect(slot.source?.method == way && slot.tried["film.mov"] == [.direct] && !slot.isUnavailable)
        #expect(Set(slot.player?.currentItem?.tracks.compactMap { $0.assetTrack?.mediaType } ?? []) == [.video, .audio])

        await eventually("has a time") { scene.model.currentVideoTime?.isNumeric == true }
        // As after some seconds of playing well. The file is still the same
        scene.queue.clearFailures(slot)
        #expect(slot.tried.isEmpty)
        guard case .film = scene.model.currentClipSource else { Issue.record("the trim screen gets the damaged file"); return }
        let download = TrimDownloadViewModel()
        var written: ClipFile?
        download.start(identifier: "odd", source: scene.model.currentClipSource) { written = $0 }
        await eventually("the clip is written", within: 30) { written != nil || download.errorMessage != nil }
        let part = try #require(written, "\(download.errorMessage ?? "")"), asset = AVURLAsset(url: part.url)
        defer { try? FileManager.default.removeItem(at: part.url) }
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(try await asset.load(.duration).seconds > 2)
    }

    /// With everything else off it is set aside at once, and the feed goes on.
    @Test(arguments: clips) func damagedFilm_isSetAside_whileItsWaysAreOff(clip: String) async throws {
        let scene = try await scene(try await FilmScene(clip), methods: [.direct])
        defer { scene.end() }
        scene.queue.start()
        await eventually("set aside", within: 20) { scene.queue.allSlots.first { $0.identifier == "odd" }?.isUnavailable == true }
        #expect(scene.queue.advance()?.identifier == "good1")
    }

    /// The film goes on where it was, on a new port, and the damage is not judged again.
    @Test(arguments: ways) func damagedFilm_goesOnAfterTheBackground(way: PlaybackMethod) async throws {
        let whole = try await RepeatedFilm(times: 10, hasIndexAtEnd: true)
        let scene = try await scene(try await FilmScene(content: Data(whole.data.dropFirst(whole.keyframes[1]))), methods: [.direct, way])
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays", within: 20) { scene.queue.current?.identifier == "odd" && scene.queue.isPlayingCurrent && scene.time > 1 }
        let slot = try #require(scene.queue.current), session = try #require(slot.session)
        let port = try #require((slot.player?.currentItem?.asset as? AVURLAsset)?.url.port)
        scene.queue.setInBackground(true)
        LostArchiveTVApp.tell(scene.films.films, about: .background)
        try await Task.sleep(for: .milliseconds(800))
        let left = scene.time, thief = try await FilmSessionsTests.take(port)
        defer { thief.cancel() }

        scene.queue.setInBackground(false)
        LostArchiveTVApp.tell(scene.films.films, about: .active)

        await eventually("goes on", within: 12) { scene.queue.isPlayingCurrent && scene.time > left + 6 }
        #expect(scene.time < left + 13, "It did not begin again or jump")
        #expect(slot.session === session && !session.isEnded && slot.source?.method == way)
        // After five seconds that went well, nothing is held against the video any more
        #expect(slot.attempts == 0 && slot.failures.isEmpty)
    }
}
}
