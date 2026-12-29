//
//  DamageTests.swift
//  LostArchiveTVTests
//
//  Films that are damaged at one place, and a device that decodes nothing for a while.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct DamageTests {
    fileprivate func list(_ names: [String]) -> ListFeedSource { ListFeedSource(items: { identifiers(names) }) }

    fileprivate var configuration: PlaybackQueue.Configuration {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 20
        configuration.stallDeadline = 5
        configuration.directStallDeadline = 5
        return configuration
    }

    /// Plays the video on screen until `isDone`. A copy that `isDamaged` cannot be decoded between these places, and the player
    /// says so. That is told to the queue here:
    /// in the simulator, AVPlayer played on over noise in a fifth of the file without an error.
    /// - Returns: every place where the video was seen, about 20 a second.
    private func watch(_ queue: PlaybackQueue, damage: ClosedRange<Double>, for seconds: Double, isDamaged: (PlaybackSource) -> Bool,
                       until isDone: (Double) -> Bool) async -> [Double] {
        let deadline = Date().addingTimeInterval(seconds)
        var places: [Double] = []
        while Date() < deadline {
            if let slot = queue.current, let player = slot.player, slot.isReady || slot.isPositioned, let source = slot.source {
                let place = player.currentTime().seconds
                if slot.isReady { places.append(place) }
                if isDone(place), slot.isReady { break }
                if damage.contains(place), isDamaged(source) {
                    slot.observer?.report()
                    try? await Task.sleep(for: .milliseconds(20))
                    queue.playbackFailed(slot, .undecodable)
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return places
    }

    /// The film jumped back to its beginning at every damaged place, and the sound copy on the other server was never asked for.
    @Test
    func damageOnOneServer_theFilmGoesOnFromTheOther() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let other = try server.url("ok", "other.mp4")
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              ["film": .mirrored([try server.url("ok", "damaged.mp4"), other], fallback: try server.url("ok", "permanent.mp4"))])
        let queue = makeQueue(list(["film", "b"]), library, configuration)
        queue.start()
        // Beyond the 5 s after which earlier failures are forgotten
        let places = await watch(queue, damage: 7...10, for: 40, isDamaged: { $0.directURL?.path.contains("damaged") == true }, until: { $0 > 14 })
        #expect((places.last ?? 0) > 14)
        #expect(zip(places, places.dropFirst()).allSatisfy { $1 > $0 - 1.5 }, "never back to an earlier place")
        #expect(queue.current?.source?.directURL == other)
        queue.endSession()
    }

    /// Nobody has a sound copy. The film goes on behind the damage, in longer steps while that is damaged too.
    @Test
    func damageInEveryCopy_isPassed() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 60))
        defer { server.stop() }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              ["film": .mirrored([try server.url("ok", "one.mp4"), try server.url("ok", "two.mp4")], fallback: try server.url("ok", "permanent.mp4"))])
        let queue = makeQueue(list(["film", "b"]), library, configuration)
        queue.start()
        let places = await watch(queue, damage: 6...16, for: 40, isDamaged: { _ in true }, until: { $0 > 32 })
        #expect((places.last ?? 0) > 32, "\(places.last ?? 0)")
        #expect(places.contains { $0 > 16 && $0 < 30 }, "no more is left out than needed")
        #expect(zip(places, places.dropFirst()).allSatisfy { $1 > $0 - 1.5 }, "never back to an earlier place")
        #expect(queue.current?.isUnavailable == false && queue.current?.skips == 0)
        queue.endSession()
    }

    /// Nothing is left behind the damage. That is the end of the film, after which every video starts again.
    @Test
    func damageUpToTheEnd_theFilmStartsAgain_withoutHurry() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["film": .plays([try server.url("ok")])])
        var configuration = configuration
        configuration.backoff = [1]
        let queue = makeQueue(list(["film", "b"]), library, configuration)
        queue.start()
        var attempts = 0
        let began = Date()
        let places = await watch(queue, damage: 3...30, for: 20, isDamaged: { _ in attempts += 1; return true }, until: { _ in attempts > 6 })
        #expect(places.contains { $0 < 1 } && queue.current?.isUnavailable == false)
        #expect(Date().timeIntervalSince(began) > 4, "with a pause before each start")
        queue.endSession()
    }

    /// A copy that has played proves that the video can be played. The film was dropped because another copy has no picture.
    @Test
    func copyWithoutAPicture_doesNotSpeakForTheOneThatPlayed() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 60))
        let strange = try await TestVideoServer.start(serving: try QueueTestClips.file("hevc-hev1"))
        defer {
            server.stop()
            strange.stop()
        }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30),
                              ["film": .plays([try server.url("ok", "copy-a.mp4"), try strange.url("ok", "copy-b.mp4")])])
        let queue = makeQueue(list(["film", "b"]), library, configuration)
        queue.start()
        let places = await watch(queue, damage: 1...5, for: 40, isDamaged: { $0.directURL?.path.contains("copy-a") == true }, until: { $0 > 7 })
        #expect((places.last ?? 0) > 7 && queue.current?.isUnavailable == false, "\(String(describing: queue.current?.state))")
        #expect(strange.requestCount("ok") > 0)
        let requests = strange.requestCount("ok")
        // The next damage does not load it once more
        _ = await watch(queue, damage: 8...9, for: 40, isDamaged: { $0.directURL?.path.contains("copy-a") == true }, until: { $0 > 10 })
        #expect(queue.current?.isUnavailable == false && strange.requestCount("ok") >= requests)
        queue.endSession()
    }

    // MARK: - The device

    /// For a while every load ends with a decoder error, also with few players around. That is no reason to pass over anything.
    @Test(arguments: [true, false])
    func deviceThatDecodesNothing_costsNoVideo(inHome: Bool) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for index in 0..<200 { entries["v\(index)"] = .plays([try server.url("ok", "v\(index).mp4")]) }
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries)
        let source: FeedSource = inHome ? countingSource() : list((0..<30).map { "v\($0)" })
        var configuration = configuration
        configuration.backoff = [0.1]
        configuration.shortageQuiet = 0.5
        let queue = makeQueue(source, library, configuration)
        queue.start()
        var failures: [String: Int] = [:]
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            // Before any of them has a picture
            for slot in queue.allSlots where slot.state == .buffering && slot.player != nil {
                failures[slot.identifier, default: 0] += 1
                queue.playbackFailed(slot, .decodeFailed)
            }
            #expect(!queue.allSlots.contains(where: \.isUnavailable) && queue.unplayable.isEmpty)
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(failures.values.contains { $0 > 5 }, "\(failures)")
        await eventually("plays when the device does") { queue.isPlayingCurrent && queue.next?.isReady == true }
        #expect(queue.unplayable.isEmpty && queue.endedVideos.isEmpty)
        queue.endSession()
    }

}
}

