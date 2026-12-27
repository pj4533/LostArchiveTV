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

    /// A list in which `odd` is played from the byte store first, and directly after that.
    ///
    /// - Parameters:
    ///   - start: where `odd` begins to play.
    ///   - seconds: the length of `odd` by its metadata.
    private func stored(_ films: FilmScene, names: [String] = ["odd"] + names.dropFirst(2), start: Double = 0, seconds: Double? = nil,
                        configure: (inout PlaybackQueue.Configuration) -> Void = { _ in },
                        ways: ((ArchiveFile, _ mirror: URL, _ permanent: URL) throws -> [PlaybackSource])? = nil) async throws -> Scene {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good), library = Library(good: good), mirror = try films.web.url()
        let permanent = try server.url("ok", "permanent.mp4")
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: seconds.map { "\($0)" })
        let sources = try ways?(file, mirror, permanent) ?? [PlaybackSource.stored(file: file, method: .indexed, mirrors: [mirror], download: permanent),
                       .direct(file: file, url: permanent, download: permanent)]
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, .indexed]
        configure(&configuration)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            // Each slot gets an asset of its own, which cannot load anything: the film is in the session
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: permanent, asset: sources[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        return Scene(films: films, queue: queue, server: server)
    }

    private static func time(of slot: QueueSlot?) -> Double { slot?.player?.currentTime().seconds ?? -1 }

    // MARK: - A film loads and plays

    /// 100 minutes with an index of 2 MB, from a server that needs 13 seconds for it over one connection. The file itself would
    /// show nothing before all of that has come.
    @Test func indexedVideo_playsInAQueue() async throws {
        let film = try await RepeatedFilm.long(), place = 4000.0
        let scene = try await stored(FilmScene(content: film.data, pace: 150_000), start: place, seconds: film.seconds)
        defer { scene.end() }
        scene.queue.start()

        await eventually("moving", within: 30) { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > place + 0.3 }
        let odd = try #require(scene.queue.current)
        #expect(scene.films.web.sentBytes < film.index.count, "moving before the index could have come")
        #expect(odd.identifier == "odd" && odd.source?.method == .indexed && odd.methodName == "indexed")
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty)
        #expect(abs(odd.startTime - place) < 2.01 && Self.time(of: odd) < place + 10)
        let session = try #require(odd.session)
        #expect(session.owners == 1 && scene.films.films.count == 1 && scene.films.films.ports == 1)
        // The player of a film is told to load little ahead, and nobody sets that back after the landing
        let item = try #require(odd.player?.currentItem)
        await always("the forward buffer of a film", for: 1.5) { item.preferredForwardBufferDuration == SlotReadiness.neededSeconds }
        #expect(odd.player?.allowsExternalPlayback == false)

        scene.queue.endSession()
        #expect(session.isEnded && scene.films.films.count == 0)
    }

    /// AVPlayer says after one piece that it will keep up, which is not true. And while the bytes are late, nothing that takes
    /// long is a failure: the deadlines here are a second.
    @Test func halfSpeedSource_isNotReadyWithOneFragment_andNeverFails() async throws {
        // 40 seconds in 83 kB, from a server that sends 1 kB each second
        let scene = try await stored(FilmScene("ordinary.mp4", pace: 1000), seconds: 40)
        defer { scene.end() }
        scene.queue.start()
        await eventually("on screen") { scene.queue.current?.identifier == "odd" }
        let odd = try #require(scene.queue.current)

        var believed = false, wrong: [String] = [], waitsBefore = false, waitsAgain = false, piecesWhenReady: Int?
        await eventually("8 seconds of film", within: 80) {
            guard let session = odd.session else { return false }
            if odd.state == .buffering, let reading = odd.lastReading, reading.status == .readyToPlay, reading.isLikelyToKeepUp,
               !reading.lacksPicture, session.stretch(from: reading.time).pieces == 1 { believed = true }
            if odd.isReady, piecesWhenReady == nil { piecesWhenReady = session.stretch(from: odd.startTime).pieces }
            if odd.state == .waiting || odd.attempts > 0 || !odd.isStored { wrong.append("\(odd.state) \(odd.attempts) \(odd.methodName)") }
            if scene.queue.isStarved(odd) {
                if Self.time(of: odd) > 0.5 { waitsAgain = true } else { waitsBefore = true }
            }
            return Self.time(of: odd) > 8 || !wrong.isEmpty
        }
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(believed, "The player never believed in one piece, so nothing was tested")
        #expect((piecesWhenReady ?? 0) >= 2, "ready with \(String(describing: piecesWhenReady)) pieces")
        #expect(waitsBefore && waitsAgain, "The source was too fast to test anything")
        #expect(odd.isReady && odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.source?.method == .indexed)
    }

    /// A player that prefers the keyframe behind the start is in the next piece, and one piece is all it wants. Nobody asked for the
    /// second one, so the film was not late but stuck, and gave way to the file after a minute.
    @Test func playerInAnotherPiece_getsWhatItNeeds() async throws {
        let scene = try await stored(FilmScene("uneven-keyframes.mp4"), seconds: 40)
        defer { scene.end() }
        scene.queue.start()
        await eventually("on screen") { scene.queue.current?.identifier == "odd" }
        let odd = try #require(scene.queue.current)
        await eventually("open") { odd.player != nil && odd.opening == nil }
        let session = try #require(odd.session)
        #expect(!session.stretch(from: 21).isEnough && !session.isStarved(at: 21))
        scene.queue.buildWhereItIs(odd, SlotReadiness.Snapshot(status: .readyToPlay, time: 21))
        #expect(odd.opening != nil, "the queue asks, and does not leave it to the player")
        await eventually("made") { session.stretch(from: 21).isEnough }
        #expect(odd.attempts == 0 && odd.source?.method == .indexed)
    }

    /// FLAC in MP4 is not carried: the film says so as soon as it has read the index. That is no trouble, so nothing waits.
    @Test func refusedKind_goesToTheNextMethod_withoutAWait() async throws {
        let scene = try await stored(FilmScene("carried-flac.mp4"))
        defer { scene.end() }
        scene.queue.start()
        var waited = false
        await eventually("plays in the other way") {
            if scene.queue.current?.state == .waiting { waited = true }
            return scene.queue.current?.isReady == true
        }
        let odd = try #require(scene.queue.current)
        #expect(odd.identifier == "odd" && odd.source?.method == .direct && odd.session == nil)
        #expect(odd.tried == ["film.mp4": [.indexed]] && odd.unfit.isEmpty)
        #expect(!waited && odd.waits == 0 && odd.attempts == 1)
        await eventually("the film is let go") { scene.films.films.count == 0 }
    }

    /// A list that is shorter than the stock has every video more than once. They are one film with one port.
    @Test func sameVideoTwice_inAListShorterThanTheStock() async throws {
        let scene = try await stored(FilmScene("ordinary.mp4"), names: ["odd", "a"])
        defer { scene.end() }
        scene.queue.start()
        await eventually("the first one plays") { scene.queue.current?.isReady == true && scene.queue.ahead.count >= 2 }
        let first = try #require(scene.queue.current), second = scene.queue.ahead[1]
        #expect(first.identifier == "odd" && second.identifier == "odd" && first !== second)
        await eventually("the second one can be swiped to") { second.isSwipeReady }
        scene.queue.advance()
        scene.queue.advance()
        await eventually("both are ready") { first.isReady && second.isReady && Self.time(of: second) > 0.3 }
        let session = try #require(second.session)
        #expect(first.session === session && session.owners >= 2)
        #expect(scene.films.films.count == 1 && scene.films.films.ports == 1)
        #expect(first.player?.currentItem?.asset !== second.player?.currentItem?.asset, "an asset for each item")
        #expect(scene.queue.allSlots.allSatisfy { $0.attempts == 0 })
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
        // While it waits for bytes, a film cannot fail
        await eventually("plays as a film") { odd.isReady && odd.isStored }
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

    /// The one on screen decides who gets the converter and the connections. A film that was left ready kept its rank for good.
    @Test func swiping_changesThePriorityOfFilmsThatAreReady() async throws {
        let scene = try await stored(try await FilmScene("ordinary.mp4"))
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays") { scene.queue.current?.identifier == "odd" && scene.queue.current?.isReady == true }
        let odd = try #require(scene.queue.current)
        #expect(odd.toldPriority == .current)
        scene.queue.advance()
        await eventually("is left", within: 3) { odd.toldPriority == .neighbour }
        #expect(odd.isReady || odd.isPrimed)
        scene.queue.goBack()
        await eventually("is back", within: 3) { odd.toldPriority == .current }
    }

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

    /// Only the end of the upload arrived. The film plays from its index, but nobody can open the file, so the trim screen must not
    /// get that. Direct was never tried, because the look into the file has shown the damage.
    @Test func restoredFilm_isTrimmedFromItsPieces() async throws {
        let films = try await FilmScene("end-only.mov"), url = try films.web.url()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let kind = await MediaProbe().kind(of: file, stored: FilmSource(file: file, method: .indexed, mirrors: [url]).stored(identifier: "look"),
                                           store: films.store, priority: .current)
        #expect(kind.findings == [.endOnly])
        let scene = try await stored(films, ways: { file, mirror, permanent in
            try VideoResolver.routed([file], direct: [.direct(file: file, url: mirror, download: permanent)], settings: .init(methods: [.direct, .indexed]),
                                     kinds: [file.name: kind]) { _ in ([mirror], permanent) }
        })
        defer { scene.end() }
        let storage = try TestDefaults()
        let model = QueueFeedViewModel(favoritesManager: FavoritesManager(defaults: storage.defaults), queue: scene.queue)
        scene.queue.start()
        await eventually("plays") { scene.queue.current?.isReady == true && model.currentVideoTime?.isNumeric == true }
        #expect(scene.queue.current?.sources.map(\.method) == [.indexed])

        let source = try #require(model.currentClipSource), download = TrimDownloadViewModel()
        guard case .film = source else { Issue.record("the trim screen gets the damaged file"); return }
        var written: ClipFile?
        download.start(identifier: "odd", source: source) { written = $0 }
        await eventually("the clip is written", within: 30) { written != nil || download.errorMessage != nil }
        let clip = try #require(written, "\(download.errorMessage ?? "")")
        defer { try? FileManager.default.removeItem(at: clip.url) }
        #expect(try await AVURLAsset(url: clip.url).loadTracks(withMediaType: .video).count == 1)
        let damaged = AVURLAsset(url: try QueueTestClips.file("end-only", type: "mov"))
        await #expect(throws: (any Error).self) { _ = try await damaged.loadTracks(withMediaType: .video) }
    }
}
}
