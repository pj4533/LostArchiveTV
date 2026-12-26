//
//  StoredQueueTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension QueueSuites {
/// Videos in a queue that can be played from the byte store.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct StoredQueueTests {
    /// A list in which `odd` can be played directly, from two servers and the permanent address, and then in pieces.
    @MainActor private struct Scene {
        let films: FilmScene
        let queue: PlaybackQueue
        let server: TestVideoServer
        var odd: QueueSlot? { queue.allSlots.first { $0.identifier == "odd" } }
        func end() {
            queue.endSession()
            server.stop()
        }
    }

    private static let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)

    /// Longer than the stock: in a short list the same video is there twice, and the two share what they have.
    private static let names = ["a", "odd"] + (1...30).map { "good\($0)" }

    private func scene(methods: [PlaybackMethod] = [.indexed], names: [String] = names) async throws -> Scene {
        let films = try await FilmScene("ordinary.mp4"), good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good), library = Library(good: good), mirror = try films.web.url()
        let permanent = try server.url("ok", "permanent.mp4")
        let sources = try [server.url("ok", "one.mp4"), server.url("ok", "two.mp4"), permanent].map {
            PlaybackSource.direct(file: Self.file, url: $0, download: permanent)
        } + methods.map { .stored(file: Self.file, method: $0, mirrors: [mirror], download: permanent) }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = Set(methods).union([.direct])
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: Self.file,
                                    videoURL: permanent, asset: sources[0].asset, startPosition: 0, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        return Scene(films: films, queue: queue, server: server)
    }

    /// Direct has failed with the whole file in hand, wherever it came from. That says nothing about the other way.
    @Test func failuresAreKeptPerMethod() async throws {
        let scene = try await scene()
        defer { scene.end() }
        scene.queue.start()
        await eventually("ready") { scene.odd?.isReady == true }
        let odd = try #require(scene.odd)
        #expect(odd.source?.method == .direct && odd.session == nil && odd.methodName == "direct")

        scene.queue.playbackFailed(odd, .noPicture)

        #expect(odd.source?.method == .indexed && odd.methodName == "indexed")
        #expect(odd.tried == ["film.mp4": [.direct]] && odd.unfit.isEmpty && !odd.isUnavailable)
        #expect(odd.session?.owners == 1 && scene.films.films.count == 1)
        #expect(!odd.isPrimed && odd.heldBytes == 0)
    }

    /// Another server may hold a good copy. Only then the next way.
    @Test func damagedCopy_isLookedForOnAllServers_beforeTheNextMethod() async throws {
        let scene = try await scene()
        defer { scene.end() }
        scene.queue.start()
        var hosts: [String] = []
        for _ in 0..<3 {
            await eventually("ready") { scene.odd?.isReady == true && scene.odd?.isStored == false }
            let odd = try #require(scene.odd)
            hosts.append(odd.source?.directURL?.lastPathComponent ?? "")
            scene.queue.playbackFailed(odd, .undecodable)
            if odd.isStored { break }
            #expect(odd.tried.isEmpty)
        }
        #expect(hosts == ["one.mp4", "two.mp4"])
        #expect(scene.odd?.source?.method == .indexed)
    }

    @Test func allWaysFailed_setsTheVideoAside_andLetsTheFilmGo() async throws {
        let scene = try await scene()
        defer { scene.end() }
        scene.queue.start()
        await eventually("ready") { scene.odd?.isReady == true }
        let odd = try #require(scene.odd)
        scene.queue.playbackFailed(odd, .noPicture)
        let session = try #require(odd.session)
        // For now the player gets an asset that cannot load, and any player will do
        await eventually("has a player") { odd.player != nil }
        scene.queue.playbackFailed(odd, .noPicture)
        #expect(odd.state == .setAside(.method([.transport, .packagedCopy, .packagedConvert])))
        #expect(odd.session == nil && session.isEnded && scene.films.films.count == 0)
    }

    /// A switch that is on in a build without the library. The video goes on in its other ways, or waits for that one.
    @Test func methodThatIsNotInTheBuild_isPassedOver() async throws {
        let scene = try await self.scene(methods: [.transport, .indexed]), alone = try await self.scene(methods: [.transport])
        defer { scene.end(); alone.end() }
        for each in [scene, alone] {
            each.queue.start()
            await eventually("ready") { each.odd?.isReady == true }
            each.queue.playbackFailed(try #require(each.odd), .noPicture)
        }
        #expect(scene.odd?.source?.method == .indexed && scene.odd?.session != nil)
        #expect(alone.odd?.isUnavailable == true, "\(String(describing: alone.odd?.state))")
        #expect(alone.films.films.count == 0)
    }

    // MARK: - Who has a film

    @Test func noSessionOutlivesItsSlots() async throws {
        let scene = try await scene()
        defer { scene.end() }
        scene.queue.start()
        await eventually("ready") { scene.odd?.isReady == true }
        let odd = try #require(scene.odd)
        scene.queue.playbackFailed(odd, .noPicture)
        let session = try #require(odd.session)
        scene.queue.endSession()
        #expect(odd.session == nil && session.owners == 0 && session.isEnded && scene.films.films.count == 0)
    }

    /// Far away a slot lets go of its data. For a stored film that is the session.
    @Test func releasedData_isTheFilm_andComesBackOnDemand() async throws {
        let scene = try await scene()
        defer { scene.end() }
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "odd", collection: "test")))
        let stored = PlaybackSource.stored(file: Self.file, method: .indexed, mirrors: [try scene.films.web.url()], download: try scene.films.web.url())
        #expect(scene.queue.setSource(slot, stored))
        let first = try #require(slot.session)
        // Setting it again keeps the film
        #expect(scene.queue.setSource(slot, stored) && slot.session === first && first.owners == 1)
        slot.releaseData()
        #expect(slot.session == nil && first.isEnded && slot.source == stored)
        let second = try #require(scene.queue.takeSession(slot))
        #expect(second !== first && second.owners == 1 && scene.queue.takeSession(slot) === second && second.owners == 1)
        // Back to a source without a film
        scene.queue.setSource(slot, .direct(file: Self.file, url: try scene.films.web.url(), download: try scene.films.web.url()))
        #expect(slot.session == nil && second.isEnded && scene.films.films.count == 0)
    }

    /// A film that a list row has prepared comes with an owner.
    @Test func preparedFilm_changesHands() async throws {
        let scene = try await scene()
        defer { scene.end() }
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "item", collection: "test")))
        let stored = PlaybackSource.stored(file: Self.file, method: .indexed, mirrors: [try scene.films.web.url()], download: try scene.films.web.url())
        let session = try scene.films.session()
        session.retain()
        #expect(scene.queue.setSource(slot, stored, session: session) && slot.session === session && session.owners == 1)
        slot.releaseData()
        #expect(session.isEnded)
    }

    /// In a list shorter than the stock.
    @Test func sameVideoTwice_isOneFilm() async throws {
        let scene = try await scene()
        defer { scene.end() }
        let slots = (0..<2).map { _ in QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "odd", collection: "test"))) }
        let url = try scene.films.web.url(), stored = PlaybackSource.stored(file: Self.file, method: .indexed, mirrors: [url], download: url)
        for slot in slots {
            slot.video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: Self.file,
                                     videoURL: url, asset: stored.asset, startPosition: 0, addedToFavoritesAt: nil, totalFiles: 1)
        }
        scene.queue.setSource(slots[0], stored)
        slots[0].heldBytes = 1000
        slots[1].share(slots[0], from: 3)
        let session = try #require(slots[1].session)
        #expect(session === slots[0].session && session.owners == 2 && slots[1].heldBytes == 0 && slots[1].isPrimed && slots[1].source == stored)
        slots[0].releaseData()
        #expect(!session.isEnded)
        slots[1].releaseData()
        #expect(session.isEnded)
    }

    @Test func forgottenSlot_letsTheFilmGo() async throws {
        let scene = try await scene()
        defer { scene.end() }
        var slot: QueueSlot? = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "odd", collection: "test")))
        let url = try scene.films.web.url()
        if let slot { scene.queue.setSource(slot, .stored(file: Self.file, method: .indexed, mirrors: [url], download: url)) }
        let session = try #require(slot?.session)
        slot = nil
        await eventually("the film is let go") { session.isEnded && scene.films.films.count == 0 }
    }

    // MARK: - The trim screen

    /// The file itself for whatever AVFoundation reads, and pieces of the film for the rest.
    @Test(arguments: [false, true]) func trimming_getsTheFileOrTheFilm(needsPieces: Bool) async throws {
        let scene = try await scene(names: ["odd"] + Self.names.dropFirst(2))
        defer { scene.end() }
        let storage = try TestDefaults()
        let model = QueueFeedViewModel(favoritesManager: FavoritesManager(defaults: storage.defaults), queue: scene.queue)
        scene.queue.start()
        await eventually("plays") { scene.queue.current?.isReady == true && model.currentVideoTime?.isNumeric == true }
        let slot = try #require(scene.queue.current), url = try scene.films.web.url()
        guard case .file(let direct) = model.currentClipSource else { Issue.record("a direct video is a file"); return }
        #expect(direct == slot.video?.videoURL)

        // The player goes on, so there is a time
        scene.queue.setSource(slot, .stored(file: Self.file, method: .indexed, mirrors: [url], download: url, needsPieces: needsPieces))
        let session = try #require(slot.session)
        switch model.currentClipSource {
        case .film(let clip):
            #expect(needsPieces && session.owners == 2 && clip.place >= 0)
        case .file(let file): #expect(!needsPieces && file == url && session.owners == 1)
        case nil: Issue.record("nothing to trim")
        }
        await eventually("the clip is let go") { session.owners == 1 }

        // Direct has shown that it cannot read the file, so trimming could not either
        slot.tried = ["film.mp4": [.direct]]
        guard case .film = model.currentClipSource else { Issue.record("it was to be a film"); return }
    }
}
}