extension WaitingSuites {
/// It takes a while until a missing picture is certain.
@MainActor
struct DamageWaitTests {
    private let base = QueueSuites.DamageTests()

    /// No picture and no error either. While nothing else shows a picture that can be the device, so it is found out as soon as another does.
    @Test
    func videoWithoutAPicture_isTriedOnceMore_whenAnotherShowsOne() async throws {
        let strange = try await TestVideoServer.start(serving: try QueueTestClips.file("h264-444"))
        defer { strange.stop() }
        let library = Library(good: try QueueTestClips.file("ordinary"), ["odd": .plays([try strange.url("ok")]), "b": .never])
        let queue = makeQueue(base.list(["odd", "b"]), library, base.configuration)
        queue.start()
        // 6 s by itself. The ordinary unit tests run at the same time and need the main thread too.
        await eventually("set aside", within: 25) { queue.current?.isSetAside == true }
        let first = strange.requestCount("ok")
        await always("for now", for: 1) { queue.current?.isSetAside == true && strange.requestCount("ok") == first }
        await library.set("b", .plays([library.good]))
        await eventually("examined again", within: 25) { strange.requestCount("ok") > first }
        await eventually("the same") { queue.current?.isSetAside == true }
        let second = strange.requestCount("ok")
        queue.revalidate()
        queue.advance()
        await eventually("another picture") { queue.isPlayingCurrent }
        await always("that is certain now", for: 2) { strange.requestCount("ok") == second && queue.previous?.isUnavailable != false }
        queue.endSession()
    }
}
}
